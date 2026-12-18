import Testing
import Foundation
import UIKit
import SwiftUI
@testable import Softcover

@MainActor
struct ReadingFeaturesTests {
    private func session(_ pages: Int = 20, seconds: Double = 1800, audio: Bool = false,
                         end: String = "2026-02-01T10:00:00Z") -> ReadingSessionRecord {
        let date = ISO8601DateFormatter().date(from: end)!
        return .init(id: UUID(), bookID: 1, title: "Test", isAudiobook: audio,
                     startedAt: date.addingTimeInterval(-seconds), endedAt: date,
                     durationSeconds: seconds, startingUnits: 0, endingUnits: pages)
    }
    private func book(_ id: Int, pages: Int, rating: Double = 4) -> BookProgress {
        BookProgress(id: String(id), title: "A", author: "B", totalPages: pages, bookId: id,
                     originalTitle: "A", editionAverageRating: rating, statusId: 1)
    }
    private func sample() -> ReadingYear {
        let reads: [ReadingYear.Read] = [
            .init(id: 1, bookID: 1, title: "Glasblåsarens barn", author: "Maria Gripe", day: "2026-12-29", rating: 5),
            .init(id: 2, bookID: 2, title: "Skuggorna över stenbänken", author: "Maria Gripe", day: "2026-01-19", rating: 4),
            .init(id: 3, bookID: 1, title: "Glasblåsarens barn", author: "Maria Gripe", day: "2026-01-01", rating: 5),
            .init(id: 4, bookID: 3, title: "Test", author: "A", day: "2025-12-31", rating: 1),
            .init(id: 5, bookID: 4, title: "Test", author: "A", day: "2026-02-29", rating: 1)
        ]
        return ReadingYear(year: 2026, reads: reads + reads, events: [],
                           sessions: [session(), session(end: "2026-02-02T10:00:00Z"), session(end: "2026-02-02T12:00:00Z")],
                           timeZone: TimeZone(secondsFromGMT: 0)!)
    }

    @Test func wrappedDecodesHardcoverHistoryAndCredits() throws {
        let payload = Data("""
        {"data":{"user_book_reads":[
          {"id":41,"finished_at":"2026-03-15","edition":{"title":"  Glas &amp; stål "},
           "user_book":{"book_id":8,"rating":4.5,"book":{"title":"Glass","contributions":[
             {"author":{"name":"Mia"},"contribution":null,"contributor_role":{"slug":"author"}},
             {"author":{"name":"Lo"},"contribution":"Writer","contributor_role":null},
             {"author":{"name":"Kim"},"contribution":null,"contributor_role":{"slug":"translator"}}
           ]}}}
        ]}}
        """.utf8)
        let page = try ReadingYearAPI.decodeHistory(payload)
        let read = try #require(page.items.first)
        #expect(read.bookID == 8 && read.id == 41 && read.title == "Glas & stål")
        #expect(read.author == "Mia" && read.coauthors == ["Lo"])
        let year = ReadingYear(year: 2026, reads: page.items, events: [], sessions: [])
        #expect(year.months[2] == 1 && year.average == 4.5 && year.hasData)
    }

    @Test func wrappedKeepsUnratedBooksAndSkipsIncompleteReads() throws {
        let payload = Data("""
        {"data":{"user_book_reads":[
          {"id":5,"finished_at":"2026-07-14","edition":null,"user_book":null},
          {"id":4,"finished_at":"2026-06-08","edition":{"title":" "},
           "user_book":{"book_id":30,"rating":null,"book":{"title":"Havet","contributions":[]}}},
          {"id":3,"finished_at":"2026-05-04","edition":null,
           "user_book":{"book_id":29,"rating":null,"book":{"title":null,"contributions":[]}}},
          {"id":2,"finished_at":"2026-02-29","user_book":{"book_id":10,"book":{"title":"B"}}},
          {"id":1,"finished_at":null,"user_book":{"book_id":10,"book":{"title":"A"}}}
        ]}}
        """.utf8)
        let page = try ReadingYearAPI.decodeHistory(payload)
        #expect(page.count == 5)
        #expect(page.items.map(\.id) == [4, 3])
        #expect(page.items.first?.title == "Havet")
        #expect(page.items.last?.title == String(localized: "Untitled book"))
        let year = ReadingYear(year: 2026, reads: page.items, events: [], sessions: [])
        #expect(year.distinctBooks == 2 && year.average == nil && year.author == nil)
    }

