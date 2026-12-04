import Foundation

// MARK: - BodyMassTrend

/// Summary of recent body-mass measurements read from Apple Health over a rolling window.
public struct BodyMassTrend: Codable, Sendable, Equatable, Hashable {
    public var sampleCount: Int
    public var latestKg: Double
    public var weeklyChangeKg: Double
    public var windowDays: Int

    public init(
        sampleCount: Int,
        latestKg: Double,
        weeklyChangeKg: Double,
        windowDays: Int
    ) {
        self.sampleCount = sampleCount
        self.latestKg = latestKg
        self.weeklyChangeKg = weeklyChangeKg
        self.windowDays = windowDays
    }

    private enum CodingKeys: String, CodingKey {
        case sampleCount = "sample_count"
        case latestKg = "latest_kg"
        case weeklyChangeKg = "weekly_change_kg"
        case windowDays = "window_days"
    }
}

// MARK: - AdaptiveEnergyEstimate

/// Calm, evidence-grounded daily energy estimate derived from 7–28 days of logged intake
/// paired with Apple Health body-mass trend data (7,700 kcal/kg, gently clamped to ±300 kcal/day,
/// with a 1,200 kcal floor and zero judgmental language).
public struct AdaptiveEnergyEstimate: Codable, Sendable, Equatable, Hashable {
    public static let kcalPerKgBodyMass: Double = 7_700.0
    public static let maxDailyAdjustmentKcal: Int = 300
    public static let minimumSuggestedCaloriesKcal: Int = 1_200
    public static let minimumLoggedDays: Int = 7
    public static let maximumWindowDays: Int = 28

    public var suggestedCaloriesKcal: Int
    public var estimatedMaintenanceKcal: Int
    public var currentTargetKcal: Int
    public var deltaFromCurrentTargetKcal: Int
    public var averageDailyIntakeKcal: Double
    public var loggedDaysCount: Int
    public var bodyMassTrend: BodyMassTrend
    public var rationale: String

    public init(
        suggestedCaloriesKcal: Int,
        estimatedMaintenanceKcal: Int,
        currentTargetKcal: Int,
        deltaFromCurrentTargetKcal: Int,
        averageDailyIntakeKcal: Double,
        loggedDaysCount: Int,
        bodyMassTrend: BodyMassTrend,
        rationale: String
    ) {
        self.suggestedCaloriesKcal = suggestedCaloriesKcal
        self.estimatedMaintenanceKcal = estimatedMaintenanceKcal
        self.currentTargetKcal = currentTargetKcal
        self.deltaFromCurrentTargetKcal = deltaFromCurrentTargetKcal
        self.averageDailyIntakeKcal = averageDailyIntakeKcal
        self.loggedDaysCount = loggedDaysCount
        self.bodyMassTrend = bodyMassTrend
        self.rationale = rationale
    }

    private enum CodingKeys: String, CodingKey {
        case suggestedCaloriesKcal = "suggested_calories_kcal"
        case estimatedMaintenanceKcal = "estimated_maintenance_kcal"
        case currentTargetKcal = "current_target_kcal"
        case deltaFromCurrentTargetKcal = "delta_from_current_target_kcal"
        case averageDailyIntakeKcal = "average_daily_intake_kcal"
        case loggedDaysCount = "logged_days_count"
        case bodyMassTrend = "body_mass_trend"
        case rationale
    }

    /// Computes a calm adaptive daily calorie suggestion from individual logged daily calorie totals
    /// (requiring at least 7 logged days and capping to the most recent 28 days) plus a `BodyMassTrend`.
    public static func estimate(
        dailyIntakesKcal: [Double],
        currentTargetKcal: Int,
        bodyMassTrend: BodyMassTrend,
        desiredWeeklyChangeKg: Double = 0.0
    ) -> AdaptiveEnergyEstimate? {
        let validIntakes = dailyIntakesKcal.filter { $0.isFinite && $0 > 0 }
        let windowed = Array(validIntakes.suffix(maximumWindowDays))
        guard windowed.count >= minimumLoggedDays else {
            return nil
        }

        let averageIntake = windowed.reduce(0.0, +) / Double(windowed.count)
        return estimate(
            averageDailyIntakeKcal: averageIntake,
            loggedDaysCount: windowed.count,
            currentTargetKcal: currentTargetKcal,
            bodyMassTrend: bodyMassTrend,
            desiredWeeklyChangeKg: desiredWeeklyChangeKg
        )
    }

