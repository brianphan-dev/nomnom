import AppIntents
import Foundation
import NomNomCore
import NomNomShared

// MARK: - App Intent Notification & Handoff Signals

public extension Notification.Name {
    /// Posted when `OpenLogMealIntent` asks nomnom to open directly into the unified meal composer.
    static let nomnomOpenLogMeal = Notification.Name("dev.brianphan.nomnom.openLogMeal")

    /// Posted when `QuickLogMealNoteIntent` queues a pending meal note for nomnom to log and analyze.
    static let nomnomQuickLogQueued = Notification.Name("dev.brianphan.nomnom.quickLogQueued")
}

// MARK: - Shared Daily Nutrition Summary Cache (Widgets & Siri)

/// Lightweight daily nutrition snapshot persisted for instant Siri App Intent responses and Widgets.
public struct NomNomQuickSummarySnapshot: Codable, Sendable, Equatable {
    public let kcal: Int
    public let targetKcal: Int
    public let proteinG: Int
    public let carbsG: Int
    public let fatG: Int
    public let targetProteinG: Int?
    public let targetCarbsG: Int?
    public let targetFatG: Int?
    public let mealCount: Int
    public let localDate: String
    public let updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case kcal
        case targetKcal
        case proteinG
        case carbsG
        case fatG
        case targetProteinG
        case targetCarbsG
        case targetFatG
        case mealCount
        case localDate
        case updatedAt
    }

    public init(
        kcal: Int,
        targetKcal: Int,
        proteinG: Int,
        carbsG: Int,
        fatG: Int,
        targetProteinG: Int? = nil,
        targetCarbsG: Int? = nil,
        targetFatG: Int? = nil,
        mealCount: Int,
        localDate: String,
        updatedAt: Date = Date()
    ) {
        self.kcal = kcal
        self.targetKcal = targetKcal
        self.proteinG = proteinG
        self.carbsG = carbsG
        self.fatG = fatG
        self.targetProteinG = targetProteinG
        self.targetCarbsG = targetCarbsG
        self.targetFatG = targetFatG
        self.mealCount = mealCount
        self.localDate = localDate
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kcal = try container.decode(Int.self, forKey: .kcal)
        self.targetKcal = try container.decode(Int.self, forKey: .targetKcal)
        self.proteinG = try container.decode(Int.self, forKey: .proteinG)
        self.carbsG = try container.decode(Int.self, forKey: .carbsG)
        self.fatG = try container.decode(Int.self, forKey: .fatG)
        self.targetProteinG = try container.decodeIfPresent(Int.self, forKey: .targetProteinG)
        self.targetCarbsG = try container.decodeIfPresent(Int.self, forKey: .targetCarbsG)
        self.targetFatG = try container.decodeIfPresent(Int.self, forKey: .targetFatG)
        self.mealCount = try container.decode(Int.self, forKey: .mealCount)
        self.localDate = try container.decode(String.self, forKey: .localDate)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    /// Calm spoken and displayed summary line, e.g. `"Today: 1,420 of 2,100 kcal · P95 C140 F48."`
    public var spokenSummary: String {
        let kcalText = Self.formatInteger(kcal)
        let targetText = Self.formatInteger(targetKcal)
        return "Today: \(kcalText) of \(targetText) kcal \u{00B7} P\(proteinG) C\(carbsG) F\(fatG)."
    }

    fileprivate static func formatInteger(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }
}

/// Queued quick-logged meal entry created via Siri / Shortcuts for `nomnom` to save and analyze.
public struct PendingQuickLogMeal: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let description: String
    public let mealType: MealType
    public let loggedAt: Date

    public init(
        id: UUID = UUID(),
        description: String,
        mealType: MealType,
        loggedAt: Date = Date()
    ) {
        self.id = id
        self.description = description
        self.mealType = mealType
        self.loggedAt = loggedAt
    }
}

/// Shared `UserDefaults` cache backing Siri App Intents and Home Screen Widgets.
/// Uses the optional shared App Group suite `"group.dev.brianphan.nomnom"` with automatic fallback
/// to `UserDefaults.standard` so both sandboxed dev builds and App Group extensions work seamlessly.
public enum NomNomQuickSummaryCache: Sendable {
    public static let appGroupSuiteName = "group.dev.brianphan.nomnom"
    public static let summaryStorageKey = "dev.brianphan.nomnom.quickSummarySnapshot"
    public static let openLogMealFlagKey = "dev.brianphan.nomnom.pendingOpenLogMeal"
    public static let quickLogQueueKey = "dev.brianphan.nomnom.pendingQuickLogQueue"

