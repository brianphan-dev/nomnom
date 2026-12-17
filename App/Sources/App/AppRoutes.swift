import Foundation
import SwiftUI
import UIKit
#if canImport(WidgetKit)
import WidgetKit
#endif
import NomNomShared
import NomNomCore
import NomNomDesignSystem

// MARK: - Capture & Navigation Routes

public enum CaptureMode: String, CaseIterable, Hashable, Sendable, Identifiable {
    case manual
    case photo
    case barcode

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .manual: "Manual"
        case .photo: "Photo"
        case .barcode: "Barcode"
        }
    }
}

public struct ServingSelectionContext: Identifiable, Sendable {
    public let id: UUID
    public let foodItem: FoodItem
    public let mealType: MealType
    public let captureMethod: CaptureMethod
    public let eatenAt: Date
    public let initialQuantity: Double

    public init(
        id: UUID = UUID(),
        foodItem: FoodItem,
        mealType: MealType = .defaultForCurrentTime(),
        captureMethod: CaptureMethod = .manualDB,
        eatenAt: Date = Date(),
        initialQuantity: Double = 1.0
    ) {
        self.id = id
        self.foodItem = foodItem
        self.mealType = mealType
        self.captureMethod = captureMethod
        self.eatenAt = eatenAt
        self.initialQuantity = initialQuantity
    }
}

// MARK: - Multi-Photo Attachment

public struct MealPhotoAttachment: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var jpegData: Data

    public init(id: UUID = UUID(), jpegData: Data) {
        self.id = id
        self.jpegData = jpegData
    }
}

// MARK: - Review / Meal Editor Draft Model

public struct ReviewItemDraft: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var foodItemId: UUID?
    public var displayName: String
    public var brand: String?
    public var servingLabel: String
    public var quantity: Double
    public var gramWeight: Double?
    public var portionMultiplier: Double
    public var confidence: Double
    public var baseNutrition: NutritionSnapshot

    public init(
        id: UUID = UUID(),
        foodItemId: UUID? = nil,
        displayName: String,
        brand: String? = nil,
        servingLabel: String,
        quantity: Double = 1.0,
        gramWeight: Double? = nil,
        portionMultiplier: Double = 1.0,
        confidence: Double = 0.85,
        baseNutrition: NutritionSnapshot
    ) {
        self.id = id
        self.foodItemId = foodItemId
        self.displayName = displayName
        self.brand = brand
        self.servingLabel = servingLabel
        self.quantity = quantity
        self.gramWeight = gramWeight
        self.portionMultiplier = portionMultiplier
        self.confidence = confidence
        self.baseNutrition = baseNutrition
    }

    public var scaledNutrition: NutritionSnapshot {
        baseNutrition.scaled(by: portionMultiplier)
    }

    public var scaledGrams: Double? {
        gramWeight.map { $0 * portionMultiplier }
    }

    public var needsCheck: Bool {
        confidence < 0.76
    }

    public var portionSubtitle: String {
        let gramsText = scaledGrams.map { "\(Int($0.rounded())) g" }
        return NNFormatting.metadataLine(brand, servingLabel, gramsText)
    }

    public static func from(entryItem: MealEntryItem) -> ReviewItemDraft {
        ReviewItemDraft(
            id: entryItem.id,
            foodItemId: entryItem.foodItemId,
            displayName: entryItem.displayName,
            brand: entryItem.brand,
            servingLabel: entryItem.servingLabel,
            quantity: entryItem.quantity,
            gramWeight: entryItem.gramWeight,
            portionMultiplier: entryItem.portionMultiplier,
            confidence: entryItem.confidence ?? 1.0,
            baseNutrition: entryItem.nutrition
        )
    }
}

public struct ReviewSauceDraft: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var estimatedGrams: Double?
    public var nutrition: NutritionSnapshot
    public var isIncluded: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        estimatedGrams: Double? = nil,
        nutrition: NutritionSnapshot,
        isIncluded: Bool = true
    ) {
        self.id = id
        self.name = name
        self.estimatedGrams = estimatedGrams
        self.nutrition = nutrition
        self.isIncluded = isIncluded
    }
}

