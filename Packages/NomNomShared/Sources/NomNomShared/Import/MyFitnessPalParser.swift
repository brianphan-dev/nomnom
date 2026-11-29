import Foundation

// MARK: - RFC-4180 CSV Parser

public enum CSVParseError: Error, Sendable, Equatable {
    case unterminatedQuotedField(row: Int)
    case unexpectedCharacterAfterClosingQuote(row: Int)
}

/// Strict RFC-4180 CSV parser supporting quoted fields, embedded commas,
/// escaped double quotes (`""`), embedded newlines, UTF-8 BOM, and CRLF/LF line endings.
public enum RFC4180CSVParser: Sendable {
    public static func parse(_ input: String) throws -> [[String]] {
        let scalars = Array(input.unicodeScalars)
        guard !scalars.isEmpty else { return [] }

        var index = 0
        // Strip leading UTF-8 BOM if present.
        if scalars[0] == "\u{FEFF}" {
            index = 1
        }
        guard index < scalars.count else { return [] }

        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField: [UnicodeScalar] = []
        var inQuotes = false
        var fieldStarted = false

        while index < scalars.count {
            let scalar = scalars[index]

            if inQuotes {
                if scalar == "\"" {
                    if index + 1 < scalars.count, scalars[index + 1] == "\"" {
                        currentField.append("\"")
                        index += 2
                    } else {
                        inQuotes = false
                        index += 1
                        if index < scalars.count {
                            let next = scalars[index]
                            if next != "," && next != "\r" && next != "\n" {
                                throw CSVParseError.unexpectedCharacterAfterClosingQuote(row: rows.count + 1)
                            }
                        }
                    }
                } else {
                    currentField.append(scalar)
                    index += 1
                }
            } else {
                if scalar == "\"" && !fieldStarted {
                    inQuotes = true
                    fieldStarted = true
                    index += 1
                } else if scalar == "," {
                    currentRow.append(String(String.UnicodeScalarView(currentField)))
                    currentField.removeAll(keepingCapacity: true)
                    fieldStarted = false
                    index += 1
                } else if scalar == "\r" || scalar == "\n" {
                    currentRow.append(String(String.UnicodeScalarView(currentField)))
                    rows.append(currentRow)
                    currentField.removeAll(keepingCapacity: true)
                    currentRow.removeAll(keepingCapacity: true)
                    fieldStarted = false
                    if scalar == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" {
                        index += 2
                    } else {
                        index += 1
                    }
                } else {
                    fieldStarted = true
                    currentField.append(scalar)
                    index += 1
                }
            }
        }

        if inQuotes {
            throw CSVParseError.unterminatedQuotedField(row: rows.count + 1)
        }

        if fieldStarted || !currentRow.isEmpty {
            currentRow.append(String(String.UnicodeScalarView(currentField)))
            rows.append(currentRow)
        }

        return rows
    }
}

// MARK: - MyFitnessPal Importer

public enum MyFitnessPalImportError: Error, Sendable, Equatable {
    case emptyCSV
    case missingRequiredColumns([String])
    case csvSyntaxError(CSVParseError)
}

public enum DuplicatePolicy: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case skip = "skip"
    case keepBoth = "keep_both"
    case replaceDate = "replace_date"
}

/// A parsed meal-level summary row from a MyFitnessPal `Nutrition-Summary-*.csv` export.
public struct ParsedMyFitnessPalRow: Codable, Sendable, Equatable, Hashable {
    public var rowNumber: Int
    public var localDate: String
    public var rawMealName: String
    public var rawTime: String?
    public var mealType: MealType
    public var nutrition: NutritionSnapshot
    public var note: String?
    public var fingerprint: String

    public init(
        rowNumber: Int,
        localDate: String,
        rawMealName: String,
        rawTime: String? = nil,
        mealType: MealType,
        nutrition: NutritionSnapshot,
        note: String? = nil,
        fingerprint: String
    ) {
        self.rowNumber = rowNumber
        self.localDate = localDate
        self.rawMealName = rawMealName
        self.rawTime = rawTime
        self.mealType = mealType
        self.nutrition = nutrition
        self.note = note
        self.fingerprint = fingerprint
    }

    private enum CodingKeys: String, CodingKey {
        case rowNumber = "row_number"
        case localDate = "local_date"
        case rawMealName = "raw_meal_name"
        case rawTime = "raw_time"
        case mealType = "meal_type"
        case nutrition
        case note
        case fingerprint
    }

