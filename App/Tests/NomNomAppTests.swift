import Foundation
import CoreGraphics
import Testing
@testable import nomnom
import NomNomShared

@Suite("nomnom App Adaptive Layout & Review Draft")
struct NomNomAppTests {
    @Test("Resolves iPhone, iPhone Duo folded, iPhone Duo unfolded, and iPad form factors")
    func layoutClassResolution() {
        // Standard iPhone 18 Pro portrait
        let phone = NNLayoutClass.resolve(
            size: CGSize(width: 402, height: 874),
            horizontalSizeClass: .compact,
            idiom: .phone
        )
        #expect(phone == .phone)

        // iPhone Duo folded 5.4" cover display (466 x 678 pt)
        let duoFolded = NNLayoutClass.resolve(
            size: CGSize(width: 466, height: 678),
            horizontalSizeClass: .compact,
            idiom: .phone
        )
        #expect(duoFolded == .duoFolded)
        #expect(duoFolded.isCompactCover)

        // iPhone Duo unfolded 7.6" inner display (both 890 x 626 pt landscape and 669 x 951 pt portrait)
        let duoUnfolded = NNLayoutClass.resolve(
            size: CGSize(width: 890, height: 626),
            horizontalSizeClass: .regular,
            idiom: .phone
        )
        #expect(duoUnfolded == .dualPane(isDuoUnfolded: true))
        #expect(duoUnfolded.isDualPane)
        #expect(duoUnfolded.isDuoUnfolded)

        let duoUnfoldedPortrait = NNLayoutClass.resolve(
            size: CGSize(width: 669, height: 951),
            horizontalSizeClass: .regular,
            idiom: .phone
        )
        #expect(duoUnfoldedPortrait == .dualPane(isDuoUnfolded: true))

        // iPad Pro 11" landscape/portrait regular width
        let ipad = NNLayoutClass.resolve(
            size: CGSize(width: 834, height: 1194),
            horizontalSizeClass: .regular,
            idiom: .pad
        )
        #expect(ipad == .dualPane(isDuoUnfolded: false))
        #expect(ipad.isDualPane)
        #expect(!ipad.isDuoUnfolded)
    }

    @Test("ReviewDraft totals scale item multipliers and toggle optional sauces accurately")
    func reviewDraftTotals() {
        var draft = ReviewDraft(
            title: "Salmon rice bowl",
            mealType: .lunch,
            captureMethod: .photoAI,
            items: [
                ReviewItemDraft(
                    displayName: "Grilled salmon",
                    servingLabel: "1 fillet",
                    gramWeight: 150,
                    portionMultiplier: 1.5,
                    confidence: 0.91,
                    baseNutrition: NutritionSnapshot(caloriesKcal: 300, proteinG: 32, carbsG: 0, fatG: 18)
                ),
                ReviewItemDraft(
                    displayName: "Steamed rice",
                    servingLabel: "1 cup",
                    gramWeight: 180,
                    portionMultiplier: 1.0,
                    confidence: 0.68,
                    baseNutrition: NutritionSnapshot(caloriesKcal: 200, proteinG: 4, carbsG: 44, fatG: 0.5)
                ),
            ],
            sauces: [
                ReviewSauceDraft(
                    name: "Sesame oil",
                    estimatedGrams: 5,
                    nutrition: NutritionSnapshot(caloriesKcal: 45, proteinG: 0, carbsG: 0, fatG: 5),
                    isIncluded: true
                ),
                ReviewSauceDraft(
                    name: "Spicy mayo",
                    estimatedGrams: 15,
                    nutrition: NutritionSnapshot(caloriesKcal: 90, proteinG: 0, carbsG: 1, fatG: 10),
                    isIncluded: false
                ),
            ]
        )

        #expect(draft.items[0].needsCheck == false)
        #expect(draft.items[1].needsCheck == true)
        #expect(draft.includedSauceCount == 1)
        #expect(Int(draft.totalNutrition.caloriesKcal.rounded()) == 695) // 450 + 200 + 45

        draft.sauces[1].isIncluded = true
        #expect(draft.includedSauceCount == 2)
        #expect(Int(draft.totalNutrition.caloriesKcal.rounded()) == 785)

        let meal = draft.toMeal(localDate: "2026-11-28")
        #expect(meal.title == "Salmon rice bowl")
        #expect(meal.items.count == 2)
        #expect(Int(meal.totalNutrition.caloriesKcal.rounded()) == 785)
    }

