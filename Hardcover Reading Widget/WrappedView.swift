import SwiftUI
import UIKit

struct WrappedLink: View {
    var body: some View {
        NavigationLink {
            WrappedView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "book.pages.fill")
                    .font(.title2).foregroundStyle(.white)
                    .frame(width: 46, height: 52)
                    .background(LinearGradient(colors: [.indigo, .purple], startPoint: .bottomLeading,
                                               endPoint: .topTrailing), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "sparkle").foregroundStyle(.yellow).offset(x: 4, y: -4)
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Softcover Wrapped").font(.headline).foregroundStyle(.primary)
                    Text("Your year in books and reading insights").font(.caption).foregroundStyle(.secondary)
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }.padding(.vertical, 4)
        }
    }
}

struct WrappedView: View {
    @State private var year = ReadingYear.current
    @State private var summary: ReadingYear?
    @State private var error: String?
    @State private var retry = 0
    @State private var loading = false
    @State private var selectedQuote: ReadingYear.Passage?
    @State private var selectingQuote = false
    @State private var favoriteID: Int?
    @State private var share: WrappedExport?
    @State private var exportFailed = false
    @AppStorage("HardcoverAuthRevision", store: AppGroup.defaults) private var revision = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Picker("Year", selection: $year) {
                    ForEach((1900...ReadingYear.current).reversed(), id: \.self) { Text(String($0)).tag($0) }
                }.pickerStyle(.menu).font(.headline)
                if let error {
                    InlineLoadError(message: error) { retry += 1 }
                } else if let summary, summary.year == year {
                    if summary.hasData {
                        report(summary)
                    } else {
                        ContentUnavailableView("No reading recorded", systemImage: "book.closed",
                            description: Text("Choose another year or add a finish date to a book."))
                    }
                } else if loading { ProgressView("Building your year…").frame(minHeight: 180) }
            }
            .padding().frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Softcover Wrapped").navigationBarTitleDisplayMode(.inline)
        .task(id: "\(revision)-\(year)-\(retry)") {
            let selectedYear = year, account = HardcoverConfig.accountIdentifier
            error = nil
            summary = nil
            loading = true
            selectedQuote = nil
            favoriteID = nil
            guard HardcoverConfig.isSignedIn else { error = String(localized: "Connect with Hardcover"); return }
            do {
                let reads = try await ReadingYearAPI.reads(year: selectedYear)
                try Task.checkCancellation()
                guard account == HardcoverConfig.accountIdentifier, selectedYear == year else { return }
                let store = ReadingActivityStore.shared
                store.reload()
                summary = ReadingYear(year: year, reads: reads, events: store.events, sessions: store.sessions)
                loading = false
            } catch {
                if !Task.isCancelled, account == HardcoverConfig.accountIdentifier, selectedYear == year {
                    self.error = error.localizedDescription
                }
            }
        }
        .onChange(of: revision) { _, _ in
            summary = nil
            selectedQuote = nil
            selectingQuote = false
            share = nil
        }
        .sheet(isPresented: $selectingQuote) {
            YearQuotePicker(year: year, selected: $selectedQuote)
        }
        .sheet(item: $share) { item in WrappedShareSheet(export: item) }
        .alert("Could not export the card", isPresented: $exportFailed) { Button("OK") {} }
    }

    @ViewBuilder private func report(_ data: ReadingYear) -> some View {
        let favorite = data.reads.first { $0.id == favoriteID }
        let poster = WrappedPoster(summary: data, favorite: favorite, quote: selectedQuote)
        WrappedPreview(poster: poster)
        VStack(spacing: 12) {
            if !data.reads.isEmpty {
                Picker("Favorite book", selection: $favoriteID) {
                    Text("Automatic").tag(nil as Int?)
                    ForEach(data.reads) { read in Text(read.title).tag(Optional(read.id)) }
                }.pickerStyle(.menu)
            }
            Button { selectingQuote = true } label: {
                Label(selectedQuote == nil ? "Choose a quote" : "Change quote", systemImage: "quote.opening")
            }
            if selectedQuote != nil { Button("Remove quote") { selectedQuote = nil } }
            Divider()
            HStack {
                Button { export(poster, pdf: false) } label: {
                    Label("Image", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent)
                Button { export(poster, pdf: true) } label: {
                    Label("PDF", systemImage: "doc.richtext").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
            }
            Text("Only the card above is shared. Check the title and any selected quote first.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding().background(.background, in: RoundedRectangle(cornerRadius: 20))
        YearInsights(summary: data)
    }

    private func export(_ poster: WrappedPoster, pdf: Bool) {
        guard let item = WrappedExport.render(poster, pdf: pdf) else { exportFailed = true; return }
        share = item
    }
}

struct WrappedPreview: View {
    let poster: WrappedPoster
    var body: some View {
        Color.clear.aspectRatio(2.0 / 3, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    poster.scaleEffect(proxy.size.width / WrappedPoster.width, anchor: .topLeading)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .indigo.opacity(0.13), radius: 12, y: 7)
            .accessibilityElement(children: .combine)
    }
}

struct WrappedPoster: View {
    static let width: CGFloat = 360
    let summary: ReadingYear
    let favorite: ReadingYear.Read?
    let quote: ReadingYear.Passage?
    private let apricot = Color(red: 1, green: 0.79, blue: 0.56)
    private let lilac = Color(red: 0.82, green: 0.76, blue: 1)
    private var chosen: ReadingYear.Read? { favorite ?? summary.favorite ?? summary.reads.first }
    private var bookLabel: LocalizedStringKey {
        if favorite != nil { return "My favorite" }
        return summary.favorite == nil ? "Last finish" : "Highest rated"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "book.fill")
                Text("Softcover Wrapped").bold()
                Spacer()
                Text(String(summary.year)).monospacedDigit().bold()
            }.font(.system(size: 15)).foregroundStyle(lilac)
            Spacer()
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(String(summary.reads.count)).font(.system(size: 82, weight: .semibold, design: .serif))
                    .minimumScaleFactor(0.52).lineLimit(1)
                Text("Books finished").font(.system(size: 19, weight: .medium, design: .serif))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<12, id: \.self) { index in
                    VStack(spacing: 6) {
                        let amount = summary.months[index]
                        let relative = CGFloat(amount) / CGFloat(max(1, summary.months.max() ?? 1))
                        Text(amount > 0 ? String(amount) : " ").font(.system(size: 10, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.6)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(amount == 0 ? .white.opacity(0.2) : (index == summary.bestMonth ? apricot : lilac))
                            .frame(height: 4 + 56 * relative)
                        Text(Calendar.current.veryShortStandaloneMonthSymbols[index]).font(.system(size: 11))
                    }.frame(maxWidth: .infinity)
                }
            }.frame(height: 98, alignment: .bottom).accessibilityHidden(true)
            Spacer()
            HStack(alignment: .top, spacing: 8) {
                if summary.sessions > 0 {
                    metric(BookProgressPresentation.duration(summary.sessionMinutes), "Focus time")
                } else {
                    metric(String(summary.distinctBooks), "Unique books")
                }
                if summary.longestStreak > 0 {
                    metric(String(summary.longestStreak), "Best streak (days)")
                } else {
                    metric(String(summary.months.filter { $0 > 0 }.count), "Reading months")
                }
                if let rating = summary.average {
                    metric(rating.formatted(.number.precision(.fractionLength(1))) + " ★", "Average rating")
                }
            }
            Spacer()
            if let author = summary.author {
                heading("Most read author")
                Text(author).lineLimit(1).minimumScaleFactor(0.7).font(.system(size: 19, weight: .bold, design: .serif))
            }
            if let chosen {
                Spacer()
                heading(bookLabel)
                Text(chosen.title).font(.system(size: 22, weight: .bold, design: .serif))
                    .lineLimit(2).minimumScaleFactor(0.72)
            }
            if let quote {
                Spacer()
                Text("“\(quote.entry)”").font(.system(size: 16, design: .serif).italic())
                    .lineLimit(3).truncationMode(.tail)
                Text(quote.title).font(.system(size: 12, weight: .medium)).foregroundStyle(lilac).lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .foregroundStyle(.white).padding(24)
        .frame(width: Self.width, height: 540, alignment: .leading)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.23, green: 0.16, blue: 0.40), Color(red: 0.09, green: 0.07, blue: 0.18)],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
                ForEach(0..<9, id: \.self) { i in
                    Ellipse().stroke(lilac.opacity(0.15), lineWidth: 1)
                        .frame(width: CGFloat(240 + i * 15), height: CGFloat(300 + i * 10))
                        .rotationEffect(.degrees(-32)).offset(x: 205, y: 177)
                }
                Image(systemName: "sparkles").font(.system(size: 28)).foregroundStyle(apricot)
                    .offset(x: 126, y: -181)
            }.clipped().accessibilityHidden(true)
        }
        .clipped().environment(\.dynamicTypeSize, .medium)
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).textCase(.uppercase).tracking(1.25).font(.system(size: 10, weight: .bold)).foregroundStyle(apricot)
            .padding(.bottom, 4)
    }
    private func metric(_ value: String, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.system(size: 21, weight: .semibold, design: .rounded)).foregroundStyle(apricot)
                .lineLimit(1).minimumScaleFactor(0.62)
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(lilac).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct YearInsights: View {
    let summary: ReadingYear
    private var periods: [String] {
        [String(localized: "Night"), String(localized: "Morning"), String(localized: "Afternoon"), String(localized: "Evening")]
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Reading insights", systemImage: "chart.bar.xaxis").font(.title2.bold())
            if let month = summary.bestMonth {
                row("Best month", Calendar.current.standaloneMonthSymbols[month].localizedCapitalized,
                    String(localized: "\(summary.months[month]) finishes"))
                DisclosureGroup("Books by month") {
                    ForEach(0..<12, id: \.self) { i in
                        LabeledContent(Calendar.current.standaloneMonthSymbols[i].localizedCapitalized,
                                       value: String(summary.months[i])).font(.subheadline)
                    }
                }
            }
            if summary.reads.count > summary.distinctBooks {
                row("Repeat reads this year", String(summary.reads.count - summary.distinctBooks))
            }
            if let author = summary.author {
                row("Most read author", author, String(localized: "\(summary.authorCount) finishes"))
            }
            Divider()
            Label("On this device", systemImage: "iphone").font(.headline)
            if summary.activeDays > 0 {
                row("Active days", String(summary.activeDays))
                row("Best streak (days)", String(summary.longestStreak))
            }
            if let day = summary.weekday, let period = summary.period {
                row("Most sessions", Calendar.current.standaloneWeekdaySymbols[day].localizedCapitalized,
                    String(localized: "\(summary.weekdays[day]) sessions"))
                row("Usual start", periods[period], ["00–06","06–12","12–18","18–24"][period])
                row("Average per session day", BookProgressPresentation.duration(summary.dailyMinutes))
                row("Longest session", BookProgressPresentation.duration(summary.longestSession))
            } else {
                Text("Record a timed session to discover when you read most.").foregroundStyle(.secondary)
            }
            Text("Finishes come from Hardcover. Streaks and time use activity saved on this device. Sessions count on the day they end.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding().background(.background, in: RoundedRectangle(cornerRadius: 20))
    }
    private func row(_ label: LocalizedStringKey, _ value: String, _ detail: String? = nil) -> some View {
        LabeledContent {
            VStack(alignment: .trailing) {
                Text(value).fontWeight(.semibold).foregroundStyle(.primary)
                if let detail { Text(detail).font(.caption) }
            }.multilineTextAlignment(.trailing)
        } label: { Text(label) }
    }
}

private struct YearQuotePicker: View {
    let year: Int
    @Binding var selected: ReadingYear.Passage?
    @Environment(\.dismiss) private var dismiss
    @State private var quotes: [ReadingYear.Passage]?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            Group {
                if let error { InlineLoadError(message: error) { retry += 1 } }
                else if let quotes {
                    if quotes.isEmpty { ContentUnavailableView("No quotes saved this year", systemImage: "quote.opening") }
                    else {
                        List(quotes) { item in
                            Button {
                                selected = item
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.entry).foregroundStyle(.primary)
                                    Text(item.title).font(.caption).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                } else { ProgressView() }
            }
            .navigationTitle("Choose a quote").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task(id: retry) {
                error = nil
                do { quotes = try await ReadingYearAPI.quotes(year: year) }
                catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }
    }
}

struct WrappedExport: Identifiable {
    let id = UUID()
    let item: Any
    @MainActor static func render(_ poster: WrappedPoster, pdf: Bool) -> Self? {
        let renderer = ImageRenderer(content: poster)
        renderer.scale = 3
        guard let image = renderer.uiImage else { return nil }
        if !pdf { return Self(item: image) }
        let bounds = CGRect(x: 0, y: 0, width: 540, height: 810)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            image.draw(in: bounds)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Softcover-\(poster.summary.year)-\(UUID()).pdf")
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            return Self(item: url)
        } catch { return nil }
    }
    func cleanup() {
        if let file = item as? URL { try? FileManager.default.removeItem(at: file) }
    }
}

private struct WrappedShareSheet: UIViewControllerRepresentable {
    let export: WrappedExport
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let view = UIActivityViewController(activityItems: [export.item], applicationActivities: nil)
        view.completionWithItemsHandler = { _, _, _, _ in export.cleanup() }
        return view
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
