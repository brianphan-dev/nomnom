import Foundation
import CoreGraphics
import UIKit
import Testing
@testable import nomnom
import NomNomCore
import NomNomShared

@Suite("nomnom App Adaptive Layout & Review Draft", .serialized)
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
        let eatenAt = Date(timeIntervalSince1970: 1_764_320_400) // exact minute (:00 seconds)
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

    @Test("Assumed meal intervals order chronologically across a single day with :59 second marker")
    func assumedMealIntervalsOrderChronologically() throws {
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc

        let day = try #require(
            calendar.date(from: DateComponents(timeZone: utc, year: 2026, month: 11, day: 28, hour: 14, minute: 0))
        )

        let breakfast = MealTimeSchedule.assumedDate(on: day, mealType: .breakfast, timeZone: utc)
        let morningSnack = MealTimeSchedule.assumedDate(on: day, mealType: .snack, snackPeriod: .morning, timeZone: utc)
        let lunch = MealTimeSchedule.assumedDate(on: day, mealType: .lunch, timeZone: utc)
        let afternoonSnack = MealTimeSchedule.assumedDate(on: day, mealType: .snack, snackPeriod: .afternoon, timeZone: utc)
        let dinner = MealTimeSchedule.assumedDate(on: day, mealType: .dinner, timeZone: utc)
        let eveningSnack = MealTimeSchedule.assumedDate(on: day, mealType: .snack, snackPeriod: .evening, timeZone: utc)

        let expected: [(Date, Int, Int, Int)] = [
            (breakfast, 8, 30, 59),
            (morningSnack, 10, 30, 59),
            (lunch, 12, 30, 59),
            (afternoonSnack, 15, 30, 59),
            (dinner, 18, 30, 59),
            (eveningSnack, 21, 0, 59),
        ]

        for (date, hour, minute, second) in expected {
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            #expect(comps.year == 2026)
            #expect(comps.month == 11)
            #expect(comps.day == 28)
            #expect(comps.hour == hour)
            #expect(comps.minute == minute)
            #expect(comps.second == second)
            #expect(MealTimeSchedule.isAssumedInterval(date, timeZone: utc))
        }

        #expect(breakfast < morningSnack)
        #expect(morningSnack < lunch)
        #expect(lunch < afternoonSnack)
        #expect(afternoonSnack < dinner)
        #expect(dinner < eveningSnack)

        let shuffledMeals = [
            Meal(localDate: "2026-11-28", eatenAt: eveningSnack, timezoneId: "UTC", mealType: .snack, title: "Evening snack", captureMethod: .manualDB),
            Meal(localDate: "2026-11-28", eatenAt: lunch, timezoneId: "UTC", mealType: .lunch, title: "Lunch", captureMethod: .manualDB),
            Meal(localDate: "2026-11-28", eatenAt: breakfast, timezoneId: "UTC", mealType: .breakfast, title: "Breakfast", captureMethod: .manualDB),
            Meal(localDate: "2026-11-28", eatenAt: dinner, timezoneId: "UTC", mealType: .dinner, title: "Dinner", captureMethod: .manualDB),
            Meal(localDate: "2026-11-28", eatenAt: afternoonSnack, timezoneId: "UTC", mealType: .snack, title: "Afternoon snack", captureMethod: .manualDB),
            Meal(localDate: "2026-11-28", eatenAt: morningSnack, timezoneId: "UTC", mealType: .snack, title: "Morning snack", captureMethod: .manualDB),
        ]
        #expect(
            TodayView.chronologicalMeals(shuffledMeals).map(\.title)
                == ["Breakfast", "Morning snack", "Lunch", "Afternoon snack", "Dinner", "Evening snack"]
        )
    }

    @Test("Exact clock time clamps seconds to :00 and interleaves chronologically with assumed intervals")
    func exactClockTimeClampsSecondsAndInterleaves() throws {
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc

        let day = try #require(
            calendar.date(from: DateComponents(timeZone: utc, year: 2026, month: 11, day: 28, hour: 12, minute: 0))
        )
        let rawClockTime = try #require(
            calendar.date(from: DateComponents(timeZone: utc, year: 2026, month: 11, day: 28, hour: 9, minute: 15, second: 59))
        )

        let exact = MealTimeSchedule.exactDate(rawClockTime, timeZone: utc)
        let combined = MealTimeSchedule.combine(day: day, clockTime: rawClockTime, timeZone: utc)

        let exactComps = calendar.dateComponents([.hour, .minute, .second], from: exact)
        #expect(exactComps.hour == 9)
        #expect(exactComps.minute == 15)
        #expect(exactComps.second == 0)
        #expect(exact == combined)
        #expect(MealTimeSchedule.isAssumedInterval(exact, timeZone: utc) == false)

        let assumedBreakfast = MealTimeSchedule.assumedDate(on: day, mealType: .breakfast, timeZone: utc)
        let assumedMorningSnack = MealTimeSchedule.assumedDate(on: day, mealType: .snack, snackPeriod: .morning, timeZone: utc)

        #expect(assumedBreakfast < exact)
        #expect(exact < assumedMorningSnack)

        let ordered = TodayView.chronologicalMeals([
            Meal(localDate: "2026-11-28", eatenAt: assumedMorningSnack, timezoneId: "UTC", mealType: .snack, title: "Apple", captureMethod: .manualDB),
            Meal(localDate: "2026-11-28", eatenAt: assumedBreakfast, timezoneId: "UTC", mealType: .breakfast, title: "Oatmeal", captureMethod: .manualDB),
            Meal(localDate: "2026-11-28", eatenAt: exact, timezoneId: "UTC", mealType: .snack, title: "Latte", captureMethod: .manualDB),
        ])
        #expect(ordered.map(\.title) == ["Oatmeal", "Latte", "Apple"])
    }

    @Test("MealTimeSchedule.displayParts formats assumed meals, assumed snacks, and explicit clock times")
    func mealTimeScheduleDisplayParts() throws {
        let tz = TimeZone.current
        let calendar: Calendar = {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            return cal
        }()
        let today = Date()

        func localDateKey(_ date: Date) -> String {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year ?? 2026, parts.month ?? 1, parts.day ?? 1)
        }

        let todayStr = localDateKey(today)

        func makeMeal(type: MealType, eatenAt: Date, localDate: String = todayStr) -> Meal {
            Meal(
                localDate: localDate,
                eatenAt: eatenAt,
                timezoneId: tz.identifier,
                mealType: type,
                title: "Test meal",
                captureMethod: .manualDB
            )
        }

        let assumedBreakfast = makeMeal(
            type: .breakfast,
            eatenAt: MealTimeSchedule.assumedDate(on: today, mealType: .breakfast, timeZone: tz)
        )
        let breakfastParts = MealTimeSchedule.displayParts(for: assumedBreakfast)
        #expect(breakfastParts.category == "Breakfast")
        #expect(breakfastParts.time == "Morning")

        let assumedLunch = makeMeal(
            type: .lunch,
            eatenAt: MealTimeSchedule.assumedDate(on: today, mealType: .lunch, timeZone: tz)
        )
        let lunchParts = MealTimeSchedule.displayParts(for: assumedLunch)
        #expect(lunchParts.category == "Lunch")
        #expect(lunchParts.time == "Midday")

        let assumedDinner = makeMeal(
            type: .dinner,
            eatenAt: MealTimeSchedule.assumedDate(on: today, mealType: .dinner, timeZone: tz)
        )
        let dinnerParts = MealTimeSchedule.displayParts(for: assumedDinner)
        #expect(dinnerParts.category == "Dinner")
        #expect(dinnerParts.time == "Evening")

        let morningSnack = makeMeal(
            type: .snack,
            eatenAt: MealTimeSchedule.assumedDate(on: today, mealType: .snack, snackPeriod: .morning, timeZone: tz)
        )
        let morningSnackParts = MealTimeSchedule.displayParts(for: morningSnack)
        #expect(morningSnackParts.category == "Morning snack")
        #expect(morningSnackParts.time == "")

        let afternoonSnack = makeMeal(
            type: .snack,
            eatenAt: MealTimeSchedule.assumedDate(on: today, mealType: .snack, snackPeriod: .afternoon, timeZone: tz)
        )
        let afternoonSnackParts = MealTimeSchedule.displayParts(for: afternoonSnack)
        #expect(afternoonSnackParts.category == "Afternoon snack")
        #expect(afternoonSnackParts.time == "")

        let eveningSnack = makeMeal(
            type: .snack,
            eatenAt: MealTimeSchedule.assumedDate(on: today, mealType: .snack, snackPeriod: .evening, timeZone: tz)
        )
        let eveningSnackParts = MealTimeSchedule.displayParts(for: eveningSnack)
        #expect(eveningSnackParts.category == "Evening snack")
        #expect(eveningSnackParts.time == "")

        var explicitBreakfastComps = calendar.dateComponents([.year, .month, .day], from: today)
        explicitBreakfastComps.hour = 8
        explicitBreakfastComps.minute = 15
        explicitBreakfastComps.second = 0
        explicitBreakfastComps.timeZone = tz
        let explicitBreakfastDate = MealTimeSchedule.exactDate(try #require(calendar.date(from: explicitBreakfastComps)), timeZone: tz)
        let explicitBreakfastParts = MealTimeSchedule.displayParts(for: makeMeal(type: .breakfast, eatenAt: explicitBreakfastDate))
        #expect(explicitBreakfastParts.category == "Breakfast")
        #expect(explicitBreakfastParts.time == explicitBreakfastDate.formatted(date: .omitted, time: .shortened))
        #expect(!explicitBreakfastParts.time.isEmpty)

        var explicitSnackComps = calendar.dateComponents([.year, .month, .day], from: today)
        explicitSnackComps.hour = 15
        explicitSnackComps.minute = 40
        explicitSnackComps.second = 0
        explicitSnackComps.timeZone = tz
        let explicitSnackDate = MealTimeSchedule.exactDate(try #require(calendar.date(from: explicitSnackComps)), timeZone: tz)
        let explicitSnackParts = MealTimeSchedule.displayParts(for: makeMeal(type: .snack, eatenAt: explicitSnackDate))
        #expect(explicitSnackParts.category == "Snack")
        #expect(explicitSnackParts.time == explicitSnackDate.formatted(date: .omitted, time: .shortened))

        // Verify includeDateIfNotToday omits date for today and includes date prefix for prior days.
        let todaySnackWithDateFlag = MealTimeSchedule.displayParts(for: morningSnack, includeDateIfNotToday: true)
        #expect(todaySnackWithDateFlag.category == "Morning snack")
        #expect(todaySnackWithDateFlag.time == "")

        let priorDay = try #require(calendar.date(byAdding: .day, value: -2, to: today))
        let priorDinnerDate = MealTimeSchedule.assumedDate(on: priorDay, mealType: .dinner, timeZone: tz)
        let priorDinner = makeMeal(
            type: .dinner,
            eatenAt: priorDinnerDate,
            localDate: localDateKey(priorDay)
        )
        let priorDinnerParts = MealTimeSchedule.displayParts(for: priorDinner, includeDateIfNotToday: true)
        let expectedDatePrefix = priorDinnerDate.formatted(.dateTime.month(.abbreviated).day())
        #expect(priorDinnerParts.category == "Dinner")
        #expect(priorDinnerParts.time == "\(expectedDatePrefix) \u{00B7} Evening")

        let priorSnackDate = MealTimeSchedule.assumedDate(on: priorDay, mealType: .snack, snackPeriod: .morning, timeZone: tz)
        let priorSnack = makeMeal(
            type: .snack,
            eatenAt: priorSnackDate,
            localDate: localDateKey(priorDay)
        )
        let priorSnackParts = MealTimeSchedule.displayParts(for: priorSnack, includeDateIfNotToday: true)
        #expect(priorSnackParts.category == "Morning snack")
        #expect(priorSnackParts.time == priorSnackDate.formatted(.dateTime.month(.abbreviated).day()))
    }

    @Test("ReviewDraft with assumed evening snack encodes via toMeal() and round-trips via ReviewDraft.from(meal:photos:)")
    func reviewDraftRoundTripsAssumedEveningSnack() {
        let day = Date()
        let draft = ReviewDraft(
            title: "Dark chocolate",
            mealType: .snack,
            eatenAt: day,
            hasExactTime: false,
            snackPeriod: .evening,
            captureMethod: .manualDB,
            items: [
                ReviewItemDraft(
                    displayName: "Dark chocolate",
                    servingLabel: "2 squares",
                    baseNutrition: NutritionSnapshot(caloriesKcal: 120, proteinG: 2, carbsG: 10, fatG: 8)
                ),
            ]
        )

        #expect(draft.hasExactTime == false)
        #expect(draft.snackPeriod == .evening)

        let meal = draft.toMeal()
        #expect(meal.mealType == .snack)
        #expect(MealTimeSchedule.isAssumedInterval(meal.eatenAt))
        #expect(MealTimeSchedule.snackPeriod(for: meal.eatenAt) == .evening)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let comps = calendar.dateComponents([.hour, .minute, .second], from: meal.eatenAt)
        #expect(comps.hour == 21)
        #expect(comps.minute == 0)
        #expect(comps.second == 59)

        let displayParts = MealTimeSchedule.displayParts(for: meal)
        #expect(displayParts.category == "Evening snack")
        #expect(displayParts.time == "")

        let restored = ReviewDraft.from(meal: meal, photos: [])
        #expect(restored.mealType == .snack)
        #expect(restored.hasExactTime == false)
        #expect(restored.snackPeriod == .evening)
        #expect(restored.eatenAt == meal.eatenAt)
    }

    @Test("PendingAIContextStorage round-trips attached barcodes, description, notes, custom title flag, and deletes cleanly")
    func pendingAIContextStorageRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-pending-ai-tests-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let mealId = UUID()
        let fixedTimestamp = Date(timeIntervalSince1970: 1_764_320_400)
        let servingId = UUID()
        let foodId = UUID()
        let barcodeFood = FoodItem(
            id: foodId,
            name: "Fairlife Nutrition Plan Chocolate Shake",
            brand: "Fairlife",
            barcode: "0811620022163",
            source: .openFoodFacts,
            externalId: "0811620022163",
            nutritionPer100g: NutritionSnapshot(
                caloriesKcal: 44.1,
                proteinG: 8.8,
                carbsG: 1.2,
                fatG: 0.7,
                sugarG: 0.6,
                sodiumMg: 70.6
            ),
            servingOptions: [
                ServingOption(
                    id: servingId,
                    label: "1 bottle",
                    gramWeight: 340,
                    isDefault: true
                ),
            ],
            isFavorite: false,
            lastUsedAt: fixedTimestamp,
            createdAt: fixedTimestamp,
            updatedAt: fixedTimestamp
        )

        let combinedPrompt = """
        Meal category: Breakfast

        Meal description: avocado toast with fairlife shake

        Notes: light butter on sourdough

        Scanned barcode products (verified nutrition facts):
        - Fairlife Nutrition Plan Chocolate Shake | brand: Fairlife | barcode: 0811620022163
        """

        let context = PendingAIContext(
            mealId: mealId,
            description: "avocado toast with fairlife shake",
            notes: "light butter on sourdough",
            attachedBarcodes: [barcodeFood],
            combinedPromptContext: combinedPrompt,
            hasCustomTitle: true
        )

        #expect(PendingAIContextStorage.load(forMealId: mealId, in: tempDir) == nil)

        PendingAIContextStorage.save(context, in: tempDir)

        let loaded = try #require(PendingAIContextStorage.load(forMealId: mealId, in: tempDir))
        #expect(loaded == context)
        #expect(loaded.mealId == mealId)
        #expect(loaded.description == "avocado toast with fairlife shake")
        #expect(loaded.notes == "light butter on sourdough")
        #expect(loaded.hasCustomTitle == true)
        #expect(loaded.combinedPromptContext == combinedPrompt)
        #expect(loaded.attachedBarcodes.count == 1)
        #expect(loaded.attachedBarcodes[0] == barcodeFood)
        #expect(loaded.attachedBarcodes[0].barcode == "0811620022163")
        #expect(loaded.attachedBarcodes[0].servingOptions.first?.gramWeight == 340)

        PendingAIContextStorage.delete(forMealId: mealId, in: tempDir)
        #expect(PendingAIContextStorage.load(forMealId: mealId, in: tempDir) == nil)

        // Verify minimal photo-only context with nil optional fields and hasCustomTitle == false.
        let minimalMealId = UUID()
        let minimalContext = PendingAIContext(
            mealId: minimalMealId,
            description: nil,
            notes: nil,
            attachedBarcodes: [],
            combinedPromptContext: "Meal category: Lunch",
            hasCustomTitle: false
        )
        PendingAIContextStorage.save(minimalContext, in: tempDir)
        let loadedMinimal = try #require(PendingAIContextStorage.load(forMealId: minimalMealId, in: tempDir))
        #expect(loadedMinimal == minimalContext)
        #expect(loadedMinimal.description == nil)
        #expect(loadedMinimal.notes == nil)
        #expect(loadedMinimal.attachedBarcodes.isEmpty)
        #expect(loadedMinimal.hasCustomTitle == false)
        PendingAIContextStorage.delete(forMealId: minimalMealId, in: tempDir)
        #expect(PendingAIContextStorage.load(forMealId: minimalMealId, in: tempDir) == nil)
    }

    @Test("PendingMealAnalyzer.recentStaplesContext deduplicates meals and recipes, excludes pending entries, and honors budget")
    func recentStaplesContextFormatting() throws {
        let now = Date(timeIntervalSince1970: 1_764_320_400)
        let currentMealId = UUID()
        let meal1 = Meal(
            id: UUID(),
            localDate: "2026-11-28",
            eatenAt: now,
            mealType: .breakfast,
            title: "Oat milk matcha",
            captureMethod: .photoAI,
            aiStatus: .analyzed,
            items: [
                MealEntryItem(
                    mealId: UUID(),
                    displayName: "Oat milk matcha",
                    servingLabel: "12 oz",
                    nutrition: NutritionSnapshot(caloriesKcal: 120, proteinG: 4, carbsG: 14, fatG: 5)
                ),
            ]
        )
        let duplicateMeal = Meal(
            id: UUID(),
            localDate: "2026-11-27",
            eatenAt: now.addingTimeInterval(-86_400),
            mealType: .breakfast,
            title: "oat milk matcha",
            captureMethod: .photoAI,
            aiStatus: .analyzed,
            items: [
                MealEntryItem(
                    mealId: UUID(),
                    displayName: "Oat milk matcha",
                    servingLabel: "12 oz",
                    nutrition: NutritionSnapshot(caloriesKcal: 120, proteinG: 4, carbsG: 14, fatG: 5)
                ),
            ]
        )
        let excludedCurrent = Meal(
            id: currentMealId,
            localDate: "2026-11-28",
            eatenAt: now,
            mealType: .lunch,
            title: "Current editing meal",
            captureMethod: .photoAI,
            aiStatus: .analyzed,
            items: [
                MealEntryItem(
                    mealId: currentMealId,
                    displayName: "Soup",
                    servingLabel: "1 bowl",
                    nutrition: NutritionSnapshot(caloriesKcal: 250, proteinG: 12, carbsG: 20, fatG: 8)
                ),
            ]
        )
        let pendingMeal = Meal(
            id: UUID(),
            localDate: "2026-11-28",
            eatenAt: now,
            mealType: .dinner,
            title: "Still pending meal",
            captureMethod: .photoAI,
            aiStatus: .pending,
            items: []
        )
        let recipe = Recipe(
            name: "Chicken chili",
            defaultMealType: .dinner,
            totalServings: 4,
            items: [
                MealEntryItem(
                    mealId: UUID(),
                    displayName: "Chicken chili batch",
                    servingLabel: "4 bowls",
                    nutrition: NutritionSnapshot(caloriesKcal: 1600, proteinG: 140, carbsG: 120, fatG: 48)
                ),
            ]
        )

        let block = try #require(
            PendingMealAnalyzer.recentStaplesContext(
                recentMeals: [excludedCurrent, pendingMeal, meal1, duplicateMeal],
                recipes: [recipe],
                excludingMealId: currentMealId,
                maxEntries: 6,
                maxCharacters: 480
            )
        )

        #expect(block.hasPrefix(PendingMealAnalyzer.recentStaplesMarker))
        #expect(block.contains("Oat milk matcha"))
        #expect(block.contains("Chicken chili"))
        #expect(block.contains("400 kcal"))
        #expect(!block.contains("Current editing meal"))
        #expect(!block.contains("Still pending meal"))
        #expect(block.count <= 480)
    }

    @Test("NomNomQuickSummaryCache round-trips summary snapshots, spoken text, and quick-log queue")
    func quickSummaryCacheRoundTrip() throws {
        let suite = "group.dev.brianphan.nomnom.test.\(UUID().uuidString)"
        defer {
            NomNomQuickSummaryCache.clear(suiteName: suite)
            _ = NomNomQuickSummaryCache.consumeOpenLogMealRequest(suiteName: suite)
            _ = NomNomQuickSummaryCache.consumePendingQuickLogs(suiteName: suite)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }

        let snapshot = NomNomQuickSummarySnapshot(
            kcal: 1420,
            targetKcal: 2100,
            proteinG: 95,
            carbsG: 140,
            fatG: 48,
            mealCount: 2,
            localDate: "2026-11-28"
        )
        #expect(snapshot.spokenSummary.contains("1,420"))
        #expect(snapshot.spokenSummary.contains("P95 C140 F48"))

        NomNomQuickSummaryCache.save(snapshot, suiteName: suite)
        let loaded = try #require(NomNomQuickSummaryCache.load(suiteName: suite))
        #expect(loaded.kcal == 1420)
        #expect(loaded.targetKcal == 2100)
        #expect(loaded.mealCount == 2)

        NomNomQuickSummaryCache.markOpenLogMealRequested(suiteName: suite)
        #expect(NomNomQuickSummaryCache.consumeOpenLogMealRequest(suiteName: suite) == true)
        #expect(NomNomQuickSummaryCache.consumeOpenLogMealRequest(suiteName: suite) == false)

        let queued = PendingQuickLogMeal(description: "Turkey club sandwich", mealType: .lunch)
        NomNomQuickSummaryCache.enqueueQuickLog(queued, suiteName: suite)
        let drained = NomNomQuickSummaryCache.consumePendingQuickLogs(suiteName: suite)
        #expect(drained.count == 1)
        #expect(drained.first?.description == "Turkey club sandwich")
        #expect(drained.first?.mealType == .lunch)
        #expect(NomNomQuickSummaryCache.consumePendingQuickLogs(suiteName: suite).isEmpty)
    }

    @Test("AppPhotoStorage persists multi-photo attachments and recovers them via meal index when meal.photoIds is empty")
    func appPhotoStoragePersistsAndRecoversViaIndex() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-photo-storage-tests-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let mealId = UUID()
        let eatenAt = Date(timeIntervalSince1970: 1_764_320_400)
        let photo1 = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0xFF, 0x01, 0xAA]))
        let photo2 = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0xFF, 0x02, 0xBB]))

        AppPhotoStorage.savePhotos([photo1, photo2], forMealId: mealId, in: tempDir)

        let indexURL = tempDir.appendingPathComponent("\(mealId.uuidString).photo_ids.json")
        #expect(FileManager.default.fileExists(atPath: indexURL.path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(photo1.id.uuidString).jpg").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(photo2.id.uuidString).jpg").path))

        let mealWithIds = Meal(
            id: mealId,
            localDate: "2026-11-28",
            eatenAt: eatenAt,
            mealType: .lunch,
            title: "Salmon rice bowl",
            captureMethod: .photoAI,
            aiStatus: .analyzed,
            photoIds: [photo1.id, photo2.id]
        )
        let loadedWithIds = AppPhotoStorage.loadPhotos(for: mealWithIds, in: tempDir)
        #expect(loadedWithIds == [photo1, photo2])

        // Simulate a meal whose photoIds were cleared: index should recover both photos in original order.
        let mealWithoutIds = Meal(
            id: mealId,
            localDate: "2026-11-28",
            eatenAt: eatenAt,
            mealType: .lunch,
            title: "Salmon rice bowl",
            captureMethod: .photoAI,
            aiStatus: .analyzed,
            photoIds: []
        )
        let recovered = AppPhotoStorage.loadPhotos(for: mealWithoutIds, in: tempDir)
        #expect(recovered == [photo1, photo2])
        #expect(AppPhotoStorage.loadPrimaryPhotoData(for: mealWithoutIds, in: tempDir) == photo1.jpegData)

        // Updating to keep only photo2 cleans up photo1 via the stored index even without previousPhotoIds.
        AppPhotoStorage.savePhotos([photo2], forMealId: mealId, in: tempDir)
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(photo1.id.uuidString).jpg").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(photo2.id.uuidString).jpg").path))
        #expect(AppPhotoStorage.loadPhotos(for: mealWithoutIds, in: tempDir) == [photo2])
    }

    @Test("AppPhotoStorage removes image files and photo index on empty save and deletePhotos")
    func appPhotoStorageClearsFilesAndIndexOnRemovalAndDelete() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-photo-delete-tests-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let eatenAt = Date(timeIntervalSince1970: 1_764_320_400)

        // Verify savePhotos([]) removes all image files and the index file so removed photos do not return.
        let mealAId = UUID()
        let photoA1 = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0xFF, 0x11]))
        let photoA2 = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0xFF, 0x12]))
        AppPhotoStorage.savePhotos([photoA1, photoA2], forMealId: mealAId, in: tempDir)

        let mealAWithIds = Meal(
            id: mealAId,
            localDate: "2026-11-28",
            eatenAt: eatenAt,
            mealType: .dinner,
            title: "Pasta",
            captureMethod: .photoAI,
            photoIds: [photoA1.id, photoA2.id]
        )
        let mealAEmptyIds = Meal(
            id: mealAId,
            localDate: "2026-11-28",
            eatenAt: eatenAt,
            mealType: .dinner,
            title: "Pasta",
            captureMethod: .photoAI,
            photoIds: []
        )
        #expect(AppPhotoStorage.loadPhotos(for: mealAEmptyIds, in: tempDir).count == 2)

        AppPhotoStorage.savePhotos([], forMealId: mealAId, in: tempDir)
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(photoA1.id.uuidString).jpg").path))
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(photoA2.id.uuidString).jpg").path))
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(mealAId.uuidString).photo_ids.json").path))
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(mealAId.uuidString).jpg").path))
        #expect(AppPhotoStorage.loadPhotos(for: mealAWithIds, in: tempDir).isEmpty)
        #expect(AppPhotoStorage.loadPhotos(for: mealAEmptyIds, in: tempDir).isEmpty)

        // Verify deletePhotos(for:) removes indexed image files and index file even when meal.photoIds is empty.
        let mealBId = UUID()
        let photoB1 = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0xFF, 0x21]))
        let photoB2 = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0xFF, 0x22]))
        AppPhotoStorage.savePhotos([photoB1, photoB2], forMealId: mealBId, in: tempDir)

        let mealBEmptyIds = Meal(
            id: mealBId,
            localDate: "2026-11-28",
            eatenAt: eatenAt,
            mealType: .breakfast,
            title: "Avocado toast",
            captureMethod: .photoAI,
            photoIds: []
        )
        let mealBWithIds = Meal(
            id: mealBId,
            localDate: "2026-11-28",
            eatenAt: eatenAt,
            mealType: .breakfast,
            title: "Avocado toast",
            captureMethod: .photoAI,
            photoIds: [photoB1.id, photoB2.id]
        )

        AppPhotoStorage.deletePhotos(for: mealBEmptyIds, in: tempDir)
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(photoB1.id.uuidString).jpg").path))
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(photoB2.id.uuidString).jpg").path))
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(mealBId.uuidString).photo_ids.json").path))
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(mealBId.uuidString).jpg").path))
        #expect(AppPhotoStorage.loadPhotos(for: mealBWithIds, in: tempDir).isEmpty)
        #expect(AppPhotoStorage.loadPhotos(for: mealBEmptyIds, in: tempDir).isEmpty)
    }

    @Test("AppPhotoStorage.saveSinglePhoto round-trips and deleteAllLocalPhotos / LocalAppDataCleaner clear local files")
    func photoSingleSaveAndLocalDataCleanup() throws {
        let tempPhotosDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-single-photo-tests-\(UUID().uuidString)", isDirectory: true)
        let tempPendingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-pending-cleanup-tests-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempPhotosDir)
            try? FileManager.default.removeItem(at: tempPendingDir)
        }

        let mealId = UUID()
        let eatenAt = Date(timeIntervalSince1970: 1_764_320_400)
        let photo1Id = UUID()
        let photo2Id = UUID()
        let photo1Bytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        let photo2Bytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x03, 0x04])

        AppPhotoStorage.saveSinglePhoto(photo1Bytes, photoId: photo1Id, forMealId: mealId, in: tempPhotosDir)
        AppPhotoStorage.saveSinglePhoto(photo2Bytes, photoId: photo2Id, forMealId: mealId, in: tempPhotosDir)
        // Saving the same photoId again should not duplicate its entry in the meal index.
        AppPhotoStorage.saveSinglePhoto(photo1Bytes, photoId: photo1Id, forMealId: mealId, in: tempPhotosDir)

        let mealWithIds = Meal(
            id: mealId,
            localDate: "2026-11-28",
            eatenAt: eatenAt,
            mealType: .lunch,
            title: "Cloud synced lunch",
            captureMethod: .photoAI,
            photoIds: [photo1Id, photo2Id]
        )
        let mealWithoutIds = Meal(
            id: mealId,
            localDate: "2026-11-28",
            eatenAt: eatenAt,
            mealType: .lunch,
            title: "Cloud synced lunch",
            captureMethod: .photoAI,
            photoIds: []
        )

        let loaded = AppPhotoStorage.loadPhotos(for: mealWithIds, in: tempPhotosDir)
        #expect(loaded.map(\.id) == [photo1Id, photo2Id])
        #expect(loaded.map(\.jpegData) == [photo1Bytes, photo2Bytes])
        #expect(AppPhotoStorage.loadPrimaryPhotoData(for: mealWithIds, in: tempPhotosDir) == photo1Bytes)

        let recoveredViaIndex = AppPhotoStorage.loadPhotos(for: mealWithoutIds, in: tempPhotosDir)
        #expect(recoveredViaIndex.map(\.id) == [photo1Id, photo2Id])

        AppPhotoStorage.deleteAllLocalPhotos(in: tempPhotosDir)
        #expect(AppPhotoStorage.loadPhotos(for: mealWithIds, in: tempPhotosDir).isEmpty)
        #expect(AppPhotoStorage.loadPhotos(for: mealWithoutIds, in: tempPhotosDir).isEmpty)

        let pendingContext = PendingAIContext(
            mealId: mealId,
            description: "Pending cleanup meal",
            combinedPromptContext: "Meal category: Lunch"
        )
        PendingAIContextStorage.save(pendingContext, in: tempPendingDir)
        #expect(PendingAIContextStorage.load(forMealId: mealId, in: tempPendingDir) != nil)
        PendingAIContextStorage.deleteAll(in: tempPendingDir)
        #expect(PendingAIContextStorage.load(forMealId: mealId, in: tempPendingDir) == nil)

        // Verify LocalAppDataCleaner.clearAllLocalFilesAndCaches() wipes default local photos,
        // pending AI context files, quick summary cache, and queued Siri handoffs.
        let defaultMealId = UUID()
        let defaultPhotoId = UUID()
        let defaultMeal = Meal(
            id: defaultMealId,
            localDate: "2026-11-28",
            eatenAt: eatenAt,
            mealType: .dinner,
            title: "Cleanup check",
            captureMethod: .photoAI,
            photoIds: [defaultPhotoId]
        )
        AppPhotoStorage.saveSinglePhoto(photo1Bytes, photoId: defaultPhotoId, forMealId: defaultMealId)
        PendingAIContextStorage.save(
            PendingAIContext(
                mealId: defaultMealId,
                description: "Cleanup check",
                combinedPromptContext: "Meal category: Dinner"
            )
        )
        NomNomQuickSummaryCache.save(
            NomNomQuickSummarySnapshot(
                kcal: 1100,
                targetKcal: 2100,
                proteinG: 80,
                carbsG: 110,
                fatG: 35,
                mealCount: 2,
                localDate: "2026-11-28"
            )
        )
        NomNomQuickSummaryCache.markOpenLogMealRequested()
        NomNomQuickSummaryCache.enqueueQuickLog(PendingQuickLogMeal(description: "Matcha latte", mealType: .breakfast))

        LocalAppDataCleaner.clearAllLocalFilesAndCaches()

        #expect(AppPhotoStorage.loadPhotos(for: defaultMeal).isEmpty)
        #expect(PendingAIContextStorage.load(forMealId: defaultMealId) == nil)
        #expect(NomNomQuickSummaryCache.load() == nil)
        #expect(NomNomQuickSummaryCache.consumeOpenLogMealRequest() == false)
        #expect(NomNomQuickSummaryCache.loadPendingQuickLogs().isEmpty)
    }

    @Test("NomNomQuickSummarySnapshot encodes and decodes optional macro targets cleanly")
    func quickSummarySnapshotOptionalMacroTargetsCodable() throws {
        let encoder = NomNomJSON.makeEncoder()
        let decoder = NomNomJSON.makeDecoder()
        let fixedDate = Date(timeIntervalSince1970: 1_764_350_000)

        let snapshotWithTargets = NomNomQuickSummarySnapshot(
            kcal: 1540,
            targetKcal: 2200,
            proteinG: 118,
            carbsG: 152,
            fatG: 49,
            targetProteinG: 165,
            targetCarbsG: 230,
            targetFatG: 72,
            mealCount: 3,
            localDate: "2026-11-28",
            updatedAt: fixedDate
        )

        let encoded = try encoder.encode(snapshotWithTargets)
        let decoded = try decoder.decode(NomNomQuickSummarySnapshot.self, from: encoded)
        #expect(decoded == snapshotWithTargets)
        #expect(decoded.targetProteinG == 165)
        #expect(decoded.targetCarbsG == 230)
        #expect(decoded.targetFatG == 72)

        // Verify legacy JSON without macro target fields decodes with nil optional targets.
        let legacyJSON = """
        {
            "kcal": 1200,
            "targetKcal": 2100,
            "proteinG": 90,
            "carbsG": 120,
            "fatG": 40,
            "mealCount": 2,
            "localDate": "2026-11-28",
            "updatedAt": "2026-11-28T12:00:00.000Z"
        }
        """
        let legacyDecoded = try decoder.decode(NomNomQuickSummarySnapshot.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.kcal == 1200)
        #expect(legacyDecoded.targetKcal == 2100)
        #expect(legacyDecoded.targetProteinG == nil)
        #expect(legacyDecoded.targetCarbsG == nil)
        #expect(legacyDecoded.targetFatG == nil)

        // Verify default initializer omits optional macro targets cleanly as nil.
        let snapshotWithoutTargets = NomNomQuickSummarySnapshot(
            kcal: 900,
            targetKcal: 2000,
            proteinG: 70,
            carbsG: 90,
            fatG: 30,
            mealCount: 1,
            localDate: "2026-11-28",
            updatedAt: fixedDate
        )
        let encodedWithoutTargets = try encoder.encode(snapshotWithoutTargets)
        let decodedWithoutTargets = try decoder.decode(NomNomQuickSummarySnapshot.self, from: encodedWithoutTargets)
        #expect(decodedWithoutTargets.targetProteinG == nil)
        #expect(decodedWithoutTargets.targetCarbsG == nil)
        #expect(decodedWithoutTargets.targetFatG == nil)
    }

    @Test("AppPhotoStorage.compressForArchival produces valid downscaled JPEG bytes")
    func photoCompressForArchivalProducesDownscaledJPEG() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let sourceSize = CGSize(width: 2400, height: 1600)
        let renderer = UIGraphicsImageRenderer(size: sourceSize, format: format)
        let sourceImage = renderer.image { ctx in
            UIColor(red: 0.94, green: 0.91, blue: 0.86, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: sourceSize))
            UIColor(red: 0.85, green: 0.42, blue: 0.24, alpha: 1).setFill()
            ctx.fill(CGRect(x: 400, y: 300, width: 1200, height: 800))
        }
        let rawPNG = try #require(sourceImage.pngData())

        let compressed = AppPhotoStorage.compressForArchival(rawPNG)
        #expect(!compressed.isEmpty)
        // JPEG files start with SOI marker 0xFF 0xD8.
        #expect(compressed.count >= 2)
        #expect(compressed[0] == 0xFF)
        #expect(compressed[1] == 0xD8)

        let decodedImage = try #require(UIImage(data: compressed))
        let cgImage = try #require(decodedImage.cgImage)
        #expect(max(cgImage.width, cgImage.height) <= 1200)
        #expect(max(cgImage.width, cgImage.height) < 2400)
        #expect(cgImage.width > cgImage.height)
        #expect(min(cgImage.width, cgImage.height) > 0)

        // Non-image bytes fall back cleanly without crashing.
        let fallbackBytes = Data("not-an-image".utf8)
        #expect(AppPhotoStorage.compressForArchival(fallbackBytes) == fallbackBytes)
    }

    @Test("WeekTrendPane header titles classify this week, last week, and older weeks accurately")
    func weekTrendHeaderTitles() throws {
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc

        func makeDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) throws -> Date {
            try #require(
                calendar.date(
                    from: DateComponents(timeZone: utc, year: year, month: month, day: day, hour: hour)
                )
            )
        }

        let reference = try makeDate(2026, 11, 28, hour: 15)

        // Same day (different clock time) -> "This week"
        #expect(
            WeekTrendPane.headerTitle(
                anchorDate: try makeDate(2026, 11, 28, hour: 8),
                referenceDate: reference,
                calendar: calendar
            ) == "This week"
        )

        // Exactly 7 days earlier -> "Last week"
        #expect(
            WeekTrendPane.headerTitle(
                anchorDate: try makeDate(2026, 11, 21, hour: 21),
                referenceDate: reference,
                calendar: calendar
            ) == "Last week"
        )

        // Older & intermediate windows -> "Week"
        #expect(
            WeekTrendPane.headerTitle(
                anchorDate: try makeDate(2026, 11, 14),
                referenceDate: reference,
                calendar: calendar
            ) == "Week"
        )
        #expect(
            WeekTrendPane.headerTitle(
                anchorDate: try makeDate(2026, 11, 25),
                referenceDate: reference,
                calendar: calendar
            ) == "Week"
        )
        #expect(
            WeekTrendPane.headerTitle(
                anchorDate: try makeDate(2024, 10, 20),
                referenceDate: reference,
                calendar: calendar
            ) == "Week"
        )
        #expect(
            WeekTrendPane.headerTitle(
                anchorDate: try makeDate(2026, 11, 29),
                referenceDate: reference,
                calendar: calendar
            ) == "Week"
        )
    }

    @Test("WeekTrendPane formats same-year, cross-month, historical, and cross-year date ranges clearly")
    func weekTrendDateRangeFormatting() throws {
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let locale = Locale(identifier: "en_US")

        func makeDate(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
            try #require(
                calendar.date(
                    from: DateComponents(timeZone: utc, year: year, month: month, day: day, hour: 12)
                )
            )
        }

        let reference = try makeDate(2026, 11, 28)

        // Same month in current year
        #expect(
            WeekTrendPane.formattedDateRange(
                first: try makeDate(2026, 11, 22),
                last: try makeDate(2026, 11, 28),
                referenceDate: reference,
                calendar: calendar,
                locale: locale
            ) == "22 \u{2013} 28 November"
        )

        // Cross-month in current year
        #expect(
            WeekTrendPane.formattedDateRange(
                first: try makeDate(2026, 10, 29),
                last: try makeDate(2026, 11, 4),
                referenceDate: reference,
                calendar: calendar,
                locale: locale
            ) == "29 Oct \u{2013} 4 Nov"
        )

        // Same month in historical year includes year
        #expect(
            WeekTrendPane.formattedDateRange(
                first: try makeDate(2024, 10, 14),
                last: try makeDate(2024, 10, 20),
                referenceDate: reference,
                calendar: calendar,
                locale: locale
            ) == "14 \u{2013} 20 Oct 2024"
        )

        // Cross-month in historical year includes year
        #expect(
            WeekTrendPane.formattedDateRange(
                first: try makeDate(2024, 10, 28),
                last: try makeDate(2024, 11, 3),
                referenceDate: reference,
                calendar: calendar,
                locale: locale
            ) == "28 Oct \u{2013} 3 Nov 2024"
        )

        // Cross-year historical week includes both years
        #expect(
            WeekTrendPane.formattedDateRange(
                first: try makeDate(2024, 12, 29),
                last: try makeDate(2025, 1, 4),
                referenceDate: reference,
                calendar: calendar,
                locale: locale
            ) == "29 Dec 2024 \u{2013} 4 Jan 2025"
        )

        // Cross-year week straddling start of current year includes both years
        #expect(
            WeekTrendPane.formattedDateRange(
                first: try makeDate(2025, 12, 29),
                last: try makeDate(2026, 1, 4),
                referenceDate: reference,
                calendar: calendar,
                locale: locale
            ) == "29 Dec 2025 \u{2013} 4 Jan 2026"
        )

        // Per-day fullDateLabel omits current year and includes prior year
        #expect(
            WeekTrendPane.formattedFullDateLabel(
                for: try makeDate(2026, 11, 25),
                referenceDate: reference,
                calendar: calendar,
                locale: locale
            ) == "Wed, Nov 25"
        )
        #expect(
            WeekTrendPane.formattedFullDateLabel(
                for: try makeDate(2024, 11, 25),
                referenceDate: reference,
                calendar: calendar,
                locale: locale
            ) == "Mon, Nov 25, 2024"
        )

        // Next-week stepping gate respects max(today, selectedDate)
        #expect(
            WeekTrendPane.canStepNextWeek(
                anchorDate: reference,
                selectedDate: reference,
                referenceDate: reference,
                calendar: calendar
            ) == false
        )
        #expect(
            WeekTrendPane.canStepNextWeek(
                anchorDate: try makeDate(2026, 11, 21),
                selectedDate: reference,
                referenceDate: reference,
                calendar: calendar
            ) == true
        )
        #expect(
            WeekTrendPane.canStepNextWeek(
                anchorDate: try makeDate(2026, 11, 27),
                selectedDate: try makeDate(2026, 11, 27),
                referenceDate: reference,
                calendar: calendar
            ) == true
        )
        #expect(
            WeekTrendPane.canStepNextWeek(
                anchorDate: try makeDate(2026, 11, 30),
                selectedDate: try makeDate(2026, 11, 30),
                referenceDate: reference,
                calendar: calendar
            ) == false
        )
        #expect(
            WeekTrendPane.canStepNextWeek(
                anchorDate: reference,
                selectedDate: try makeDate(2026, 11, 30),
                referenceDate: reference,
                calendar: calendar
            ) == true
        )
    }

    @Test("WeekTrendPane computes Monday-first leading empty calendar slots accurately across all weekdays")
    func monthCalendarMondayFirstLeadingEmptyDays() throws {
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc

        // Monday 1st -> 0 leading empty slots (June 2026, September 2025)
        #expect(WeekTrendPane.mondayFirstLeadingEmptyDays(year: 2026, month: 6, calendar: calendar) == 0)
        #expect(WeekTrendPane.mondayFirstLeadingEmptyDays(year: 2025, month: 9, calendar: calendar) == 0)

        // Tuesday 1st -> 1 leading empty slot (July 2025)
        #expect(WeekTrendPane.mondayFirstLeadingEmptyDays(year: 2025, month: 7, calendar: calendar) == 1)

        // Wednesday 1st -> 2 leading empty slots (January 2025, April 2026)
        #expect(WeekTrendPane.mondayFirstLeadingEmptyDays(year: 2025, month: 1, calendar: calendar) == 2)
        #expect(WeekTrendPane.mondayFirstLeadingEmptyDays(year: 2026, month: 4, calendar: calendar) == 2)

        // Thursday 1st -> 3 leading empty slots (February 2024 leap year)
        #expect(WeekTrendPane.mondayFirstLeadingEmptyDays(year: 2024, month: 2, calendar: calendar) == 3)

        // Friday 1st -> 4 leading empty slots (May 2026)
        #expect(WeekTrendPane.mondayFirstLeadingEmptyDays(year: 2026, month: 5, calendar: calendar) == 4)

        // Saturday 1st -> 5 leading empty slots (February 2025)
        #expect(WeekTrendPane.mondayFirstLeadingEmptyDays(year: 2025, month: 2, calendar: calendar) == 5)

        // Sunday 1st -> 6 leading empty slots (November 2026, December 2024)
        #expect(WeekTrendPane.mondayFirstLeadingEmptyDays(year: 2026, month: 11, calendar: calendar) == 6)
        #expect(WeekTrendPane.mondayFirstLeadingEmptyDays(year: 2024, month: 12, calendar: calendar) == 6)
    }

    @Test("WeekTrendPane.stepMonth steps cleanly across year boundaries and multi-month spans")
    func monthSteppingAcrossYearBoundaries() {
        let backAcrossYear = WeekTrendPane.stepMonth(year: 2025, month: 1, by: -1)
        #expect(backAcrossYear.year == 2024)
        #expect(backAcrossYear.month == 12)

        let forwardAcrossYear = WeekTrendPane.stepMonth(year: 2024, month: 12, by: 1)
        #expect(forwardAcrossYear.year == 2025)
        #expect(forwardAcrossYear.month == 1)

        let sameYearBack = WeekTrendPane.stepMonth(year: 2026, month: 11, by: -1)
        #expect(sameYearBack.year == 2026)
        #expect(sameYearBack.month == 10)

        let sameYearForward = WeekTrendPane.stepMonth(year: 2026, month: 6, by: 2)
        #expect(sameYearForward.year == 2026)
        #expect(sameYearForward.month == 8)

        let multiYearBack = WeekTrendPane.stepMonth(year: 2026, month: 3, by: -15)
        #expect(multiYearBack.year == 2024)
        #expect(multiYearBack.month == 12)

        let multiYearForward = WeekTrendPane.stepMonth(year: 2024, month: 11, by: 14)
        #expect(multiYearForward.year == 2026)
        #expect(multiYearForward.month == 1)

        let noChange = WeekTrendPane.stepMonth(year: 2026, month: 11, by: 0)
        #expect(noChange.year == 2026)
        #expect(noChange.month == 11)
    }

    @Test("WeekTrendPane month/year header titles, formattedMonthTitle, and date-bound parsing work deterministically")
    func monthAndYearHeaderAndTitleFormatting() throws {
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let locale = Locale(identifier: "en_US")

        func makeDate(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
            try #require(
                calendar.date(
                    from: DateComponents(timeZone: utc, year: year, month: month, day: day, hour: 12)
                )
            )
        }

        let novRef = try makeDate(2026, 11, 28)
        let janRef = try makeDate(2026, 1, 10)

        #expect(TrendPeriodScope.allCases == [.week, .month, .year])

        // Month header titles
        #expect(WeekTrendPane.monthHeaderTitle(year: 2026, month: 11, referenceDate: novRef, calendar: calendar) == "This month")
        #expect(WeekTrendPane.monthHeaderTitle(year: 2026, month: 10, referenceDate: novRef, calendar: calendar) == "Last month")
        #expect(WeekTrendPane.monthHeaderTitle(year: 2026, month: 9, referenceDate: novRef, calendar: calendar) == "Month")
        #expect(WeekTrendPane.monthHeaderTitle(year: 2024, month: 10, referenceDate: novRef, calendar: calendar) == "Month")
        #expect(WeekTrendPane.monthHeaderTitle(year: 2026, month: 12, referenceDate: novRef, calendar: calendar) == "Month")
        // Cross-year "Last month" check (Jan 2026 -> Dec 2025)
        #expect(WeekTrendPane.monthHeaderTitle(year: 2025, month: 12, referenceDate: janRef, calendar: calendar) == "Last month")
        #expect(WeekTrendPane.monthHeaderTitle(year: 2025, month: 11, referenceDate: janRef, calendar: calendar) == "Month")

        // Year header titles
        #expect(WeekTrendPane.yearHeaderTitle(year: 2026, referenceDate: novRef, calendar: calendar) == "This year")
        #expect(WeekTrendPane.yearHeaderTitle(year: 2025, referenceDate: novRef, calendar: calendar) == "Last year")
        #expect(WeekTrendPane.yearHeaderTitle(year: 2024, referenceDate: novRef, calendar: calendar) == "Year")
        #expect(WeekTrendPane.yearHeaderTitle(year: 2014, referenceDate: novRef, calendar: calendar) == "Year")
        #expect(WeekTrendPane.yearHeaderTitle(year: 2027, referenceDate: novRef, calendar: calendar) == "Year")

        // Formatted month titles
        #expect(WeekTrendPane.formattedMonthTitle(year: 2026, month: 11, calendar: calendar, locale: locale) == "November 2026")
        #expect(WeekTrendPane.formattedMonthTitle(year: 2024, month: 10, calendar: calendar, locale: locale) == "October 2024")
        #expect(WeekTrendPane.formattedMonthTitle(year: 2014, month: 1, calendar: calendar, locale: locale) == "January 2014")
        #expect(WeekTrendPane.formattedMonthTitle(year: 2024, month: 2, calendar: calendar, locale: locale) == "February 2024")

        // Earliest logged date parsing
        let parsed = try #require(WeekTrendPane.parseYearMonth(from: "2014-03-19"))
        #expect(parsed.year == 2014)
        #expect(parsed.month == 3)
        #expect(WeekTrendPane.parseYearMonth(from: "invalid") == nil)
        #expect(WeekTrendPane.parseYearMonth(from: "2026-13-01") == nil)
    }

    @Test("ServingSelectionContext defaults initialQuantity to 1.0 and preserves custom prefill quantities")
    func servingSelectionContextInitialQuantity() {
        let avocado = FoodItem(
            name: "Avocado",
            source: .usda,
            nutritionPer100g: NutritionSnapshot(caloriesKcal: 160, proteinG: 2, carbsG: 8.5, fatG: 14.7),
            servingOptions: [
                ServingOption(label: "1 medium", gramWeight: 150, isDefault: true),
            ]
        )

        let defaultContext = ServingSelectionContext(foodItem: avocado)
        #expect(defaultContext.initialQuantity == 1.0)

        let customContext = ServingSelectionContext(
            foodItem: avocado,
            mealType: .lunch,
            captureMethod: .manualDB,
            initialQuantity: 0.5
        )
        #expect(customContext.initialQuantity == 0.5)
        #expect(customContext.mealType == .lunch)
    }

    @Test("CaptureView.photosForAIEstimate excludes already-analyzed meal photos during incremental add and sends new or pending photos")
    func captureViewIncrementalPhotoSelection() {
        let existingPhoto1 = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0x01]))
        let existingPhoto2 = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0x02]))
        let newlyAddedPhoto = MealPhotoAttachment(id: UUID(), jpegData: Data([0xFF, 0xD8, 0x03]))
        let analyzedIds: Set<UUID> = [existingPhoto1.id, existingPhoto2.id]

        // Text-only incremental add on an already-analyzed meal: never re-send existing meal photos.
        let textOnlyIncremental = CaptureView.photosForAIEstimate(
            allPhotos: [existingPhoto1, existingPhoto2],
            analyzedPhotoIds: analyzedIds,
            isIncrementalAdd: true
        )
        #expect(textOnlyIncremental.isEmpty)

        // Incremental add after attaching a new photo: send ONLY the newly added photo.
        let incrementalWithNewPhoto = CaptureView.photosForAIEstimate(
            allPhotos: [existingPhoto1, existingPhoto2, newlyAddedPhoto],
            analyzedPhotoIds: analyzedIds,
            isIncrementalAdd: true
        )
        #expect(incrementalWithNewPhoto.map(\.id) == [newlyAddedPhoto.id])

        // Empty or pending meal (not incremental add): send ALL attached photos.
        let pendingMealPhotos = CaptureView.photosForAIEstimate(
            allPhotos: [existingPhoto1, existingPhoto2, newlyAddedPhoto],
            analyzedPhotoIds: [],
            isIncrementalAdd: false
        )
        #expect(pendingMealPhotos.map(\.id) == [existingPhoto1.id, existingPhoto2.id, newlyAddedPhoto.id])

        // Full re-estimate after clearing all items (not incremental add): re-send all photos even if previously analyzed.
        let fullReEstimate = CaptureView.photosForAIEstimate(
            allPhotos: [existingPhoto1, existingPhoto2],
            analyzedPhotoIds: analyzedIds,
            isIncrementalAdd: false
        )
        #expect(fullReEstimate.map(\.id) == [existingPhoto1.id, existingPhoto2.id])
    }

    @Test("ServingQueryParser extracts search terms and prefill quantities for catalog search and ServingSelectionContext")
    func servingQueryParserCatalogIntegration() throws {
        let avocadoQuery = ServingQueryParser.parse("half avocado")
        #expect(avocadoQuery.searchQuery == "avocado")
        #expect(avocadoQuery.quantity == 0.5)

        let eggQuery = ServingQueryParser.parse("half egg")
        #expect(eggQuery.searchQuery == "egg")
        #expect(eggQuery.quantity == 0.5)

        let milkQuery = ServingQueryParser.parse("2% milk")
        #expect(milkQuery.searchQuery == "2% milk")
        #expect(milkQuery.quantity == nil)

        let avocado = FoodItem(
            name: "Avocado",
            source: .usda,
            nutritionPer100g: NutritionSnapshot(caloriesKcal: 160, proteinG: 2, carbsG: 8.5, fatG: 14.7),
            servingOptions: [
                ServingOption(label: "1 medium", gramWeight: 150, isDefault: true),
            ]
        )
        let serving = try #require(avocado.servingOptions.first)
        let previewQuantity = avocadoQuery.quantity ?? 1.0
        let context = ServingSelectionContext(
            foodItem: avocado,
            initialQuantity: previewQuantity
        )

        #expect(context.initialQuantity == 0.5)
        let fullKcal = avocado.nutrition(for: serving, quantity: 1.0).caloriesKcal
        let halfKcal = avocado.nutrition(for: serving, quantity: context.initialQuantity).caloriesKcal
        #expect(Int(fullKcal.rounded()) == 240)
        #expect(Int(halfKcal.rounded()) == 120)
    }

    @Test("Title-only new meal queues background AI instead of saving as 0 kcal / .none")
    func titleOnlyNewMealQueuesBackgroundAI() {
        // Title-only empty new meal (e.g. "Stoks cold brew") must queue background AI.
        #expect(
            CaptureView.shouldQueueBackgroundAIOnCreate(
                isEditing: false,
                trimmedTitle: "Stoks cold brew",
                trimmedDescription: "",
                hasPhotos: false,
                hasAttachedBarcodes: false,
                hasItems: false,
                includedSauceCount: 0,
                usedPhotoAI: false,
                usedTextAI: false
            ) == true
        )

        // Manual meal with items + title must NOT queue background AI when no AI signals exist.
        #expect(
            CaptureView.shouldQueueBackgroundAIOnCreate(
                isEditing: false,
                trimmedTitle: "Breakfast",
                trimmedDescription: "",
                hasPhotos: false,
                hasAttachedBarcodes: false,
                hasItems: true,
                includedSauceCount: 0,
                usedPhotoAI: false,
                usedTextAI: false
            ) == false
        )

        // Sauce-only meal with title must NOT queue background AI.
        #expect(
            CaptureView.shouldQueueBackgroundAIOnCreate(
                isEditing: false,
                trimmedTitle: "Olive oil",
                trimmedDescription: "",
                hasPhotos: false,
                hasAttachedBarcodes: false,
                hasItems: false,
                includedSauceCount: 1,
                usedPhotoAI: false,
                usedTextAI: false
            ) == false
        )

        // Editing never uses the create-queue fast path.
        #expect(
            CaptureView.shouldQueueBackgroundAIOnCreate(
                isEditing: true,
                trimmedTitle: "Stoks cold brew",
                trimmedDescription: "",
                hasPhotos: false,
                hasAttachedBarcodes: false,
                hasItems: false,
                includedSauceCount: 0,
                usedPhotoAI: false,
                usedTextAI: false
            ) == false
        )

        // ReviewDraft.toMeal() keeps empty manualAI / photoAI drafts .pending (never falsely .analyzed).
        let emptyManualAIDraft = ReviewDraft(
            title: "Stoks cold brew",
            mealType: .breakfast,
            captureMethod: .manualAI,
            items: []
        )
        #expect(emptyManualAIDraft.toMeal(localDate: "2026-11-28").aiStatus == .pending)

        let emptyManualDBDraft = ReviewDraft(
            title: "Empty note",
            mealType: .snack,
            captureMethod: .manualDB,
            items: []
        )
        #expect(emptyManualDBDraft.toMeal(localDate: "2026-11-28").aiStatus == .none)
    }

    @Test("Editing a pending text-only or photo+barcode meal preserves .pending status instead of flipping to .analyzed with 0 items")
    func editingPendingMealPreservesPendingStatus() {
        // Text-only pending meal edited without tapping Re-estimate must stay .pending (even when usedTextAI == true).
        #expect(
            CaptureView.shouldPreservePendingOnEdit(
                editingMealAIStatus: .pending,
                hasItems: false,
                includedSauceCount: 0,
                hasPhotos: false,
                trimmedTitle: "Half wholefoods asian chicken soup",
                trimmedDescription: "Half wholefoods asian chicken soup",
                hasAttachedBarcodes: false
            ) == true
        )
        #expect(
            CaptureView.resolvedAIStatusOnSave(
                editingMealAIStatus: .pending,
                hasFinalItems: false,
                includedSauceCount: 0,
                hasPhotos: false,
                trimmedTitle: "Half wholefoods asian chicken soup",
                trimmedDescription: "Half wholefoods asian chicken soup",
                hasAttachedBarcodes: false,
                usedPhotoAI: false,
                usedTextAI: true
            ) == .pending
        )

        // Photo + barcode pending meal with 0 items must also preserve .pending so barcode isn't prematurely flattened.
        #expect(
            CaptureView.shouldPreservePendingOnEdit(
                editingMealAIStatus: .pending,
                hasItems: false,
                includedSauceCount: 0,
                hasPhotos: true,
                trimmedTitle: "",
                trimmedDescription: "",
                hasAttachedBarcodes: true
            ) == true
        )

        // Once items are populated (via AI or manual entry), editing transitions out of .pending cleanly.
        #expect(
            CaptureView.shouldPreservePendingOnEdit(
                editingMealAIStatus: .pending,
                hasItems: true,
                includedSauceCount: 0,
                hasPhotos: false,
                trimmedTitle: "Chicken soup",
                trimmedDescription: "Half wholefoods asian chicken soup",
                hasAttachedBarcodes: false
            ) == false
        )
        #expect(
            CaptureView.resolvedAIStatusOnSave(
                editingMealAIStatus: .pending,
                hasFinalItems: true,
                includedSauceCount: 0,
                hasPhotos: false,
                trimmedTitle: "Chicken soup",
                trimmedDescription: "Half wholefoods asian chicken soup",
                hasAttachedBarcodes: false,
                usedPhotoAI: false,
                usedTextAI: true
            ) == .analyzed
        )

        // Already-analyzed meal cleared to 0 items without photos never falsely saves as .analyzed.
        #expect(
            CaptureView.resolvedAIStatusOnSave(
                editingMealAIStatus: .analyzed,
                hasFinalItems: false,
                includedSauceCount: 0,
                hasPhotos: false,
                trimmedTitle: "Cleared meal",
                trimmedDescription: "",
                hasAttachedBarcodes: false,
                usedPhotoAI: false,
                usedTextAI: true
            ) == .none
        )
    }

    @Test("PendingMealAnalyzer.capAIContext enforces <= 3,800 chars cleanly and drops optional staples first")
    func pendingMealAnalyzerCapAIContext() {
        #expect(PendingMealAnalyzer.maxAIContextLength == 3_800)

        let shortPrompt = "Meal category: Lunch\n\nMeal description: Chicken bowl"
        #expect(PendingMealAnalyzer.capAIContext(shortPrompt) == shortPrompt)

        // When prompt exceeds max length only because of the recent staples block, drop staples first
        // so all user-entered context survives untouched.
        let userBody = "Meal category: Dinner\n\nMeal description: " + String(repeating: "salmon ", count: 500)
        let staplesBlock = "\(PendingMealAnalyzer.recentStaplesMarker) (recent staple foods)\n- Matcha latte (120 kcal)\n" + String(repeating: "- Staple item (200 kcal)\n", count: 30)
        let combined = "\(userBody)\n\n\(staplesBlock)"
        #expect(combined.count > PendingMealAnalyzer.maxAIContextLength)
        let cappedDroppingStaples = PendingMealAnalyzer.capAIContext(combined)
        #expect(cappedDroppingStaples.count <= PendingMealAnalyzer.maxAIContextLength)
        #expect(!cappedDroppingStaples.contains(PendingMealAnalyzer.recentStaplesMarker))
        #expect(cappedDroppingStaples == userBody.trimmingCharacters(in: .whitespacesAndNewlines))

        // Overlong user text without staples is truncated cleanly with an ellipsis within <= 3,800 chars.
        let hugePrompt = "Meal description: " + Array(repeating: "grilled chicken rice bowl", count: 250).joined(separator: " ")
        #expect(hugePrompt.count > PendingMealAnalyzer.maxAIContextLength)
        let cappedHuge = PendingMealAnalyzer.capAIContext(hugePrompt)
        #expect(cappedHuge.count <= PendingMealAnalyzer.maxAIContextLength)
        #expect(cappedHuge.hasSuffix("\u{2026}"))
        #expect(cappedHuge.hasPrefix("Meal description:"))
    }

    @Test("ReviewDraft.from(response:) preserves exact item calories without double-counting non-optional AI sub-ingredients")
    func reviewDraftDoesNotDoubleCountNonOptionalIngredients() {
        // ServerWireAdapter.toDomainIngredient marks sub-ingredients with isOptionalEstimate == false
        // because item.nutrition already includes them (even when category is .oil / .sauce / .seasoning).
        let wireOil = ServerWireAdapter.ServerIngredientBreakdownDTO(
            name: "Olive oil",
            grams: 10,
            calories: 90,
            proteinG: 0,
            carbsG: 0,
            fatG: 10
        )
        let wireSauce = ServerWireAdapter.ServerIngredientBreakdownDTO(
            name: "Teriyaki sauce",
            grams: 30,
            calories: 45,
            proteinG: 1,
            carbsG: 10,
            fatG: 0
        )
        let nonOptionalOil = ServerWireAdapter.toDomainIngredient(wireOil)
        let nonOptionalSauce = ServerWireAdapter.toDomainIngredient(wireSauce)
        #expect(nonOptionalOil.isOptionalEstimate == false)
        #expect(nonOptionalOil.category == .oil)
        #expect(nonOptionalSauce.isOptionalEstimate == false)
        #expect(nonOptionalSauce.category == .sauce)

        let optionalExtra = IngredientEstimate(
            name: "Extra chili oil",
            category: .oil,
            estimatedGrams: 5,
            nutrition: NutritionSnapshot(caloriesKcal: 45, proteinG: 0, carbsG: 0, fatG: 5),
            isOptionalEstimate: true,
            isIncluded: true
        )

        // Response containing ONLY non-optional server sub-ingredients -> exact 520 kcal, zero double-counting.
        let nonOptionalResponse = AnalyzeMealResponse(
            suggestedTitle: "Teriyaki chicken bowl",
            items: [
                DetectedMealItemDTO(
                    displayName: "Teriyaki chicken & rice",
                    servingLabel: "1 bowl",
                    quantity: 1.0,
                    gramWeight: 380,
                    confidence: 0.9,
                    nutrition: NutritionSnapshot(caloriesKcal: 520, proteinG: 38, carbsG: 54, fatG: 16),
                    ingredients: [nonOptionalOil, nonOptionalSauce]
                ),
            ]
        )
        let draft = ReviewDraft.from(response: nonOptionalResponse, captureMethod: .photoAI)
        #expect(draft.sauces.isEmpty)
        #expect(Int(draft.totalNutrition.caloriesKcal.rounded()) == 520)

        let meal = draft.toMeal(localDate: "2026-11-28")
        #expect(Int(meal.totalNutrition.caloriesKcal.rounded()) == 520)

        // Response containing a genuinely optional estimate (isOptionalEstimate == true) still promotes it.
        let mixedResponse = AnalyzeMealResponse(
            suggestedTitle: "Teriyaki chicken bowl",
            items: [
                DetectedMealItemDTO(
                    displayName: "Teriyaki chicken & rice",
                    servingLabel: "1 bowl",
                    quantity: 1.0,
                    gramWeight: 380,
                    confidence: 0.9,
                    nutrition: NutritionSnapshot(caloriesKcal: 520, proteinG: 38, carbsG: 54, fatG: 16),
                    ingredients: [nonOptionalOil, optionalExtra]
                ),
            ]
        )
        let mixedDraft = ReviewDraft.from(response: mixedResponse, captureMethod: .photoAI)
        #expect(mixedDraft.sauces.count == 1)
        #expect(mixedDraft.sauces[0].name == "Extra chili oil")
        #expect(Int(mixedDraft.totalNutrition.caloriesKcal.rounded()) == 565) // 520 + 45 (not 520 + 90 + 45)
        #expect(Int(mixedDraft.toMeal(localDate: "2026-11-28").totalNutrition.caloriesKcal.rounded()) == 565)
    }

    @Test("PendingMealAnalyzer.analyze re-fetches latest meal to preserve concurrent edits, skips already-analyzed meals, and downloads missing cloud photos")
    @MainActor
    func pendingMealAnalyzerRefetchesLatestAndDownloadsCloudPhotos() async throws {
        let localStore = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore()
        try credentials.saveAuthSession(
            AuthTokenResponse(
                accessToken: "test-access",
                refreshToken: "test-refresh",
                expiresInSeconds: 3600,
                user: UserProfileDTO(id: UUID(), displayName: "Tester", email: "t@example.com")
            )
        )

        let sampleJPEG = AppPhotoStorage.makeSimulatorSamplePlateJPEG()
        let mockAPI = MockPendingAnalysisAPIClient(downloadedPhotoBytes: sampleJPEG)
        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: mockAPI,
            credentialStore: credentials,
            selectedDate: Date(timeIntervalSince1970: 1_764_320_400),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        try await appStore.bootstrap()

        // 1. Concurrent edits to title, notes, mealType, eatenAt, and photoIds while AI is running are preserved.
        let mealId = UUID()
        let originalEatenAt = Date(timeIntervalSince1970: 1_764_320_400)
        let editedEatenAt = originalEatenAt.addingTimeInterval(1800)
        let addedPhotoId = UUID()
        let initialMeal = Meal(
            id: mealId,
            localDate: "2026-11-28",
            eatenAt: originalEatenAt,
            timezoneId: "UTC",
            mealType: .lunch,
            title: "Chicken soup",
            notes: "Initial note",
            captureMethod: .manualAI,
            aiStatus: .pending,
            items: [],
            photoIds: []
        )
        defer {
            PendingAIContextStorage.delete(forMealId: mealId)
            AppPhotoStorage.deletePhotos(for: initialMeal)
        }
        try await appStore.logMeal(initialMeal)

        await mockAPI.setOnEstimateText {
            var edited = initialMeal
            edited.title = "Edited Chicken Soup"
            edited.notes = "Updated note while AI ran"
            edited.mealType = .dinner
            edited.eatenAt = editedEatenAt
            edited.photoIds = [addedPhotoId]
            edited.updatedAt = Date()
            try await localStore.saveMeal(edited, enqueueSync: false)
        }

        let analyzed = try await PendingMealAnalyzer.analyze(meal: initialMeal, store: appStore)
        #expect(analyzed.aiStatus == .analyzed)
        #expect(analyzed.title == "Edited Chicken Soup")
        #expect(analyzed.notes == "Updated note while AI ran")
        #expect(analyzed.mealType == .dinner)
        #expect(analyzed.eatenAt == editedEatenAt)
        #expect(analyzed.photoIds == [addedPhotoId])
        #expect(analyzed.items.count == 1)
        #expect(Int(analyzed.totalNutrition.caloriesKcal.rounded()) == 310)

        // 2. If latest meal is already .analyzed with items by the time AI returns, do not overwrite it.
        let meal2Id = UUID()
        let pendingMeal2 = Meal(
            id: meal2Id,
            localDate: "2026-11-28",
            eatenAt: originalEatenAt,
            timezoneId: "UTC",
            mealType: .lunch,
            title: "Ramen",
            captureMethod: .manualAI,
            aiStatus: .pending,
            items: []
        )
        defer { PendingAIContextStorage.delete(forMealId: meal2Id) }
        try await appStore.logMeal(pendingMeal2)

        await mockAPI.setOnEstimateText {
            var alreadyDone = pendingMeal2
            alreadyDone.aiStatus = .analyzed
            alreadyDone.title = "Manual Ramen"
            alreadyDone.items = [
                MealEntryItem(
                    mealId: meal2Id,
                    displayName: "Tonkotsu ramen",
                    servingLabel: "1 bowl",
                    nutrition: NutritionSnapshot(caloriesKcal: 680, proteinG: 32, carbsG: 70, fatG: 28)
                ),
            ]
            try await localStore.saveMeal(alreadyDone, enqueueSync: false)
        }

        let preserved = try await PendingMealAnalyzer.analyze(meal: pendingMeal2, store: appStore)
        #expect(preserved.title == "Manual Ramen")
        #expect(Int(preserved.totalNutrition.caloriesKcal.rounded()) == 680)

        // 3. Cross-device pending meal with missing local photo downloads cloud photo and analyzes via photoAI.
        let meal3Id = UUID()
        let cloudPhotoId = UUID()
        let cloudPendingMeal = Meal(
            id: meal3Id,
            localDate: "2026-11-28",
            eatenAt: originalEatenAt,
            timezoneId: "UTC",
            mealType: .dinner,
            title: "Meal photo",
            captureMethod: .photoAI,
            aiStatus: .pending,
            items: [],
            photoIds: [cloudPhotoId]
        )
        defer {
            PendingAIContextStorage.delete(forMealId: meal3Id)
            AppPhotoStorage.deletePhotos(for: cloudPendingMeal)
        }
        AppPhotoStorage.deletePhotos(for: cloudPendingMeal)
        try await appStore.logMeal(cloudPendingMeal)
        await mockAPI.setOnEstimateText(nil)

        let analyzedPhotoMeal = try await PendingMealAnalyzer.analyze(meal: cloudPendingMeal, store: appStore)
        #expect(analyzedPhotoMeal.aiStatus == .analyzed)
        #expect(analyzedPhotoMeal.captureMethod == .photoAI)
        #expect(await mockAPI.photoAnalyzeCallCount == 1)
        #expect(await mockAPI.downloadedPhotoIds == [cloudPhotoId])
        #expect(AppPhotoStorage.loadPhotoData(photoId: cloudPhotoId) == sampleJPEG)
    }
}

