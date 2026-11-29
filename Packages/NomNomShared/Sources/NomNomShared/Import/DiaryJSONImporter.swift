import Foundation

// MARK: - Diary JSON Importer Models

public enum DiaryJSONImportError: Error, Sendable, Equatable, LocalizedError {
    case invalidJSON
    case unsupportedSchemaVersion(String)
    case emptyArchive

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            "This file is not a valid nomnom JSON archive."
        case let .unsupportedSchemaVersion(version):
            "Unsupported archive schema version '\(version)'. Expected \(ExportManifest.currentSchemaVersion)."
        case .emptyArchive:
            "This archive contains no active meals to import."
        }
    }
}

/// Validated, non-deleted contents decoded from a portable `DiaryExport` JSON archive.
public struct DiaryJSONParseResult: Sendable, Equatable {
    public var manifest: ExportManifest
    public var meals: [Meal]
    public var foodItems: [FoodItem]
    public var recipes: [Recipe]
    public var targets: DailyNutritionTargets?
    public var warnings: [String]

    public var totalItemCount: Int {
        meals.reduce(0) { $0 + $1.items.count }
    }

    public init(
        manifest: ExportManifest,
        meals: [Meal],
        foodItems: [FoodItem] = [],
        recipes: [Recipe] = [],
        targets: DailyNutritionTargets? = nil,
        warnings: [String] = []
    ) {
        self.manifest = manifest
        self.meals = meals
        self.foodItems = foodItems
        self.recipes = recipes
        self.targets = targets
        self.warnings = warnings
    }
}

/// Reconciliation plan comparing a parsed `DiaryExport` archive against existing local diary meals.
public struct DiaryJSONReconcileResult: Sendable, Equatable {
    public var mealsToInsert: [Meal]
    public var mealIdsToDelete: [UUID]
    public var skippedMeals: [Meal]
    public var foodItemsToUpsert: [FoodItem]
    public var recipesToUpsert: [Recipe]
    public var targets: DailyNutritionTargets?

    public var importedCount: Int { mealsToInsert.count }
    public var skippedCount: Int { skippedMeals.count }
    public var replacedCount: Int { mealIdsToDelete.count }
    public var foodItemCount: Int { foodItemsToUpsert.count }
    public var recipeCount: Int { recipesToUpsert.count }

    public init(
        mealsToInsert: [Meal],
        mealIdsToDelete: [UUID],
        skippedMeals: [Meal],
        foodItemsToUpsert: [FoodItem] = [],
        recipesToUpsert: [Recipe] = [],
        targets: DailyNutritionTargets? = nil
    ) {
        self.mealsToInsert = mealsToInsert
        self.mealIdsToDelete = mealIdsToDelete
        self.skippedMeals = skippedMeals
        self.foodItemsToUpsert = foodItemsToUpsert
        self.recipesToUpsert = recipesToUpsert
        self.targets = targets
    }
}

// MARK: - Diary JSON Importer

/// Lossless parser and duplicate-reconciliation engine for portable nomnom `DiaryExport` JSON archives.
public enum DiaryJSONImporter: Sendable {
    public static let supportedSchemaVersions: Set<String> = [
        ExportManifest.currentSchemaVersion,
    ]