public struct ReviewDraft: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var editingMealId: UUID?
    public var originalCreatedAt: Date?
    public var title: String
    public var mealType: MealType
    public var eatenAt: Date
    public var hasExactTime: Bool
    public var snackPeriod: SnackPeriod
    public var captureMethod: CaptureMethod
    public var photos: [MealPhotoAttachment]
    public var items: [ReviewItemDraft]
    public var sauces: [ReviewSauceDraft]
    public var warnings: [String]
    public var userHint: String?
    public var notes: String?

    public var photoJPEGData: Data? {
        get { photos.first?.jpegData }
        set {
            if let newValue {
                if photos.isEmpty {
                    photos = [MealPhotoAttachment(jpegData: newValue)]
                } else {
                    photos[0].jpegData = newValue
                }
            } else {
                photos = []
            }
        }
    }

    public var isEditingExistingMeal: Bool {
        editingMealId != nil
    }

    public init(
        id: UUID = UUID(),
        editingMealId: UUID? = nil,
        originalCreatedAt: Date? = nil,
        title: String,
        mealType: MealType = .defaultForCurrentTime(),
        eatenAt: Date = Date(),
        hasExactTime: Bool? = nil,
        snackPeriod: SnackPeriod? = nil,
        captureMethod: CaptureMethod = .manualDB,
        photoJPEGData: Data? = nil,
        photos: [MealPhotoAttachment]? = nil,
        items: [ReviewItemDraft],
        sauces: [ReviewSauceDraft] = [],
        warnings: [String] = [],
        userHint: String? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.editingMealId = editingMealId
        self.originalCreatedAt = originalCreatedAt
        self.title = title
        self.mealType = mealType
        self.eatenAt = eatenAt
        self.hasExactTime = hasExactTime ?? !MealTimeSchedule.isAssumedInterval(eatenAt)
        self.snackPeriod = snackPeriod ?? MealTimeSchedule.snackPeriod(for: eatenAt)
        self.captureMethod = captureMethod
        if let photos {
            self.photos = photos
        } else if let photoJPEGData {
            self.photos = [MealPhotoAttachment(jpegData: photoJPEGData)]
        } else {
            self.photos = []
        }
        self.items = items
        self.sauces = sauces
        self.warnings = warnings
        self.userHint = userHint
        self.notes = notes ?? userHint
    }

    public var totalNutrition: NutritionSnapshot {
        let itemTotals = items.map(\.scaledNutrition)
        let sauceTotals = sauces.filter(\.isIncluded).map(\.nutrition)
        return NutritionSnapshot.sum(itemTotals + sauceTotals)
    }

    public var includedSauceCount: Int {
        sauces.filter(\.isIncluded).count
    }

    public var includedSauceKcal: Double {
        sauces.filter(\.isIncluded).reduce(0) { $0 + $1.nutrition.caloriesKcal }
    }

    public static func from(
        response: AnalyzeMealResponse,
        photoJPEGData: Data? = nil,
        photos: [MealPhotoAttachment]? = nil,
        captureMethod: CaptureMethod,
        mealType: MealType? = nil,
        eatenAt: Date = Date(),
        hint: String? = nil,
        notes: String? = nil,
        existingItems: [ReviewItemDraft] = []
    ) -> ReviewDraft {
        var reviewItems: [ReviewItemDraft] = existingItems
        var reviewSauces: [ReviewSauceDraft] = []

        for detected in response.items {
            reviewItems.append(
                ReviewItemDraft(
                    displayName: detected.displayName,
                    servingLabel: detected.servingLabel,
                    quantity: detected.quantity,
                    gramWeight: detected.gramWeight,
                    portionMultiplier: 1.0,
                    confidence: detected.confidence,
                    baseNutrition: detected.nutrition
                )
            )
            for ingredient in detected.ingredients where ingredient.isOptionalEstimate {
                reviewSauces.append(
                    ReviewSauceDraft(
                        id: ingredient.id,
                        name: ingredient.name,
                        estimatedGrams: ingredient.estimatedGrams,
                        nutrition: ingredient.nutrition,
                        isIncluded: ingredient.isIncluded
                    )
                )
            }
        }

        let resolvedPhotos: [MealPhotoAttachment]
        if let photos {
            resolvedPhotos = photos
        } else if let photoJPEGData {
            resolvedPhotos = [MealPhotoAttachment(jpegData: photoJPEGData)]
        } else {
            resolvedPhotos = []
        }

        return ReviewDraft(
            title: response.suggestedTitle.isEmpty ? "Logged meal" : response.suggestedTitle,
            mealType: mealType ?? response.suggestedMealType ?? .defaultForCurrentTime(eatenAt),
            eatenAt: eatenAt,
            captureMethod: captureMethod,
            photos: resolvedPhotos,
            items: reviewItems,
            sauces: reviewSauces,
            warnings: response.warnings,
            userHint: hint,
            notes: notes
        )
    }

    public static func from(meal: Meal, photos: [MealPhotoAttachment]) -> ReviewDraft {
        let items = meal.items.map(ReviewItemDraft.from(entryItem:))
        var sauces: [ReviewSauceDraft] = []
        for entryItem in meal.items {
            for ingredient in entryItem.ingredients where ingredient.isOptionalEstimate {
                sauces.append(
                    ReviewSauceDraft(
                        id: ingredient.id,
                        name: ingredient.name,
                        estimatedGrams: ingredient.estimatedGrams,
                        nutrition: ingredient.nutrition,
                        isIncluded: ingredient.isIncluded
                    )
                )
            }
        }

        return ReviewDraft(
            editingMealId: meal.id,
            originalCreatedAt: meal.createdAt,
            title: meal.title,
            mealType: meal.mealType,
            eatenAt: meal.eatenAt,
            captureMethod: meal.captureMethod,
            photos: photos,
            items: items,
            sauces: sauces,
            warnings: [],
            userHint: meal.notes,
            notes: meal.notes
        )
    }

    public func toMeal(
        localDate: String? = nil,
        eatenAt overrideEatenAt: Date? = nil,
        mealId overrideMealId: UUID? = nil
    ) -> Meal {
        let effectiveMealId = overrideMealId ?? editingMealId ?? UUID()
        let effectiveEatenAt: Date
        if let overrideEatenAt {
            effectiveEatenAt = overrideEatenAt
        } else if hasExactTime {
            effectiveEatenAt = MealTimeSchedule.exactDate(eatenAt)
        } else {
            effectiveEatenAt = MealTimeSchedule.assumedDate(
                on: eatenAt,
                mealType: mealType,
                snackPeriod: snackPeriod
            )
        }
        let effectiveLocalDate = localDate ?? NomNomAppStore.localDateString(for: effectiveEatenAt)

        var entryItems: [MealEntryItem] = items.enumerated().map { index, item in
            let attachedSauces: [IngredientEstimate] = (index == 0)
                ? sauces.map { sauce in
                    IngredientEstimate(
                        id: sauce.id,
                        name: sauce.name,
                        category: .sauce,
                        estimatedGrams: sauce.estimatedGrams,
                        nutrition: sauce.nutrition,
                        isOptionalEstimate: true,
                        isIncluded: sauce.isIncluded
                    )
                }
                : []

            return MealEntryItem(
                id: item.id,
                mealId: effectiveMealId,
                foodItemId: item.foodItemId,
                displayName: item.displayName,
                brand: item.brand,
                servingLabel: item.servingLabel,
                quantity: item.quantity,
                gramWeight: item.gramWeight,
                portionMultiplier: item.portionMultiplier,
                confidence: item.confidence,
                nutrition: item.baseNutrition,
                ingredients: attachedSauces
            )
        }

        if entryItems.isEmpty, !sauces.filter(\.isIncluded).isEmpty {
            let sauceEstimates = sauces.map { sauce in
                IngredientEstimate(
                    id: sauce.id,
                    name: sauce.name,
                    category: .sauce,
                    estimatedGrams: sauce.estimatedGrams,
                    nutrition: sauce.nutrition,
                    isOptionalEstimate: true,
                    isIncluded: sauce.isIncluded
                )
            }
            entryItems.append(
                MealEntryItem(
                    mealId: effectiveMealId,
                    displayName: "Sauces and oils",
                    servingLabel: "1 serving",
                    nutrition: .zero,
                    ingredients: sauceEstimates
                )
            )
        }

        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = entryItems.first?.displayName ?? mealType.displayName

        let resolvedAIStatus: AIStatus
        if entryItems.isEmpty {
            let isAICapture = captureMethod == .manualAI || captureMethod == .photoAI
            if !photos.isEmpty || (isAICapture && !resolvedTitle.isEmpty) {
                resolvedAIStatus = .pending
            } else {
                resolvedAIStatus = .none
            }
        } else {
            resolvedAIStatus = .analyzed
        }

        return Meal(
            id: effectiveMealId,
            localDate: effectiveLocalDate,
            eatenAt: effectiveEatenAt,
            timezoneId: TimeZone.current.identifier,
            mealType: mealType,
            title: resolvedTitle.isEmpty ? fallbackTitle : resolvedTitle,
            notes: (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil,
            captureMethod: captureMethod,
            aiStatus: resolvedAIStatus,
            items: entryItems,
            photoIds: photos.map(\.id),
            createdAt: originalCreatedAt ?? Date(),
            updatedAt: Date()
        )
    }
}

