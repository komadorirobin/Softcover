import WidgetKit
import SwiftUI
import AppIntents
import UIKit

struct QuoteWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> QuoteEntry {
        QuoteEntry(
            date: Date(),
            quote: "Reading is essential for those who seek to rise above the ordinary.",
            bookTitle: "The Book Thief",
            authorName: "Markus Zusak",
            quoteId: nil,
            bookId: nil,
            configuration: QuoteUpdateIntervalIntent()
        )
    }
    
    func snapshot(for configuration: QuoteUpdateIntervalIntent, in context: Context) async -> QuoteEntry {
        if context.isPreview { return placeholder(in: context) }
        let account = HardcoverConfig.accountIdentifier
        let loaded = await WidgetReaders.quotes()
        return await makeEntry(quotes: loaded.value, configuration: configuration, failed: loaded.failed, account: account)
    }
    
    func timeline(for configuration: QuoteUpdateIntervalIntent, in context: Context) async -> Timeline<QuoteEntry> {
        let account = HardcoverConfig.accountIdentifier
        let loaded = await WidgetReaders.quotes()
        let updateHours = (configuration.updateInterval ?? .fourHours).hours
        let entry = await makeEntry(quotes: loaded.value, configuration: configuration, failed: loaded.failed, account: account)
        let interval = loaded.failed ? 900 : TimeInterval(updateHours * 3600)
        return Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(interval)))
    }

    private func makeEntry(quotes: [HardcoverService.ReadingJournalQuote], configuration: QuoteUpdateIntervalIntent,
                           failed: Bool, account: String) async -> QuoteEntry {
        guard account == HardcoverConfig.accountIdentifier, !Task.isCancelled else {
            return emptyEntry(configuration: configuration, failed: true)
        }
        guard let picked = quotes.randomElement() else {
            return emptyEntry(configuration: configuration, failed: failed)
        }
        let authorNames = picked.book.contributions
            .compactMap { $0.author?.name }
            .joined(separator: ", ")
        // Only download the selected cover, not the whole journal. Reuse the widget image cache.
        let cover = await HardcoverService.loadWidgetCover(from: picked.coverURLs)
        guard account == HardcoverConfig.accountIdentifier, !Task.isCancelled else {
            return emptyEntry(configuration: configuration, failed: true)
        }

        return QuoteEntry(
            date: Date(),
            quote: picked.entry,
            bookTitle: picked.book.title,
            authorName: authorNames.isEmpty ? NSLocalizedString("Unknown Author", comment: "") : authorNames,
            quoteId: picked.id,
            bookId: picked.bookId,
            configuration: configuration,
            coverImageData: cover
        )

    }

    private func emptyEntry(configuration: QuoteUpdateIntervalIntent, failed: Bool) -> QuoteEntry {
        let message = HardcoverConfig.apiKey.isEmpty ? "Sign in to Hardcover" : (failed ? "Could not load quotes" : "No quotes found. Add quotes to your Reading Journal on Hardcover!")
        return QuoteEntry(date: Date(), quote: NSLocalizedString(message, comment: "Quote widget empty state"),
            bookTitle: "", authorName: "", quoteId: nil, bookId: nil, configuration: configuration)
    }
}

struct QuoteEntry: TimelineEntry {
    let date: Date
    let quote: String
    let bookTitle: String
    let authorName: String
    let quoteId: Int?
    let bookId: Int?
    let configuration: QuoteUpdateIntervalIntent
    let coverImageData: Data?

    init(date: Date, quote: String, bookTitle: String, authorName: String, quoteId: Int?, bookId: Int?,
         configuration: QuoteUpdateIntervalIntent, coverImageData: Data? = nil) {
        self.date = date
        self.quote = quote
        self.bookTitle = bookTitle
        self.authorName = authorName
        self.quoteId = quoteId
        self.bookId = bookId
        self.configuration = configuration
        self.coverImageData = coverImageData
    }
    
    /// Deep link URL for opening this specific quote in the app
    var deepLinkURL: URL? {
        guard let quoteId = quoteId, let bookId = bookId else { return nil }
        var components = URLComponents()
        components.scheme = "softcover"
        components.host = "quote"
        components.queryItems = [
            URLQueryItem(name: "quoteId", value: String(quoteId)),
            URLQueryItem(name: "bookId", value: String(bookId)),
            URLQueryItem(name: "bookTitle", value: bookTitle)
        ]
        return components.url
    }
}

struct QuoteWidgetView: View {
    var entry: QuoteEntry
    @Environment(\.widgetFamily) var family
    @Environment(\.widgetRenderingMode) var renderingMode
    @Environment(\.showsWidgetContainerBackground) var showsBackground

    var body: some View {
        QuoteWidgetCard(entry: entry, family: family, renderingMode: renderingMode, showsBackground: showsBackground)
    }
}

/// The same card is used by WidgetKit and the account-free layout test host.
struct QuoteWidgetCard: View {
    let entry: QuoteEntry
    let family: WidgetFamily
    let renderingMode: WidgetRenderingMode
    let showsBackground: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    // Older widget configurations don't contain appearance parameters.
    private var theme: QuoteColorTheme { entry.configuration.colorTheme ?? .classic }
    private var isLocked: Bool { theme.requiresSupporter && !SupporterAccess.isUnlocked }
    private var fontDesign: Font.Design { (entry.configuration.font ?? .system).design }
    private var foregroundColor: Color {
        renderingMode == .fullColor && showsBackground ? theme.textColor : .primary
    }

