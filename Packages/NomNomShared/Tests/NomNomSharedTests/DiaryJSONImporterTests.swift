import Foundation
import Testing
@testable import NomNomShared

@Suite("DiaryJSONImporter")
struct DiaryJSONImporterTests {
    private func makeRichSampleExport(includeDeleted: Bool = false) -> DiaryExport {
        let tBreakfast = NomNomJSON.parseISO8601("2026-11-27T16:00:00.000Z")!
        let tLunch = NomNomJSON.parseISO8601("2026-11-27T20:15:00.000Z")!
        let tPrevDinner = NomNomJSON.parseISO8601("2026-11-26T02:30:00.000Z")!
        let exportedAt = NomNomJSON.parseISO8601("2026-11-27T23:59:59.000Z")!

        let breakfastId = UUID(uuidString: "11111111-1111-4111-8111-111111111101")!
        let lunchId = UUID(uuidString: "11111111-1111-4111-8111-111111111102")!
        let prevDinnerId = UUID(uuidString: "11111111-1111-4111-8111-111111111103")!
        let deletedId = UUID(uuidString: "11111111-1111-4111-8111-111111111104")!

        let breakfast = Meal(
            id: breakfastId,
            localDate: "2026-11-27",
            eatenAt: tBreakfast,
            timezoneId: "America/Los_Angeles",
            mealType: .breakfast,
            title: "Greek Yogurt & Granola Bowl",
            notes: "Pre-workout fuel.\nAdded cinnamon + extra blueberries; felt great!",
            captureMethod: .photoAI,
            aiStatus: .analyzed,
            items: [
                MealEntryItem(
                    mealId: breakfastId,
                    displayName: "Greek Yogurt",
                    brand: "Fage 2%",
                    servingLabel: "1 cup",
                    quantity: 1.0,
                    gramWeight: 200,
                    portionMultiplier: 1.0,
                    confidence: 0.95,
                    nutrition: NutritionSnapshot(
                        caloriesKcal: 150,
                        proteinG: 20,
                        carbsG: 8,
                        fatG: 4,
                        fiberG: 0,
                        sugarG: 6,
                        sodiumMg: 70,
                        extraNutrients: ["cholesterol_mg": 15]
                    )
                ),
                MealEntryItem(
                    mealId: breakfastId,
                    displayName: "Honey Almond Granola",
                    brand: "Purely Elizabeth",
                    servingLabel: "1/2 cup",
                    quantity: 1.0,
                    gramWeight: 50,
                    portionMultiplier: 1.5,
                    confidence: 0.88,
                    nutrition: NutritionSnapshot(
                        caloriesKcal: 200,
                        proteinG: 4,
                        carbsG: 30,
                        fatG: 7,
                        fiberG: 4,
                        sugarG: 10
                    )
                ),
            ],
            createdAt: tBreakfast,
            updatedAt: tBreakfast
        )

        let lunch = Meal(
            id: lunchId,
            localDate: "2026-11-27",
            eatenAt: tLunch,
            timezoneId: "America/Los_Angeles",
            mealType: .lunch,
            title: "Teriyaki Salmon Rice Bowl",
            notes: "Extra ginger on the side.",
            captureMethod: .manualDB,
            aiStatus: .none,
            dedupeFingerprint: "existing-custom-fp-123",
            items: [
                MealEntryItem(
                    mealId: lunchId,
                    displayName: "Grilled Salmon",
                    servingLabel: "1 fillet (~150g)",
                    quantity: 1.0,
                    gramWeight: 150,
                    portionMultiplier: 1.0,
                    nutrition: NutritionSnapshot(
                        caloriesKcal: 300,
                        proteinG: 34,
                        carbsG: 0,
                        fatG: 18,
                        sodiumMg: 90
                    ),
                    ingredients: [
                        IngredientEstimate(
                            name: "Olive oil",
                            category: .oil,
                            estimatedGrams: 10,
                            nutrition: NutritionSnapshot(caloriesKcal: 88, proteinG: 0, carbsG: 0, fatG: 10),
                            isOptionalEstimate: true,
                            isIncluded: true
                        ),
                        IngredientEstimate(
                            name: "Spicy mayo",
                            category: .sauce,
                            estimatedGrams: 15,
                            nutrition: NutritionSnapshot(caloriesKcal: 90, proteinG: 0, carbsG: 1, fatG: 10),
                            isOptionalEstimate: true,
                            isIncluded: false
                        ),
                    ]
                ),
                MealEntryItem(
                    mealId: lunchId,
                    displayName: "Jasmine Rice",
                    servingLabel: "1 cup cooked",
                    quantity: 1.0,
                    gramWeight: 158,
                    portionMultiplier: 1.0,
                    nutrition: NutritionSnapshot(
                        caloriesKcal: 205,
                        proteinG: 4.3,
                        carbsG: 44.5,
                        fatG: 0.4,
                        fiberG: 0.6
                    )
                ),
            ],
            createdAt: tLunch,
            updatedAt: tLunch
        )

        let prevDinner = Meal(
            id: prevDinnerId,
            localDate: "2026-11-26",
            eatenAt: tPrevDinner,
            timezoneId: "America/Los_Angeles",
            mealType: .dinner,
            title: "Steak & Sweet Potato",
            notes: nil,
            captureMethod: .manualAI,
            aiStatus: .analyzed,
            items: [
                MealEntryItem(
                    mealId: prevDinnerId,
                    displayName: "Sirloin Steak",
                    servingLabel: "6 oz",
                    quantity: 1.0,
                    gramWeight: 170,
                    nutrition: NutritionSnapshot(caloriesKcal: 380, proteinG: 46, carbsG: 0, fatG: 20)
                ),
            ],
            createdAt: tPrevDinner,
            updatedAt: tPrevDinner
        )

        let deletedMeal = Meal(
            id: deletedId,
            localDate: "2026-11-27",
            eatenAt: tBreakfast,
            mealType: .snack,
            title: "Deleted Cookie",
            captureMethod: .manualDB,
            items: [
                MealEntryItem(
                    mealId: deletedId,
                    displayName: "Cookie",
                    servingLabel: "1 cookie",
                    nutrition: NutritionSnapshot(caloriesKcal: 220, proteinG: 2, carbsG: 28, fatG: 11)
                ),
            ],
            createdAt: tBreakfast,
            updatedAt: tBreakfast,
            deletedAt: tBreakfast
        )

        let activeFood = FoodItem(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222201")!,
            name: "Matcha Whey Isolate",
            brand: "NomNom Pantry",
            barcode: "0098765432109",
            source: .custom,
            nutritionPer100g: NutritionSnapshot(caloriesKcal: 375, proteinG: 82, carbsG: 6, fatG: 2),
            servingOptions: [ServingOption(label: "1 scoop (32g)", gramWeight: 32, isDefault: true)],
            isFavorite: true,
            createdAt: tBreakfast,
            updatedAt: tBreakfast
        )

        let deletedFood = FoodItem(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222202")!,
            name: "Retired Bar",
            source: .custom,
            nutritionPer100g: NutritionSnapshot(caloriesKcal: 400, proteinG: 20, carbsG: 40, fatG: 15),
            createdAt: tBreakfast,
            updatedAt: tBreakfast,
            deletedAt: tBreakfast
        )

        return PortableExporter.makeDiaryExport(
            meals: [breakfast, lunch, prevDinner, deletedMeal],
            foodItems: [activeFood, deletedFood],
            appVersion: "1.0.0",
            exportedAt: exportedAt,
            includeDeleted: includeDeleted
        )
    }