    /// Decodes and validates a `DiaryExport` JSON archive, filtering deleted records,
    /// validating `localDate` (`YYYY-MM-DD`), and ensuring every meal carries a deterministic
    /// deduplication fingerprint.
    public static func parse(data: Data) throws -> DiaryJSONParseResult {
        guard !data.isEmpty else {
            throw DiaryJSONImportError.invalidJSON
        }

        let export: DiaryExport
        do {
            export = try PortableExporter.decodeJSON(data)
        } catch {
            if let probedVersion = probeUnsupportedSchemaVersion(from: data) {
                throw DiaryJSONImportError.unsupportedSchemaVersion(probedVersion)
            }
            throw DiaryJSONImportError.invalidJSON
        }

        guard supportedSchemaVersions.contains(export.manifest.schemaVersion) else {
            throw DiaryJSONImportError.unsupportedSchemaVersion(export.manifest.schemaVersion)
        }

        var validMeals: [Meal] = []
        validMeals.reserveCapacity(export.meals.count)
        var warnings: [String] = []
        var skippedDeletedMeals = 0

        for meal in export.meals {
            if meal.isDeleted {
                skippedDeletedMeals += 1
                continue
            }

            guard isValidLocalDate(meal.localDate) else {
                warnings.append("Meal '\(meal.title)': skipped invalid date '\(meal.localDate)'.")
                continue
            }

            var normalized = meal
            let existingFingerprint = normalized.dedupeFingerprint?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let existingFingerprint, !existingFingerprint.isEmpty {
                normalized.dedupeFingerprint = existingFingerprint
            } else {
                normalized.dedupeFingerprint = fingerprint(for: normalized)
            }

            validMeals.append(normalized)
        }

        if skippedDeletedMeals > 0 {
            let unit = skippedDeletedMeals == 1 ? "meal" : "meals"
            warnings.append("Skipped \(skippedDeletedMeals) deleted \(unit) from archive.")
        }

        guard !validMeals.isEmpty else {
            throw DiaryJSONImportError.emptyArchive
        }

        var activeFoodItems: [FoodItem] = []
        activeFoodItems.reserveCapacity(export.foodItems.count)
        var seenFoodIds = Set<UUID>()
        for foodItem in export.foodItems where foodItem.deletedAt == nil {
            if seenFoodIds.insert(foodItem.id).inserted {
                activeFoodItems.append(foodItem)
            }
        }

        var activeRecipes: [Recipe] = []
        if let exportedRecipes = export.recipes {
            activeRecipes.reserveCapacity(exportedRecipes.count)
            var seenRecipeIds = Set<UUID>()
            for recipe in exportedRecipes where !recipe.isDeleted {
                if seenRecipeIds.insert(recipe.id).inserted {
                    activeRecipes.append(recipe)
                }
            }
        }

        return DiaryJSONParseResult(
            manifest: export.manifest,
            meals: validMeals,
            foodItems: activeFoodItems,
            recipes: activeRecipes,
            targets: export.targets,
            warnings: warnings
        )
    }

    /// Computes a deterministic SHA-256 deduplication fingerprint for a meal:
    /// `PureSHA256.hex("json|\(localDate)|\(mealType)|\(title)|\(notes)|\(kcal)|\(p)|\(c)|\(f)|\(itemCount)")`
    public static func fingerprint(for meal: Meal) -> String {
        let totals = meal.totalNutrition
        let kcal = CanonicalNumberFormatter.fixed1(totals.caloriesKcal)
        let protein = CanonicalNumberFormatter.fixed1(totals.proteinG)
        let carbs = CanonicalNumberFormatter.fixed1(totals.carbsG)
        let fat = CanonicalNumberFormatter.fixed1(totals.fatG)
        let notes = meal.notes ?? ""
        return PureSHA256.hex(
            "json|\(meal.localDate)|\(meal.mealType.rawValue)|\(meal.title)|\(notes)|\(kcal)|\(protein)|\(carbs)|\(fat)|\(meal.items.count)"
        )
    }

