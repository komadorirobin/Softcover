import SwiftUI
import WidgetKit
import UIKit

// Layout-only host: production widget view, appearance, entry, and refresh intent.
// No App Group, credentials, network transport, or live reading journal is used.
enum HardcoverConfig {
    static let apiKey = ""
    static let accountIdentifier = "quote-widget-fixture"
}
enum SupporterAccess { static let isUnlocked = true }
enum HardcoverService {
    struct ReadingJournalQuote: Sendable {
        let id: Int
        let entry: String
        let bookId: Int
        let book: Book
        var coverURLs: [String] { book.image?.url.map { [$0] } ?? [] }
        struct Book: Sendable {
            let title: String
            let contributions: [Contribution]
            let image: Cover?
        }
        struct Contribution: Sendable { let author: Author? }
        struct Author: Sendable { let name: String }
        struct Cover: Sendable { let url: String? }
    }
    static func loadWidgetCover(from: [String]) async -> Data? { nil }
}
enum WidgetSync { static let quoteKind = "QuoteWidget" }
enum WidgetSnapshotStore { static func invalidate(kind: String) {} }
enum WidgetReaders {
    struct Load { let value: [HardcoverService.ReadingJournalQuote] = []; let failed = false }
    static func quotes() async -> Load { Load() }
}

@main struct QuoteWidgetFixture: App {
    var body: some Scene { WindowGroup { QuoteFixtureScreen() } }
}

private struct QuoteFixtureScreen: View {
    @State private var size = 1
    @State private var paper = false
    @State private var longQuote = false
    @State private var showCover = true
    @State private var largeText = false
    @State private var serif = true

    private var family: WidgetFamily { size == 0 ? .systemSmall : (size == 2 ? .systemLarge : .systemMedium) }
    private var theme: QuoteColorTheme { paper ? .paper : .classic }
    private var quote: String {
        longQuote
            ? "Throughout the movie, I keep glancing over at him. He doesn't speak, and neither do I. This is part of what movies can be, a shared experience for people who don't know how to share experiences."
            : "Theo raised his glass. “Here's to Tony, who made it home from the jungle, so he could care for St. Ellen of the Promenade.”"
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 20) {
                        Picker("Widget size", selection: $size) {
                            Text("Small").tag(0); Text("Medium").tag(1); Text("Large").tag(2)
                        }.pickerStyle(.segmented)
                        let width = size == 0 ? 158.0 : min(364.0, max(180, geometry.size.width - 32))
                        let height = size == 0 ? 158.0 : (size == 2 ? 376.0 : 170.0)
                        QuoteWidgetCard(entry: QuoteEntry(date: Date(), quote: quote,
                            bookTitle: longQuote ? "Hollywood, Ending" : "Theo of Golden",
                            authorName: longQuote ? "John Green" : "Example Author", quoteId: 1, bookId: 2,
                            configuration: QuoteUpdateIntervalIntent(colorTheme: theme, font: serif ? .serif : .system),
                            coverImageData: showCover ? Self.cover : nil), family: family,
                            renderingMode: .fullColor, showsBackground: true)
                            .environment(\.dynamicTypeSize, largeText ? .accessibility2 : .large)
                            .frame(width: width, height: height)
                            .background(LinearGradient(colors: [theme.backgroundColor, theme.gradientEndColor],
                                startPoint: .topLeading, endPoint: .bottomTrailing))
                            .clipShape(RoundedRectangle(cornerRadius: 24))
                            .accessibilityIdentifier("Quote widget preview")
                        Toggle("Light theme", isOn: $paper)
                        Toggle("Long quote", isOn: $longQuote)
                        Toggle("Book cover", isOn: $showCover)
                        Toggle("Large text", isOn: $largeText)
                        Toggle("Serif font", isOn: $serif)
                        Text("Production QuoteWidgetCard. Network disabled; refresh runs outside WidgetKit in this host.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(16)
                }
            }
            .navigationTitle("Quote widget layout")
        }
    }

    private static let cover: Data = UIGraphicsImageRenderer(size: CGSize(width: 72, height: 108)).image { context in
        UIColor(red: 0.91, green: 0.83, blue: 0.59, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: 0, width: 72, height: 108))
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center
        ("THEO\nOF\nGOLDEN" as NSString).draw(in: CGRect(x: 4, y: 20, width: 64, height: 80), withAttributes: [
            .font: UIFont.boldSystemFont(ofSize: 11), .foregroundColor: UIColor.darkGray, .paragraphStyle: paragraph
        ])
    }.pngData()!
}
