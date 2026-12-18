import Foundation

enum ReleaseDate {
    static func parse(_ string: String?) -> Date? {
        guard let string, string.utf8.count == 10 else { return nil }
        let parts = string.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              string.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }),
              let year = Int(parts[0]), (1...9999).contains(year), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day], from: date) == components else { return nil }
        return date
    }

    static func string(_ date: Date) -> String {
        localDay(date, timeZone: TimeZone(secondsFromGMT: 0)!)
    }

    // Reading events are instants. Their calendar day belongs to the reader's time zone.
    static func localDate(_ string: String?, timeZone: TimeZone = .current) -> Date? {
        guard let utc = parse(string) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = calendar.dateComponents([.year, .month, .day], from: utc)
        calendar.timeZone = timeZone
        return calendar.date(from: components)
    }

    static func localDay(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}

struct LibraryPage: Sendable {
    let books: [BookProgress]
    let nextOffset: Int
    let hasMore: Bool
}

enum LibraryAPI {
    static let editionsQuery = """
    query EditionsForBook($bookId: Int!) {
      editions(
        where: {book_id: {_eq: $bookId}},
        order_by: [{users_count: desc_nulls_last}, {id: asc}]
      ) {
        id
        title
        isbn_10
        isbn_13
        pages
        audio_seconds
        release_date
        language { code2 language }
        publisher { name }
        image { url }
        reading_format { format }
      }
    }
    """
    static let fields = """
    id book_id status_id edition_id rating updated_at
    user_book_reads(order_by: {id: desc}, limit: 1) { id started_at finished_at progress_pages progress_seconds edition_id }
    book { id title rating release_date cached_contributors image { url } }
    edition { id title pages audio_seconds release_date reading_format { format } image { url } }
    """
    static let pageQuery = """
    query LibraryPage($status: Int!, $offset: Int!, $limit: Int!, $order: [user_books_order_by!]!) {
      me {
        user_books(where: {status_id: {_eq: $status}}, order_by: $order, offset: $offset, limit: $limit) {
          \(fields)
        }
      }
    }
    """
    static let libraryUserQuery = """
    query LibraryUser($username: citext!) {
      users(where: {username: {_eq: $username}}, limit: 1) { id username }
    }
    """
    static let otherUserPageQuery = """
    query OtherLibraryPage($userID: Int!, $status: Int!, $offset: Int!, $limit: Int!, $order: [user_books_order_by!]!) {
      user_books(where: {user_id: {_eq: $userID}, status_id: {_eq: $status}}, order_by: $order, offset: $offset, limit: $limit) {
        \(fields)
      }
    }
    """
    static let currentBookQuery = """
    query LibraryBook($bookID: Int!) {
      me {
        user_books(where: {book_id: {_eq: $bookID}}, order_by: {id: desc}, limit: 1) { \(fields) }
      }
    }
    """
    static let identityQuery = "query SoftcoverIdentity { me { id username } }"

