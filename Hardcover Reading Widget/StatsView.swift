import SwiftUI
import UIKit

struct StatsView: View {
    let highlightGoalID: Int?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var didRevealGoal = false
    @State private var readingStats: HardcoverService.ReadingStats?
    @State private var readingGoals: [ReadingGoal] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var generation = UUID()
    @ObservedObject private var activity = ReadingActivityStore.shared
    @StateObject private var atlasStore = ReadingAtlasStore()
    @State private var shareImage: UIImage?
    @State private var showingShare = false

    init(highlightGoalID: Int? = nil) {
        self.highlightGoalID = highlightGoalID
    }
    
    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(spacing: 24) {
                if let errorMessage, !isLoading {
                    InlineLoadError(message: errorMessage) { Task { await loadData() } }.padding(.horizontal)
                }
                if isLoading && readingStats == nil && readingGoals.isEmpty {
                    VStack(spacing: 20) {
                        ProgressView()
                            .scaleEffect(1.5)
                        Text("Loading statistics...")
                            .font(.headline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 100)
                } else {
                    WrappedLink().buttonStyle(.plain)
                        .padding().background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal)
                    // Reading Statistics Section
                    if let stats = readingStats {
                        VStack(alignment: .leading, spacing: 16) {
                            LazyVGrid(columns: [
                                GridItem(.flexible()),
                                GridItem(.flexible())
                            ], spacing: 16) {
                                // Books Read
                                StatCard(
                                    icon: "checkmark.circle.fill",
                                    iconColor: .green,
                                    title: "Books Read",
                                    value: "\(stats.booksFinished)"
                                )
                                
                                // Pages Read
                                StatCard(
                                    icon: "doc.text.fill",
                                    iconColor: .purple,
                                    title: "Pages Read",
                                    value: "\(stats.estimatedPages)"
                                )
                                
                                // Average Rating
                                if let avgRating = stats.averageRating {
                                    StatCard(
                                        icon: "star.fill",
                                        iconColor: .yellow,
                                        title: "Average Rating",
                                        value: String(format: "%.1f", avgRating)
                                    )
                                }
                            }
                            .padding(.horizontal)
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Image(systemName: "flame.fill").foregroundStyle(.orange)
                            Text("Reading Activity").font(.title2.weight(.semibold))
                            Spacer()
                            Button("Share", systemImage: "square.and.arrow.up") { prepareShareCard() }
                        }
                        .padding(.horizontal)
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
                            StatCard(icon: "flame.fill", iconColor: .orange,
                                     title: "Current Streak", value: "\(activity.metrics.currentStreak) days")
                            StatCard(icon: "calendar", iconColor: .blue,
                                     title: "Active Days", value: "\(activity.metrics.activeDays)")
                            StatCard(icon: "timer", iconColor: .indigo,
                                     title: "Reading Sessions", value: "\(activity.metrics.sessionCount)")
                            StatCard(icon: "clock.fill", iconColor: .teal,
                                     title: "Focused Time", value: focusedTime(activity.metrics.sessionSeconds))
                        }
                        .padding(.horizontal)
                        NavigationLink {
                            ReadingSessionHistoryView()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.title3)
                                    .foregroundStyle(.indigo)
                                    .frame(width: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Session History").font(.headline).foregroundStyle(.primary)
                                    Text("Review and correct your focused reading time")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .padding()
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal)
                        Text("Activity statistics are recorded on this device from this version onward.")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
                    }

                    if atlasStore.isLoading && atlasStore.atlas == nil {
                        ProgressView("Building your Reading Atlas…").padding()
                    } else if let atlas = atlasStore.atlas {
                        ReadingAtlasSection(atlas: atlas)
                    }
                    if let atlasError = atlasStore.error, atlasStore.atlas != nil {
                        InlineLoadError(message: atlasError) { Task { await atlasStore.load(refresh: true) } }
                            .padding(.horizontal)
                    }
                    
                    // Reading Goals Section
                    if !readingGoals.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: "target")
                                    .foregroundColor(.blue)
                                Text("Reading Goals")
                                    .font(.title2)
                                    .fontWeight(.semibold)
                            }
                            .padding(.horizontal)
                            
                            ForEach(readingGoals, id: \.id) { goal in
                                ReadingGoalCard(goal: goal)
                                    .id(goal.id)
                                    .overlay {
                                        if goal.id == highlightGoalID {
                                            RoundedRectangle(cornerRadius: 8)
                                                .stroke(Color.accentColor, lineWidth: 2)
                                                .padding(.horizontal)
                                                .allowsHitTesting(false)
                                        }
                                    }
                                    .accessibilityAddTraits(goal.id == highlightGoalID ? .isSelected : [])
                            }
                        }
                    }
                    
                    if readingGoals.isEmpty && readingStats == nil {
                        VStack(spacing: 20) {
                            Image(systemName: "chart.bar")
                                .font(.system(size: 50))
                                .foregroundColor(.secondary)
                            Text("No statistics available")
                                .font(.headline)
                            Text("Start reading and setting goals to see your statistics here")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 100)
                    }
                }
            }
            .padding(.vertical)
        }
        .background(Color(UIColor.systemGroupedBackground))
        .navigationTitle("Reading Stats")
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            async let stats: Void = loadData()
            async let atlas: Void = atlasStore.load(refresh: true)
            _ = await (stats, atlas)
        }
        .task { if readingGoals.isEmpty && readingStats == nil { await loadData() } }
        .task { await atlasStore.load() }
        .sheet(isPresented: $showingShare) {
            if let shareImage { ReadingActivityShareSheet(items: [shareImage]) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hardcoverAccountDidChange)) { _ in
            generation = UUID(); readingStats = nil; readingGoals = []; didRevealGoal = false
            Task {
                async let stats: Void = loadData()
                async let atlas: Void = atlasStore.load(refresh: true)
                _ = await (stats, atlas)
            }
        }
        .task(id: readingGoals.map(\.id)) {
            guard !didRevealGoal, let goalID = highlightGoalID,
                  readingGoals.contains(where: { $0.id == goalID }) else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            if reduceMotion { proxy.scrollTo(goalID, anchor: .center) }
            else { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(goalID, anchor: .center) } }
            didRevealGoal = true
        }
        }
    }

    @MainActor private func prepareShareCard() {
        let renderer = ImageRenderer(content:
            ReadingStatsShareCard(stats: readingStats, metrics: activity.metrics, atlas: atlasStore.atlas)
                .frame(width: 390, height: 520)
        )
        renderer.scale = displayScale
        shareImage = renderer.uiImage
        showingShare = shareImage != nil
    }

    private func focusedTime(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds)) / 60
        if minutes < 60 { return "\(minutes)m" }
        return String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }

    @MainActor private func loadData() async {
        let request = UUID()
        let account = HardcoverConfig.accountIdentifier
        generation = request
        isLoading = true; errorMessage = nil
        defer { if request == generation { isLoading = false } }
        do {
            let goals = try await HardcoverReadScope.checked { await HardcoverService.fetchReadingGoals() }
            try Task.checkCancellation()
            guard generation == request, account == HardcoverConfig.accountIdentifier else { return }
            readingGoals = goals
            let stats = try await HardcoverReadScope.checked { await HardcoverService.fetchReadingStats(year: nil) }
            try Task.checkCancellation()
            guard generation == request, account == HardcoverConfig.accountIdentifier else { return }
            guard let stats else { throw HardcoverNetworkError.invalidResponse }
            readingStats = stats
        } catch {
            guard !Task.isCancelled, generation == request else { return }
            errorMessage = error.localizedDescription
        }
    }
}

