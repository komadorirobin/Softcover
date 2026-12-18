import AppIntents
import WidgetKit

struct QuoteRefreshIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh Quote"
    static var description = IntentDescription("Get a new random quote")

    func perform() async throws -> some IntentResult {
        // Refresh metadata as well as selecting another cached quote. This also upgrades old snapshots.
        WidgetSnapshotStore.invalidate(kind: WidgetSync.quoteKind)
        // WidgetKit automatically reloads the timeline after a Button(intent:)
        // completes, so no manual reloadTimelines call is needed here.
        // Calling it explicitly would cause a double-update.
        return .result()
    }
}

struct QuoteUpdateIntervalIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Quote Widget"
    static var description = IntentDescription("Choose the quote appearance and update interval")
    
    @Parameter(title: "Update Every", default: .fourHours)
    var updateInterval: UpdateInterval?

    @Parameter(title: "Color Theme", default: .classic)
    var colorTheme: QuoteColorTheme?

    @Parameter(title: "Font", default: .system)
    var font: QuoteFont?

    @Parameter(title: "Background", default: .gradient)
    var background: QuoteBackground?
    
    init(
        updateInterval: UpdateInterval? = .fourHours,
        colorTheme: QuoteColorTheme = .classic,
        font: QuoteFont = .system,
        background: QuoteBackground = .gradient
    ) {
        self.updateInterval = updateInterval
        self.colorTheme = colorTheme
        self.font = font
        self.background = background
    }
    
    init() {
        self.updateInterval = .fourHours
        self.colorTheme = .classic
        self.font = .system
        self.background = .gradient
    }
}

enum UpdateInterval: String, AppEnum {
    case oneHour = "1 hour"
    case twoHours = "2 hours"
    case fourHours = "4 hours"
    case eightHours = "8 hours"
    case twelveHours = "12 hours"
    case oneDay = "24 hours"
    
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Update Interval"
    
    static var caseDisplayRepresentations: [UpdateInterval: DisplayRepresentation] = [
        .oneHour: "Every hour",
        .twoHours: "Every 2 hours",
        .fourHours: "Every 4 hours",
        .eightHours: "Every 8 hours",
        .twelveHours: "Every 12 hours",
        .oneDay: "Once a day"
    ]
    
    var hours: Int {
        switch self {
        case .oneHour: return 1
        case .twoHours: return 2
        case .fourHours: return 4
        case .eightHours: return 8
        case .twelveHours: return 12
        case .oneDay: return 24
        }
    }
}