    static func request(_ query: String, variables: [String: Any] = [:], authorization: String? = nil, fresh: Bool = false, cost: Int = 1) async throws -> Data {
        let auth = authorization ?? HardcoverConfig.authorizationHeaderValue
        let account = authorization == nil ? HardcoverConfig.accountIdentifier : auth
        guard !auth.isEmpty else { throw HardcoverNetworkError.signIn }
        var request = URLRequest(url: URL(string: "https://api.hardcover.app/v1/graphql")!)
        request.httpMethod = "POST"
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables], options: [.sortedKeys])
        let (data, _) = try await HardcoverHTTP.shared.data(for: request, cacheTTL: fresh ? 0 : 60, cost: cost)
        try Task.checkCancellation()
        if authorization == nil, account != HardcoverConfig.accountIdentifier { throw HardcoverNetworkError.accountChanged }
        return data
    }

    static let privacyQuery = """
    query AccountPrivacy { me { account_privacy_setting_id } }
    """
    static let addMutation = """
    mutation AddBook($object: UserBookCreateInput!) {
      insert_user_book(object: $object) { error user_book { id book_id status_id } }
    }
    """
    static let updateMutation = """
    mutation UpdateBook($id: Int!, $object: UserBookUpdateInput!) {
      update_user_book(id: $id, object: $object) { error user_book { id } }
    }
    """

    static func privacySetting() async throws -> Int {
        struct Response: Decodable {
            struct Payload: Decodable {
                struct User: Decodable { let account_privacy_setting_id: Int }
                let me: [User]
            }
            let data: Payload
        }
        let data = try await request(privacyQuery, fresh: true)
        guard let privacy = try JSONDecoder().decode(Response.self, from: data).data.me.first?.account_privacy_setting_id,
              privacy > 0 else { throw HardcoverNetworkError.invalidResponse }
        return privacy
    }

    static func addBook(id: Int, edition: Int?, status: Int) async -> Bool {
        let account = HardcoverConfig.accountIdentifier
        do {
            let privacy = try await privacySetting()
            guard account == HardcoverConfig.accountIdentifier else { return false }
            var fields: [String: Any] = ["book_id": id, "status_id": status, "privacy_setting_id": privacy]
            if status == 1 { fields["user_date"] = ReleaseDate.localDay(Date()) }
            fields["edition_id"] = edition
            let data = try await request(addMutation, variables: ["object": fields])
            let row = try mutationRow(data, action: "insert_user_book")
            return row["book_id"] as? Int == id && row["status_id"] as? Int == status
        } catch { return false }
    }

    static func updateBook(id: Int, fields: [String: Any]) async throws {
        let data = try await request(updateMutation, variables: ["id": id, "object": fields])
        let row = try mutationRow(data, action: "update_user_book")
        guard row["id"] as? Int == id else { throw HardcoverNetworkError.invalidResponse }
    }

    private static func mutationRow(_ data: Data, action: String) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any], let result = payload[action] as? [String: Any],
              (result["error"] as? String)?.isEmpty != false, let row = result["user_book"] as? [String: Any],
              let id = row["id"] as? Int, id > 0 else { throw HardcoverNetworkError.invalidResponse }
        return row
    }

    static func identity(authorization: String? = nil, fresh: Bool = false) async throws -> MeUser {
        let data = try await request(identityQuery, authorization: authorization, fresh: fresh)
        guard let user = try JSONDecoder().decode(GraphQLMeResponse.self, from: data).data?.me?.first else {
            throw HardcoverNetworkError.invalidResponse
        }
        return user
    }

    static func page(status: Int, offset: Int = 0, limit: Int = 50, username: String? = nil, fresh: Bool = false) async throws -> LibraryPage {
        guard offset >= 0, (1...100).contains(limit) else { throw HardcoverNetworkError.invalidResponse }
        let query: String
        var variables: [String: Any] = ["status": status, "offset": offset, "limit": limit + 1]
        if let username {
            let data = try await request(libraryUserQuery, variables: ["username": username])
            struct Response: Decodable { struct Value: Decodable { let users: [MeUser] }; let data: Value }
            guard let user = try JSONDecoder().decode(Response.self, from: data).data.users.first else { throw HardcoverNetworkError.invalidResponse }
            variables["userID"] = user.id
            query = otherUserPageQuery
        } else { query = pageQuery }
        let recentlyAdded = AppGroup.defaults.string(forKey: "CurrentlyReadingSortOrder") == "recentlyAdded"
        let order = status == 2 && !recentlyAdded ? [["updated_at": "desc"], ["id": "desc"]] : [["id": "desc"]]
        variables["order"] = order
        let data = try await request(query, variables: variables, fresh: fresh)
        let rows = try decodeUserBooks(data)
        return LibraryPage(books: rows.prefix(limit).compactMap(makeBook), nextOffset: offset + min(limit, rows.count), hasMore: rows.count > limit)
    }

    static func ownBook(bookID: Int, fresh: Bool = false) async throws -> BookProgress? {
        let data = try await request(currentBookQuery, variables: ["bookID": bookID], fresh: fresh)
        let rows = try decodeUserBooks(data)
        guard let row = rows.first else { return nil }
        guard let book = makeBook(row) else { throw HardcoverNetworkError.invalidResponse }
        return book
    }

    private static func decodeUserBooks(_ data: Data) throws -> [UserBook] {
        struct Response: Decodable {
            struct Payload: Decodable {
                struct CurrentUser: Decodable { let user_books: [UserBook]? }
                let user_books: [UserBook]?
                let me: [CurrentUser]?
            }
            let data: Payload?
        }
        let payload = try JSONDecoder().decode(Response.self, from: data).data
        if let rows = payload?.user_books { return rows }
        if let rows = payload?.me?.first?.user_books { return rows }
        throw HardcoverNetworkError.invalidResponse
    }

    static func makeBook(_ row: UserBook) -> BookProgress? {
        guard let source = row.book, let id = row.id else { return nil }
        let edition = row.edition
        let audio = edition?.isAudiobook ?? false
        let current = row.userBookReads?.first
        let total = audio ? edition?.totalMinutes ?? 0 : edition?.pages ?? 0
        let rawUnits = audio ? (current?.progressSeconds ?? 0) / 60 : current?.progressPages ?? 0
        let units = max(0, total > 0 ? min(rawUnits, total) : rawUnits)
        let release = edition?.releaseDate ?? source.releaseDate
        let title = edition?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return BookProgress(
            id: String(id), title: (title.isEmpty ? source.title : title).decodedHTMLEntities,
            author: source.contributions?.compactMap { $0.author?.name }.joined(separator: ", ") ?? "",
            coverImageUrl: edition?.image?.url ?? source.image?.url,
            progress: total > 0 ? min(1, max(0, Double(units) / Double(total))) : 0,
            totalPages: edition?.pages ?? 0, currentPage: audio ? 0 : units,
            bookId: source.id, userBookId: id, editionId: row.editionId, originalTitle: source.title.decodedHTMLEntities,
            editionAverageRating: source.rating, userRating: row.rating, releaseDate: release,
            isAudiobook: audio, totalMinutes: edition?.totalMinutes ?? 0, currentMinute: audio ? units : 0,
            readingFormat: edition?.readingFormat?.format, statusId: row.statusId, parsedReleaseDate: ReleaseDate.parse(release)
        )
    }
}