private struct ReadingStatsShareCard: View {
    let stats: HardcoverService.ReadingStats?
    let metrics: ReadingActivityMetrics
    let atlas: ReadingAtlas?

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.indigo.opacity(0.95), Color.purple, Color.pink.opacity(0.9)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Image(systemName: "books.vertical.fill").font(.title)
                    Text("My Reading Atlas").font(.title.bold())
                }
                Text(atlas?.genres.first.map { "Mostly \($0.name) — and always exploring" }
                     ?? "A snapshot of my reading life").font(.headline).opacity(0.8)
                Spacer()
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 18) {
                    shareMetric("Books read", "\(stats?.booksFinished ?? 0)", "checkmark.circle.fill")
                    shareMetric("Pages read", "\(stats?.estimatedPages ?? 0)", "doc.text.fill")
                    shareMetric("Current streak", "\(metrics.currentStreak) days", "flame.fill")
                    shareMetric("Focused time", focusedTime, "timer")
                }
                Spacer()
                HStack {
                    Text("SOFTCOVER").font(.caption.bold()).tracking(2)
                    Spacer()
                    Text(Date.now, format: .dateTime.year().month(.abbreviated).day())
                        .font(.caption).opacity(0.8)
                }
            }
            .padding(30).foregroundStyle(.white)
        }
        .clipShape(RoundedRectangle(cornerRadius: 30))
    }

    private func shareMetric(_ label: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Image(systemName: icon).font(.title3)
            Text(value).font(.title2.bold()).minimumScaleFactor(0.7).lineLimit(1)
            Text(label).font(.caption).opacity(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 105, alignment: .leading)
        .padding(14).background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 18))
    }

    private var focusedTime: String {
        let minutes = Int(max(0, metrics.sessionSeconds)) / 60
        return minutes < 60 ? "\(minutes)m" : String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }
}