    // MARK: Summary Snapshot

    public static func save(
        _ snapshot: NomNomQuickSummarySnapshot,
        suiteName: String? = appGroupSuiteName
    ) {
        let encoder = NomNomJSON.makeEncoder()
        guard let data = try? encoder.encode(snapshot) else { return }

        UserDefaults.standard.set(data, forKey: summaryStorageKey)
        if let suiteName, let shared = UserDefaults(suiteName: suiteName) {
            shared.set(data, forKey: summaryStorageKey)
        }
    }

    public static func load(
        suiteName: String? = appGroupSuiteName
    ) -> NomNomQuickSummarySnapshot? {
        let decoder = NomNomJSON.makeDecoder()
        let sharedSnapshot: NomNomQuickSummarySnapshot? = {
            guard let suiteName,
                  let shared = UserDefaults(suiteName: suiteName),
                  let data = shared.data(forKey: summaryStorageKey)
            else {
                return nil
            }
            return try? decoder.decode(NomNomQuickSummarySnapshot.self, from: data)
        }()

        let standardSnapshot: NomNomQuickSummarySnapshot? = {
            guard let data = UserDefaults.standard.data(forKey: summaryStorageKey) else {
                return nil
            }
            return try? decoder.decode(NomNomQuickSummarySnapshot.self, from: data)
        }()

        switch (sharedSnapshot, standardSnapshot) {
        case let (shared?, standard?):
            return shared.updatedAt >= standard.updatedAt ? shared : standard
        case let (shared?, nil):
            return shared
        case let (nil, standard?):
            return standard
        case (nil, nil):
            return nil
        }
    }

    /// Loads the cached summary only when it matches today's local calendar date.
    public static func loadToday(
        now: Date = Date(),
        timeZone: TimeZone = .current,
        suiteName: String? = appGroupSuiteName
    ) -> NomNomQuickSummarySnapshot? {
        guard let snapshot = load(suiteName: suiteName) else { return nil }
        let today = NomNomAppStore.localDateString(for: now, timeZone: timeZone)
        return snapshot.localDate == today ? snapshot : nil
    }

    public static func clear(suiteName: String? = appGroupSuiteName) {
        UserDefaults.standard.removeObject(forKey: summaryStorageKey)
        if let suiteName, let shared = UserDefaults(suiteName: suiteName) {
            shared.removeObject(forKey: summaryStorageKey)
        }
    }

    /// Updates today's cached summary snapshot from `NomNomAppStore` when viewing today's diary.
    @MainActor
    public static func update(
        from store: NomNomAppStore,
        suiteName: String? = appGroupSuiteName
    ) {
        let todayString = NomNomAppStore.localDateString(for: Date())
        guard store.selectedLocalDate == todayString else { return }

        let totals = store.todayTotals
        let snapshot = NomNomQuickSummarySnapshot(
            kcal: Int(totals.caloriesKcal.rounded()),
            targetKcal: store.targets.caloriesKcal,
            proteinG: Int(totals.proteinG.rounded()),
            carbsG: Int(totals.carbsG.rounded()),
            fatG: Int(totals.fatG.rounded()),
            targetProteinG: store.targets.proteinG,
            targetCarbsG: store.targets.carbsG,
            targetFatG: store.targets.fatG,
            mealCount: store.todayMeals.count,
            localDate: todayString
        )
        save(snapshot, suiteName: suiteName)
    }

    /// Refreshes today's cached summary directly from the local diary store regardless of selected date.
    @MainActor
    public static func refreshToday(
        from store: NomNomAppStore,
        suiteName: String? = appGroupSuiteName
    ) async {
        let todayString = NomNomAppStore.localDateString(for: Date())
        let meals = (try? await store.store.meals(forLocalDate: todayString)) ?? []
        let totals = NutritionSnapshot.sum(meals.map(\.totalNutrition))

        let snapshot = NomNomQuickSummarySnapshot(
            kcal: Int(totals.caloriesKcal.rounded()),
            targetKcal: store.targets.caloriesKcal,
            proteinG: Int(totals.proteinG.rounded()),
            carbsG: Int(totals.carbsG.rounded()),
            fatG: Int(totals.fatG.rounded()),
            targetProteinG: store.targets.proteinG,
            targetCarbsG: store.targets.carbsG,
            targetFatG: store.targets.fatG,
            mealCount: meals.count,
            localDate: todayString
        )
        save(snapshot, suiteName: suiteName)
    }