/// An empty list means no read exists. A failed or partial lookup must never trigger an insert.
enum ReadingRecordAPI {
    static let contextQuery = """
    query ReadingContext($id: Int!, $day: date!) {
      me {
        user_books(where: {id: {_eq: $id}}, limit: 1) {
          id edition_id
          ongoing: user_book_reads(where: {finished_at: {_is_null: true}}, order_by: {id: desc}, limit: 1) {
            id started_at
          }
          completed: user_book_reads(where: {finished_at: {_eq: $day}}, limit: 1) { id }
        }
      }
    }
    """
    static let insertMutation = """
    mutation InsertRead($id: Int!, $object: DatesReadInput!) {
      result: insert_user_book_read(user_book_id: $id, user_book_read: $object) {
        error user_book_read { id }
      }
    }
    """
    static let updateMutation = """
    mutation UpdateRead($id: Int!, $object: DatesReadInput!) {
      result: update_user_book_read(id: $id, object: $object) { error user_book_read { id } }
    }
    """
    struct Context: Decodable {
        struct Read: Decodable { let id: Int; let started_at: String? }
        let id: Int
        let edition_id: Int?
        let ongoing: [Read]
        let completed: [Read]
    }

    private static func context(id: Int, day: String) async throws -> Context {
        struct Response: Decodable {
            struct Payload: Decodable {
                struct User: Decodable { let user_books: [Context] }
                let me: [User]
            }
            let data: Payload
        }
        let data = try await LibraryAPI.request(contextQuery, variables: ["id": id, "day": day], fresh: true)
        guard let row = try JSONDecoder().decode(Response.self, from: data).data.me.first?.user_books.first,
              row.id == id, (row.ongoing + row.completed).allSatisfy({ $0.id > 0 }) else {
            throw HardcoverNetworkError.invalidResponse
        }
        return row
    }