    /// Converts this imported MFP summary row into a domain `Meal` with a single rolled-up item.
    public func toMeal(
        id: UUID = UUID(),
        itemId: UUID = UUID(),
        timezoneId: String = "UTC",
        now: Date = Date()
    ) -> Meal {
        let eatenAt = MyFitnessPalParser.defaultEatenAt(
            localDate: localDate,
            mealType: mealType,
            rawMealName: rawMealName,
            rawTime: rawTime,
            timezoneId: timezoneId
        ) ?? now

        let item = MealEntryItem(
            id: itemId,
            mealId: id,
            displayName: "\(rawMealName) (MyFitnessPal Summary)",
            servingLabel: "1 meal summary",
            quantity: 1.0,
            portionMultiplier: 1.0,
            nutrition: nutrition
        )

        return Meal(
            id: id,
            localDate: localDate,
            eatenAt: eatenAt,
            timezoneId: timezoneId,
            mealType: mealType,
            title: rawMealName,
            notes: note,
            captureMethod: .importedMFP,
            aiStatus: .none,
            dedupeFingerprint: fingerprint,
            items: [item],
            photoIds: [],
            createdAt: now,
            updatedAt: now
        )
    }
}

public struct MyFitnessPalParseResult: Sendable, Equatable {
    public var headers: [String]
    public var detectedColumns: [String]
    public var rows: [ParsedMyFitnessPalRow]
    public var warnings: [String]

    public init(
        headers: [String],
        detectedColumns: [String] = [],
        rows: [ParsedMyFitnessPalRow],
        warnings: [String]
    ) {
        self.headers = headers
        self.detectedColumns = detectedColumns
        self.rows = rows
        self.warnings = warnings
    }
}

public struct MyFitnessPalReconcileResult: Sendable, Equatable {
    public var mealsToInsert: [Meal]
    public var mealIdsToDelete: [UUID]
    public var skippedRows: [ParsedMyFitnessPalRow]

    public var importedCount: Int { mealsToInsert.count }
    public var skippedCount: Int { skippedRows.count }
    public var replacedCount: Int { mealIdsToDelete.count }

    public init(
        mealsToInsert: [Meal],
        mealIdsToDelete: [UUID],
        skippedRows: [ParsedMyFitnessPalRow]
    ) {
        self.mealsToInsert = mealsToInsert
        self.mealIdsToDelete = mealIdsToDelete
        self.skippedRows = skippedRows
    }
}

/// Parser and duplicate-reconciliation engine for MyFitnessPal `Nutrition-Summary-*.csv` files.
public enum MyFitnessPalParser: Sendable {
    private static let kjPerKcal: Double = 4.184
    private static let calciumMgPerDV: Double = 13.0 // FDA 1,300 mg DV
    private static let ironMgPerDV: Double = 0.18 // FDA 18 mg DV
    private static let vitaminCMgPerDV: Double = 0.9 // FDA 90 mg DV
    private static let assumedIntervalSecond: Int = 59

    private struct MicronutrientColumn {
        let index: Int
        let isDailyValuePct: Bool
    }

    private struct ColumnMap {
        let date: Int
        let time: Int?
        let meal: Int
        let calories: Int
        let caloriesIsKilojoules: Bool
        let fat: Int
        let carbs: Int
        let protein: Int
        let fiber: Int?
        let sugar: Int?
        let saturatedFat: Int?
        let polyunsaturatedFat: Int?
        let monounsaturatedFat: Int?
        let transFat: Int?
        let cholesterol: Int?
        let sodium: Int?
        let potassium: Int?
        let calcium: MicronutrientColumn?
        let iron: MicronutrientColumn?
        let vitaminA: Int?
        let vitaminC: MicronutrientColumn?
        let vitaminD: Int?
        let note: Int?
        let detectedColumns: [String]
    }

    private enum MacroCellParseResult {
        case valid(Double)
        case negative
        case invalid
    }