    // MARK: Open Log Meal Signal

    public static func markOpenLogMealRequested(suiteName: String? = appGroupSuiteName) {
        UserDefaults.standard.set(true, forKey: openLogMealFlagKey)
        if let suiteName, let shared = UserDefaults(suiteName: suiteName) {
            shared.set(true, forKey: openLogMealFlagKey)
        }
    }

    /// Reads and clears any pending Action Button / Siri request to open the meal composer.
    public static func consumeOpenLogMealRequest(suiteName: String? = appGroupSuiteName) -> Bool {
        let standardPending = UserDefaults.standard.bool(forKey: openLogMealFlagKey)
        let sharedPending = suiteName.flatMap { UserDefaults(suiteName: $0)?.bool(forKey: openLogMealFlagKey) } ?? false

        if standardPending {
            UserDefaults.standard.removeObject(forKey: openLogMealFlagKey)
        }
        if sharedPending, let suiteName, let shared = UserDefaults(suiteName: suiteName) {
            shared.removeObject(forKey: openLogMealFlagKey)
        }

        return standardPending || sharedPending
    }

    // MARK: Quick-Log Pending Queue

    public static func enqueueQuickLog(
        _ entry: PendingQuickLogMeal,
        suiteName: String? = appGroupSuiteName
    ) {
        var queue = loadPendingQuickLogs(suiteName: suiteName)
        queue.append(entry)
        persistQuickLogQueue(queue, suiteName: suiteName)
    }

    public static func loadPendingQuickLogs(
        suiteName: String? = appGroupSuiteName
    ) -> [PendingQuickLogMeal] {
        let decoder = NomNomJSON.makeDecoder()
        var mergedById: [UUID: PendingQuickLogMeal] = [:]

        if let data = UserDefaults.standard.data(forKey: quickLogQueueKey),
           let items = try? decoder.decode([PendingQuickLogMeal].self, from: data)
        {
            for item in items {
                mergedById[item.id] = item
            }
        }

        if let suiteName,
           let shared = UserDefaults(suiteName: suiteName),
           let data = shared.data(forKey: quickLogQueueKey),
           let items = try? decoder.decode([PendingQuickLogMeal].self, from: data)
        {
            for item in items {
                mergedById[item.id] = item
            }
        }

        return mergedById.values.sorted { $0.loggedAt < $1.loggedAt }
    }

    /// Reads and clears all queued quick-log entries so nomnom can save and analyze them once.
    public static func consumePendingQuickLogs(
        suiteName: String? = appGroupSuiteName
    ) -> [PendingQuickLogMeal] {
        let pending = loadPendingQuickLogs(suiteName: suiteName)
        guard !pending.isEmpty else { return [] }

        UserDefaults.standard.removeObject(forKey: quickLogQueueKey)
        if let suiteName, let shared = UserDefaults(suiteName: suiteName) {
            shared.removeObject(forKey: quickLogQueueKey)
        }
        return pending
    }

    private static func persistQuickLogQueue(
        _ entries: [PendingQuickLogMeal],
        suiteName: String?
    ) {
        let encoder = NomNomJSON.makeEncoder()
        guard let data = try? encoder.encode(entries) else { return }

        UserDefaults.standard.set(data, forKey: quickLogQueueKey)
        if let suiteName, let shared = UserDefaults(suiteName: suiteName) {
            shared.set(data, forKey: quickLogQueueKey)
        }
    }
}

// MARK: - Meal Category AppEnum

public enum MealCategoryAppEnum: String, AppEnum, Sendable {
    case breakfast = "Breakfast"
    case lunch = "Lunch"
    case dinner = "Dinner"
    case snack = "Snack"

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Meal")

    public static let caseDisplayRepresentations: [MealCategoryAppEnum: DisplayRepresentation] = [
        .breakfast: DisplayRepresentation(title: "Breakfast"),
        .lunch: DisplayRepresentation(title: "Lunch"),
        .dinner: DisplayRepresentation(title: "Dinner"),
        .snack: DisplayRepresentation(title: "Snack"),
    ]