    @Test("Round-trip encode/decode preserves multi-item meals, optional ingredients, verbatim notes, food items, and deterministic fingerprints")
    func roundTripParsePreservesLosslessFields() throws {
        let export = makeRichSampleExport(includeDeleted: false)
        let data = try PortableExporter.encodeJSON(export)

        let parsed = try DiaryJSONImporter.parse(data: data)
        #expect(parsed.manifest == export.manifest)
        #expect(parsed.warnings.isEmpty)
        #expect(parsed.meals.count == 3)
        #expect(parsed.totalItemCount == 5) // 2 + 2 + 1
        #expect(parsed.foodItems.count == 1)
        #expect(parsed.foodItems[0].name == "Matcha Whey Isolate")

        // Breakfast: multi-item meal with multiline notes & portionMultiplier; had nil fingerprint -> deterministic SHA-256 computed
        let breakfast = parsed.meals[0]
        #expect(breakfast.items.count == 2)
        #expect(breakfast.items[0].brand == "Fage 2%")
        #expect(breakfast.items[0].nutrition.extraNutrients?["cholesterol_mg"] == 15)
        #expect(breakfast.items[1].portionMultiplier == 1.5)
        #expect(breakfast.notes == "Pre-workout fuel.\nAdded cinnamon + extra blueberries; felt great!")

        // Effective totals for breakfast:
        // Yogurt: 150 kcal, P 20, C 8, F 4
        // Granola * 1.5: 300 kcal, P 6, C 45, F 10.5
        // Sum: 450.0 kcal, P 26.0, C 53.0, F 14.5, itemCount = 2
        let expectedBreakfastFp = PureSHA256.hex(
            "json|2026-11-27|breakfast|Greek Yogurt & Granola Bowl|Pre-workout fuel.\nAdded cinnamon + extra blueberries; felt great!|450.0|26.0|53.0|14.5|2"
        )
        #expect(breakfast.dedupeFingerprint == expectedBreakfastFp)
        #expect(DiaryJSONImporter.fingerprint(for: breakfast) == expectedBreakfastFp)

        // Lunch: already had non-empty dedupeFingerprint -> preserved verbatim, optional ingredients preserved
        let lunch = parsed.meals[1]
        #expect(lunch.dedupeFingerprint == "existing-custom-fp-123")
        #expect(lunch.items.count == 2)
        #expect(lunch.items[0].ingredients.count == 2)
        #expect(lunch.items[0].ingredients[0].isIncluded == true)
        #expect(lunch.items[0].ingredients[1].isIncluded == false)
        // Effective calories: 300 + 88 (olive oil) + 205 (rice) = 593
        #expect(lunch.totalNutrition.caloriesKcal == 593)
    }