// MARK: - Optional Time Eaten & Meal Time Intervals

/// Time-of-day bucket differentiating snacks when exact time eaten is not entered.
public enum SnackPeriod: String, CaseIterable, Hashable, Sendable, Identifiable {
    case morning
    case afternoon
    case evening

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .morning: "Morning"
        case .afternoon: "Afternoon"
        case .evening: "Evening"
        }
    }

    public var displayTitle: String {
        switch self {
        case .morning: "Morning snack"
        case .afternoon: "Afternoon snack"
        case .evening: "Evening snack"
        }
    }

    public var canonicalHourMinute: (hour: Int, minute: Int) {
        switch self {
        case .morning: (10, 30)
        case .afternoon: (15, 30)
        case .evening: (21, 0)
        }
    }

    public static func defaultForCurrentTime(
        _ date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> SnackPeriod {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 0..<12: return .morning
        case 12..<18: return .afternoon
        default: return .evening
        }
    }
}

/// Maps optional exact time vs. assumed meal intervals onto deterministic chronological `eatenAt` timestamps
/// so chronological sorting and multi-device sync work seamlessly with zero schema changes.
public enum MealTimeSchedule: Sendable {
    /// Deterministic second marker (`:59`) denoting an assumed meal interval rather than an explicit clock time.
    /// Explicitly chosen times always clamp seconds to `:00`.
    public static let assumedIntervalSecond = 59

    /// Assumed interval label for a main meal category (or snack period).
    public static func intervalLabel(for mealType: MealType, snackPeriod: SnackPeriod) -> String {
        switch mealType {
        case .breakfast: "Morning"
        case .lunch: "Midday"
        case .dinner: "Evening"
        case .snack: snackPeriod.shortLabel
        }
    }

    /// Canonical chronological anchor `(hour, minute)` for an assumed meal interval on a given calendar day.
    /// Ordering: Breakfast (08:30) < Morning snack (10:30) < Lunch (12:30) < Afternoon snack (15:30) < Dinner (18:30) < Evening snack (21:00).
    public static func canonicalHourMinute(
        for mealType: MealType,
        snackPeriod: SnackPeriod
    ) -> (hour: Int, minute: Int) {
        switch mealType {
        case .breakfast: (8, 30)
        case .lunch: (12, 30)
        case .dinner: (18, 30)
        case .snack: snackPeriod.canonicalHourMinute
        }
    }

    /// Builds a canonical `eatenAt` timestamp on `day` for an assumed meal interval (time not entered).
    public static func assumedDate(
        on day: Date,
        mealType: MealType,
        snackPeriod: SnackPeriod = .afternoon,
        timeZone: TimeZone = .current
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let dayParts = calendar.dateComponents([.year, .month, .day], from: day)
        let (hour, minute) = canonicalHourMinute(for: mealType, snackPeriod: snackPeriod)

        var components = DateComponents()
        components.year = dayParts.year
        components.month = dayParts.month
        components.day = dayParts.day
        components.hour = hour
        components.minute = minute
        components.second = assumedIntervalSecond
        components.timeZone = timeZone

        return calendar.date(from: components) ?? day
    }

    /// Clamps an explicitly chosen exact clock time to `:00` seconds so it never collides with `:59`.
    public static func exactDate(_ date: Date, timeZone: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        components.second = 0
        components.timeZone = timeZone
        return calendar.date(from: components) ?? date
    }

    /// Combines the calendar date from `day` with the hour/minute from `clockTime` (clamped to `:00` seconds).
    public static func combine(day: Date, clockTime: Date, timeZone: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let dayParts = calendar.dateComponents([.year, .month, .day], from: day)
        let timeParts = calendar.dateComponents([.hour, .minute], from: clockTime)
        var components = DateComponents()
        components.year = dayParts.year
        components.month = dayParts.month
        components.day = dayParts.day
        components.hour = timeParts.hour
        components.minute = timeParts.minute
        components.second = 0
        components.timeZone = timeZone
        return calendar.date(from: components) ?? day
    }