    @Test func wrappedDistinguishesAnEmptyYearFromAnInvalidResponse() throws {
        let empty = try ReadingYearAPI.decodeHistory(Data(#"{"data":{"user_book_reads":[]}}"#.utf8))
        #expect(empty.items.isEmpty && empty.count == 0)
        for payload in [#"{"data":{}}"#, #"{"data":{"user_book_reads":[{"id":"invalid"}]}}"#] {
            #expect(throws: HardcoverNetworkError.self) {
                try ReadingYearAPI.decodeHistory(Data(payload.utf8))
            }
        }
    }

    @Test func annualSummaryDeduplicatesByReadAndRatesPerBook() {
        let a = sample()
        #expect(a.reads.count == 3 && a.distinctBooks == 2)
        #expect(a.average == 4.5 && a.favorite?.bookID == 1)
        #expect(a.authorCount == 3 && a.author == "Maria Gripe")
        #expect(a.longestStreak == 2 && a.activeDays == 2)
        #expect(a.sessions == 3 && a.sessionMinutes == 90 && a.dailyMinutes == 45)
        #expect(a.bestMonth == 0 && a.months[0] == 2 && a.months[11] == 1)
        #expect(a.weekday == 1 && a.period == 1)
    }

    @Test func localYearAndDaylightSavingTransitions() {
        let year = ReadingYear(year: 2026, reads: [], events: [], sessions: [
            session(end: "2025-12-31T23:15:00Z"), session(end: "2026-12-31T23:15:00Z"),
            session(end: "2026-03-28T15:00:00Z"), session(end: "2026-03-29T15:00:00Z"),
            session(end: "2026-03-30T15:00:00Z")], timeZone: TimeZone(identifier: "Europe/Stockholm")!)
        #expect(year.sessions == 4 && year.longestStreak == 3)
        #expect(year.bestMonth == nil && year.average == nil)
        #expect(!ReadingYear(year: 2024, reads: [], events: [], sessions: []).hasData)
    }

    @Test func readingSpeedRejectsAudioAndOutliers() {
        #expect(ReadingPlan.speed([session(seconds: 10), session(audio: true), session(0)]) == nil)
        #expect(ReadingPlan.speed([session(20), session(10), session(1_000)]) == 30)
    }

    @Test func readingSuggestionsRespectTimeAndEdition() {
        var future = book(2, pages: 10)
        future.releaseDate = "2026-03-16"
        var recording = book(3, pages: 0, rating: 4.5)
        recording.isAudiobook = true
        recording.totalMinutes = 130
        recording.currentMinute = 10
        let paper = book(1, pages: 90).withProgress(10)
        let picks = ReadingPlan.suggestions([paper, future, recording, paper, book(4, pages: 81), book(5, pages: 0)],
                                            days: 4, minutesPerDay: 30, pagesPerHour: 40, today: "2026-03-15")
        #expect(picks.map(\.book.bookId) == [3,1])
        #expect(picks.map(\.minutes) == [120,120])
        #expect(picks.map(\.days) == [4,4])
    }

    @Test func shelfWithoutSelectedEditionUsesBookLength() throws {
        let payload = Data(#"{"data":{"me":[{"user_books":[{"id":10,"book_id":7,"status_id":1,"book":{"id":7,"title":"Test","pages":120}}]}]}}"#.utf8)
        let page = try PlanShelf.decode(payload)
        #expect(page.0.first?.totalPages == 120)
    }

    @Test func isbnChecksumConversionAndExactMatch() throws {
        #expect(BookISBN.canonical("0-306-40615-2") == "9780306406157")
        #expect(BookISBN.canonical("978 0 306 40615 7") == "9780306406157")
        #expect(BookISBN.short("9780804429573") == "080442957X")
        #expect(BookISBN.canonical("9780306406158") == nil)
        #expect(BookISBN.canonical("4006381333931") == nil)
        #expect(BookISBN.canonical("0X06406152") == nil)
        let data = Data(#"{"data":{"editions":[{"id":7,"isbn_10":"0306406152","book":{"id":9,"title":"Test"}},{"id":6,"isbn_13":"9780804429573","book":{"id":4,"title":"Other"}}]}}"#.utf8)
        let matches = try BatchBooksAPI.decode(data, requested: ["9780306406157"])
        #expect(matches.count == 1 && matches["9780306406157"]?.first?.editionId == 7)
    }

    @Test func textSelectionRemovesPageAndKeepsOrder() {
        let sample = ScannedPassage([" first ", "", "second", "third", "fourth", "137"], totalPages: 300)
        #expect(sample.page == 137)
        #expect(sample.selection([3,0,1]) == "first second\n\nfourth")
        #expect(ScannedPassage(["1890","text"], totalPages: 320).page == nil)
        #expect(ScannedPassage(["57"], totalPages: nil).lines == ["57"])
    }

    @Test func recognizesLocalPageImage() async throws {
        let renderer = UIGraphicsImageRenderer(size: .init(width: 720, height: 360))
        let page = renderer.pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 720, height: 360))
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 36), .foregroundColor: UIColor.black]
            ("Reading under the stars" as NSString).draw(at: .init(x: 40, y: 70), withAttributes: attributes)
            ("The library opens tomorrow" as NSString).draw(at: .init(x: 40, y: 140), withAttributes: attributes)
        }
        let result = try await ScannedPassage.recognize(page, totalPages: 300)
        #expect(result.lines.joined(separator: " ").lowercased().contains("library"))
    }

    @Test func spoilerGateUsesBookAndConservativeRounding() {
        let current = ClubPosition(book(1, pages: 3).withProgress(1))
        #expect(current.visible == 33 && current.send == 34)
        let post = ClubMessage(id: UUID(), bookID: 1, through: current.send, text: "spoiler")
        #expect(!post.visible(book: 1, progress: current.visible))
        #expect(!post.visible(book: 2, progress: 100))
        #expect(post.visible(book: 1, progress: 34))
        #expect(!ClubMessage(id: UUID(), bookID: 1, through: -1, text: "spoiler").valid)
        #expect(!ClubMessage(id: UUID(), bookID: 1, through: 101, text: "spoiler").valid)
        #expect(!ClubMessage(id: UUID(), bookID: 1, through: 1, text: "   ").valid)
        #expect(ClubPosition(nil).visible == 0)
    }

    @Test func rendersImageAndOnePagePDF() throws {
        let poster = WrappedPoster(summary: sample(), favorite: nil,
            quote: .init(id: 1, entry: "Bland de tusen böckerna fanns en som aldrig tog slut.", title: "En testbok"))
        let card = try #require(WrappedExport.render(poster, pdf: false)?.item as? UIImage)
        #expect(card.cgImage?.width == 1080 && card.cgImage?.height == 1620)
        let pdf = try #require(WrappedExport.render(poster, pdf: true))
        let url = try #require(pdf.item as? URL)
        #expect(CGPDFDocument(url as CFURL)?.numberOfPages == 1)
        pdf.cleanup()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