    /// Parses a MyFitnessPal `Nutrition-Summary-*.csv` text payload into structured meal rows.
    public static func parse(csv: String) throws -> MyFitnessPalParseResult {
        let rawRows: [[String]]
        do {
            rawRows = try RFC4180CSVParser.parse(csv)
        } catch let error as CSVParseError {
            throw MyFitnessPalImportError.csvSyntaxError(error)
        }

        // Drop completely blank rows before identifying headers.
        guard let headerRowIndex = rawRows.firstIndex(where: { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }) else {
            throw MyFitnessPalImportError.emptyCSV
        }

        let headers = rawRows[headerRowIndex].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let columnMap = try buildColumnMap(from: headers)

        var parsedRows: [ParsedMyFitnessPalRow] = []
        var warnings: [String] = []

        for idx in (headerRowIndex + 1)..<rawRows.count {
            let row = rawRows[idx]
            let rowNumber = idx + 1 // 1-based line/row index including header

            // Ignore blank spacer lines.
            if row.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                continue
            }

            let rawDate = cell(row, at: columnMap.date)
            guard let normalizedDate = normalizeLocalDate(rawDate) else {
                warnings.append("Row \(rowNumber): skipped invalid date '\(rawDate)'.")
                continue
            }

            let rawMeal = cell(row, at: columnMap.meal)
            guard !rawMeal.isEmpty else {
                warnings.append("Row \(rowNumber): skipped empty meal name.")
                continue
            }

            let rawCaloriesCell = cell(row, at: columnMap.calories)
            guard let rawCalories = parseNumeric(rawCaloriesCell) else {
                warnings.append("Row \(rowNumber): skipped due to non-numeric required macro values.")
                continue
            }
            guard rawCalories >= 0 else {
                warnings.append("Row \(rowNumber): skipped due to negative calories value '\(rawCaloriesCell)'.")
                continue
            }
            let calories = columnMap.caloriesIsKilojoules
                ? (rawCalories / kjPerKcal)
                : rawCalories

            let fatResult = parseRequiredMacro(cell(row, at: columnMap.fat))
            let carbsResult = parseRequiredMacro(cell(row, at: columnMap.carbs))
            let proteinResult = parseRequiredMacro(cell(row, at: columnMap.protein))

            let fat: Double
            let carbs: Double
            let protein: Double
            switch (fatResult, carbsResult, proteinResult) {
            case let (.valid(f), .valid(c), .valid(p)):
                fat = f
                carbs = c
                protein = p
            case (.negative, _, _), (_, .negative, _), (_, _, .negative):
                warnings.append("Row \(rowNumber): skipped due to negative required macro values.")
                continue
            default:
                warnings.append("Row \(rowNumber): skipped due to non-numeric required macro values.")
                continue
            }

            let fiber = parseOptionalNutrient(row, at: columnMap.fiber, label: "Fiber", rowNumber: rowNumber, warnings: &warnings)
            let sugar = parseOptionalNutrient(row, at: columnMap.sugar, label: "Sugar", rowNumber: rowNumber, warnings: &warnings)
            let saturatedFat = parseOptionalNutrient(row, at: columnMap.saturatedFat, label: "Saturated Fat", rowNumber: rowNumber, warnings: &warnings)
            let sodium = parseOptionalNutrient(row, at: columnMap.sodium, label: "Sodium", rowNumber: rowNumber, warnings: &warnings)
            let potassium = parseOptionalNutrient(row, at: columnMap.potassium, label: "Potassium", rowNumber: rowNumber, warnings: &warnings)
            let vitaminD = parseOptionalNutrient(row, at: columnMap.vitaminD, label: "Vitamin D", rowNumber: rowNumber, warnings: &warnings)

            let calciumMg = parseMicronutrientMg(
                row,
                column: columnMap.calcium,
                mgPerDV: calciumMgPerDV,
                label: "Calcium",
                rowNumber: rowNumber,
                warnings: &warnings
            )
            let ironMg = parseMicronutrientMg(
                row,
                column: columnMap.iron,
                mgPerDV: ironMgPerDV,
                label: "Iron",
                rowNumber: rowNumber,
                warnings: &warnings
            )
            let vitaminCMg = parseMicronutrientMg(
                row,
                column: columnMap.vitaminC,
                mgPerDV: vitaminCMgPerDV,
                label: "Vitamin C",
                rowNumber: rowNumber,
                warnings: &warnings
            )

            var extraNutrients: [String: Double] = [:]
            if let polyFat = parseOptionalNutrient(row, at: columnMap.polyunsaturatedFat, label: "Polyunsaturated Fat", rowNumber: rowNumber, warnings: &warnings) {
                extraNutrients["polyunsaturated_fat_g"] = polyFat
            }
            if let monoFat = parseOptionalNutrient(row, at: columnMap.monounsaturatedFat, label: "Monounsaturated Fat", rowNumber: rowNumber, warnings: &warnings) {
                extraNutrients["monounsaturated_fat_g"] = monoFat
            }
            if let transFat = parseOptionalNutrient(row, at: columnMap.transFat, label: "Trans Fat", rowNumber: rowNumber, warnings: &warnings) {
                extraNutrients["trans_fat_g"] = transFat
            }
            if let cholesterol = parseOptionalNutrient(row, at: columnMap.cholesterol, label: "Cholesterol", rowNumber: rowNumber, warnings: &warnings) {
                extraNutrients["cholesterol_mg"] = cholesterol
            }
            if let vitaminA = parseOptionalNutrient(row, at: columnMap.vitaminA, label: "Vitamin A", rowNumber: rowNumber, warnings: &warnings) {
                extraNutrients["vitamin_a_dv_pct"] = vitaminA
            }

            let nutrition = NutritionSnapshot(
                caloriesKcal: calories,
                proteinG: protein,
                carbsG: carbs,
                fatG: fat,
                fiberG: fiber,
                sugarG: sugar,
                saturatedFatG: saturatedFat,
                sodiumMg: sodium,
                potassiumMg: potassium,
                calciumMg: calciumMg,
                ironMg: ironMg,
                vitaminCMg: vitaminCMg,
                vitaminDMcg: vitaminD,
                extraNutrients: extraNutrients.isEmpty ? nil : extraNutrients
            )

            var parsedRawTime: String? = nil
            if let timeIndex = columnMap.time {
                let rawTimeCell = cell(row, at: timeIndex)
                if !rawTimeCell.isEmpty {
                    if parseTimeOfDay(rawTimeCell) != nil {
                        parsedRawTime = rawTimeCell
                    } else {
                        warnings.append("Row \(rowNumber): ignored invalid time '\(rawTimeCell)'; using assumed meal time.")
                    }
                }
            }

            let rawNote = columnMap.note.map { cell(row, at: $0) }
            let normalizedNote: String? = rawNote.flatMap { $0.isEmpty ? nil : $0 }
            let mealType = mapMealType(rawMeal)
            let dedupeHash = fingerprint(
                localDate: normalizedDate,
                mealType: mealType,
                rawMealName: rawMeal,
                nutrition: nutrition
            )

            parsedRows.append(
                ParsedMyFitnessPalRow(
                    rowNumber: rowNumber,
                    localDate: normalizedDate,
                    rawMealName: rawMeal,
                    rawTime: parsedRawTime,
                    mealType: mealType,
                    nutrition: nutrition,
                    note: normalizedNote,
                    fingerprint: dedupeHash
                )
            )
        }