    @Test("Filters deleted meals and deleted food items, and warns on invalid localDate without dropping valid meals")
    func deletedAndInvalidDateFiltering() throws {
        var export = makeRichSampleExport(includeDeleted: true)
        let badDateMeal = Meal(
            localDate: "2026-02-30",
            eatenAt: NomNomJSON.parseISO8601("2026-11-27T12:00:00.000Z")!,
            mealType: .snack,
            title: "Impossible Leap Day",
            captureMethod: .manualDB
        )
        export.meals.append(badDateMeal)

        let data = try PortableExporter.encodeJSON(export)
        let parsed = try DiaryJSONImporter.parse(data: data)

        // 3 active valid meals remain; 1 deleted meal and 1 invalid-date meal skipped
        #expect(parsed.meals.count == 3)
        #expect(!parsed.meals.contains { $0.title == "Deleted Cookie" })
        #expect(!parsed.meals.contains { $0.title == "Impossible Leap Day" })
        #expect(parsed.foodItems.count == 1)
        #expect(parsed.foodItems.allSatisfy { $0.deletedAt == nil })
        #expect(parsed.warnings.count == 2)
        #expect(parsed.warnings.contains { $0.contains("2026-02-30") })
        #expect(parsed.warnings.contains { $0.contains("deleted") })
    }