    @discardableResult
    private static func save(userBookID: Int, readID: Int?, fields: [String: Any], actionAt: Date?) async throws -> Int {
        struct Response: Decodable {
            struct Payload: Decodable {
                struct Result: Decodable { let error: String?; let user_book_read: Context.Read }
                let result: Result
            }
            let data: Payload
        }
        var object = fields
        if let actionAt {
            object["action_at"] = ISO8601DateFormatter().string(from: actionAt)
            object["action"] = fields["finished_at"] == nil ? "progress_updated" : "user_book_read_finished"
        }
        let data = try await LibraryAPI.request(readID == nil ? insertMutation : updateMutation,
            variables: ["id": readID ?? userBookID, "object": object], fresh: true)
        let result = try JSONDecoder().decode(Response.self, from: data).data.result
        guard result.error?.isEmpty != false, result.user_book_read.id > 0,
              readID == nil || result.user_book_read.id == readID else { throw HardcoverNetworkError.invalidResponse }
        return result.user_book_read.id
    }

    static func changeEdition(id: Int, edition: Int) async throws {
        let account = HardcoverConfig.accountIdentifier
        try await HardcoverWriteScope.$account.withValue(account) {
            let row = try await context(id: id, day: ReleaseDate.localDay(Date()))
            try await LibraryAPI.updateBook(id: id, fields: ["edition_id": edition])
            // Changing the active edition must never rewrite a finished read.
            if let active = row.ongoing.first {
                try await save(userBookID: id, readID: active.id, fields: ["edition_id": edition], actionAt: nil)
            }
        }
    }

    static func start(id: Int, edition: Int?, day: String) async throws -> Int {
        guard ReleaseDate.parse(day) != nil else { throw HardcoverNetworkError.invalidResponse }
        let row = try await context(id: id, day: day)
        var fields: [String: Any] = ["started_at": day]
        fields["edition_id"] = edition ?? row.edition_id
        return try await save(userBookID: id, readID: row.ongoing.first?.id, fields: fields, actionAt: nil)
    }

    static func saveDates(id: Int, readID: Int?, edition: Int?, start: String, end: String?) async throws {
        guard ReleaseDate.parse(start) != nil else { throw HardcoverNetworkError.invalidResponse }
        if let end {
            guard ReleaseDate.parse(end) != nil, start <= end else { throw HardcoverNetworkError.invalidResponse }
        } else if readID == nil {
            _ = try await Self.start(id: id, edition: edition, day: start)
            return
        }
        // A date edit must not reset page/time progress or switch the edition.
        var fields: [String: Any] = ["started_at": start]
        if let end { fields["finished_at"] = end }
        else { fields["finished_at"] = NSNull() }
        if readID == nil { fields["edition_id"] = edition }
        try await save(userBookID: id, readID: readID, fields: fields, actionAt: nil)
    }

    static func progress(id: Int, edition: Int?, units: Int, audio: Bool, actionAt: Date?) async throws {
        let factor = audio ? 60 : 1
        guard (0...Int(Int32.max) / factor).contains(units) else { throw HardcoverNetworkError.invalidResponse }
        let day = ReleaseDate.localDay(actionAt ?? Date())
        let row = try await context(id: id, day: day)
        let read = row.ongoing.first
        var fields: [String: Any] = [audio ? "progress_seconds" : "progress_pages": units * factor]
        fields["edition_id"] = edition ?? row.edition_id
        fields["started_at"] = read?.started_at ?? (read == nil ? day : nil)
        try await save(userBookID: id, readID: read?.id, fields: fields, actionAt: actionAt)

        // Refresh activity (#8). Progress is already committed even if this ancillary request fails.
        try? await LibraryAPI.updateBook(id: id, fields: ["user_date": day])
    }

