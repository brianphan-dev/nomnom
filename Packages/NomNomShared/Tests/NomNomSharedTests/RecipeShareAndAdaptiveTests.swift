import Foundation
import Testing
@testable import NomNomShared

@Suite("Recipes, Meal Shares, Label OCR DTOs & Adaptive Energy")
struct RecipeShareAndAdaptiveTests {
    private let encoder = NomNomJSON.makeEncoder(sortedKeys: true)
    private let decoder = NomNomJSON.makeDecoder()

    private func fixedDate(_ iso: String) -> Date {
        guard let date = NomNomJSON.parseISO8601(iso) else {
            fatalError("Invalid fixture date: \(iso)")
        }
        return date
    }

    @Test("Recipe computes total & per-serving nutrition and scales makeMealItems with fresh UUIDs")
    func recipeScalingAndRoundTrip() throws {
        let now = fixedDate("2026-11-28T10:00:00.000Z")
        let chickenItemId = UUID()
        let oilIngredientId = UUID()

        let chicken = MealEntryItem(
            id: chickenItemId,
            displayName: "Chicken Thighs",
            servingLabel: "600g raw",
            quantity: 1.0,
            gramWeight: 600,
            portionMultiplier: 1.0,
            nutrition: NutritionSnapshot(
                caloriesKcal: 1000,
                proteinG: 120,
                carbsG: 0,
                fatG: 56,
                ironMg: 4.0
            ),
            ingredients: [
                IngredientEstimate(
                    id: oilIngredientId,
                    name: "Avocado oil",
                    category: .oil,
                    estimatedGrams: 20,
                    nutrition: NutritionSnapshot(caloriesKcal: 176, proteinG: 0, carbsG: 0, fatG: 20),
                    isOptionalEstimate: true,
                    isIncluded: true
                ),
            ]
        )

        let rice = RecipeIngredient(
            displayName: "Jasmine Rice",
            servingLabel: "2 cups dry",
            quantity: 2.0,
            gramWeight: 360,
            nutrition: NutritionSnapshot(caloriesKcal: 824, proteinG: 16, carbsG: 184, fatG: 2, fiberG: 4)
        )

        let recipe = Recipe(
            name: "Meal Prep Chicken & Rice",
            defaultMealType: .dinner,
            totalServings: 4.0,
            notes: "Batch cook on Sunday",
            photoAssetId: UUID(),
            items: [chicken, rice.toMealEntryItem()],
            createdAt: now,
            updatedAt: now
        )

        // Total: (1000 + 176) + 824 = 2000 kcal across 4 servings -> 500 kcal/serving
        #expect(recipe.totalNutrition.caloriesKcal == 2000)
        #expect(recipe.nutritionPerServing.caloriesKcal == 500)
        #expect(recipe.nutritionPerServing.proteinG == 34)
        #expect(recipe.nutritionPerServing.carbsG == 46)
        #expect(recipe.nutritionPerServing.fatG == 19.5)
        #expect(recipe.nutritionPerServing.ironMg == 1.0)
        #expect(recipe.nutritionPerServing.fiberG == 1.0)

        // Scale to 1.5 servings -> 750 kcal total with fresh item & ingredient UUIDs
        let mealItems = recipe.makeMealItems(servingsEaten: 1.5)
        #expect(mealItems.count == 2)
        #expect(mealItems[0].id != chickenItemId)
        #expect(mealItems[0].ingredients.first?.id != oilIngredientId)
        let scaledTotal = NutritionSnapshot.sum(mealItems.map(\.effectiveNutrition))
        #expect(abs(scaledTotal.caloriesKcal - 750.0) < 1e-6)
        #expect(abs(scaledTotal.proteinG - 51.0) < 1e-6)
        #expect(abs((mealItems[0].gramWeight ?? 0) - 225.0) < 1e-6)
        #expect(abs((mealItems[0].ingredients.first?.estimatedGrams ?? 0) - 7.5) < 1e-6)

        // Denominator clamps safely at 0.25 when totalServings <= 0
        var tinyServingsRecipe = recipe
        tinyServingsRecipe.totalServings = 0
        #expect(tinyServingsRecipe.effectiveTotalServings == 0.25)
        #expect(tinyServingsRecipe.nutritionPerServing.caloriesKcal == 8000)

        // Snake_case JSON round-trip
        let data = try encoder.encode(recipe)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"default_meal_type\":\"dinner\""))
        #expect(json.contains("\"total_servings\":4"))
        #expect(json.contains("\"photo_asset_id\""))
        let decoded = try decoder.decode(Recipe.self, from: data)
        #expect(decoded == recipe)

        // RecipeIngredient init & round-trip
        let ingredientRoundTrip = try decoder.decode(RecipeIngredient.self, from: encoder.encode(rice))
        #expect(ingredientRoundTrip == rice)
        #expect(recipe.recipeIngredients.count == 2)
    }

    @Test("MealSharePayload round-trips JSON and builds fresh scaled Meals via toMeal")
    func mealSharePayloadToMealAndRoundTrip() throws {
        let now = fixedDate("2026-11-28T12:00:00.000Z")
        let expires = fixedDate("2026-12-05T12:00:00.000Z")
        let originalItemId = UUID()
        let originalSauceId = UUID()

        let item = MealEntryItem(
            id: originalItemId,
            displayName: "Salmon Poke Bowl",
            servingLabel: "1 bowl",
            quantity: 1.0,
            gramWeight: 360,
            portionMultiplier: 1.0,
            nutrition: NutritionSnapshot(caloriesKcal: 500, proteinG: 36, carbsG: 54, fatG: 14),
            ingredients: [
                IngredientEstimate(
                    id: originalSauceId,
                    name: "Spicy Mayo",
                    category: .sauce,
                    estimatedGrams: 15,
                    nutrition: NutritionSnapshot(caloriesKcal: 100, proteinG: 0, carbsG: 2, fatG: 10),
                    isOptionalEstimate: true,
                    isIncluded: true
                ),
            ]
        )

        let payload = MealSharePayload(
            shareCode: "NOM-8421",
            creatorName: "Brian",
            title: "Salmon Poke Bowl",
            mealType: .lunch,
            notes: "Extra furikake",
            servingsCount: 2.0,
            items: [item],
            createdAt: now,
            expiresAt: expires
        )

        // JSON round-trip with snake_case keys
        let data = try encoder.encode(payload)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"share_code\":\"NOM-8421\""))
        #expect(json.contains("\"creator_name\":\"Brian\""))
        #expect(json.contains("\"servings_count\":2"))
        #expect(try decoder.decode(MealSharePayload.self, from: data) == payload)

        // toMeal(servingsMultiplier: 0.5) scales total nutrition cleanly to 300 kcal with fresh UUIDs
        let halfMeal = payload.toMeal(
            servingsMultiplier: 0.5,
            eatenAt: now,
            localDate: "2026-11-28",
            timezoneId: "UTC"
        )
        #expect(halfMeal.title == "Salmon Poke Bowl")
        #expect(halfMeal.mealType == .lunch)
        #expect(halfMeal.notes == "Extra furikake")
        #expect(halfMeal.localDate == "2026-11-28")
        #expect(halfMeal.items.count == 1)
        #expect(halfMeal.items[0].id != originalItemId)
        #expect(halfMeal.items[0].mealId == halfMeal.id)
        #expect(halfMeal.items[0].ingredients.first?.id != originalSauceId)
        #expect(abs(halfMeal.totalNutrition.caloriesKcal - 300.0) < 1e-6)
        #expect(abs(halfMeal.totalNutrition.proteinG - 18.0) < 1e-6)
        #expect(abs(halfMeal.totalNutrition.fatG - 12.0) < 1e-6)

        // Per-serving overload logs 1 of 2 servings -> 300 kcal
        let oneServing = payload.toMeal(servingsEaten: 1.0, eatenAt: now, localDate: "2026-11-28", timezoneId: "UTC")
        #expect(abs(oneServing.totalNutrition.caloriesKcal - 300.0) < 1e-6)
    }

    @Test("ParseNutritionLabel DTOs and accurate_mode flags serialize cleanly")
    func labelOCRAndAccurateModeDTOs() throws {
        let now = fixedDate("2026-11-28T12:00:00.000Z")
        let photoReq = AnalyzeMealPhotoRequest(
            imageBase64: "AQID",
            mimeType: "image/jpeg",
            contextHint: "lunch",
            accurateMode: true
        )
        let photoData = try encoder.encode(photoReq)
        #expect(String(decoding: photoData, as: UTF8.self).contains("\"accurate_mode\":true"))
        #expect(try decoder.decode(AnalyzeMealPhotoRequest.self, from: photoData) == photoReq)

        let textReq = EstimateMealTextRequest(text: "2 eggs", mealTypeHint: .breakfast, accurateMode: false)
        let textData = try encoder.encode(textReq)
        #expect(String(decoding: textData, as: UTF8.self).contains("\"accurate_mode\":false"))
        #expect(try decoder.decode(EstimateMealTextRequest.self, from: textData) == textReq)

        let ocrReq = ParseNutritionLabelRequest(
            imageBase64: "LABELBASE64",
            mimeType: "image/jpeg",
            barcodeGTIN: "0049000042566"
        )
        let ocrReqData = try encoder.encode(ocrReq)
        #expect(String(decoding: ocrReqData, as: UTF8.self).contains("\"barcode_gtin\":\"0049000042566\""))
        #expect(try decoder.decode(ParseNutritionLabelRequest.self, from: ocrReqData) == ocrReq)

        let food = FoodItem(
            name: "Almond Butter",
            brand: "Kirkland",
            barcode: "0049000042566",
            source: .labelOCR,
            nutritionPer100g: NutritionSnapshot(caloriesKcal: 625, proteinG: 21.9, carbsG: 18.8, fatG: 53.1),
            servingOptions: [ServingOption(label: "2 tbsp (32g)", gramWeight: 32, isDefault: true)],
            createdAt: now,
            updatedAt: now
        )
        let ocrResp = ParseNutritionLabelResponse(
            foodItem: food,
            confidence: 0.94,
            provider: "gemini",
            model: "gemini-2.5-flash"
        )
        #expect(try decoder.decode(ParseNutritionLabelResponse.self, from: encoder.encode(ocrResp)) == ocrResp)
    }

    @Test("AdaptiveEnergyEstimate computes maintenance, clamps to ±300 kcal/day, enforces 1200 floor, and stays calm")
    func adaptiveEnergyEstimateMathAndBounds() {
        // 1. Insufficient data (< 7 logged days or < 2 samples) -> nil
        let validTrend = BodyMassTrend(sampleCount: 10, latestKg: 72.0, weeklyChangeKg: 0.0, windowDays: 14)
        #expect(
            AdaptiveEnergyEstimate.estimate(
                dailyIntakesKcal: [2100, 2100, 2100, 2100, 2100, 2100],
                currentTargetKcal: 2100,
                bodyMassTrend: validTrend
            ) == nil
        )
        let singleSampleTrend = BodyMassTrend(sampleCount: 1, latestKg: 72.0, weeklyChangeKg: 0.0, windowDays: 14)
        #expect(
            AdaptiveEnergyEstimate.estimate(
                dailyIntakesKcal: Array(repeating: 2100, count: 10),
                currentTargetKcal: 2100,
                bodyMassTrend: singleSampleTrend
            ) == nil
        )

        // 2. Steady weight trend at 2,100 kcal -> ~2,100 maintenance & target unchanged
        let steady = AdaptiveEnergyEstimate.estimate(
            dailyIntakesKcal: Array(repeating: 2100, count: 14),
            currentTargetKcal: 2100,
            bodyMassTrend: validTrend
        )
        #expect(steady != nil)
        #expect(steady?.estimatedMaintenanceKcal == 2100)
        #expect(steady?.suggestedCaloriesKcal == 2100)
        #expect(steady?.deltaFromCurrentTargetKcal == 0)
        #expect(steady?.loggedDaysCount == 14)

        // 3. Losing 0.5 kg/wk while eating 2,000 kcal -> maintenance = 2,000 + 550 = 2,550 kcal
        //    Adjustment from 2,000 target is clamped gently to +300 -> 2,300 kcal!
        let losingTrend = BodyMassTrend(sampleCount: 14, latestKg: 70.5, weeklyChangeKg: -0.5, windowDays: 21)
        let losingEstimate = AdaptiveEnergyEstimate.estimate(
            dailyIntakesKcal: Array(repeating: 2000, count: 14),
            currentTargetKcal: 2000,
            bodyMassTrend: losingTrend
        )
        #expect(losingEstimate?.estimatedMaintenanceKcal == 2550)
        #expect(losingEstimate?.suggestedCaloriesKcal == 2300)
        #expect(losingEstimate?.deltaFromCurrentTargetKcal == 300)

        // 4. Gaining 0.5 kg/wk while eating 2,500 kcal -> maintenance = 2,500 - 550 = 1,950 kcal
        //    Adjustment from 2,500 target is clamped gently to -300 -> 2,200 kcal!
        let gainingTrend = BodyMassTrend(sampleCount: 12, latestKg: 74.0, weeklyChangeKg: 0.5, windowDays: 21)
        let gainingEstimate = AdaptiveEnergyEstimate.estimate(
            dailyIntakesKcal: Array(repeating: 2500, count: 14),
            currentTargetKcal: 2500,
            bodyMassTrend: gainingTrend
        )
        #expect(gainingEstimate?.estimatedMaintenanceKcal == 1950)
        #expect(gainingEstimate?.suggestedCaloriesKcal == 2200)
        #expect(gainingEstimate?.deltaFromCurrentTargetKcal == -300)

        // 5. Low target + gaining trend -> minimum 1,200 kcal floor strictly respected
        let floored = AdaptiveEnergyEstimate.estimate(
            dailyIntakesKcal: Array(repeating: 1350, count: 10),
            currentTargetKcal: 1300,
            bodyMassTrend: gainingTrend
        )
        #expect(floored?.suggestedCaloriesKcal == 1200)
        #expect(floored?.rationale.contains("1200") == true)

        // 6. Calm, non-judgmental rationale copy
        for est in [steady, losingEstimate, gainingEstimate, floored].compactMap({ $0 }) {
            let lower = est.rationale.lowercased()
            #expect(!lower.contains("bad"))
            #expect(!lower.contains("overeat"))
            #expect(!lower.contains("fail"))
            #expect(!lower.contains("cheat"))
            #expect(!est.rationale.isEmpty)
        }
    }

    @Test("PortableExporter.obsidianDailyMarkdown embeds included photo wikilinks when supplied")
    func obsidianDailyMarkdownPhotoEmbeds() {
        let photoId = UUID()
        let t = fixedDate("2026-11-28T12:30:00Z")
        let meal = Meal(
            localDate: "2026-11-28",
            eatenAt: t,
            mealType: .lunch,
            title: "Ramen Bowl",
            captureMethod: .photoAI,
            items: [
                MealEntryItem(
                    displayName: "Tonkotsu Ramen",
                    servingLabel: "1 bowl",
                    nutrition: NutritionSnapshot(caloriesKcal: 680, proteinG: 34, carbsG: 72, fatG: 26)
                ),
            ],
            photoIds: [photoId],
            createdAt: t,
            updatedAt: t
        )

        let withoutPhotos = PortableExporter.obsidianDailyMarkdown(date: "2026-11-28", meals: [meal])
        #expect(!withoutPhotos.contains("![[../photos/"))

        let withPhotos = PortableExporter.obsidianDailyMarkdown(
            date: "2026-11-28",
            meals: [meal],
            includedPhotoIds: [photoId]
        )
        #expect(withPhotos.contains("![[../photos/\(photoId.uuidString).jpg]]"))
    }
}