    /// Reconciles parsed JSON archive meals against existing diary meals under the requested `DuplicatePolicy`.
    public static func reconcile(
        parsed: DiaryJSONParseResult,
        existingMeals: [Meal],
        policy: DuplicatePolicy
    ) -> DiaryJSONReconcileResult {
        let activeExisting = existingMeals.filter { !$0.isDeleted }
        let foodItemsToUpsert: [FoodItem] = parsed.foodItems
            .filter { $0.deletedAt == nil }
            .map { item in
                var prepared = item
                prepared.syncSeq = nil
                return prepared
            }
        let recipesToUpsert: [Recipe] = parsed.recipes
            .filter { !$0.isDeleted }
            .map { recipe in
                var prepared = recipe
                prepared.syncSeq = nil
                return prepared
            }

        switch policy {
        case .skip:
            var seenFingerprints = Set<String>()
            var seenIds = Set<UUID>()
            for existing in activeExisting {
                seenIds.insert(existing.id)
                if let stored = existing.dedupeFingerprint?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !stored.isEmpty
                {
                    seenFingerprints.insert(stored)
                }
                seenFingerprints.insert(fingerprint(for: existing))
            }

            var mealsToInsert: [Meal] = []
            var skippedMeals: [Meal] = []
            for meal in parsed.meals {
                let computedFp = fingerprint(for: meal)
                let storedFp = meal.dedupeFingerprint?.trimmingCharacters(in: .whitespacesAndNewlines)
                let matchesStored = storedFp.map { !$0.isEmpty && seenFingerprints.contains($0) } ?? false
                let matchesComputed = seenFingerprints.contains(computedFp)
                let matchesId = seenIds.contains(meal.id)

                if matchesStored || matchesComputed || matchesId {
                    skippedMeals.append(meal)
                } else {
                    seenIds.insert(meal.id)
                    seenFingerprints.insert(computedFp)
                    if let storedFp, !storedFp.isEmpty {
                        seenFingerprints.insert(storedFp)
                    }
                    mealsToInsert.append(prepareMealForInsert(meal, reassignIds: false))
                }
            }

            return DiaryJSONReconcileResult(
                mealsToInsert: mealsToInsert,
                mealIdsToDelete: [],
                skippedMeals: skippedMeals,
                foodItemsToUpsert: foodItemsToUpsert,
                recipesToUpsert: recipesToUpsert,
                targets: parsed.targets
            )

        case .keepBoth:
            var usedIds = Set(activeExisting.map(\.id))
            var mealsToInsert: [Meal] = []
            mealsToInsert.reserveCapacity(parsed.meals.count)

            for meal in parsed.meals {
                let needsFreshId = usedIds.contains(meal.id)
                let prepared = prepareMealForInsert(meal, reassignIds: needsFreshId)
                usedIds.insert(prepared.id)
                mealsToInsert.append(prepared)
            }

            return DiaryJSONReconcileResult(
                mealsToInsert: mealsToInsert,
                mealIdsToDelete: [],
                skippedMeals: [],
                foodItemsToUpsert: foodItemsToUpsert,
                recipesToUpsert: recipesToUpsert,
                targets: parsed.targets
            )

        case .replaceDate:
            let importedDates = Set(parsed.meals.map(\.localDate))
            let idsToDelete = activeExisting
                .filter { importedDates.contains($0.localDate) }
                .map(\.id)

            var usedIds = Set(activeExisting.map(\.id))
            var mealsToInsert: [Meal] = []
            mealsToInsert.reserveCapacity(parsed.meals.count)

            for meal in parsed.meals {
                let needsFreshId = usedIds.contains(meal.id)
                let prepared = prepareMealForInsert(meal, reassignIds: needsFreshId)
                usedIds.insert(prepared.id)
                mealsToInsert.append(prepared)
            }

            return DiaryJSONReconcileResult(
                mealsToInsert: mealsToInsert,
                mealIdsToDelete: idsToDelete,
                skippedMeals: [],
                foodItemsToUpsert: foodItemsToUpsert,
                recipesToUpsert: recipesToUpsert,
                targets: parsed.targets
            )
        }
    }

    // MARK: - Private Helpers

    private struct ManifestVersionProbe: Decodable {
        struct Header: Decodable {
            let schemaVersion: String

            private enum CodingKeys: String, CodingKey {
                case schemaVersion = "schema_version"
            }
        }

        let manifest: Header
    }

    private static func probeUnsupportedSchemaVersion(from data: Data) -> String? {
        guard let probe = try? JSONDecoder().decode(ManifestVersionProbe.self, from: data) else {
            return nil
        }
        let version = probe.manifest.schemaVersion
        return supportedSchemaVersions.contains(version) ? nil : version
    }

    private static func prepareMealForInsert(_ meal: Meal, reassignIds: Bool) -> Meal {
        var prepared = meal
        prepared.deletedAt = nil
        prepared.syncSeq = nil

        let existingFingerprint = prepared.dedupeFingerprint?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let existingFingerprint, !existingFingerprint.isEmpty {
            prepared.dedupeFingerprint = existingFingerprint
        } else {
            prepared.dedupeFingerprint = fingerprint(for: prepared)
        }

        if reassignIds {
            let newMealId = UUID()
            prepared.id = newMealId
            prepared.items = prepared.items.map { item in
                var copiedItem = item
                copiedItem.id = UUID()
                copiedItem.mealId = newMealId
                return copiedItem
            }
        } else {
            let mealId = prepared.id
            prepared.items = prepared.items.map { item in
                var normalizedItem = item
                normalizedItem.mealId = mealId
                return normalizedItem
            }
        }

        return prepared
    }

    private static func isValidLocalDate(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return false }
        let parts = value.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day)
        else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else { return false }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        return roundTrip.year == year && roundTrip.month == month && roundTrip.day == day
    }
}