    /// Returns `true` when `date` encodes an assumed time interval (no exact time entered).
    public static func isAssumedInterval(_ date: Date, timeZone: TimeZone = .current) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.component(.second, from: date) == assumedIntervalSecond
    }

    /// Infers the snack period (Morning / Afternoon / Evening) from a snack's `eatenAt`.
    public static func snackPeriod(for date: Date, timeZone: TimeZone = .current) -> SnackPeriod {
        SnackPeriod.defaultForCurrentTime(date, timeZone: timeZone)
    }

    /// Resolves display metadata (`category`, `time`) for `NNMealRow` and `MealDetailView`.
    /// - Exact time entered: `("Breakfast", "8:15 AM")` or `("Snack", "3:40 PM")`
    /// - Assumed Breakfast/Lunch/Dinner: `("Breakfast", "Morning")` / `("Lunch", "Midday")` / `("Dinner", "Evening")`
    /// - Assumed Snack: `("Morning snack", "")` / `("Afternoon snack", "")` / `("Evening snack", "")`
    public static func displayParts(
        for meal: Meal,
        includeDateIfNotToday: Bool = false
    ) -> (category: String, time: String) {
        let tz = TimeZone(identifier: meal.timezoneId) ?? .current
        let assumed = isAssumedInterval(meal.eatenAt, timeZone: tz)
        let datePrefix: String? = {
            guard includeDateIfNotToday else { return nil }
            var calendar = Calendar.current
            calendar.timeZone = tz
            if calendar.isDateInToday(meal.eatenAt) { return nil }
            return meal.eatenAt.formatted(.dateTime.month(.abbreviated).day())
        }()

        if assumed {
            if meal.mealType == .snack {
                let period = snackPeriod(for: meal.eatenAt, timeZone: tz)
                return (period.displayTitle, datePrefix ?? "")
            } else {
                let interval = intervalLabel(for: meal.mealType, snackPeriod: .afternoon)
                let timePart = NNFormatting.metadataLine(datePrefix, interval)
                return (meal.mealType.displayName, timePart)
            }
        } else {
            let clock = meal.eatenAt.formatted(date: .omitted, time: .shortened)
            let timePart = NNFormatting.metadataLine(datePrefix, clock)
            return (meal.mealType.displayName, timePart)
        }
    }
}

// MARK: - Domain <-> Design System Mappers

public extension MealType {
    static func defaultForCurrentTime(_ date: Date = Date()) -> MealType {
        let hour = Calendar.current.component(.hour, from: date)
        switch hour {
        case 5..<11: return .breakfast
        case 11..<16: return .lunch
        case 16..<22: return .dinner
        default: return .snack
        }
    }
}

public extension CaptureMethod {
    var nnLoggingMethod: NNLoggingMethod {
        switch self {
        case .photoAI: .photoAI
        case .barcode: .barcode
        case .labelOCR: .labelOCR
        case .manualDB, .manualAI: .manual
        case .importedMFP, .importedHealthKit: .imported
        }
    }
}

@MainActor
public func mapSyncStatus(from store: NomNomAppStore) -> NNSyncStatus {
    if store.isOffline || store.syncStatus == .offline {
        return .offline(queued: store.queuedCount > 0 ? store.queuedCount : nil)
    }
    switch store.syncStatus {
    case .syncing:
        return .syncing
    case .offline:
        return .offline(queued: store.queuedCount > 0 ? store.queuedCount : nil)
    case .synced, .error:
        return store.queuedCount > 0 ? .offline(queued: store.queuedCount) : .synced
    }
}

// MARK: - Local Meal Photo Storage (Single & Multi-Photo)

public enum AppPhotoStorage: Sendable {
    private static var photosDirectory: URL? {
        guard let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            return nil
        }
        let dir = appSupport
            .appendingPathComponent("NomNom", isDirectory: true)
            .appendingPathComponent("Photos", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func resolvedDirectory(_ directory: URL?, createIfNeeded: Bool) -> URL? {
        if let directory {
            if createIfNeeded {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            return directory
        }
        return photosDirectory
    }

    private static func photoIndexURL(forMealId mealId: UUID, in dir: URL) -> URL {
        dir.appendingPathComponent("\(mealId.uuidString).photo_ids.json")
    }

    private static func loadIndexedPhotoIds(forMealId mealId: UUID, in dir: URL) -> [UUID] {
        let url = photoIndexURL(forMealId: mealId, in: dir)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        let decoder = NomNomJSON.makeDecoder()
        return (try? decoder.decode([UUID].self, from: data)) ?? []
    }

    private static func saveIndexedPhotoIds(_ ids: [UUID], forMealId mealId: UUID, in dir: URL) {
        let url = photoIndexURL(forMealId: mealId, in: dir)
        let encoder = NomNomJSON.makeEncoder()
        guard let data = try? encoder.encode(ids) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Compresses and normalizes a raw photo to archival dimensions (1200px max long edge)
    /// as JPEG with EXIF GPS metadata stripped, falling back to `rawData` if decoding fails.
    public static func compressForArchival(_ rawData: Data) -> Data {
        guard !rawData.isEmpty else { return rawData }
        if let processed = try? PhotoProcessor.prepareArchivalCopy(
            from: rawData,
            preferHEIC: false
        ), !processed.data.isEmpty {
            return processed.data
        }
        return rawData
    }

    /// Saves a single legacy meal photo keyed by mealId.
    public static func savePhoto(_ jpegData: Data, forMealId mealId: UUID, in directory: URL? = nil) {
        guard let url = resolvedDirectory(directory, createIfNeeded: true)?
            .appendingPathComponent("\(mealId.uuidString).jpg")
        else { return }
        try? jpegData.write(to: url, options: .atomic)
    }

    /// Writes `<photoId>.jpg` atomically and appends `photoId` to `<mealId>.photo_ids.json`
    /// if not already present (used by on-demand cloud photo downloads).
    public static func saveSinglePhoto(
        _ jpegData: Data,
        photoId: UUID,
        forMealId mealId: UUID,
        in directory: URL? = nil
    ) {
        guard !jpegData.isEmpty,
              let dir = resolvedDirectory(directory, createIfNeeded: true)
        else { return }
        let url = dir.appendingPathComponent("\(photoId.uuidString).jpg")
        try? jpegData.write(to: url, options: .atomic)

        var indexedIds = loadIndexedPhotoIds(forMealId: mealId, in: dir)
        if !indexedIds.contains(photoId) {
            indexedIds.append(photoId)
            saveIndexedPhotoIds(indexedIds, forMealId: mealId, in: dir)
        }
    }

    /// Persists all photo attachments for a meal keyed by each attachment's UUID,
    /// writes a meal-scoped `<mealId>.photo_ids.json` recovery index, and cleans up
    /// any removed photo files (including legacy `<mealId>.jpg` when superseded).
    public static func savePhotos(
        _ attachments: [MealPhotoAttachment],
        forMealId mealId: UUID,
        previousPhotoIds: [UUID] = [],
        in directory: URL? = nil
    ) {
        guard let dir = resolvedDirectory(directory, createIfNeeded: !attachments.isEmpty) else { return }
        let keptIds = Set(attachments.map(\.id))
        var idsToCleanup = Set(previousPhotoIds)
        idsToCleanup.formUnion(loadIndexedPhotoIds(forMealId: mealId, in: dir))

        for oldId in idsToCleanup where !keptIds.contains(oldId) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(oldId.uuidString).jpg"))
        }

        if attachments.isEmpty {
            try? FileManager.default.removeItem(at: photoIndexURL(forMealId: mealId, in: dir))
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(mealId.uuidString).jpg"))
            return
        }

        for attachment in attachments {
            let url = dir.appendingPathComponent("\(attachment.id.uuidString).jpg")
            try? attachment.jpegData.write(to: url, options: .atomic)
        }

        saveIndexedPhotoIds(attachments.map(\.id), forMealId: mealId, in: dir)

        // Keep legacy mealId file removed when multi-photo IDs are stored cleanly (unless an attachment uses mealId).
        if !keptIds.contains(mealId) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(mealId.uuidString).jpg"))
        }
    }

    /// Loads all persisted photos for a meal, checking `meal.photoIds`,
    /// the meal-scoped `<meal.id>.photo_ids.json` index, and legacy single `<meal.id>.jpg`.
    public static func loadPhotos(for meal: Meal, in directory: URL? = nil) -> [MealPhotoAttachment] {
        guard let dir = resolvedDirectory(directory, createIfNeeded: false) else { return [] }
        var results: [MealPhotoAttachment] = []

        for photoId in meal.photoIds {
            let url = dir.appendingPathComponent("\(photoId.uuidString).jpg")
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                results.append(MealPhotoAttachment(id: photoId, jpegData: data))
            }
        }

        if results.isEmpty {
            for photoId in loadIndexedPhotoIds(forMealId: meal.id, in: dir) {
                let url = dir.appendingPathComponent("\(photoId.uuidString).jpg")
                if let data = try? Data(contentsOf: url), !data.isEmpty {
                    results.append(MealPhotoAttachment(id: photoId, jpegData: data))
                }
            }
        }

        // Backwards compatibility for meals logged before multi-photo photoIds persistence.
        if results.isEmpty {
            let legacyURL = dir.appendingPathComponent("\(meal.id.uuidString).jpg")
            if let data = try? Data(contentsOf: legacyURL), !data.isEmpty {
                results.append(MealPhotoAttachment(id: meal.id, jpegData: data))
            }
        }

        return results
    }