    @Test("Schema validation and error handling reject invalid JSON, unsupported versions, and empty archives")
    func schemaValidationAndErrors() throws {
        // Empty data & garbage JSON
        #expect(throws: DiaryJSONImportError.invalidJSON) {
            _ = try DiaryJSONImporter.parse(data: Data())
        }
        #expect(throws: DiaryJSONImportError.invalidJSON) {
            _ = try DiaryJSONImporter.parse(data: Data("{not-json".utf8))
        }
        #expect(throws: DiaryJSONImportError.invalidJSON) {
            _ = try DiaryJSONImporter.parse(data: Data(#"{"hello":"world"}"#.utf8))
        }

        // Unsupported schema version on valid DiaryExport shape
        var unsupportedExport = makeRichSampleExport(includeDeleted: false)
        unsupportedExport.manifest.schemaVersion = "2.0"
        let unsupportedData = try PortableExporter.encodeJSON(unsupportedExport)
        #expect(throws: DiaryJSONImportError.unsupportedSchemaVersion("2.0")) {
            _ = try DiaryJSONImporter.parse(data: unsupportedData)
        }

        // Unsupported schema version even if future body shape differs
        let futureShapeJSON = Data(#"{"manifest":{"schema_version":"3.5"},"entries":[]}"#.utf8)
        #expect(throws: DiaryJSONImportError.unsupportedSchemaVersion("3.5")) {
            _ = try DiaryJSONImporter.parse(data: futureShapeJSON)
        }

        // Empty meals array -> emptyArchive
        let emptyExport = PortableExporter.makeDiaryExport(meals: [], appVersion: "1.0.0")
        let emptyData = try PortableExporter.encodeJSON(emptyExport)
        #expect(throws: DiaryJSONImportError.emptyArchive) {
            _ = try DiaryJSONImporter.parse(data: emptyData)
        }

        // Only deleted meals -> emptyArchive
        let deletedOnly = Meal(
            localDate: "2026-11-27",
            eatenAt: NomNomJSON.parseISO8601("2026-11-27T12:00:00.000Z")!,
            mealType: .lunch,
            title: "Gone",
            captureMethod: .manualDB,
            deletedAt: NomNomJSON.parseISO8601("2026-11-27T13:00:00.000Z")!
        )
        let deletedOnlyExport = PortableExporter.makeDiaryExport(
            meals: [deletedOnly],
            appVersion: "1.0.0",
            includeDeleted: true
        )
        let deletedOnlyData = try PortableExporter.encodeJSON(deletedOnlyExport)
        #expect(throws: DiaryJSONImportError.emptyArchive) {
            _ = try DiaryJSONImporter.parse(data: deletedOnlyData)
        }
    }

    @Test("Reconciliation handles skip, keepBoth, replaceDate, soft-deleted existing meals, and re-import idempotency")
    func duplicatePolicyReconciliationAndIdempotency() throws {
        var export = makeRichSampleExport(includeDeleted: false)
        // Add an intra-archive duplicate of prevDinner (different UUID, identical content)
        var duplicatePrevDinner = export.meals[2]
        duplicatePrevDinner.id = UUID()
        duplicatePrevDinner.dedupeFingerprint = nil
        export.meals.append(duplicatePrevDinner)

        let data = try PortableExporter.encodeJSON(export)
        let parsed = try DiaryJSONImporter.parse(data: data)
        #expect(parsed.meals.count == 4)

        let now = NomNomJSON.parseISO8601("2026-11-27T18:00:00.000Z")!

        // Existing 1: Matches Breakfast via computed fallback (different UUID, nil stored dedupeFingerprint!)
        var existingBreakfast = export.meals[0]
        existingBreakfast.id = UUID()
        existingBreakfast.dedupeFingerprint = nil

        // Existing 2: Matches Lunch via stored dedupeFingerprint
        let existingLunchByStoredFp = Meal(
            id: UUID(),
            localDate: "2026-11-27",
            eatenAt: now,
            mealType: .lunch,
            title: "Different Title Same Stored Fingerprint",
            captureMethod: .manualDB,
            dedupeFingerprint: "existing-custom-fp-123",
            createdAt: now,
            updatedAt: now
        )

        // Existing 3: Unrelated active meal on an unaffected date (2026-11-25)
        let existingUnaffectedDate = Meal(
            id: UUID(),
            localDate: "2026-11-25",
            eatenAt: now,
            mealType: .breakfast,
            title: "Earlier Day Oats",
            captureMethod: .manualDB,
            createdAt: now,
            updatedAt: now
        )

        // Existing 4: Soft-deleted match for prevDinner (should NOT block .skip and NOT appear in mealIdsToDelete)
        var softDeletedPrevDinner = export.meals[2]
        softDeletedPrevDinner.deletedAt = now

        let existingMeals = [
            existingBreakfast,
            existingLunchByStoredFp,
            existingUnaffectedDate,
            softDeletedPrevDinner,
        ]

        // 1. Policy: .skip
        let skipResult = DiaryJSONImporter.reconcile(
            parsed: parsed,
            existingMeals: existingMeals,
            policy: .skip
        )
        // Breakfast (computed fp match), Lunch (stored fp match), and duplicatePrevDinner (intra-archive dup) skipped.
        // Only prevDinner imported (soft-deleted existing meal does not block it).
        #expect(skipResult.importedCount == 1)
        #expect(skipResult.skippedCount == 3)
        #expect(skipResult.replacedCount == 0)
        #expect(skipResult.mealsToInsert[0].title == "Steak & Sweet Potato")
        #expect(skipResult.foodItemsToUpsert.count == 1)

        // Idempotency check: reconciling again after inserting skipResult.mealsToInsert skips all 4!
        let secondSkip = DiaryJSONImporter.reconcile(
            parsed: parsed,
            existingMeals: existingMeals + skipResult.mealsToInsert,
            policy: .skip
        )
        #expect(secondSkip.importedCount == 0)
        #expect(secondSkip.skippedCount == 4)
        #expect(secondSkip.replacedCount == 0)

        // 2. Policy: .keepBoth (also test UUID collision disambiguation when same meal ID already exists)
        let existingWithExactSameId = export.meals[0]
        let keepBothResult = DiaryJSONImporter.reconcile(
            parsed: parsed,
            existingMeals: [existingWithExactSameId, existingUnaffectedDate],
            policy: .keepBoth
        )
        #expect(keepBothResult.importedCount == 4)
        #expect(keepBothResult.skippedCount == 0)
        #expect(keepBothResult.replacedCount == 0)
        // Colliding breakfast UUID must be reassigned so both records coexist without SQLite PK conflict.
        #expect(keepBothResult.mealsToInsert[0].id != existingWithExactSameId.id)
        #expect(keepBothResult.mealsToInsert[0].items.allSatisfy { $0.mealId == keepBothResult.mealsToInsert[0].id })
        // Non-colliding lunch UUID stays preserved.
        #expect(keepBothResult.mealsToInsert[1].id == export.meals[1].id)

        // 3. Policy: .replaceDate
        let replaceResult = DiaryJSONImporter.reconcile(
            parsed: parsed,
            existingMeals: existingMeals,
            policy: .replaceDate
        )
        #expect(replaceResult.importedCount == 4)
        #expect(replaceResult.skippedCount == 0)
        // Deletes active meals on 2026-11-27 (existingBreakfast + existingLunchByStoredFp),
        // ignores 2026-11-25 (existingUnaffectedDate) and already-deleted 2026-11-26 (softDeletedPrevDinner).
        #expect(Set(replaceResult.mealIdsToDelete) == Set([existingBreakfast.id, existingLunchByStoredFp.id]))
        #expect(replaceResult.replacedCount == 2)
    }

    @Test("Preserves optional recipes and DailyNutritionTargets through parse and reconcile")
    func preservesRecipesAndTargets() throws {
        let now = NomNomJSON.parseISO8601("2026-11-27T18:00:00.000Z")!
        let activeRecipe = Recipe(
            name: "Matcha Overnight Oats",
            defaultMealType: .breakfast,
            totalServings: 2,
            items: [
                MealEntryItem(
                    displayName: "Rolled Oats",
                    servingLabel: "1 cup",
                    nutrition: NutritionSnapshot(caloriesKcal: 300, proteinG: 10, carbsG: 54, fatG: 5)
                ),
            ],
            createdAt: now,
            updatedAt: now,
            syncSeq: 99
        )
        let deletedRecipe = Recipe(
            name: "Old Recipe",
            createdAt: now,
            updatedAt: now,
            deletedAt: now
        )
        let targets = DailyNutritionTargets(caloriesKcal: 2400, proteinG: 180, carbsG: 250, fatG: 75)

        var export = makeRichSampleExport(includeDeleted: false)
        export.recipes = [activeRecipe, deletedRecipe]
        export.targets = targets
        export.manifest.recipeCount = 2

        let data = try PortableExporter.encodeJSON(export)
        let parsed = try DiaryJSONImporter.parse(data: data)
        #expect(parsed.recipes == [activeRecipe])
        #expect(parsed.targets == targets)

        let reconciled = DiaryJSONImporter.reconcile(parsed: parsed, existingMeals: [], policy: .skip)
        #expect(reconciled.recipeCount == 1)
        #expect(reconciled.recipesToUpsert[0].id == activeRecipe.id)
        #expect(reconciled.recipesToUpsert[0].syncSeq == nil)
        #expect(reconciled.targets == targets)
    }
}
