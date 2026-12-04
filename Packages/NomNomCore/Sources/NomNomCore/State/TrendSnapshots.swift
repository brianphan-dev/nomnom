import Foundation
import NomNomShared

/// Aggregated calendar-month nutrition trend snapshot computed off the main actor.
public struct MonthTrendSnapshot: Sendable, Equatable {
    public var year: Int
    public var month: Int
    /// All calendar days `1...daysInMonth` in chronological order.
    public var days: [DayCaloriePoint]
    /// Number of days in the month with at least one completed (non-deleted, non-pending) meal.
    public var loggedDayCount: Int
    /// Total number of completed (non-deleted, non-pending) meals in the month.
    public var totalMealCount: Int
    /// Daily average across `loggedDayCount` completed days, or `.zero` if `loggedDayCount == 0`.
    public var averageDailyNutrition: NutritionSnapshot
    /// Non-deleted meals in that month with at least one photo, sorted newest `eatenAt` first, then `createdAt` desc.
    public var photoMeals: [Meal]

    public init(
        year: Int,
        month: Int,
        days: [DayCaloriePoint],
        loggedDayCount: Int,
        totalMealCount: Int,
        averageDailyNutrition: NutritionSnapshot,
        photoMeals: [Meal]
    ) {
        self.year = year
        self.month = month
        self.days = days
        self.loggedDayCount = loggedDayCount
        self.totalMealCount = totalMealCount
        self.averageDailyNutrition = averageDailyNutrition
        self.photoMeals = photoMeals
    }
}

/// Aggregated monthly daily-average point powering the Year trend bar chart.
public struct MonthCaloriePoint: Sendable, Equatable, Identifiable {
    public var id: String {
        String(format: "%04d-%02d", year, month)
    }

    public var year: Int
    public var month: Int
    /// Start of day on the 1st of this month in the aggregation `TimeZone`.
    public var date: Date
    /// Daily average calories across logged completed days in this month (`0` if none).
    public var averageCaloriesKcal: Double
    /// Daily average protein (g) across logged completed days in this month (`0` if none).
    public var averageProteinG: Double
    /// Daily average carbs (g) across logged completed days in this month (`0` if none).
    public var averageCarbsG: Double
    /// Daily average fat (g) across logged completed days in this month (`0` if none).
    public var averageFatG: Double
    /// Number of distinct logged completed days in this month.
    public var loggedDayCount: Int
    /// Total calendar days in this month (e.g., 29 for Feb 2024, 28 for Feb 2025).
    public var daysInMonth: Int
    /// Total completed (non-deleted, non-pending) meals in this month.
    public var mealCount: Int

    public init(
        year: Int,
        month: Int,
        date: Date,
        averageCaloriesKcal: Double,
        averageProteinG: Double,
        averageCarbsG: Double,
        averageFatG: Double,
        loggedDayCount: Int,
        daysInMonth: Int,
        mealCount: Int
    ) {
        self.year = year
        self.month = month
        self.date = date
        self.averageCaloriesKcal = averageCaloriesKcal
        self.averageProteinG = averageProteinG
        self.averageCarbsG = averageCarbsG
        self.averageFatG = averageFatG
        self.loggedDayCount = loggedDayCount
        self.daysInMonth = daysInMonth
        self.mealCount = mealCount
    }
}

/// Aggregated calendar-year nutrition trend snapshot computed off the main actor.
public struct YearTrendSnapshot: Sendable, Equatable {
    public var year: Int
    /// Always 12 monthly points covering months `1...12` in chronological order.
    public var months: [MonthCaloriePoint]
    /// Total distinct logged completed days across the entire calendar year.
    public var loggedDayCount: Int
    /// Total completed (non-deleted, non-pending) meals across the entire calendar year.
    public var totalMealCount: Int
    /// True day-weighted daily average across all `loggedDayCount` completed days in that year, or `.zero` if none.
    public var averageDailyNutrition: NutritionSnapshot

    public init(
        year: Int,
        months: [MonthCaloriePoint],
        loggedDayCount: Int,
        totalMealCount: Int,
        averageDailyNutrition: NutritionSnapshot
    ) {
        self.year = year
        self.months = months
        self.loggedDayCount = loggedDayCount
        self.totalMealCount = totalMealCount
        self.averageDailyNutrition = averageDailyNutrition
    }
}

internal extension NutritionSnapshot {
    /// Divides every macro, optional micronutrient, and extra nutrient by `divisor`,
    /// returning `.zero` when `divisor` is non-positive or non-finite.
    func divided(by divisor: Double) -> NutritionSnapshot {
        guard divisor.isFinite, divisor > 0 else {
            return .zero
        }
        return NutritionSnapshot(
            caloriesKcal: caloriesKcal / divisor,
            proteinG: proteinG / divisor,
            carbsG: carbsG / divisor,
            fatG: fatG / divisor,
            fiberG: fiberG.map { $0 / divisor },
            sugarG: sugarG.map { $0 / divisor },
            saturatedFatG: saturatedFatG.map { $0 / divisor },
            sodiumMg: sodiumMg.map { $0 / divisor },
            potassiumMg: potassiumMg.map { $0 / divisor },
            calciumMg: calciumMg.map { $0 / divisor },
            ironMg: ironMg.map { $0 / divisor },
            vitaminCMg: vitaminCMg.map { $0 / divisor },
            vitaminDMcg: vitaminDMcg.map { $0 / divisor },
            extraNutrients: extraNutrients?.mapValues { $0 / divisor }
        )
    }
}
