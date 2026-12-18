import SwiftUI

enum ReadingPlan {
    struct Suggestion: Identifiable {
        let book: BookProgress
        let minutes: Int
        let days: Int
        var id: String { book.id }
    }

    /// Median of recent timed sessions. Never infer pages per hour from listening time.
    static func speed(_ records: [ReadingSessionRecord]) -> Int? {
        let rates = records.filter { !$0.isAudiobook && $0.durationSeconds >= 180 && $0.progressedUnits > 0 }
            .sorted { $0.endedAt > $1.endedAt }
            .compactMap { log -> Double? in
                let speed = Double(log.progressedUnits) * 3600 / log.durationSeconds
                return (1...500).contains(speed) ? speed : nil
            }.prefix(30).sorted()
        guard !rates.isEmpty else { return nil }
        return Int(((rates[rates.count / 2] + rates[(rates.count - 1) / 2]) / 2).rounded())
    }

    static func suggestions(_ books: [BookProgress], days: Int, minutesPerDay: Int, pagesPerHour: Int,
                            today: String = ReleaseDate.localDay(Date())) -> [Suggestion] {
        guard days > 0, minutesPerDay > 0, pagesPerHour > 0 else { return [] }
        var seen = Set<Int>()
        var result: [Suggestion] = []
        for book in books {
            guard let id = book.bookId, book.statusId == 1, book.totalUnits > 0,
                  (book.releaseDate ?? "") <= today else { continue }
            let units = book.totalUnits - max(0, book.currentUnits)
            guard units > 0 else { continue }
            let estimate = book.isAudiobook ? Double(units) : ceil(Double(units) * 60 / Double(pagesPerHour))
            guard estimate <= Double(days) * Double(minutesPerDay), estimate <= Double(Int32.max),
                  seen.insert(id).inserted else { continue }
            result.append(.init(book: book, minutes: Int(estimate), days: Int(ceil(estimate / Double(minutesPerDay)))))
        }
        // Prefer good community ratings, then books that make full use of the requested time.
        return Array(result.sorted { a, b in
            let lhs = a.book.editionAverageRating ?? 0, rhs = b.book.editionAverageRating ?? 0
            if lhs != rhs { return lhs > rhs }
            if a.minutes != b.minutes { return a.minutes > b.minutes }
            return a.id < b.id
        }.prefix(3))
    }
}

enum PlanShelf {
    static let query = """
    query ReadingPlanShelf($offset: Int!) {
      me {
        user_books(where: {status_id: {_eq: 1}}, order_by: {id: desc}, limit: 50, offset: $offset) {
          id book_id status_id edition_id rating
          user_book_reads(where: {finished_at: {_is_null: true}}, order_by: {id: desc}, limit: 1) {
            id started_at progress_pages progress_seconds edition_id
          }
          book { id title rating pages release_date cached_contributors image { url } }
          edition { id title pages audio_seconds release_date reading_format { format } image { url } }
        }
      }
    }
    """
    static func load() async throws -> [BookProgress] {
        let account = HardcoverConfig.accountIdentifier
        var all = [BookProgress]()
        var offset = 0
        while true {
            try Task.checkCancellation()
            guard account == HardcoverConfig.accountIdentifier else { throw HardcoverNetworkError.accountChanged }
            let data = try await LibraryAPI.request(query, variables: ["offset": offset])
            let (page,count) = try decode(data)
            all += page
            if count < 50 { return all }
            offset += count
        }
    }

    static func decode(_ data: Data) throws -> ([BookProgress], Int) {
        struct Response: Decodable {
            struct Payload: Decodable {
                struct User: Decodable { let user_books: [UserBook] }
                let me: [User]
            }
            let data: Payload
        }
        guard let rows = try JSONDecoder().decode(Response.self, from: data).data.me.first?.user_books else {
            throw HardcoverNetworkError.invalidResponse
        }
        return (rows.compactMap { row -> BookProgress? in
            guard var model = LibraryAPI.makeBook(row) else { return nil }
            if !model.isAudiobook && model.totalPages == 0 { model.totalPages = row.book?.pages ?? 0 }
            return model
        }, rows.count)
    }
}

struct NextBookView: View {
    @State private var days = 7
    @State private var minutes = 30
    @State private var speed = 40
    @State private var measured: Int?
    @State private var books: [BookProgress]?
    @State private var selected: BookProgress?
    @State private var retry = 0
    @State private var error: String?
    @AppStorage("HardcoverAuthRevision", store: AppGroup.defaults) private var revision = ""

    var body: some View {
        List {
            Section {
                Stepper("\(days) days", value: $days, in: 1...365)
                Stepper("\(minutes) min per day", value: $minutes, in: 5...720, step: 5)
                Stepper("\(speed) pages per hour", value: $speed, in: 1...500)
                if let measured, speed != measured {
                    Button("Use my pace of \(measured) pages per hour") { speed = measured }
                }
            } header: {
                Label("Your time budget", systemImage: "hourglass")
            } footer: {
                if measured != nil {
                    Text("Your pace is the median of recent reading sessions of at least three minutes. Audio uses normal playback speed.")
                } else {
                    Text("Start with an estimate of 40 pages per hour or adjust it. Audio uses normal playback speed.")
                }
            }
            Section {
                if let error {
                    InlineLoadError(message: error) { retry += 1 }
                } else if let books {
                    let picks = ReadingPlan.suggestions(books, days: days, minutesPerDay: minutes, pagesPerHour: speed)
                    if picks.isEmpty {
                        ContentUnavailableView("No match yet", systemImage: "clock",
                            description: Text("Allow more time or add books with a known length to Want to Read."))
                    }
                    ForEach(picks) { pick in
                        BookRow(book: pick.book,
                                subtitle: String(localized: "About \(BookProgressPresentation.duration(pick.minutes)) left"),
                                supplementalText: String(localized: "\(pick.days) days at this pace"),
                                onOpen: { selected = pick.book })
                    }
                } else { ProgressView("Checking your shelf…") }
            } header: { Text("From Want to Read") }
              footer: { Text("Up to three published books that fit, ordered by Hardcover rating. Books without a length are skipped.") }
        }
        .navigationTitle("What should I read next?").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selected) { BookDetailView(book: $0) }
        .task(id: "\(revision)-\(retry)") {
            let account = HardcoverConfig.accountIdentifier
            error = nil
            books = nil
            if retry == 0 {
                ReadingActivityStore.shared.reload()
                measured = ReadingPlan.speed(ReadingActivityStore.shared.sessions)
                speed = measured ?? 40
            }
            do {
                let shelf = try await PlanShelf.load()
                guard account == HardcoverConfig.accountIdentifier, !Task.isCancelled else { return }
                books = shelf
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange)) { _ in retry += 1 }
    }
}