    public var mealType: MealType {
        switch self {
        case .breakfast: .breakfast
        case .lunch: .lunch
        case .dinner: .dinner
        case .snack: .snack
        }
    }
}

// MARK: - 1. Open Log Meal Intent (Action Button / Siri / Shortcuts)

public struct OpenLogMealIntent: AppIntent {
    public static let title: LocalizedStringResource = "Log a Meal"

    public static let description = IntentDescription(
        "Opens nomnom directly into the meal composer to snap, scan, or describe a meal."
    )

    public static let openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult {
        NomNomQuickSummaryCache.markOpenLogMealRequested()
        await MainActor.run {
            NotificationCenter.default.post(name: .nomnomOpenLogMeal, object: nil)
        }
        return .result()
    }
}

// MARK: - 2. Quick Log Meal Note Intent

public struct QuickLogMealNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Quick Log Meal"

    public static let description = IntentDescription(
        "Queues a meal description for nomnom to log and estimate nutrition."
    )

    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Meal description")
    public var description: String

    @Parameter(title: "Meal")
    public var mealCategory: MealCategoryAppEnum

    public static var parameterSummary: some ParameterSummary {
        Summary("Log \(\.$description) for \(\.$mealCategory)")
    }

    public init() {}

    public init(description: String, mealCategory: MealCategoryAppEnum) {
        self.description = description
        self.mealCategory = mealCategory
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(
                dialog: IntentDialog("Add a short meal description so nomnom can log it.")
            )
        }

        let pendingEntry = PendingQuickLogMeal(
            description: trimmed,
            mealType: mealCategory.mealType
        )
        NomNomQuickSummaryCache.enqueueQuickLog(pendingEntry)

        await MainActor.run {
            NotificationCenter.default.post(name: .nomnomQuickLogQueued, object: nil)
        }

        return .result(
            dialog: IntentDialog("Logged \(trimmed) for \(mealCategory.rawValue).")
        )
    }
}

// MARK: - 3. Today Nutrition Summary Intent

public struct TodayNutritionSummaryIntent: AppIntent {
    public static let title: LocalizedStringResource = "Today's Nutrition Summary"

    public static let description = IntentDescription(
        "Reads today's calories and macros from nomnom without opening the app."
    )

    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let message: String
        if let todaySnapshot = NomNomQuickSummaryCache.loadToday() {
            message = todaySnapshot.spokenSummary
        } else if let previousSnapshot = NomNomQuickSummaryCache.load() {
            let targetText = NomNomQuickSummarySnapshot.formatInteger(previousSnapshot.targetKcal)
            message = "Today: 0 of \(targetText) kcal \u{00B7} P0 C0 F0."
        } else {
            let defaultTarget = NomNomQuickSummarySnapshot.formatInteger(
                DailyNutritionTargets.default.caloriesKcal
            )
            message = "Today: 0 of \(defaultTarget) kcal \u{00B7} P0 C0 F0."
        }

        return .result(value: message, dialog: IntentDialog("\(message)"))
    }
}

// MARK: - App Shortcuts Provider

public struct NomNomAppShortcuts: AppShortcutsProvider {
    public static let shortcutTileColor: ShortcutTileColor = .grayBlue

    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenLogMealIntent(),
            phrases: [
                "Log a meal in \(.applicationName)",
                "Open \(.applicationName) to log a meal",
                "Add a meal in \(.applicationName)",
            ],
            shortTitle: "Log meal",
            systemImageName: "plus.circle"
        )

        AppShortcut(
            intent: QuickLogMealNoteIntent(),
            phrases: [
                "Quick log \(\.$mealCategory) in \(.applicationName)",
                "Log \(\.$mealCategory) note in \(.applicationName)",
            ],
            shortTitle: "Quick log meal",
            systemImageName: "text.badge.plus"
        )

        AppShortcut(
            intent: TodayNutritionSummaryIntent(),
            phrases: [
                "Today's nutrition in \(.applicationName)",
                "How many calories today in \(.applicationName)",
                "Check my macros in \(.applicationName)",
            ],
            shortTitle: "Today's nutrition",
            systemImageName: "chart.bar"
        )
    }
}