    /// Returns the first available photo bytes for compact meal row thumbnails without reading
    /// remaining photo files from disk.
    public static func loadPrimaryPhotoData(for meal: Meal, in directory: URL? = nil) -> Data? {
        guard let dir = resolvedDirectory(directory, createIfNeeded: false) else { return nil }

        for photoId in meal.photoIds {
            let url = dir.appendingPathComponent("\(photoId.uuidString).jpg")
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                return data
            }
        }

        for photoId in loadIndexedPhotoIds(forMealId: meal.id, in: dir) {
            let url = dir.appendingPathComponent("\(photoId.uuidString).jpg")
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                return data
            }
        }

        let legacyURL = dir.appendingPathComponent("\(meal.id.uuidString).jpg")
        if let data = try? Data(contentsOf: legacyURL), !data.isEmpty {
            return data
        }

        return nil
    }

    /// Fast single-photo lookup by photo UUID (e.g. for pending cloud photo uploads).
    public static func loadPhotoData(photoId: UUID, in directory: URL? = nil) -> Data? {
        guard let dir = resolvedDirectory(directory, createIfNeeded: false) else { return nil }
        let url = dir.appendingPathComponent("\(photoId.uuidString).jpg")
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return data
    }

    /// Loads all persisted photos across `meals` keyed by photo UUID, supporting
    /// `meal.photoIds`, `<meal.id>.photo_ids.json` index recovery, and legacy single `<meal.id>.jpg` fallback.
    public static func loadAllPhotosById(for meals: [Meal], in directory: URL? = nil) -> [UUID: Data] {
        var photosById: [UUID: Data] = [:]
        for meal in meals {
            for attachment in loadPhotos(for: meal, in: directory) where !attachment.jpegData.isEmpty {
                if photosById[attachment.id] == nil {
                    photosById[attachment.id] = attachment.jpegData
                }
            }
        }
        return photosById
    }

    public static func loadUIImage(forMealId mealId: UUID, in directory: URL? = nil) -> UIImage? {
        guard let url = resolvedDirectory(directory, createIfNeeded: false)?
            .appendingPathComponent("\(mealId.uuidString).jpg"),
              let data = try? Data(contentsOf: url)
        else {
            return nil
        }
        return UIImage(data: data)
    }

    public static func deletePhoto(forMealId mealId: UUID, in directory: URL? = nil) {
        guard let url = resolvedDirectory(directory, createIfNeeded: false)?
            .appendingPathComponent("\(mealId.uuidString).jpg")
        else { return }
        try? FileManager.default.removeItem(at: url)
    }

    public static func deletePhotos(for meal: Meal, in directory: URL? = nil) {
        guard let dir = resolvedDirectory(directory, createIfNeeded: false) else { return }
        var idsToDelete = Set(meal.photoIds)
        idsToDelete.formUnion(loadIndexedPhotoIds(forMealId: meal.id, in: dir))
        for photoId in idsToDelete {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(photoId.uuidString).jpg"))
        }
        try? FileManager.default.removeItem(at: photoIndexURL(forMealId: meal.id, in: dir))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(meal.id.uuidString).jpg"))
    }

    /// Removes all persisted photo files and index files inside the local `Photos/` directory.
    public static func deleteAllLocalPhotos(in directory: URL? = nil) {
        guard let dir = resolvedDirectory(directory, createIfNeeded: false),
              let urls = try? FileManager.default.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: nil,
                  options: []
              )
        else { return }
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Generates a calm photographic-tone placeholder plate image for Simulator testing when hardware camera is unavailable.
    public static func makeSimulatorSamplePlateJPEG() -> Data {
        let size = CGSize(width: 768, height: 768)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            UIColor(red: 0.90, green: 0.89, blue: 0.87, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.78, green: 0.76, blue: 0.73, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: 96, y: 112, width: 576, height: 576))
            UIColor(red: 0.97, green: 0.96, blue: 0.94, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: 96, y: 96, width: 576, height: 576))
            UIColor(red: 0.95, green: 0.93, blue: 0.88, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: 160, y: 160, width: 448, height: 448))
            UIColor(red: 0.87, green: 0.44, blue: 0.25, alpha: 1).setFill()
            let salmon = UIBezierPath(roundedRect: CGRect(x: 210, y: 230, width: 220, height: 150), cornerRadius: 42)
            salmon.fill()
            UIColor(red: 0.43, green: 0.61, blue: 0.34, alpha: 1).setFill()
            for i in 0..<4 {
                let slice = UIBezierPath(roundedRect: CGRect(x: 425 + CGFloat(i) * 18, y: 280 + CGFloat(i) * 32, width: 115, height: 42), cornerRadius: 21)
                slice.fill()
            }
            UIColor(red: 0.28, green: 0.49, blue: 0.26, alpha: 1).setFill()
            let greens = UIBezierPath(roundedRect: CGRect(x: 220, y: 420, width: 200, height: 120), cornerRadius: 48)
            greens.fill()
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data()
    }
}

