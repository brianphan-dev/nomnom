import Foundation
import Testing
@testable import NomNomShared

@Suite("MyFitnessPalParser & RFC4180CSVParser")
struct MyFitnessPalParserTests {
    @Test("RFC-4180 parser handles quoted commas, escaped quotes, CRLF, LF, BOM, and embedded newlines")
    func rfc4180EdgeCases() throws {
        let csv = "\u{FEFF}Col1,Col2,Col3\r\n"
            + "\"Hello, world\",\"He said \"\"yum\"\"\",\"Line 1\r\nLine 2\"\r\n"
            + "plain,,trailing\n"

        let rows = try RFC4180CSVParser.parse(csv)
        #expect(rows.count == 3)
        #expect(rows[0] == ["Col1", "Col2", "Col3"])
        #expect(rows[1] == ["Hello, world", "He said \"yum\"", "Line 1\r\nLine 2"])
        #expect(rows[2] == ["plain", "", "trailing"])
    }

    @Test("RFC-4180 parser rejects unterminated quoted field")
    func rfc4180UnterminatedQuote() {
        #expect(throws: CSVParseError.unterminatedQuotedField(row: 2)) {
            _ = try RFC4180CSVParser.parse("a,b\n\"unclosed,val")
        }
    }

    @Test("Parses full MyFitnessPal Nutrition-Summary CSV with quoted commas and notes")
    func parsesRealMFPFormat() throws {
        let csv = [
            "Date,Meal,Calories,Fat (g),Saturated Fat,Polyunsaturated Fat,Monounsaturated Fat,Trans Fat,Cholesterol,Sodium (mg),Potassium,Carbohydrates (g),Fiber,Sugar,Protein (g),Vitamin A,Vitamin C,Calcium,Iron,Note",
            "2026-11-20,Breakfast,485.5,14.2,3.5,2.1,5.0,0.0,185.0,420.0,310.0,52.0,7.5,12.0,36.8,10.0,15.0,20.0,12.0,\"Oats, berries, and \"\"extra\"\" whey\"",
            "2026-11-20,Snacks,\"1,020.0\",40.0,10.0,5.0,15.0,0.0,50.0,610.0,400.0,110.0,9.0,35.0,55.0,0.0,0.0,0.0,0.0,\"Post-run refueling\nwith trail mix\"",
            "2026-11-21,Post-Workout,310,4.5,1.0,0,0,0,0,180,250,38,2,18,30,0,0,0,0,",
        ].joined(separator: "\r\n")

        let result = try MyFitnessPalParser.parse(csv: csv)
        #expect(result.warnings.isEmpty)
        #expect(result.rows.count == 3)

        let breakfast = result.rows[0]
        #expect(breakfast.localDate == "2026-11-20")
        #expect(breakfast.rawMealName == "Breakfast")
        #expect(breakfast.mealType == .breakfast)
        #expect(breakfast.nutrition.caloriesKcal == 485.5)
        #expect(breakfast.nutrition.fatG == 14.2)
        #expect(breakfast.nutrition.carbsG == 52.0)
        #expect(breakfast.nutrition.proteinG == 36.8)
        #expect(breakfast.nutrition.fiberG == 7.5)
        #expect(breakfast.nutrition.sugarG == 12.0)
        #expect(breakfast.nutrition.sodiumMg == 420.0)
        // Official MFP CSV Calcium / Iron / Vitamin C headers without (mg) are % Daily Value -> converted to mg
        #expect(breakfast.nutrition.vitaminCMg == 13.5) // 15% * 0.9 mg
        #expect(breakfast.nutrition.calciumMg == 260.0) // 20% * 13.0 mg
        #expect(breakfast.nutrition.ironMg == 2.16) // 12% * 0.18 mg
        // Extra nutrients preserved instead of dropped
        #expect(breakfast.nutrition.extraNutrients?["polyunsaturated_fat_g"] == 2.1)
        #expect(breakfast.nutrition.extraNutrients?["monounsaturated_fat_g"] == 5.0)
        #expect(breakfast.nutrition.extraNutrients?["trans_fat_g"] == 0.0)
        #expect(breakfast.nutrition.extraNutrients?["cholesterol_mg"] == 185.0)
        #expect(breakfast.nutrition.extraNutrients?["vitamin_a_dv_pct"] == 10.0)
        #expect(breakfast.note == "Oats, berries, and \"extra\" whey")
        #expect(result.detectedColumns.contains("Polyunsaturated Fat"))
        #expect(result.detectedColumns.contains("Cholesterol"))
        #expect(result.detectedColumns.contains("Vitamin A"))
        #expect(result.detectedColumns.contains("Note"))

        // Deterministic fingerprint check including normalized rawMealName
        let expectedHash = PureSHA256.hex("mfp|2026-11-20|breakfast|breakfast|485.5|36.8|52.0|14.2")
        #expect(breakfast.fingerprint == expectedHash)

        // Comma-formatted calorie number + Snacks -> .snack + multiline note
        let snacks = result.rows[1]
        #expect(snacks.mealType == .snack)
        #expect(snacks.nutrition.caloriesKcal == 1020.0)
        #expect(snacks.note == "Post-run refueling\nwith trail mix")

        // Custom MFP meal slot maps to .snack while keeping original title
        let customSlot = result.rows[2]
        #expect(customSlot.mealType == .snack)
        #expect(customSlot.rawMealName == "Post-Workout")
        #expect(customSlot.note == nil)
    }

    @Test("Parses minimal CSV missing all optional columns")
    func missingOptionalColumns() throws {
        let csv = """
        Date,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g)
        2026-11-22,Lunch,650,20,70,45
        2026-11-22,Dinner,720.4,24.5,68.2,54.1
        """

        let result = try MyFitnessPalParser.parse(csv: csv)
        #expect(result.warnings.isEmpty)
        #expect(result.rows.count == 2)
        #expect(result.rows[0].nutrition.fiberG == nil)
        #expect(result.rows[0].nutrition.sugarG == nil)
        #expect(result.rows[0].nutrition.sodiumMg == nil)
        #expect(result.rows[0].note == nil)
        #expect(result.rows[1].mealType == .dinner)
    }

    @Test("Throws structured error when required headers are missing")
    func missingRequiredHeaders() {
        let csv = """
        Date,Meal,Calories,Protein (g)
        2026-11-22,Lunch,500,40
        """

        #expect(throws: MyFitnessPalImportError.missingRequiredColumns(["Fat (g)", "Carbohydrates (g)"])) {
            _ = try MyFitnessPalParser.parse(csv: csv)
        }
    }

    @Test("Empty CSV and malformed syntax throw structured import errors")
    func emptyAndSyntaxErrorCSV() {
        #expect(throws: MyFitnessPalImportError.emptyCSV) {
            _ = try MyFitnessPalParser.parse(csv: "   \r\n  ")
        }
        #expect(throws: MyFitnessPalImportError.csvSyntaxError(.unterminatedQuotedField(row: 2))) {
            _ = try MyFitnessPalParser.parse(csv: "Date,Meal\n\"2026-11-22,Lunch")
        }
    }

    @Test("Invalid rows generate warnings without failing valid rows")
    func malformedRowsProduceWarnings() throws {
        let csv = """
        Date,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g)
        2026-02-30,Breakfast,400,10,50,30
        2026-11-22,Lunch,N/A,20,70,45
        2026-11-22,Dinner,700,25,65,50
        """

        let result = try MyFitnessPalParser.parse(csv: csv)
        #expect(result.rows.count == 1)
        #expect(result.rows[0].mealType == .dinner)
        #expect(result.warnings.count == 2)
    }

    @Test("DuplicatePolicy reconciliation handles skip, keepBoth, and replaceDate deterministically")
    func duplicatePolicyReconciliation() throws {
        let csv = """
        Date,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g),Note
        2026-11-20,Breakfast,500,15,55,35,Morning oats
        2026-11-20,Lunch,700,22,72,50,Chicken bowl
        2026-11-20,Lunch,700,22,72,50,Duplicate row inside same CSV
        2026-11-21,Dinner,620,18,60,48,Salmon
        """

        let parsed = try MyFitnessPalParser.parse(csv: csv)
        #expect(parsed.rows.count == 4)

        let now = NomNomJSON.parseISO8601("2026-11-27T12:00:00.000Z")!

        // Existing meals:
        // 1. Matches 2026-11-20 Breakfast (without stored fingerprint — matched by computed nutrition!)
        let existingBreakfast = Meal(
            localDate: "2026-11-20",
            eatenAt: now,
            mealType: .breakfast,
            title: "Breakfast",
            captureMethod: .manualDB,
            items: [
                MealEntryItem(
                    displayName: "Oats",
                    servingLabel: "1 bowl",
                    nutrition: NutritionSnapshot(caloriesKcal: 500, proteinG: 35, carbsG: 55, fatG: 15)
                ),
            ],
            createdAt: now,
            updatedAt: now
        )
        // 2. Unrelated existing meal on 2026-11-20 (different dinner)
        let existingSameDayOtherMeal = Meal(
            localDate: "2026-11-20",
            eatenAt: now,
            mealType: .dinner,
            title: "Tacos",
            captureMethod: .photoAI,
            items: [
                MealEntryItem(
                    displayName: "Tacos",
                    servingLabel: "3 tacos",
                    nutrition: NutritionSnapshot(caloriesKcal: 800, proteinG: 40, carbsG: 80, fatG: 35)
                ),
            ],
            createdAt: now,
            updatedAt: now
        )
        // 3. Existing meal on another unaffected date (2026-11-19)
        let existingOtherDate = Meal(
            localDate: "2026-11-19",
            eatenAt: now,
            mealType: .lunch,
            title: "Salad",
            captureMethod: .photoAI,
            createdAt: now,
            updatedAt: now
        )
        // 4. Soft-deleted matching Dinner on 2026-11-21 (should NOT block re-import!)
        let deletedDinner = Meal(
            localDate: "2026-11-21",
            eatenAt: now,
            mealType: .dinner,
            title: "Salmon",
            captureMethod: .importedMFP,
            dedupeFingerprint: parsed.rows[3].fingerprint,
            createdAt: now,
            updatedAt: now,
            deletedAt: now
        )

        let existing = [existingBreakfast, existingSameDayOtherMeal, existingOtherDate, deletedDinner]

        // Policy: .skip
        let skipResult = MyFitnessPalParser.reconcile(
            importedRows: parsed.rows,
            existingMeals: existing,
            policy: .skip,
            timezoneId: "America/Los_Angeles",
            now: now
        )
        // Row 0 (Breakfast) skipped due to existingBreakfast; Row 2 (duplicate Lunch) skipped within CSV.
        // Row 1 (Lunch) + Row 3 (2026-11-21 Dinner, since existing one was soft-deleted) imported.
        #expect(skipResult.importedCount == 2)
        #expect(skipResult.skippedCount == 2)
        #expect(skipResult.replacedCount == 0)
        #expect(skipResult.mealsToInsert.map(\.mealType) == [.lunch, .dinner])
        #expect(skipResult.mealsToInsert.allSatisfy { $0.captureMethod == .importedMFP })

        // Policy: .keepBoth
        let keepBothResult = MyFitnessPalParser.reconcile(
            importedRows: parsed.rows,
            existingMeals: existing,
            policy: .keepBoth,
            now: now
        )
        #expect(keepBothResult.importedCount == 4)
        #expect(keepBothResult.skippedCount == 0)
        #expect(keepBothResult.replacedCount == 0)

        // Policy: .replaceDate
        let replaceResult = MyFitnessPalParser.reconcile(
            importedRows: parsed.rows,
            existingMeals: existing,
            policy: .replaceDate,
            now: now
        )
        #expect(replaceResult.importedCount == 4)
        #expect(replaceResult.skippedCount == 0)
        // Replaces both active meals on 2026-11-20, leaves 2026-11-19 untouched, ignores already-deleted 2026-11-21 meal.
        #expect(Set(replaceResult.mealIdsToDelete) == Set([existingBreakfast.id, existingSameDayOtherMeal.id]))
    }

    @Test("Converts MFP % DV micronutrients to mg while preserving explicit (mg) headers without double conversion")
    func micronutrientDVConversionVsExplicitMg() throws {
        let dvCSV = """
        Date,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g),Calcium,Iron,Vitamin C
        2026-11-20,Breakfast,400,10,50,30,25,50,100
        """
        let dvResult = try MyFitnessPalParser.parse(csv: dvCSV)
        #expect(dvResult.warnings.isEmpty)
        let dvRow = try #require(dvResult.rows.first)
        #expect(dvRow.nutrition.calciumMg == 325.0) // 25 * 13.0
        #expect(dvRow.nutrition.ironMg == 9.0) // 50 * 0.18
        #expect(dvRow.nutrition.vitaminCMg == 90.0) // 100 * 0.9

        let mgCSV = """
        Date,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g),Calcium (mg),Iron (mg),Vitamin C (mg)
        2026-11-20,Breakfast,400,10,50,30,325,9.0,90
        """
        let mgResult = try MyFitnessPalParser.parse(csv: mgCSV)
        #expect(mgResult.warnings.isEmpty)
        let mgRow = try #require(mgResult.rows.first)
        #expect(mgRow.nutrition.calciumMg == 325.0)
        #expect(mgRow.nutrition.ironMg == 9.0)
        #expect(mgRow.nutrition.vitaminCMg == 90.0)
    }

    @Test("Custom MFP meal slots produce distinct fingerprints even when macros are identical")
    func customMealSlotsDoNotCollide() throws {
        let csv = """
        Date,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g)
        2026-11-20,Meal 1,350,10,30,35
        2026-11-20,Meal 4,350,10,30,35
        2026-11-20,Pre-Workout,220,2,30,20
        2026-11-20,Post-Workout,220,2,30,20
        """
        let parsed = try MyFitnessPalParser.parse(csv: csv)
        #expect(parsed.rows.count == 4)
        #expect(Set(parsed.rows.map(\.fingerprint)).count == 4)
        #expect(parsed.rows[0].fingerprint != parsed.rows[1].fingerprint)
        #expect(parsed.rows[2].fingerprint != parsed.rows[3].fingerprint)

        let reconciled = MyFitnessPalParser.reconcile(
            importedRows: parsed.rows,
            existingMeals: [],
            policy: .skip,
            timezoneId: "UTC"
        )
        #expect(reconciled.importedCount == 4)
        #expect(reconciled.skippedCount == 0)

        // Re-importing the exact same CSV skips all 4 cleanly
        let reimport = MyFitnessPalParser.reconcile(
            importedRows: parsed.rows,
            existingMeals: reconciled.mealsToInsert,
            policy: .skip,
            timezoneId: "UTC"
        )
        #expect(reimport.importedCount == 0)
        #expect(reimport.skippedCount == 4)
    }

    @Test("Parses optional Time column to exact :00 timestamps and falls back to :59 assumed intervals when missing")
    func timeColumnAndAssumedIntervalTimestamps() throws {
        let csv = """
        Date,Time,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g)
        2026-11-20,8:15 AM,Breakfast,450,14,50,30
        2026-11-20,12:30 PM,Lunch,650,20,70,45
        2026-11-20,14:05,Snacks,200,6,25,12
        2026-11-20,08:15:45,Pre-Workout,180,2,22,18
        2026-11-20,,Breakfast,400,10,50,28
        2026-11-20,,Lunch,600,18,65,42
        2026-11-20,,Dinner,750,25,75,55
        2026-11-20,,Morning Snack,150,5,18,8
        2026-11-20,,Snacks,190,7,20,10
        2026-11-20,,Meal 5,260,8,28,20
        2026-11-20,not-a-time,Meal 1,300,10,30,22
        """

        let parsed = try MyFitnessPalParser.parse(csv: csv)
        #expect(parsed.rows.count == 11)
        #expect(parsed.warnings.count == 1)
        #expect(parsed.detectedColumns.contains("Time"))

        var calendar = Calendar(identifier: .gregorian)
        let tz = TimeZone(identifier: "America/Los_Angeles")!
        calendar.timeZone = tz

        func hms(_ row: ParsedMyFitnessPalRow) -> (Int, Int, Int) {
            let meal = row.toMeal(timezoneId: tz.identifier)
            let comps = calendar.dateComponents([.hour, .minute, .second], from: meal.eatenAt)
            return (comps.hour ?? -1, comps.minute ?? -1, comps.second ?? -1)
        }

        // Explicit times -> exact clock time with :00 seconds
        #expect(hms(parsed.rows[0]) == (8, 15, 0))
        #expect(hms(parsed.rows[1]) == (12, 30, 0))
        #expect(hms(parsed.rows[2]) == (14, 5, 0))
        #expect(hms(parsed.rows[3]) == (8, 15, 0))

        // Blank times -> nomnom :59 assumed-interval schedule
        #expect(hms(parsed.rows[4]) == (8, 30, 59)) // Breakfast
        #expect(hms(parsed.rows[5]) == (12, 30, 59)) // Lunch
        #expect(hms(parsed.rows[6]) == (18, 30, 59)) // Dinner
        #expect(hms(parsed.rows[7]) == (10, 30, 59)) // Morning Snack
        #expect(hms(parsed.rows[8]) == (15, 30, 59)) // Default Afternoon Snack
        #expect(hms(parsed.rows[9]) == (21, 0, 59)) // Meal 5 -> Evening Snack
        // Invalid time warns and falls back to :59 assumed interval (Meal 1 -> Morning snack)
        #expect(hms(parsed.rows[10]) == (10, 30, 59))
    }

    @Test("Handles M/D/YYYY dates, blank macros, Fibre, kJ conversion, European comma decimals, negative rejection, and detectedColumns")
    func realWorldCSVFormatResilience() throws {
        let csv = """
        Date,Meal,Energy (kJ),Fat (g),Carbohydrates (g),Protein (g),Fibre (g),Cholesterol,Trans Fat,Vitamin A
        1/5/2026,Breakfast,"2,092","14,5","",30,"6,5",120,"0,5",15
        11/20/2026,Lunch,"1.420,5",10,"48,25",25,8,85,0,20
        2/30/2026,Dinner,1500,10,20,30,4,0,0,0
        11/21/2026,Dinner,-500,10,20,30,4,0,0,0
        11/21/2026,Snacks,836.8,5,-2,10,2,0,0,0
        11/21/2026,Late Snack,418.4,2,10,5,-3,0,0,0
        """

        let result = try MyFitnessPalParser.parse(csv: csv)
        #expect(result.rows.count == 3)
        // Warnings: invalid date 2/30/2026, negative calories, negative carbs, negative optional fibre
        #expect(result.warnings.count == 4)
        #expect(result.detectedColumns == [
            "Date", "Meal", "Calories (kJ)", "Protein", "Carbs", "Fat",
            "Fiber", "Trans Fat", "Cholesterol", "Vitamin A",
        ])

        // Row 0: 1/5/2026 -> 2026-01-05, 2,092 kJ / 4.184 = 500 kcal, blank carbs -> 0.0, comma decimals 14,5 & 6,5 & 0,5
        let row0 = result.rows[0]
        #expect(row0.localDate == "2026-01-05")
        #expect(abs(row0.nutrition.caloriesKcal - 500.0) < 0.01)
        #expect(row0.nutrition.fatG == 14.5)
        #expect(row0.nutrition.carbsG == 0.0)
        #expect(row0.nutrition.proteinG == 30.0)
        #expect(row0.nutrition.fiberG == 6.5)
        #expect(row0.nutrition.extraNutrients?["cholesterol_mg"] == 120.0)
        #expect(row0.nutrition.extraNutrients?["trans_fat_g"] == 0.5)
        #expect(row0.nutrition.extraNutrients?["vitamin_a_dv_pct"] == 15.0)

        // Row 1: 11/20/2026 -> 2026-11-20, European thousands+decimal "1.420,5" kJ -> ~339.51 kcal, "48,25" -> 48.25
        let row1 = result.rows[1]
        #expect(row1.localDate == "2026-11-20")
        #expect(abs(row1.nutrition.caloriesKcal - (1420.5 / 4.184)) < 0.01)
        #expect(row1.nutrition.carbsG == 48.25)

        // Row 2: negative optional Fibre omitted with warning while valid meal kept
        let row2 = result.rows[2]
        #expect(row2.localDate == "2026-11-21")
        #expect(abs(row2.nutrition.caloriesKcal - 100.0) < 0.01)
        #expect(row2.nutrition.fiberG == nil)
    }
}