    static func finish(id: Int, edition: Int?, pages: Int?, actionAt: Date?, finalUnits: Int? = nil, audio: Bool = false,
                       updateStatus: () async -> Bool) async throws -> Bool {
        let day = ReleaseDate.localDay(actionAt ?? Date())
        let row = try await context(id: id, day: day)
        let action = FinishBookWorkflow.readAction(ongoingReadId: row.ongoing.first?.id,
            alreadyFinishedToday: !row.completed.isEmpty, existingStartDate: nil)
        // Changing status first can create an extra completed read on Hardcover.
        return await FinishBookWorkflow.run(action: action) { action in
            var fields: [String: Any] = ["finished_at": day]
            let readID: Int?
            switch action {
            case .none: return true
            case .update(let existing):
                readID = existing
                fields["started_at"] = row.ongoing.first?.started_at
            case .insert(let started):
                readID = nil
                if let started, started <= day { fields["started_at"] = started }
                fields["edition_id"] = edition ?? row.edition_id
                if !audio, let pages { fields["progress_pages"] = max(0, pages) }
            }
            if let finalUnits {
                let factor = audio ? 60 : 1
                guard (0...Int(Int32.max) / factor).contains(finalUnits) else { return false }
                fields[audio ? "progress_seconds" : "progress_pages"] = finalUnits * factor
            }
            do {
                try await save(userBookID: id, readID: readID, fields: fields, actionAt: actionAt)
                return true
            } catch { return false }
        } updateStatus: {
            await updateStatus()
        }
    }
}

enum LibrarySnapshot {
    struct Value: Codable { var books: [BookProgress]; let date: Date; let complete: Bool; var stale = false }
    private static func key(status: Int) -> String {
        "LibrarySnapshot.\(HardcoverRequestScheduler.accountKey(HardcoverConfig.accountIdentifier)).\(status)"
    }
    static func load(status: Int, maxAge: TimeInterval = 86400) -> Value? {
        guard !HardcoverConfig.apiKey.isEmpty,
              let data = AppGroup.defaults.data(forKey: key(status: status)),
              let value = try? JSONDecoder().decode(Value.self, from: data), Date().timeIntervalSince(value.date) < maxAge else { return nil }
        return value
    }
    static func save(_ books: [BookProgress], status: Int, complete: Bool) {
        let lightweight = books.map { book in var copy = book; copy.coverImageData = nil; return copy }
        if let data = try? JSONEncoder().encode(Value(books: lightweight, date: Date(), complete: complete)) {
            AppGroup.defaults.set(data, forKey: key(status: status))
        }
    }
    static func clear() {
        for key in AppGroup.defaults.dictionaryRepresentation().keys where key.hasPrefix("LibrarySnapshot.") {
            AppGroup.defaults.removeObject(forKey: key)
        }
    }

    static func invalidate(status: Int) {
        guard var value = load(status: status) else { return }
        value.stale = true
        if let data = try? JSONEncoder().encode(value) { AppGroup.defaults.set(data, forKey: key(status: status)) }
    }

    static func update(book: BookProgress) {
        for status in [1, 2, 3] {
            guard var value = load(status: status), let index = value.books.firstIndex(where: { $0.id == book.id }) else { continue }
            if let target = book.statusId, target != status { value.books.remove(at: index) }
            else {
                var lightweight = book
                lightweight.coverImageData = nil
                value.books[index] = lightweight
            }
            if let data = try? JSONEncoder().encode(value) { AppGroup.defaults.set(data, forKey: key(status: status)) }
        }
    }
}
