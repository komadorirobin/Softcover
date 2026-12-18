import Foundation

/// Hardcover completion dates are calendar days. Session times are local instants.
struct ReadingYear {
    struct Read: Identifiable, Equatable {
        let id: Int
        let bookID: Int
        let title: String
        let author: String?
        let day: String
        let rating: Double?
        var coauthors: [String] = []
    }
    struct Passage: Identifiable, Equatable {
        let id: Int
        let entry: String
        let title: String
    }

    let year: Int
    let reads: [Read]
    let months: [Int]
    let favorite: Read?
    let author: String?
    let authorCount: Int
    let distinctBooks: Int
    let average: Double?
    let sessionMinutes: Int
    let sessions: Int
    let activeDays: Int
    let longestStreak: Int
    let weekdays: [Int]
    let periods: [Int]
    let dailyMinutes: Int
    let longestSession: Int
    var bestMonth: Int? { Self.peak(months) }
    var weekday: Int? { Self.peak(weekdays) }
    var period: Int? { Self.peak(periods) }
    var hasData: Bool { !reads.isEmpty || activeDays > 0 }
    static var current: Int { Calendar(identifier: .gregorian).component(.year, from: Date()) }

    static func peak(_ values: [Int]) -> Int? {
        guard let best = values.max(), best > 0 else { return nil }
        return values.firstIndex(of: best)
    }

    init(year: Int, reads records: [Read], events: [ReadingActivityEvent],
         sessions logs: [ReadingSessionRecord], timeZone: TimeZone = .current) {
        self.year = year
        var seen = Set<Int>()
        var histogram = [Int](repeating: 0, count: 12)
        var authors = [String:Int]()
        var rated = [Read]()
        var ratedIDs = Set<Int>()
        var titles = Set<Int>()
        var completed = [Read]()
        for read in records where read.day.hasPrefix("\(year)-") && ReleaseDate.parse(read.day) != nil {
            guard seen.insert(read.id).inserted, let month = Int(read.day.dropFirst(5).prefix(2)) else { continue }
            completed.append(read)
            histogram[month - 1] += 1
            let names = read.coauthors + [read.author].compactMap { $0 }
            for author in Set(names) where !author.isEmpty { authors[author, default: 0] += 1 }
            titles.insert(read.bookID)
            // Hardcover ratings belong to the book, even when it was read twice.
            if let value = read.rating, value > 0, value <= 5, ratedIDs.insert(read.bookID).inserted {
                rated.append(read)
            }
        }
        reads = completed
        distinctBooks = titles.count
        months = histogram
        let leading = authors.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.first
        author = leading?.key
        authorCount = leading?.value ?? 0
        favorite = rated.max { ($0.rating ?? 0) < ($1.rating ?? 0) }
        average = rated.isEmpty ? nil : rated.compactMap(\.rating).reduce(0,+) / Double(rated.count)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var days = Set(events.filter { calendar.component(.year, from: $0.date) == year }
            .map { calendar.startOfDay(for: $0.date) })
        var byWeekday = [Int](repeating: 0, count: 7)
        var byHour = [Int](repeating: 0, count: 4)
        var timedDays = Set<Date>()
        var seconds = 0.0, longest = 0.0, count = 0
        for log in logs where calendar.component(.year, from: log.endedAt) == year {
            guard log.durationSeconds.isFinite, log.durationSeconds > 0,
                  log.durationSeconds <= log.endedAt.timeIntervalSince(log.startedAt) + 1 else { continue }
            let day = calendar.startOfDay(for: log.endedAt)
            days.insert(day)
            timedDays.insert(day)
            seconds += log.durationSeconds
            longest = max(longest, log.durationSeconds)
            count += 1
            byWeekday[calendar.component(.weekday, from: day) - 1] += 1
            byHour[calendar.component(.hour, from: log.startedAt) / 6] += 1
        }
        var previous: Date?
        var best = 0, run = 0
        for day in days.sorted() {
            if let previous, calendar.dateComponents([.day], from: previous, to: day).day == 1 { run += 1 }
            else { run = 1 }
            previous = day
            best = max(best, run)
        }
        activeDays = days.count
        longestStreak = best
        sessions = count
        sessionMinutes = Int(seconds / 60)
        dailyMinutes = Int((seconds / 60 / Double(max(1, timedDays.count))).rounded())
        longestSession = Int(longest / 60)
        weekdays = byWeekday
        periods = byHour
    }
}