    /// Computes a calm adaptive daily calorie suggestion from a pre-averaged 7–28 day intake
    /// and an Apple Health body-mass trend.
    public static func estimate(
        averageDailyIntakeKcal: Double,
        loggedDaysCount: Int,
        currentTargetKcal: Int,
        bodyMassTrend: BodyMassTrend,
        desiredWeeklyChangeKg: Double = 0.0
    ) -> AdaptiveEnergyEstimate? {
        guard loggedDaysCount >= minimumLoggedDays,
              averageDailyIntakeKcal.isFinite,
              averageDailyIntakeKcal > 0,
              bodyMassTrend.sampleCount >= 2,
              bodyMassTrend.windowDays >= minimumLoggedDays,
              bodyMassTrend.latestKg.isFinite,
              bodyMassTrend.latestKg > 0,
              bodyMassTrend.weeklyChangeKg.isFinite,
              desiredWeeklyChangeKg.isFinite
        else {
            return nil
        }

        let clampedDays = min(loggedDaysCount, maximumWindowDays)

        // Energy balance implied by observed body-mass change:
        // Positive weeklyChangeKg means intake exceeded maintenance; negative means intake was below maintenance.
        let dailyEnergyBalanceKcal = (bodyMassTrend.weeklyChangeKg * kcalPerKgBodyMass) / 7.0
        let rawMaintenance = averageDailyIntakeKcal - dailyEnergyBalanceKcal
        let estimatedMaintenance = max(minimumSuggestedCaloriesKcal, Int(rawMaintenance.rounded()))

        let desiredDailyBalanceKcal = (desiredWeeklyChangeKg * kcalPerKgBodyMass) / 7.0
        let rawDesiredCalories = rawMaintenance + desiredDailyBalanceKcal

        // Gently clamp daily adjustment relative to currentTargetKcal within ±300 kcal/day.
        let rawDelta = rawDesiredCalories - Double(currentTargetKcal)
        let maxAdj = Double(maxDailyAdjustmentKcal)
        let clampedDelta = min(maxAdj, max(-maxAdj, rawDelta))
        let nudgedTarget = Int((Double(currentTargetKcal) + clampedDelta).rounded())

        let wasFloored = nudgedTarget < minimumSuggestedCaloriesKcal
        let suggested = max(minimumSuggestedCaloriesKcal, nudgedTarget)
        let actualDelta = suggested - currentTargetKcal

        let rationale = buildRationale(
            loggedDaysCount: clampedDays,
            averageDailyIntakeKcal: averageDailyIntakeKcal,
            bodyMassTrend: bodyMassTrend,
            estimatedMaintenanceKcal: estimatedMaintenance,
            currentTargetKcal: currentTargetKcal,
            suggestedCaloriesKcal: suggested,
            actualDeltaKcal: actualDelta,
            wasFloored: wasFloored
        )

        return AdaptiveEnergyEstimate(
            suggestedCaloriesKcal: suggested,
            estimatedMaintenanceKcal: estimatedMaintenance,
            currentTargetKcal: currentTargetKcal,
            deltaFromCurrentTargetKcal: actualDelta,
            averageDailyIntakeKcal: averageDailyIntakeKcal,
            loggedDaysCount: clampedDays,
            bodyMassTrend: bodyMassTrend,
            rationale: rationale
        )
    }

    private static func buildRationale(
        loggedDaysCount: Int,
        averageDailyIntakeKcal: Double,
        bodyMassTrend: BodyMassTrend,
        estimatedMaintenanceKcal: Int,
        currentTargetKcal: Int,
        suggestedCaloriesKcal: Int,
        actualDeltaKcal: Int,
        wasFloored: Bool
    ) -> String {
        let avgText = CanonicalNumberFormatter.integerRounded(averageDailyIntakeKcal)
        let trendAbs = CanonicalNumberFormatter.fixed2(abs(bodyMassTrend.weeklyChangeKg))
        let trendPhrase: String
        if abs(bodyMassTrend.weeklyChangeKg) < 0.05 {
            trendPhrase = "a steady body-mass trend"
        } else if bodyMassTrend.weeklyChangeKg > 0 {
            trendPhrase = "a +\(trendAbs) kg/wk body-mass trend"
        } else {
            trendPhrase = "a -\(trendAbs) kg/wk body-mass trend"
        }

        if wasFloored {
            return "Based on \(loggedDaysCount) logged days averaging \(avgText) kcal/day and \(trendPhrase), guidance is kept at a sustainable \(minimumSuggestedCaloriesKcal) kcal/day floor."
        }

        if abs(actualDeltaKcal) < 25 {
            return "Based on \(loggedDaysCount) logged days averaging \(avgText) kcal/day and \(trendPhrase), your current \(currentTargetKcal) kcal/day target aligns closely with estimated maintenance (~\(estimatedMaintenanceKcal) kcal/day)."
        }

        let direction = actualDeltaKcal > 0 ? "+\(actualDeltaKcal)" : "\(actualDeltaKcal)"
        return "Based on \(loggedDaysCount) logged days averaging \(avgText) kcal/day and \(trendPhrase), estimated maintenance is ~\(estimatedMaintenanceKcal) kcal/day. A gentle \(direction) kcal/day shift suggests \(suggestedCaloriesKcal) kcal/day."
    }
}