private actor MockPendingAnalysisAPIClient: NomNomAPIClientProtocol {
    private var baseURL = URL(string: "https://api.nomnom.test")!
    private let downloadedPhotoBytes: Data
    private var onEstimateText: (@Sendable () async throws -> Void)?
    private(set) var photoAnalyzeCallCount: Int = 0
    private(set) var downloadedPhotoIds: [UUID] = []

    init(downloadedPhotoBytes: Data) {
        self.downloadedPhotoBytes = downloadedPhotoBytes
    }

    func setOnEstimateText(_ handler: (@Sendable () async throws -> Void)?) {
        self.onEstimateText = handler
    }

    func getBaseURL() async -> URL { baseURL }
    func setBaseURL(_ url: URL) async { baseURL = url }
    func healthCheck() async throws -> Bool { true }
    func signInWithApple(_ request: AppleAuthRequest) async throws -> AuthTokenResponse {
        throw NomNomAPIError.invalidResponse
    }
    func refreshSession() async throws -> AuthTokenResponse {
        throw NomNomAPIError.invalidResponse
    }
    func signOut() async throws {}
    func deleteAccount() async throws {}
    func pushSync(_ request: SyncPushRequest) async throws -> SyncPushResponse {
        SyncPushResponse(acceptedCount: 0, latestSyncSeq: 0, results: [], serverTime: Date())
    }
    func fetchSyncChanges(afterSeq: Int64, limit: Int) async throws -> SyncChangesResponse {
        SyncChangesResponse(sinceSeq: afterSeq, nextSeq: afterSeq, hasMore: false)
    }
    func presignPhotoUpload(_ request: PresignUploadRequest) async throws -> PresignUploadResponse {
        throw NomNomAPIError.invalidResponse
    }
    func uploadPhotoToPresignedURL(_ url: URL, data: Data, contentType: String) async throws {}
    func photoDownloadURL(photoId: UUID) async throws -> PhotoDownloadURLResponse {
        downloadedPhotoIds.append(photoId)
        return PhotoDownloadURLResponse(
            photoId: photoId,
            r2ObjectKey: "photos/\(photoId.uuidString).jpg",
            downloadUrl: "https://cdn.nomnom.test/\(photoId.uuidString).jpg",
            expiresAt: Date().addingTimeInterval(300)
        )
    }
    func downloadPhotoData(from downloadURL: URL) async throws -> Data {
        downloadedPhotoBytes
    }
    func analyzeMealPhoto(_ request: AnalyzeMealPhotoRequest) async throws -> (AnalyzeMealResponse, quotaRemaining: Int?) {
        photoAnalyzeCallCount += 1
        return (
            AnalyzeMealResponse(
                suggestedTitle: "Salmon plate",
                items: [
                    DetectedMealItemDTO(
                        displayName: "Grilled salmon",
                        servingLabel: "1 fillet",
                        quantity: 1.0,
                        gramWeight: 180,
                        confidence: 0.9,
                        nutrition: NutritionSnapshot(caloriesKcal: 360, proteinG: 38, carbsG: 0, fatG: 22)
                    ),
                ]
            ),
            19
        )
    }
    func estimateMealText(_ request: EstimateMealTextRequest) async throws -> (AnalyzeMealResponse, quotaRemaining: Int?) {
        if let onEstimateText {
            try await onEstimateText()
        }
        return (
            AnalyzeMealResponse(
                suggestedTitle: "Asian chicken soup",
                items: [
                    DetectedMealItemDTO(
                        displayName: "Asian chicken soup",
                        servingLabel: "1 bowl",
                        quantity: 1.0,
                        gramWeight: 350,
                        confidence: 0.88,
                        nutrition: NutritionSnapshot(caloriesKcal: 310, proteinG: 24, carbsG: 28, fatG: 10)
                    ),
                ]
            ),
            19
        )
    }
    func lookupBarcode(_ gtin: String) async throws -> BarcodeLookupResponse {
        BarcodeLookupResponse(barcode: gtin, found: false, foodItem: nil, source: nil, cached: false)
    }
    func searchFoods(query: String) async throws -> FoodSearchResponse {
        FoodSearchResponse(query: query, items: [], totalCount: 0)
    }
}