private struct ReadingAtlasSection: View {
    let atlas: ReadingAtlas

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "map.fill").foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reading Atlas").font(.title2.weight(.semibold))
                    Text("\(atlas.finishedBooks) finished books · \(atlas.distinctAuthors) authors")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !atlas.genres.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Genres").font(.headline)
                    ForEach(atlas.genres.prefix(10)) { genre in
                        AtlasBar(label: genre.name, value: genre.books,
                                 maximum: max(1, atlas.genres.first?.books ?? 1), tint: .purple)
                    }
                    Text("Based on \(atlas.taggedBooks) books with genre data.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !atlas.genders.isEmpty {
                DemographicGroup(title: "Author gender", values: atlas.genders, tint: .indigo)
            }
            if !atlas.bipoc.isEmpty {
                DemographicGroup(title: "BIPOC authors", values: atlas.bipoc, tint: .orange)
            }
            if !atlas.lgbtq.isEmpty {
                DemographicGroup(title: "LGBTQ+ authors", values: atlas.lgbtq, tint: .pink)
            }
        }
        .padding().background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
    }
}

private struct DemographicGroup: View {
    let title: String
    let values: [ReadingAtlas.Demographic]
    let tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            let maximum = max(1, values.map(\.count).max() ?? 1)
            ForEach(values) { AtlasBar(label: $0.label, value: $0.count, maximum: maximum, tint: tint) }
        }
    }
}

private struct AtlasBar: View {
    let label: String
    let value: Int
    let maximum: Int
    let tint: Color
    var body: some View {
        VStack(spacing: 4) {
            HStack { Text(label).font(.subheadline); Spacer(); Text("\(value)").font(.caption).monospacedDigit() }
            GeometryReader { geometry in
                Capsule().fill(Color.secondary.opacity(0.16)).overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: geometry.size.width * CGFloat(value) / CGFloat(maximum))
                }
            }.frame(height: 7)
        }
    }
}

private struct ReadingActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) { }
}

struct ReadingGoalCard: View {
    let goal: ReadingGoal
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(translatedGoalDescription)
                        .font(.headline)
                        .fontWeight(.medium)
                    
                    HStack(spacing: 8) {
                        Image(systemName: goalIcon)
                            .foregroundColor(.blue)
                            .font(.caption)
                        Text(String(format: NSLocalizedString("%lld of %lld %@", comment: ""), goal.progress, goal.goal, NSLocalizedString("books", comment: "")))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                
                Spacer()
                
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("\(Int(goal.percentComplete * 100))%")
                            .font(.title2)
                            .fontWeight(.bold)
                            .foregroundColor(progressColor)
                        
                        // Show celebration emoji when goal is 100% complete
                        if goal.percentComplete >= 1.0 {
                            Text("🎉")
                                .font(.title2)
                                .scaleEffect(1.2)
                                .animation(.easeInOut(duration: 0.3).repeatForever(autoreverses: true), value: goal.percentComplete >= 1.0)
                        }
                    }
                    