enum ReadingYearAPI {
    static let history = """
    query ReadingYear($user: Int!, $from: date!, $until: date!, $offset: Int!) {
      user_book_reads(where: {user_book: {user_id: {_eq: $user}}, finished_at: {_gte: $from, _lt: $until}},
        order_by: [{finished_at: desc}, {id: desc}], limit: 50, offset: $offset) {
        id finished_at
        edition { title }
        user_book { book_id rating book { title contributions(order_by: {id: asc}) { author { name } contribution contributor_role { slug } } } }
      }
    }
    """
    static let passages = """
    query YearPassages($user: Int!, $from: timestamp!, $until: timestamp!, $offset: Int!) {
      reading_journals(where: {user_id: {_eq: $user}, event: {_eq: "quote"}, created_at: {_gte: $from, _lt: $until}},
        order_by: {id: desc}, limit: 50, offset: $offset) {
        id entry book { title }
      }
    }
    """

    private struct Result<Row: Decodable>: Decodable {
        let data: [String: [Row]]
    }
    private struct Title: Decodable { let title: String? }
    private struct Row: Decodable {
        struct Item: Decodable {
            struct Book: Decodable {
                struct Credit: Decodable {
                    struct Role: Decodable { let slug: String? }
                    let author: BookAuthor?
                    let contribution: String?
                    let contributor_role: Role?
                    var writer: String? {
                        let role = (contributor_role?.slug ?? contribution ?? "").lowercased()
                        guard ["", "author", "writer", "co-author", "coauthor"].contains(role) else { return nil }
                        return author?.name
                    }
                }
                let title: String?
                let contributions: [Credit]?
            }
            let book_id: Int
            let rating: Double?
            let book: Book
        }
        let id: Int
        let finished_at: String?
        let user_book: Item?
        let edition: Title?
    }
    private struct QuoteRow: Decodable { let id: Int; let entry: String?; let book: Title? }

    private static func decodeRows<Row: Decodable>(_ data: Data, key: String) throws -> [Row] {
        do {
            guard let rows = try JSONDecoder().decode(Result<Row>.self, from: data).data[key] else {
                throw HardcoverNetworkError.invalidResponse
            }
            return rows
        } catch is DecodingError {
            throw HardcoverNetworkError.invalidResponse
        }
    }

    private static func fetch<Value>(_ query: String, from: String, until: String,
                                     decode: (Data) throws -> (items: [Value], count: Int)) async throws -> [Value] {
        let account = HardcoverConfig.accountIdentifier
        let user = try await LibraryAPI.identity()
        var values = [Value]()
        var offset = 0
        while true {
            try Task.checkCancellation()
            guard account == HardcoverConfig.accountIdentifier else { throw HardcoverNetworkError.accountChanged }
            let data = try await LibraryAPI.request(query, variables: ["user": user.id, "from": from, "until": until, "offset": offset])
            let page = try decode(data)
            values += page.items
            // The offset counts server rows, including any incomplete reads we skipped.
            if page.count < 50 { return values }
            offset += page.count
        }
    }

    static func reads(year: Int) async throws -> [ReadingYear.Read] {
        try await fetch(history, from: "\(year)-01-01", until: "\(year + 1)-01-01", decode: decodeHistory)
    }

    static func decodeHistory(_ data: Data) throws -> (items: [ReadingYear.Read], count: Int) {
        let rows: [Row] = try decodeRows(data, key: "user_book_reads")
        let items: [ReadingYear.Read] = rows.compactMap { row in
            guard let own = row.user_book, let day = row.finished_at, ReleaseDate.parse(day) != nil else { return nil }
            let title = [row.edition?.title, own.book.title]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? String(localized: "Untitled book")
            let authors = own.book.contributions?.compactMap(\.writer) ?? []
            return .init(id: row.id, bookID: own.book_id, title: title.decodedHTMLEntities,
                         author: authors.first, day: day, rating: own.rating, coauthors: Array(authors.dropFirst()))
        }
        return (items, rows.count)
    }

    static func quotes(year: Int) async throws -> [ReadingYear.Passage] {
        guard let start = ReleaseDate.localDate("\(year)-01-01"), let end = ReleaseDate.localDate("\(year + 1)-01-01") else {
            throw HardcoverNetworkError.invalidResponse
        }
        let rows: [QuoteRow] = try await fetch(passages, from: start.ISO8601Format(), until: end.ISO8601Format()) { data in
            let page: [QuoteRow] = try decodeRows(data, key: "reading_journals")
            return (page, page.count)
        }
        var seen = Set<Int>()
        return rows.compactMap { row in
            guard let text = row.entry?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  let title = row.book?.title, seen.insert(row.id).inserted else { return nil }
            return .init(id: row.id, entry: text, title: title.decodedHTMLEntities)
        }
    }
}