// MARK: - Pending AI Context Sidecar Storage

public struct PendingAIContext: Codable, Sendable, Equatable {
    public let mealId: UUID
    public let description: String?
    public let notes: String?
    public let attachedBarcodes: [FoodItem]
    public let combinedPromptContext: String
    public let hasCustomTitle: Bool

    public init(
        mealId: UUID,
        description: String? = nil,
        notes: String? = nil,
        attachedBarcodes: [FoodItem] = [],
        combinedPromptContext: String,
        hasCustomTitle: Bool = false
    ) {
        self.mealId = mealId
        self.description = description
        self.notes = notes
        self.attachedBarcodes = attachedBarcodes
        self.combinedPromptContext = combinedPromptContext
        self.hasCustomTitle = hasCustomTitle
    }
}

public enum PendingAIContextStorage: Sendable {
    private static var defaultDirectory: URL? {
        guard let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            return nil
        }
        let dir = appSupport
            .appendingPathComponent("NomNom", isDirectory: true)
            .appendingPathComponent("PendingAI", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func resolvedDirectory(_ directory: URL?, createIfNeeded: Bool) -> URL? {
        if let directory {
            if createIfNeeded {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            return directory
        }
        return defaultDirectory
    }

    public static func save(_ context: PendingAIContext, in directory: URL? = nil) {
        guard let dir = resolvedDirectory(directory, createIfNeeded: true) else { return }
        let url = dir.appendingPathComponent("\(context.mealId.uuidString).json")
        let encoder = NomNomJSON.makeEncoder()
        guard let data = try? encoder.encode(context) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public static func load(forMealId mealId: UUID, in directory: URL? = nil) -> PendingAIContext? {
        guard let dir = resolvedDirectory(directory, createIfNeeded: false) else { return nil }
        let url = dir.appendingPathComponent("\(mealId.uuidString).json")
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let decoder = NomNomJSON.makeDecoder()
        return try? decoder.decode(PendingAIContext.self, from: data)
    }

    public static func delete(forMealId mealId: UUID, in directory: URL? = nil) {
        guard let dir = resolvedDirectory(directory, createIfNeeded: false) else { return }
        let url = dir.appendingPathComponent("\(mealId.uuidString).json")
        try? FileManager.default.removeItem(at: url)
    }

    /// Removes all `.json` sidecar files inside the local `PendingAI/` directory.
    public static func deleteAll(in directory: URL? = nil) {
        guard let dir = resolvedDirectory(directory, createIfNeeded: false),
              let urls = try? FileManager.default.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: nil,
                  options: []
              )
        else { return }
        for url in urls where url.pathExtension.lowercased() == "json" {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: - Local App Data Cleaner

/// Removes local disk artifacts, shared App Group handoffs, temporary exports,
/// and cached widget/Siri summaries on sign-out, revocation, or account deletion.
public enum LocalAppDataCleaner: Sendable {
    public static func clearAllLocalFilesAndCaches() {
        let fm = FileManager.default

        AppPhotoStorage.deleteAllLocalPhotos()
        PendingAIContextStorage.deleteAll()

        if let containerURL = fm.containerURL(
            forSecurityApplicationGroupIdentifier: NomNomQuickSummaryCache.appGroupSuiteName
        ) {
            let pendingSharesDir = containerURL.appendingPathComponent("PendingShares", isDirectory: true)
            if let entries = try? fm.contentsOfDirectory(
                at: pendingSharesDir,
                includingPropertiesForKeys: nil,
                options: []
            ) {
                for entry in entries {
                    try? fm.removeItem(at: entry)
                }
            }
        }

        let tempDir = fm.temporaryDirectory
        for folderName in ["nomnom-exports", "nomnom-shares"] {
            let dir = tempDir.appendingPathComponent(folderName, isDirectory: true)
            try? fm.removeItem(at: dir)
        }

        NomNomQuickSummaryCache.clear()
        _ = NomNomQuickSummaryCache.consumeOpenLogMealRequest()
        _ = NomNomQuickSummaryCache.consumePendingQuickLogs()

        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}

// MARK: - Pending Meal AI Analyzer

public enum PendingMealAnalysisError: Error, LocalizedError, Sendable {
    case missingContent

    public var errorDescription: String? {
        switch self {
        case .missingContent:
            "This entry has no photo or description available to analyze."
        }
    }
}

public enum PendingMealAnalyzer {
    public static let recentStaplesMarker = "User's recent staples:"
    public static let maxAIContextLength = 3_800

    private static let placeholderTitles: Set<String> = [
        "pending plate",
        "meal photo",
        "analyzing meal\u{2026}",
        "analyzing meal...",
    ]

    /// Caps an AI prompt/context string to `maxLength` characters (default 3,800) so requests
    /// stay cleanly below the backend's 4,000-character limit.
    public static func capAIContext(
        _ raw: String,
        maxLength: Int = PendingMealAnalyzer.maxAIContextLength
    ) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxLength > 0 else { return "" }
        guard trimmed.count > maxLength else { return trimmed }

        var working = trimmed
        if let staplesRange = working.range(of: recentStaplesMarker) {
            let withoutStaples = String(working[..<staplesRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !withoutStaples.isEmpty {
                if withoutStaples.count <= maxLength {
                    return withoutStaples
                }
                working = withoutStaples
            }
        }

        if maxLength == 1 {
            return String(working.prefix(1))
        }

        let budget = maxLength - 1
        let prefix = String(working.prefix(budget))
        let truncated: String
        if let breakIdx = prefix.lastIndex(where: { $0.isWhitespace || $0.isNewline }) {
            let candidate = String(prefix[..<breakIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.count >= (budget * 3) / 4 {
                truncated = candidate
            } else {
                truncated = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else {
            truncated = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let safeBase = truncated.isEmpty ? String(working.prefix(budget)) : truncated
        return "\(safeBase)\u{2026}"
    }

    /// Builds a compact personal-staples memory block from recent meals and saved recipes
    /// to help AI keep recurring meal names and portions consistent, capped cleanly at `maxCharacters`.
    public static func recentStaplesContext(
        recentMeals: [Meal],
        recipes: [Recipe] = [],
        excludingMealId: UUID? = nil,
        maxEntries: Int = 8,
        maxCharacters: Int = 600
    ) -> String? {
        guard maxEntries > 0, maxCharacters > 0 else { return nil }

        let mealCandidates: [(key: String, line: String)] = recentMeals.compactMap { meal in
            guard meal.id != excludingMealId, meal.aiStatus != .pending, !meal.items.isEmpty else {
                return nil
            }
            let cleanTitle = compactLabel(meal.title, maxLength: 44)
            guard !cleanTitle.isEmpty, !placeholderTitles.contains(cleanTitle.lowercased()) else {
                return nil
            }
            let totals = meal.totalNutrition
            guard hasNonZeroNutrition(totals) else { return nil }

            let servingDetail: String? = {
                guard meal.items.count == 1 else { return nil }
                let serving = compactLabel(meal.items[0].servingLabel, maxLength: 24)
                guard !serving.isEmpty, !cleanTitle.lowercased().contains(serving.lowercased()) else {
                    return nil
                }
                return serving
            }()

            let line = formatStapleLine(name: cleanTitle, serving: servingDetail, nutrition: totals)
            return (cleanTitle.lowercased(), line)
        }

        let recipeCandidates: [(key: String, line: String)] = recipes.compactMap { recipe in
            guard !recipe.items.isEmpty else { return nil }
            let cleanName = compactLabel(recipe.name, maxLength: 44)
            guard !cleanName.isEmpty else { return nil }
            let perServing = recipe.nutritionPerServing
            guard hasNonZeroNutrition(perServing) else { return nil }

            let line = formatStapleLine(name: cleanName, serving: "1 serving", nutrition: perServing)
            return (cleanName.lowercased(), line)
        }

        var seenKeys = Set<String>()
        var selectedLines: [String] = []

        let reservedRecipeSlots = recipeCandidates.isEmpty ? 0 : min(3, max(1, maxEntries / 3))
        let primaryMealTarget = max(0, maxEntries - reservedRecipeSlots)

        for candidate in mealCandidates where selectedLines.count < primaryMealTarget {
            if seenKeys.insert(candidate.key).inserted {
                selectedLines.append(candidate.line)
            }
        }
        for candidate in recipeCandidates where selectedLines.count < maxEntries {
            if seenKeys.insert(candidate.key).inserted {
                selectedLines.append(candidate.line)
            }
        }
        for candidate in mealCandidates where selectedLines.count < maxEntries {
            if seenKeys.insert(candidate.key).inserted {
                selectedLines.append(candidate.line)
            }
        }

        guard !selectedLines.isEmpty else { return nil }

        let header = "\(recentStaplesMarker) (recent staple foods & meals for consistent naming/portions when relevant)"
        var result = header
        var appendedCount = 0

        for line in selectedLines {
            let nextLength = result.count + 1 + line.count
            guard nextLength <= maxCharacters else { break }
            result.append("\n")
            result.append(line)
            appendedCount += 1
        }

        return appendedCount > 0 ? result : nil
    }

    private static func hasNonZeroNutrition(_ nutrition: NutritionSnapshot) -> Bool {
        nutrition.caloriesKcal > 0
            || nutrition.proteinG > 0
            || nutrition.carbsG > 0
            || nutrition.fatG > 0
    }

    private static func compactLabel(_ raw: String, maxLength: Int) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxLength else { return collapsed }
        let prefix = collapsed.prefix(max(1, maxLength - 1)).trimmingCharacters(in: .whitespaces)
        return "\(prefix)\u{2026}"
    }

    private static func formatStapleLine(
        name: String,
        serving: String?,
        nutrition: NutritionSnapshot
    ) -> String {
        let kcal = Int(nutrition.caloriesKcal.rounded())
        let protein = Int(nutrition.proteinG.rounded())
        let carbs = Int(nutrition.carbsG.rounded())
        let fat = Int(nutrition.fatG.rounded())
        let macroSummary = "\(kcal) kcal, P\(protein) C\(carbs) F\(fat)"
        if let serving, !serving.isEmpty {
            return "- \(name) (\(serving), \(macroSummary))"
        }
        return "- \(name) (\(macroSummary))"
    }

    @MainActor
    public static func analyze(meal: Meal, store: NomNomAppStore) async throws -> Meal {
        let savedContext = PendingAIContextStorage.load(forMealId: meal.id)
        var photos = AppPhotoStorage.loadPhotos(for: meal)

        if !meal.photoIds.isEmpty, store.isSignedIn {
            let loadedIds = Set(photos.map(\.id))
            let missingPhotoIds = meal.photoIds.filter { !loadedIds.contains($0) }
            if !missingPhotoIds.isEmpty {
                var byId: [UUID: MealPhotoAttachment] = Dictionary(
                    uniqueKeysWithValues: photos.map { ($0.id, $0) }
                )
                for photoId in missingPhotoIds {
                    if let downloaded = try? await store.downloadMealPhotoFromCloud(photoId: photoId),
                       !downloaded.isEmpty
                    {
                        let mealId = meal.id
                        await Task.detached(priority: .utility) {
                            AppPhotoStorage.saveSinglePhoto(
                                downloaded,
                                photoId: photoId,
                                forMealId: mealId
                            )
                        }.value
                        byId[photoId] = MealPhotoAttachment(id: photoId, jpegData: downloaded)
                    }
                }
                var ordered: [MealPhotoAttachment] = []
                var seen = Set<UUID>()
                for photoId in meal.photoIds {
                    if let attachment = byId[photoId] {
                        ordered.append(attachment)
                        seen.insert(photoId)
                    }
                }
                for attachment in photos where !seen.contains(attachment.id) {
                    ordered.append(attachment)
                }
                photos = ordered
            }
        }

        let trimmedTitle = meal.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let meaningfulTitle = (!trimmedTitle.isEmpty && !placeholderTitles.contains(trimmedTitle.lowercased()))
            ? trimmedTitle
            : nil
        let trimmedNotes = meal.notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let meaningfulNotes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil

        let baseHint: String
        if let saved = savedContext?.combinedPromptContext.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty
        {
            baseHint = saved
        } else {
            var contextParts: [String] = ["Meal category: \(meal.mealType.displayName)"]
            if let meaningfulTitle {
                contextParts.append("Meal description: \(meaningfulTitle)")
            }
            if let meaningfulNotes {
                contextParts.append("Notes: \(meaningfulNotes)")
            }
            baseHint = contextParts.joined(separator: "\n\n")
        }

        let rawHint: String
        if !baseHint.contains(recentStaplesMarker),
           let staplesBlock = recentStaplesContext(
               recentMeals: store.recentMealsList,
               recipes: store.recipes,
               excludingMealId: meal.id,
               maxEntries: 8,
               maxCharacters: 600
           )
        {
            rawHint = baseHint.isEmpty ? staplesBlock : "\(baseHint)\n\n\(staplesBlock)"
        } else {
            rawHint = baseHint
        }
        let hint = capAIContext(rawHint)

        let response: AnalyzeMealResponse
        let method: CaptureMethod
        if !photos.isEmpty {
            response = try await store.analyzePhotos(
                jpegs: photos.map(\.jpegData),
                hint: hint,
                mealTypeHint: meal.mealType
            )
            method = .photoAI
        } else if savedContext != nil || meaningfulTitle != nil || meaningfulNotes != nil {
            response = try await store.estimateTextMeal(hint, mealTypeHint: meal.mealType)
            method = !((savedContext?.attachedBarcodes ?? []).isEmpty) ? .barcode : .manualAI
        } else {
            throw PendingMealAnalysisError.missingContent
        }

        guard let latest = try await store.store.meal(id: meal.id), !latest.isDeleted else {
            PendingAIContextStorage.delete(forMealId: meal.id)
            return meal
        }
        if latest.aiStatus == .analyzed && !latest.items.isEmpty {
            PendingAIContextStorage.delete(forMealId: meal.id)
            return latest
        }

        let existingDraftItems = latest.items.map { ReviewItemDraft.from(entryItem: $0) }
        let draft = ReviewDraft.from(
            response: response,
            photos: photos,
            captureMethod: method,
            mealType: latest.mealType,
            eatenAt: latest.eatenAt,
            hint: hint,
            notes: latest.notes,
            existingItems: existingDraftItems
        )

        let converted = draft.toMeal(
            localDate: latest.localDate,
            eatenAt: latest.eatenAt,
            mealId: latest.id
        )

        var updated = latest
        let suggested = response.suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let originalTitleTrimmed = meal.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let latestTitleTrimmed = latest.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleEditedConcurrently = latestTitleTrimmed != originalTitleTrimmed
            && !latestTitleTrimmed.isEmpty
            && !placeholderTitles.contains(latestTitleTrimmed.lowercased())
        if savedContext?.hasCustomTitle != true, !titleEditedConcurrently, !suggested.isEmpty {
            updated.title = suggested
        }
        updated.captureMethod = method
        updated.aiStatus = converted.items.isEmpty ? .pending : .analyzed
        updated.items = converted.items
        if latest.photoIds == meal.photoIds, !photos.isEmpty {
            let loadedPhotoIds = photos.map(\.id)
            if updated.photoIds != loadedPhotoIds {
                updated.photoIds = loadedPhotoIds
                AppPhotoStorage.savePhotos(photos, forMealId: updated.id)
            }
        }
        updated.updatedAt = Date()

        try await store.updateMeal(updated)
        if updated.aiStatus == .analyzed {
            PendingAIContextStorage.delete(forMealId: meal.id)
        }

        if store.isSignedIn, !store.isOffline {
            let mealId = updated.id
            let photosToUpload = photos
            Task { @MainActor in
                _ = try? await store.syncNow()
                for attachment in photosToUpload where !attachment.jpegData.isEmpty {
                    try? await store.uploadMealPhotoToCloud(
                        photoId: attachment.id,
                        jpegData: attachment.jpegData,
                        mealId: mealId
                    )
                }
            }
        }

        return updated
    }
}