    @Test("ReviewDraft.from(meal:photos:) round-trips editing metadata, photos, multipliers, and preserves createdAt")
    func reviewDraftRoundTripsExistingMeal() {
        let mealId = UUID()
        let eatenAt = Date(timeIntervalSince1970: 1_764_320_000)
        let originalCreatedAt = Date(timeIntervalSince1970: 1_764_350_000)

        let photo1 = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0xFF, 0x01]))
        let photo2 = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0xFF, 0x02]))

        let sauce = IngredientEstimate(
            name: "Olive oil",
            category: .oil,
            estimatedGrams: 10,
            nutrition: NutritionSnapshot(caloriesKcal: 88, proteinG: 0, carbsG: 0, fatG: 10),
            isOptionalEstimate: true,
            isIncluded: true
        )
        let entryItem = MealEntryItem(
            mealId: mealId,
            displayName: "Roast chicken",
            brand: "Homemade",
            servingLabel: "1 breast",
            quantity: 1.0,
            gramWeight: 180,
            portionMultiplier: 1.25,
            confidence: 0.92,
            nutrition: NutritionSnapshot(caloriesKcal: 280, proteinG: 52, carbsG: 0, fatG: 6),
            ingredients: [sauce]
        )
        let originalMeal = Meal(
            id: mealId,
            localDate: "2026-11-28",
            eatenAt: eatenAt,
            timezoneId: "UTC",
            mealType: .dinner,
            title: "Roast chicken dinner",
            notes: "Extra herbs, no skin",
            captureMethod: .manualDB,
            aiStatus: .analyzed,
            items: [entryItem],
            photoIds: [photo1.id, photo2.id],
            createdAt: originalCreatedAt,
            updatedAt: originalCreatedAt
        )

        var draft = ReviewDraft.from(meal: originalMeal, photos: [photo1, photo2])
        #expect(draft.editingMealId == mealId)
        #expect(draft.isEditingExistingMeal)
        #expect(draft.eatenAt == eatenAt)
        #expect(draft.originalCreatedAt == originalCreatedAt)
        #expect(draft.notes == "Extra herbs, no skin")
        #expect(draft.mealType == .dinner)
        #expect(draft.photos.map(\.id) == [photo1.id, photo2.id])
        #expect(draft.items.count == 1)
        #expect(draft.items[0].portionMultiplier == 1.25)
        #expect(draft.sauces.count == 1)

        // Update eatenAt to an earlier time and confirm createdAt is preserved without being overwritten.
        let adjustedEatenAt = eatenAt.addingTimeInterval(-3600)
        draft.eatenAt = adjustedEatenAt

        let roundTripped = draft.toMeal(localDate: "2026-11-28")
        #expect(roundTripped.id == mealId)
        #expect(roundTripped.eatenAt == adjustedEatenAt)
        #expect(roundTripped.createdAt == originalCreatedAt)
        #expect(roundTripped.eatenAt != roundTripped.createdAt)
        #expect(roundTripped.notes == "Extra herbs, no skin")
        #expect(roundTripped.mealType == .dinner)
        #expect(roundTripped.photoIds == [photo1.id, photo2.id])
        #expect(roundTripped.items.count == 1)
        #expect(roundTripped.items[0].portionMultiplier == 1.25)
        #expect(Int(roundTripped.totalNutrition.caloriesKcal.rounded()) == 438) // 280 * 1.25 + 88
    }

    @Test("Chronological meal sorting orders earlier eatenAt before later eatenAt with createdAt tie-breaker")
    func chronologicalMealSorting() {
        let base = Date(timeIntervalSince1970: 1_764_316_800) // 2026-11-28 08:00 UTC
        let breakfast = Meal(
            localDate: "2026-11-28",
            eatenAt: base.addingTimeInterval(15 * 60),
            mealType: .breakfast,
            title: "Oatmeal",
            captureMethod: .manualDB,
            createdAt: base.addingTimeInterval(30 * 60)
        )
        let lunchA = Meal(
            localDate: "2026-11-28",
            eatenAt: base.addingTimeInterval(4.5 * 3600),
            mealType: .lunch,
            title: "Salad",
            captureMethod: .manualDB,
            createdAt: base.addingTimeInterval(4.5 * 3600 + 60)
        )
        let lunchB = Meal(
            localDate: "2026-11-28",
            eatenAt: base.addingTimeInterval(4.5 * 3600),
            mealType: .lunch,
            title: "Sparkling water",
            captureMethod: .manualDB,
            createdAt: base.addingTimeInterval(4.5 * 3600 + 300)
        )
        let dinner = Meal(
            localDate: "2026-11-28",
            eatenAt: base.addingTimeInterval(11 * 3600),
            mealType: .dinner,
            title: "Salmon bowl",
            captureMethod: .photoAI,
            createdAt: base.addingTimeInterval(11 * 3600 + 120)
        )

        let ordered = TodayView.chronologicalMeals([dinner, lunchB, breakfast, lunchA])
        #expect(ordered.map(\.title) == ["Oatmeal", "Salad", "Sparkling water", "Salmon bowl"])
    }
}
