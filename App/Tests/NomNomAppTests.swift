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
}