    var body: some View {
        Group {
            if isLocked { lockedContent }
            else { content }
        }
            .foregroundStyle(foregroundColor)
            .containerBackground(for: .widget) {
                if (entry.configuration.background ?? .gradient) == .solid {
                    theme.backgroundColor
                } else {
                    LinearGradient(
                        colors: [theme.backgroundColor, theme.gradientEndColor],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
    }

    private var lockedContent: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.title2)
            Text("Supporter theme")
                .font(.headline)
            Text("Open Softcover to unlock")
                .font(.caption)
                .multilineTextAlignment(.center)
                .opacity(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: family == .systemLarge ? 12 : 8) {
            quoteText
                .font(.system(quoteTextStyle, design: fontDesign))
                .lineLimit(family == .systemLarge ? 14 : 6)
                .minimumScaleFactor(0.85)
                // Fixed small widgets cannot grow; avoid splitting even single words at AX sizes.
                .dynamicTypeSize(...(family == .systemSmall ? .xxxLarge : .accessibility5))
                .multilineTextAlignment(.leading)
                .accessibilityLabel(entry.quote)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // Reserve a narrow strip for the corner control, not a full-height header row.
                .padding(.trailing, family == .systemSmall ? 36 : 32)

            if !entry.bookTitle.isEmpty {
                attribution
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(family == .systemSmall ? 12 : 16)
        .overlay(alignment: .topTrailing) {
            refreshButton(size: family == .systemSmall ? 13 : 15)
                .padding(2)
        }
    }

    private var quoteTextStyle: Font.TextStyle {
        family == .systemSmall ? .caption : (family == .systemLarge ? .title3 : .callout)
    }

    private var quoteText: Text {
        // Keep the mark in the first line, without a header or a narrower text column.
        guard !entry.bookTitle.isEmpty else { return Text(entry.quote) }
        return Text(Image(systemName: "quote.opening")) + Text(" ") + Text(entry.quote)
    }

    private func refreshButton(size: CGFloat) -> some View {
        Button(intent: QuoteRefreshIntent()) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: size))
                .foregroundStyle(foregroundColor.opacity(0.7))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Refresh Quote")
    }

    private var attribution: some View {
        let style: Font.TextStyle = family == .systemSmall ? .caption2 : (family == .systemLarge ? .subheadline : .caption)
        let coverWidth: CGFloat = family == .systemSmall ? 16 : (family == .systemLarge ? 28 : 20)
        return HStack(spacing: 8) {
            Group {
                if let data = entry.coverImageData, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(foregroundColor.opacity(0.12))
                        .overlay { Image(systemName: "book.closed").font(.system(size: coverWidth * 0.55)) }
                }
            }
            .frame(width: coverWidth, height: coverWidth * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.bookTitle)
                    .font(.system(style, design: fontDesign, weight: .semibold))
                    .foregroundStyle(foregroundColor.opacity(0.9))
                    .lineLimit(family == .systemLarge ? 2 : 1)
                if !entry.authorName.isEmpty && !typeSize.isAccessibilitySize {
                    Text(entry.authorName)
                        .font(.system(style, design: fontDesign))
                        .foregroundStyle(foregroundColor.opacity(0.7))
                        .lineLimit(1)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

struct QuoteWidget: Widget {
    let kind: String = "QuoteWidget"
    
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: QuoteUpdateIntervalIntent.self, provider: QuoteWidgetProvider()) { entry in
            QuoteWidgetView(entry: entry)
                .widgetURL(widgetURL(for: entry))
        }
        .configurationDisplayName("Reading Quote")
        .description("Display a random quote from your Reading Journal")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }

    private func widgetURL(for entry: QuoteEntry) -> URL? {
        let theme = entry.configuration.colorTheme ?? .classic
        if theme.requiresSupporter && !SupporterAccess.isUnlocked {
            return URL(string: "softcover://support")
        }
        return entry.deepLinkURL
    }
}

#if !QUOTE_WIDGET_FIXTURE
#Preview(as: .systemSmall) {
    QuoteWidget()
} timeline: {
    QuoteEntry(
        date: Date(),
        quote: "It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.",
        bookTitle: "Pride and Prejudice",
        authorName: "Jane Austen",
        quoteId: 1,
        bookId: 100,
        configuration: QuoteUpdateIntervalIntent()
    )
    QuoteEntry(
        date: Date(),
        quote: "The only way out of the labyrinth of suffering is to forgive.",
        bookTitle: "Looking for Alaska",
        authorName: "John Green",
        quoteId: 2,
        bookId: 200,
        configuration: QuoteUpdateIntervalIntent()
    )
}
#Preview(as: .systemMedium) {
    QuoteWidget()
} timeline: {
    QuoteEntry(
        date: Date(),
        quote: "It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.",
        bookTitle: "Pride and Prejudice",
        authorName: "Jane Austen",
        quoteId: 1,
        bookId: 100,
        configuration: QuoteUpdateIntervalIntent()
    )
}

#Preview(as: .systemLarge) {
    QuoteWidget()
} timeline: {
    QuoteEntry(
        date: Date(),
        quote: "It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.",
        bookTitle: "Pride and Prejudice",
        authorName: "Jane Austen",
        quoteId: 1,
        bookId: 100,
        configuration: QuoteUpdateIntervalIntent(colorTheme: .paper, font: .serif, background: .solid)
    )
    QuoteEntry(
        date: Date(),
        quote: "The only way out of the labyrinth of suffering is to forgive.",
        bookTitle: "Looking for Alaska",
        authorName: "John Green",
        quoteId: 2,
        bookId: 200,
        configuration: QuoteUpdateIntervalIntent(colorTheme: .forest, font: .rounded)
    )
}
#endif