                    Text(goal.percentComplete >= 1.0 ? LocalizedStringKey("Completed!") : LocalizedStringKey("Complete"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            
            // Progress bar
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color.gray.opacity(0.3))
                        .frame(height: 8)
                        .cornerRadius(4)
                    
                    Rectangle()
                        .fill(progressColor)
                        .frame(width: geometry.size.width * goal.percentComplete, height: 8)
                        .cornerRadius(4)
                        .animation(.easeInOut(duration: 0.5), value: goal.percentComplete)
                }
            }
            .frame(height: 8)
            
            // Schedule status (ahead/behind)
            if let schedule = scheduleStatus() {
                HStack(spacing: 6) {
                    Image(systemName: "calendar.badge.clock")
                        .foregroundColor(schedule.color)
                        .font(.caption)
                    Text(schedule.text)
                        .font(.caption)
                        .foregroundColor(schedule.color)
                }
            }
            
            // Goal period
            HStack {
                Text(formatDate(goal.startDate))
                Text("to")
                Text(formatDate(goal.endDate))
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(12)
        .shadow(color: .black.opacity(0.1), radius: 2, x: 0, y: 1)
        .padding(.horizontal)
    }
    
    private var translatedGoalDescription: String {
        guard let description = goal.description else {
            return NSLocalizedString("Reading Goal", comment: "")
        }
        
        // Check if description matches pattern like "2025 Reading Goal"
        if let regex = try? NSRegularExpression(pattern: "^(\\d{4}) Reading Goal$", options: []) {
            let range = NSRange(location: 0, length: description.count)
            if let match = regex.firstMatch(in: description, options: [], range: range) {
                let yearRange = Range(match.range(at: 1), in: description)!
                let year = String(description[yearRange])
                
                // Return localized format
                if Locale.current.language.languageCode?.identifier == "sv" {
                    return "Läsmål för \(year)"
                } else {
                    return "\(year) Reading Goal"
                }
            }
        }
        
        // If no pattern match, return original description
        return description
    }
    
    private var goalIcon: String {
        switch goal.metric.lowercased() {
        case "book":
            return "book"
        case "page":
            return "doc.text"
        default:
            return "target"
        }
    }
    
    private var progressColor: Color {
        let percentage = goal.percentComplete
        if percentage >= 1.0 {
            return .green
        } else if percentage >= 0.75 {
            return .blue
        } else if percentage >= 0.5 {
            return .orange
        } else {
            return .red
        }
    }
    
    private func formatDate(_ dateString: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        
        if let date = formatter.date(from: dateString) {
            formatter.dateFormat = "MMM d, yyyy"
            return formatter.string(from: date)
        }
        
        return dateString
    }
    
    // MARK: - Ahead/Behind schedule
    private func scheduleStatus() -> (text: String, color: Color)? {
        // Only show for known metrics (books/pages). If metric is something else, skip.
        let metric = goal.metric.lowercased()
        guard metric == "book" || metric == "page" else { return nil }
        
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd"
        
        guard let start = df.date(from: goal.startDate),
              let end = df.date(from: goal.endDate) else {
            return nil
        }
        
        // Clamp "today" to [start, end]
        let now = Date()
        let today = min(max(now, start), end)
        
        let total = max(end.timeIntervalSince(start), 1) // avoid /0
        let elapsed = max(min(today.timeIntervalSince(start), total), 0)
        let fraction = elapsed / total
        
        let expected = Int((Double(goal.goal) * fraction).rounded())
        let finished = goal.progress
        let delta = finished - expected
        
        let unit = metric == "page" ? NSLocalizedString("pages", comment: "") : NSLocalizedString("books", comment: "")
        
        if delta > 0 {
            let text = String(format: NSLocalizedString("You're %d %@ ahead of schedule.", comment: ""), delta, unit)
            return (text, .green)
        } else if delta < 0 {
            let text = String(format: NSLocalizedString("You're %d %@ behind schedule.", comment: ""), abs(delta), unit)
            return (text, .red)
        } else {
            let text = NSLocalizedString("You're right on schedule.", comment: "")
            return (text, .secondary)
        }
    }
}

struct ReadingStatsCard: View {
    let stats: HardcoverService.ReadingStats
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 20) {
                StatItem(
                    title: NSLocalizedString("Books Finished", comment: ""),
                    value: "\(stats.booksFinished)",
                    icon: "checkmark.circle.fill",
                    color: .green
                )
                
                StatItem(
                    title: NSLocalizedString("Pages Read", comment: ""),
                    value: "\(stats.estimatedPages)",
                    icon: "doc.text.fill",
                    color: .blue
                )
            }
            
            if let avgRating = stats.averageRating {
                StatItem(
                    title: NSLocalizedString("Average Rating", comment: ""),
                    value: String(format: "%.1f", avgRating),
                    icon: "star.fill",
                    color: .orange
                )
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(12)
        .shadow(color: .black.opacity(0.1), radius: 2, x: 0, y: 1)
        .padding(.horizontal)
    }
}

struct StatItem: View {
    let title: String
    let value: String
    let icon: String
    let color: Color
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundColor(color)
                    .font(.caption)
                Text(title)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            Text(value)
                .font(.title2)
                .fontWeight(.bold)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview {
    StatsView()
}