        return MyFitnessPalParseResult(
            headers: headers,
            detectedColumns: columnMap.detectedColumns,
            rows: parsedRows,
            warnings: warnings
        )
    }

    /// Computes deterministic SHA-256 deduplication fingerprint including normalized meal slot name:
    /// `PureSHA256.hex("mfp|\(date)|\(mealType)|\(normalizedMealName)|\(kcal)|\(p)|\(c)|\(f)")`
    public static func fingerprint(
        localDate: String,
        mealType: MealType,
        rawMealName: String? = nil,
        caloriesKcal: Double,
        proteinG: Double,
        carbsG: Double,
        fatG: Double
    ) -> String {
        let normalizedName = (rawMealName ?? mealType.rawValue)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let slotKey = normalizedName.isEmpty ? mealType.rawValue : normalizedName
        let kcal = CanonicalNumberFormatter.fixed1(caloriesKcal)
        let p = CanonicalNumberFormatter.fixed1(proteinG)
        let c = CanonicalNumberFormatter.fixed1(carbsG)
        let f = CanonicalNumberFormatter.fixed1(fatG)
        return PureSHA256.hex("mfp|\(localDate)|\(mealType.rawValue)|\(slotKey)|\(kcal)|\(p)|\(c)|\(f)")
    }

    public static func fingerprint(
        localDate: String,
        mealType: MealType,
        rawMealName: String? = nil,
        nutrition: NutritionSnapshot
    ) -> String {
        fingerprint(
            localDate: localDate,
            mealType: mealType,
            rawMealName: rawMealName,
            caloriesKcal: nutrition.caloriesKcal,
            proteinG: nutrition.proteinG,
            carbsG: nutrition.carbsG,
            fatG: nutrition.fatG
        )
    }

    /// Reconciles parsed MFP rows against existing diary meals under the requested `DuplicatePolicy`.
    public static func reconcile(
        importedRows: [ParsedMyFitnessPalRow],
        existingMeals: [Meal],
        policy: DuplicatePolicy,
        timezoneId: String = "UTC",
        now: Date = Date()
    ) -> MyFitnessPalReconcileResult {
        let activeExisting = existingMeals.filter { !$0.isDeleted }

        switch policy {
        case .skip:
            var seenFingerprints = Set<String>()
            for meal in activeExisting {
                if let stored = meal.dedupeFingerprint {
                    seenFingerprints.insert(stored)
                }
                seenFingerprints.insert(
                    fingerprint(
                        localDate: meal.localDate,
                        mealType: meal.mealType,
                        rawMealName: meal.title,
                        nutrition: meal.totalNutrition
                    )
                )
            }

            var toInsert: [Meal] = []
            var skipped: [ParsedMyFitnessPalRow] = []
            for row in importedRows {
                if seenFingerprints.contains(row.fingerprint) {
                    skipped.append(row)
                } else {
                    seenFingerprints.insert(row.fingerprint)
                    toInsert.append(row.toMeal(timezoneId: timezoneId, now: now))
                }
            }
            return MyFitnessPalReconcileResult(
                mealsToInsert: toInsert,
                mealIdsToDelete: [],
                skippedRows: skipped
            )

        case .keepBoth:
            let toInsert = importedRows.map { $0.toMeal(timezoneId: timezoneId, now: now) }
            return MyFitnessPalReconcileResult(
                mealsToInsert: toInsert,
                mealIdsToDelete: [],
                skippedRows: []
            )

        case .replaceDate:
            let importedDates = Set(importedRows.map(\.localDate))
            let idsToDelete = activeExisting
                .filter { importedDates.contains($0.localDate) }
                .map(\.id)
            let toInsert = importedRows.map { $0.toMeal(timezoneId: timezoneId, now: now) }
            return MyFitnessPalReconcileResult(
                mealsToInsert: toInsert,
                mealIdsToDelete: idsToDelete,
                skippedRows: []
            )
        }
    }

    // MARK: - Helpers

    public static func mapMealType(_ rawMealName: String) -> MealType {
        switch rawMealName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "breakfast":
            return .breakfast
        case "lunch":
            return .lunch
        case "dinner":
            return .dinner
        case "snack", "snacks":
            return .snack
        default:
            return .snack
        }
    }

    /// Parses optional MFP `Time` values such as `"8:15 AM"`, `"12:30 PM"`, `"14:05"`, `"08:15:00"`.
    internal static func parseTimeOfDay(_ raw: String) -> (hour: Int, minute: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lowered = trimmed.lowercased()
        let meridiem: Bool? // true = PM, false = AM, nil = 24-hour
        let timePortion: String
        if lowered.hasSuffix("a.m.") {
            meridiem = false
            timePortion = String(lowered.dropLast(4)).trimmingCharacters(in: .whitespaces)
        } else if lowered.hasSuffix("p.m.") {
            meridiem = true
            timePortion = String(lowered.dropLast(4)).trimmingCharacters(in: .whitespaces)
        } else if lowered.hasSuffix("am") {
            meridiem = false
            timePortion = String(lowered.dropLast(2)).trimmingCharacters(in: .whitespaces)
        } else if lowered.hasSuffix("pm") {
            meridiem = true
            timePortion = String(lowered.dropLast(2)).trimmingCharacters(in: .whitespaces)
        } else {
            meridiem = nil
            timePortion = lowered
        }

        guard !timePortion.isEmpty else { return nil }
        let parts = timePortion.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }) else {
            return nil
        }

        let rawHour: Int
        let minute: Int
        switch parts.count {
        case 1:
            guard meridiem != nil, let h = Int(parts[0]) else { return nil }
            rawHour = h
            minute = 0
        case 2:
            guard let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
            rawHour = h
            minute = m
        case 3:
            guard let h = Int(parts[0]),
                  let m = Int(parts[1]),
                  let s = Int(parts[2]),
                  (0...59).contains(s)
            else {
                return nil
            }
            rawHour = h
            minute = m
        default:
            return nil
        }

        guard (0...59).contains(minute) else { return nil }

        if let isPM = meridiem {
            guard (1...12).contains(rawHour) else { return nil }
            let hour24 = (rawHour % 12) + (isPM ? 12 : 0)
            return (hour24, minute)
        } else {
            guard (0...23).contains(rawHour) else { return nil }
            return (rawHour, minute)
        }
    }

    internal static func defaultEatenAt(
        localDate: String,
        mealType: MealType,
        rawMealName: String = "",
        rawTime: String? = nil,
        timezoneId: String
    ) -> Date? {
        let parts = localDate.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2])
        else {
            return nil
        }

        let hour: Int
        let minute: Int
        let second: Int

        if let rawTime, let parsed = parseTimeOfDay(rawTime) {
            hour = parsed.hour
            minute = parsed.minute
            second = 0
        } else {
            second = assumedIntervalSecond
            switch mealType {
            case .breakfast:
                (hour, minute) = (8, 30)
            case .lunch:
                (hour, minute) = (12, 30)
            case .dinner:
                (hour, minute) = (18, 30)
            case .snack:
                (hour, minute) = assumedSnackHourMinute(for: rawMealName)
            }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timezoneId) ?? TimeZone(secondsFromGMT: 0)!
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return calendar.date(from: components)
    }

    private static func assumedSnackHourMinute(for rawMealName: String) -> (Int, Int) {
        let normalized = rawMealName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if normalized.contains("morning")
            || normalized.contains("am snack")
            || normalized.contains("pre-breakfast")
            || matchesMealSlotNumber(normalized, numbers: [1])
        {
            return (10, 30)
        }

        if normalized.contains("evening")
            || normalized.contains("late")
            || normalized.contains("night")
            || normalized.contains("bedtime")
            || normalized.contains("pm snack")
            || normalized.contains("post-dinner")
            || matchesMealSlotNumber(normalized, numbers: [5, 6])
        {
            return (21, 0)
        }

        return (15, 30)
    }

    private static func matchesMealSlotNumber(_ lowered: String, numbers: Set<Int>) -> Bool {
        let tokens = lowered
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        for idx in tokens.indices {
            let token = tokens[idx]
            if token == "meal", idx + 1 < tokens.count, let num = Int(tokens[idx + 1]), numbers.contains(num) {
                return true
            }
            if token.hasPrefix("meal"), token.count > 4, let num = Int(token.dropFirst(4)), numbers.contains(num) {
                return true
            }
        }
        return false
    }

    private static func buildColumnMap(from headers: [String]) throws -> ColumnMap {
        var lookup: [String: Int] = [:]
        for (idx, header) in headers.enumerated() {
            let normalized = header
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if lookup[normalized] == nil {
                lookup[normalized] = idx
            }
        }

        func find(_ aliases: [String]) -> (index: Int, matchedAlias: String)? {
            for alias in aliases {
                if let index = lookup[alias] {
                    return (index, alias)
                }
            }
            return nil
        }

        func findIndex(_ aliases: [String]) -> Int? {
            find(aliases)?.index
        }

        func findMicronutrient(_ aliases: [String]) -> MicronutrientColumn? {
            guard let match = find(aliases) else { return nil }
            let isDailyValuePct = !match.matchedAlias.contains("(mg)")
            return MicronutrientColumn(index: match.index, isDailyValuePct: isDailyValuePct)
        }

        let dateIdx = findIndex(["date"])
        let timeIdx = findIndex(["time", "meal time"])
        let mealIdx = findIndex(["meal"])

        let kcalMatch = find(["calories", "calories (kcal)", "energy (kcal)"])
        let kjMatch = kcalMatch == nil
            ? find(["kilojoules", "energy (kj)", "calories (kj)", "kilojoules (kj)"])
            : nil
        let caloriesIdx = kcalMatch?.index ?? kjMatch?.index
        let caloriesIsKilojoules = kcalMatch == nil && kjMatch != nil

        let fatIdx = findIndex(["fat (g)", "fat"])
        let carbsIdx = findIndex(["carbohydrates (g)", "carbohydrates", "carbs (g)", "carbs"])
        let proteinIdx = findIndex(["protein (g)", "protein"])

        var missing: [String] = []
        if dateIdx == nil { missing.append("Date") }
        if mealIdx == nil { missing.append("Meal") }
        if caloriesIdx == nil { missing.append("Calories") }
        if fatIdx == nil { missing.append("Fat (g)") }
        if carbsIdx == nil { missing.append("Carbohydrates (g)") }
        if proteinIdx == nil { missing.append("Protein (g)") }

        guard missing.isEmpty,
              let date = dateIdx,
              let meal = mealIdx,
              let calories = caloriesIdx,
              let fat = fatIdx,
              let carbs = carbsIdx,
              let protein = proteinIdx
        else {
            throw MyFitnessPalImportError.missingRequiredColumns(missing)
        }

        let fiberIdx = findIndex([
            "fiber (g)", "fiber", "fibre (g)", "fibre",
            "dietary fiber (g)", "dietary fiber", "dietary fibre (g)", "dietary fibre",
        ])
        let sugarIdx = findIndex(["sugar (g)", "sugar", "sugars (g)", "sugars"])
        let satFatIdx = findIndex(["saturated fat (g)", "saturated fat"])
        let polyFatIdx = findIndex(["polyunsaturated fat (g)", "polyunsaturated fat"])
        let monoFatIdx = findIndex(["monounsaturated fat (g)", "monounsaturated fat"])
        let transFatIdx = findIndex(["trans fat (g)", "trans fat"])
        let cholesterolIdx = findIndex(["cholesterol (mg)", "cholesterol"])
        let sodiumIdx = findIndex(["sodium (mg)", "sodium"])
        let potassiumIdx = findIndex(["potassium (mg)", "potassium"])
        let calciumCol = findMicronutrient(["calcium (mg)", "calcium", "calcium (%)", "calcium (% dv)"])
        let ironCol = findMicronutrient(["iron (mg)", "iron", "iron (%)", "iron (% dv)"])
        let vitaminAIdx = findIndex(["vitamin a", "vitamin a (%)", "vitamin a (% dv)"])
        let vitaminCCol = findMicronutrient(["vitamin c (mg)", "vitamin c", "vitamin c (%)", "vitamin c (% dv)"])
        let vitaminDIdx = findIndex(["vitamin d (mcg)", "vitamin d"])
        let noteIdx = findIndex(["note", "notes"])

        var detected: [String] = ["Date"]
        if timeIdx != nil { detected.append("Time") }
        detected.append("Meal")
        detected.append(caloriesIsKilojoules ? "Calories (kJ)" : "Calories")
        detected.append("Protein")
        detected.append("Carbs")
        detected.append("Fat")
        if fiberIdx != nil { detected.append("Fiber") }
        if sugarIdx != nil { detected.append("Sugar") }
        if satFatIdx != nil { detected.append("Saturated Fat") }
        if polyFatIdx != nil { detected.append("Polyunsaturated Fat") }
        if monoFatIdx != nil { detected.append("Monounsaturated Fat") }
        if transFatIdx != nil { detected.append("Trans Fat") }
        if cholesterolIdx != nil { detected.append("Cholesterol") }
        if sodiumIdx != nil { detected.append("Sodium") }
        if potassiumIdx != nil { detected.append("Potassium") }
        if calciumCol != nil { detected.append("Calcium") }
        if ironCol != nil { detected.append("Iron") }
        if vitaminAIdx != nil { detected.append("Vitamin A") }
        if vitaminCCol != nil { detected.append("Vitamin C") }
        if vitaminDIdx != nil { detected.append("Vitamin D") }
        if noteIdx != nil { detected.append("Note") }

        return ColumnMap(
            date: date,
            time: timeIdx,
            meal: meal,
            calories: calories,
            caloriesIsKilojoules: caloriesIsKilojoules,
            fat: fat,
            carbs: carbs,
            protein: protein,
            fiber: fiberIdx,
            sugar: sugarIdx,
            saturatedFat: satFatIdx,
            polyunsaturatedFat: polyFatIdx,
            monounsaturatedFat: monoFatIdx,
            transFat: transFatIdx,
            cholesterol: cholesterolIdx,
            sodium: sodiumIdx,
            potassium: potassiumIdx,
            calcium: calciumCol,
            iron: ironCol,
            vitaminA: vitaminAIdx,
            vitaminC: vitaminCCol,
            vitaminD: vitaminDIdx,
            note: noteIdx,
            detectedColumns: detected
        )
    }

    private static func cell(_ row: [String], at index: Int) -> String {
        guard index >= 0 && index < row.count else { return "" }
        return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseRequiredMacro(_ raw: String) -> MacroCellParseResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .valid(0.0)
        }
        guard let value = parseNumeric(trimmed) else {
            return .invalid
        }
        if value < 0 {
            return .negative
        }
        return .valid(value)
    }

    private static func parseOptionalNutrient(
        _ row: [String],
        at index: Int?,
        label: String,
        rowNumber: Int,
        warnings: inout [String]
    ) -> Double? {
        guard let index else { return nil }
        let raw = cell(row, at: index)
        guard !raw.isEmpty else { return nil }
        guard let value = parseNumeric(raw) else {
            warnings.append("Row \(rowNumber): ignored non-numeric value '\(raw)' for \(label).")
            return nil
        }
        guard value >= 0 else {
            warnings.append("Row \(rowNumber): ignored negative value '\(raw)' for \(label).")
            return nil
        }
        return value
    }

    private static func parseMicronutrientMg(
        _ row: [String],
        column: MicronutrientColumn?,
        mgPerDV: Double,
        label: String,
        rowNumber: Int,
        warnings: inout [String]
    ) -> Double? {
        guard let column else { return nil }
        guard let value = parseOptionalNutrient(
            row,
            at: column.index,
            label: label,
            rowNumber: rowNumber,
            warnings: &warnings
        ) else {
            return nil
        }
        if column.isDailyValuePct {
            return ((value * mgPerDV) * 10_000.0).rounded() / 10_000.0
        }
        return value
    }

    /// Parses decimal and thousands-grouped numbers safely across US/UK and European CSV exports:
    /// - `"485,5"` / `"12,35"` -> `485.5` / `12.35` (single comma followed by 1–2 digits, no `.`)
    /// - `"1,420"` / `"1,234,567"` -> `1420.0` / `1234567.0` (comma followed by 3-digit groups)
    /// - `"1,020.0"` -> `1020.0` (US thousands comma + dot decimal)
    /// - `"1.420,5"` -> `1420.5` (European thousands dot + comma decimal)
    internal static func parseNumeric(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var signPrefix = ""
        var body = trimmed[...]
        if let first = body.first, first == "-" || first == "+" {
            signPrefix = String(first)
            body = body.dropFirst()
        }
        guard !body.isEmpty else { return nil }

        let normalizedBody: String
        let hasComma = body.contains(",")
        let hasDot = body.contains(".")

        if hasComma && hasDot {
            guard let lastComma = body.lastIndex(of: ","),
                  let lastDot = body.lastIndex(of: ".")
            else {
                return nil
            }
            if lastComma > lastDot {
                // European format e.g. "1.420,5" or "1.234.567,89"
                let commaParts = body.split(separator: ",", omittingEmptySubsequences: false)
                guard commaParts.count == 2,
                      (1...2).contains(commaParts[1].count),
                      commaParts[1].allSatisfy(\.isASCIIDigit)
                else {
                    return nil
                }
                let dotGroups = commaParts[0].split(separator: ".", omittingEmptySubsequences: false)
                guard dotGroups.count >= 2,
                      !dotGroups[0].isEmpty,
                      dotGroups[0].allSatisfy(\.isASCIIDigit),
                      dotGroups.dropFirst().allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isASCIIDigit) })
                else {
                    return nil
                }
                normalizedBody = dotGroups.joined() + "." + commaParts[1]
            } else {
                // US/UK format e.g. "1,020.0" or "1,234,567.89"
                let dotParts = body.split(separator: ".", omittingEmptySubsequences: false)
                guard dotParts.count == 2,
                      !dotParts[1].isEmpty,
                      dotParts[1].allSatisfy(\.isASCIIDigit)
                else {
                    return nil
                }
                let commaGroups = dotParts[0].split(separator: ",", omittingEmptySubsequences: false)
                guard commaGroups.count >= 2,
                      !commaGroups[0].isEmpty,
                      commaGroups[0].allSatisfy(\.isASCIIDigit),
                      commaGroups.dropFirst().allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isASCIIDigit) })
                else {
                    return nil
                }
                normalizedBody = commaGroups.joined() + "." + dotParts[1]
            }
        } else if hasComma {
            let parts = body.split(separator: ",", omittingEmptySubsequences: false)
            if parts.count == 2 {
                guard parts[0].allSatisfy(\.isASCIIDigit),
                      parts[1].allSatisfy(\.isASCIIDigit),
                      !parts[1].isEmpty
                else {
                    return nil
                }
                if (1...2).contains(parts[1].count) {
                    // Single comma followed by 1–2 digits: European decimal separator ("485,5")
                    let intPart = parts[0].isEmpty ? "0" : String(parts[0])
                    normalizedBody = "\(intPart).\(parts[1])"
                } else if parts[1].count == 3 && !parts[0].isEmpty {
                    // Single comma followed by 3 digits: thousands separator ("1,420")
                    normalizedBody = "\(parts[0])\(parts[1])"
                } else {
                    return nil
                }
            } else {
                // Multiple commas: must all be 3-digit thousands groups ("1,234,567")
                guard !parts[0].isEmpty,
                      parts[0].allSatisfy(\.isASCIIDigit),
                      parts.dropFirst().allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isASCIIDigit) })
                else {
                    return nil
                }
                normalizedBody = parts.joined()
            }
        } else {
            // Plain integer or dot-decimal number
            let dotParts = body.split(separator: ".", omittingEmptySubsequences: false)
            guard dotParts.count <= 2,
                  dotParts.allSatisfy({ $0.allSatisfy(\.isASCIIDigit) }),
                  dotParts.contains(where: { !$0.isEmpty })
            else {
                return nil
            }
            normalizedBody = String(body)
        }

        guard let value = Double(signPrefix + normalizedBody), value.isFinite else {
            return nil
        }
        return value
    }

    /// Accepts `YYYY-MM-DD` as well as Excel/Numbers-reformatted `M/D/YYYY` and `MM/DD/YYYY`,
    /// validating Gregorian calendar correctness and normalizing to `YYYY-MM-DD`.
    internal static func normalizeLocalDate(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        let year: Int
        let month: Int
        let day: Int

        if value.contains("-") {
            let bytes = Array(value.utf8)
            guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }
            let parts = value.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3,
                  parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                  parts.allSatisfy({ $0.allSatisfy(\.isASCIIDigit) }),
                  let y = Int(parts[0]),
                  let m = Int(parts[1]),
                  let d = Int(parts[2])
            else {
                return nil
            }
            year = y
            month = m
            day = d
        } else if value.contains("/") {
            let parts = value.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3,
                  (1...2).contains(parts[0].count),
                  (1...2).contains(parts[1].count),
                  parts[2].count == 4,
                  parts.allSatisfy({ $0.allSatisfy(\.isASCIIDigit) }),
                  let m = Int(parts[0]),
                  let d = Int(parts[1]),
                  let y = Int(parts[2])
            else {
                return nil
            }
            year = y
            month = m
            day = d
        } else {
            return nil
        }

        guard (1000...9999).contains(year),
              (1...12).contains(month),
              (1...31).contains(day)
        else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else { return nil }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        guard roundTrip.year == year && roundTrip.month == month && roundTrip.day == day else {
            return nil
        }

        let monthStr = month < 10 ? "0\(month)" : "\(month)"
        let dayStr = day < 10 ? "0\(day)" : "\(day)"
        return "\(year)-\(monthStr)-\(dayStr)"
    }
}

private extension Character {
    var isASCIIDigit: Bool {
        guard let ascii = asciiValue else { return false }
        return ascii >= 48 && ascii <= 57
    }
}
