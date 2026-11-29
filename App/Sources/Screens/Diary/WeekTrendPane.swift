import Foundation
import SwiftUI
import NomNomCore
import NomNomDesignSystem
import NomNomShared

public struct WeekTrendPane: View {
    public let store: NomNomAppStore
    public let onSelectMeal: (Meal) -> Void
    public let onClose: (() -> Void)?

    @State private var weekPhotoEntries: [WeekPhotoEntry] = []
    @State private var attemptedCloudPhotoIds: Set<UUID> = []
    @State private var appliedSuggestedKcal: Int?

    public init(
        store: NomNomAppStore,
        onSelectMeal: @escaping (Meal) -> Void = { _ in },
        onClose: (() -> Void)? = nil
    ) {
        self.store = store
        self.onSelectMeal = onSelectMeal
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            NNNavBar(
                largeTitle: "This week",
                subtitle: dateRangeSubtitle,
                trailing: {
                    if let onClose {
                        NNIconButton(
                            icon: .close,
                            label: "Close",
                            variant: .filled,
                            size: 36,
                            iconSize: 16,
                            weight: .bold,
                            action: onClose
                        )
                    }
                }
            )
            .padding(.top, NNSpacing.s2)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    NNWeekTrend(
                        dateRange: dateRangeSubtitle,
                        days: weekDayPoints,
                        targetKcal: Double(store.targets.caloriesKcal),
                        averageProtein: NNMacroProgress(
                            value: macroAverages.protein,
                            target: Double(store.targets.proteinG)
                        ),
                        averageCarbs: NNMacroProgress(
                            value: macroAverages.carbs,
                            target: Double(store.targets.carbsG)
                        ),
                        averageFat: NNMacroProgress(
                            value: macroAverages.fat,
                            target: Double(store.targets.fatG)
                        ),
                        showHeader: false,
                        helperNote: onClose == nil
                            ? "Tap a meal on the left to see its breakdown here."
                            : nil
                    )

                    if !weekPhotoEntries.isEmpty {
                        visualDiarySection
                    }

                    weeklyNutrientsSection

                    adaptiveEnergySection
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s4)
                .padding(.bottom, NNSpacing.s8)
            }
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .task(id: weekPhotoSignature) {
            await loadWeekPhotos()
        }
        .onChange(of: store.isOffline) { wasOffline, isOffline in
            if wasOffline && !isOffline {
                attemptedCloudPhotoIds.removeAll()
            }
        }
        .task(id: adaptiveRefreshKey) {
            await store.refreshAdaptiveEnergyEstimate()
        }
    }

    // MARK: - Visual Diary Strip

    private var visualDiarySection: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Visual diary")
                    .nnOverlineStyle()
                Spacer()
                Text("\(weekPhotoEntries.count) \(weekPhotoEntries.count == 1 ? "photo" : "photos")")
                    .nnOverlineStyle()
            }
            .padding(.horizontal, NNSpacing.s1)

            NNCard(padding: .md) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: NNSpacing.s3) {
                        ForEach(weekPhotoEntries) { entry in
                            Button {
                                onSelectMeal(entry.meal)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    NNMealPhoto(
                                        imageData: entry.imageData,
                                        size: 84,
                                        cornerRadius: NNRadius.thumb,
                                        dashedBorder: entry.meal.aiStatus == .pending,
                                        accessibilityLabel: entry.meal.title
                                    )

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.meal.title)
                                            .nnTextStyle(.caption)
                                            .foregroundStyle(NNColor.textPrimary)
                                            .lineLimit(1)

                                        Text(
                                            entry.meal.aiStatus == .pending
                                                ? "Pending"
                                                : NNFormatting.kcalWithUnit(entry.meal.totalNutrition.caloriesKcal)
                                        )
                                        .nnTextStyle(.numXs)
                                        .foregroundStyle(NNColor.textSecondary)
                                        .lineLimit(1)
                                    }
                                    .frame(width: 84, alignment: .leading)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Weekly Nutrients Card

    private var weeklyNutrientsSection: some View {
        let summary = weeklyNutrientSummary

        return VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Weekly nutrients")
                    .nnOverlineStyle()
                Spacer()
                Text("7-day daily avg")
                    .nnOverlineStyle()
            }
            .padding(.horizontal, NNSpacing.s1)

            NNCard(padding: .md) {
                if summary.loggedDayCount == 0 {
                    Text("Log meals this week to see daily averages for fiber, sodium, potassium, iron, and saturated fat.")
                        .nnTextStyle(.footnote)
                        .foregroundStyle(NNColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: NNSpacing.s3) {
                        ForEach(summary.rows) { row in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s2) {
                                    Text(row.label)
                                        .nnTextStyle(.footnote)
                                        .foregroundStyle(NNColor.textSecondary)

                                    Spacer(minLength: 8)

                                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                                        Text(row.formattedAverage)
                                            .nnTextStyle(.numSm)
                                            .foregroundStyle(NNColor.textPrimary)
                                        Text("/ \(row.formattedReference)")
                                            .font(NNFont.mono(size: 12, weight: .regular, relativeTo: .caption))
                                            .foregroundStyle(NNColor.textTertiary)
                                    }
                                }

                                NNProgressBar(
                                    value: row.average,
                                    max: row.reference,
                                    tone: .neutral,
                                    height: 6,
                                    label: row.label
                                )
                            }
                        }

                        Text(
                            "Averaged across \(summary.loggedDayCount) logged \(summary.loggedDayCount == 1 ? "day" : "days") \u{00B7} reference daily amounts"
                        )
                        .nnTextStyle(.caption)
                        .foregroundStyle(NNColor.textTertiary)
                        .padding(.top, NNSpacing.s1)
                    }
                }
            }
        }
    }

    // MARK: - Adaptive Energy Insight Card

    private var adaptiveEnergySection: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Adaptive energy")
                    .nnOverlineStyle()
                Spacer()
                if let estimate = store.adaptiveEnergyEstimate {
                    Text("\(estimate.loggedDaysCount)-day window")
                        .nnOverlineStyle()
                }
            }
            .padding(.horizontal, NNSpacing.s1)

            if let estimate = store.adaptiveEnergyEstimate {
                NNCard(padding: .md) {
                    VStack(alignment: .leading, spacing: NNSpacing.s3) {
                        HStack(alignment: .top, spacing: NNSpacing.s3) {
                            adaptiveMetric(
                                label: "Avg intake",
                                primary: NNFormatting.kcal(estimate.averageDailyIntakeKcal),
                                secondary: "kcal/day"
                            )

                            adaptiveMetric(
                                label: "Weight trend",
                                primary: formattedWeeklyWeightTrend(estimate.bodyMassTrend.weeklyChangeKg),
                                secondary: formattedLatestWeight(estimate.bodyMassTrend.latestKg)
                            )

                            adaptiveMetric(
                                label: "Suggested",
                                primary: NNFormatting.kcal(estimate.suggestedCaloriesKcal),
                                secondary: "kcal/day"
                            )
                        }

                        Rectangle()
                            .fill(NNColor.borderHairline)
                            .frame(height: 1)

                        Text(estimate.rationale)
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(alignment: .center, spacing: NNSpacing.s2) {
                            if store.targets.caloriesKcal == estimate.suggestedCaloriesKcal {
                                HStack(spacing: 6) {
                                    NNIconView(.checkCircle, size: 14, weight: .fill, color: NNColor.positiveText)
                                    Text(
                                        appliedSuggestedKcal == estimate.suggestedCaloriesKcal
                                            ? "Target updated to \(NNFormatting.kcalWithUnit(Double(estimate.suggestedCaloriesKcal)))"
                                            : "Matches your current daily target"
                                    )
                                    .nnTextStyle(.footnote)
                                    .foregroundStyle(NNColor.textSecondary)
                                }
                            } else {
                                Text("Current target \(NNFormatting.kcalWithUnit(Double(store.targets.caloriesKcal)))")
                                    .nnTextStyle(.footnote)
                                    .foregroundStyle(NNColor.textTertiary)
                                    .lineLimit(1)

                                Spacer(minLength: 8)

                                NNButton("Apply target", variant: .secondary, size: .sm) {
                                    applyAdaptiveTarget(estimate.suggestedCaloriesKcal)
                                }
                            }
                        }
                    }
                }
            } else if !store.healthKitEnabled {
                NNCard(tone: .sunken, padding: .md) {
                    HStack(alignment: .center, spacing: NNSpacing.s3) {
                        NNIconView(.appleHealth, size: 18, weight: .regular, color: NNColor.textSecondary)
                        Text("Turn on Apple Health in Settings to enable adaptive energy trends.")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                NNCard(tone: .sunken, padding: .md) {
                    HStack(alignment: .center, spacing: NNSpacing.s3) {
                        NNIconView(.appleHealth, size: 18, weight: .regular, color: NNColor.textSecondary)
                        Text("Log at least 7 days alongside Apple Health weight entries to see adaptive energy trends.")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func adaptiveMetric(label: String, primary: String, secondary: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .nnTextStyle(.caption)
                .foregroundStyle(NNColor.textSecondary)
                .lineLimit(1)

            Text(primary)
                .nnTextStyle(.numMd)
                .foregroundStyle(NNColor.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(secondary)
                .nnTextStyle(.caption)
                .foregroundStyle(NNColor.textTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Derived 7-Day Trend Data

    private var weekPhotoSignature: String {
        let mealsKey = store.weekMeals
            .map { "\($0.id.uuidString)-\($0.updatedAt.timeIntervalSince1970)-\($0.photoIds.count)-\($0.photoIds.first?.uuidString ?? "")" }
            .joined(separator: "|")
        return "\(store.isSignedIn)-\(store.isOffline)|\(mealsKey)"
    }

    private var adaptiveRefreshKey: String {
        "\(store.selectedLocalDate)-\(store.healthKitEnabled)-\(store.targets.caloriesKcal)-\(store.weekMeals.count)"
    }

    private var effectivePoints: [DayCaloriePoint] {
        if !store.weekCalories.isEmpty {
            return store.weekCalories
        }

        let calendar = Calendar.current
        let anchorStart = calendar.startOfDay(for: store.selectedDate)
        return (-6...0).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: anchorStart) else {
                return nil
            }
            return DayCaloriePoint(
                localDate: NomNomAppStore.localDateString(for: date),
                date: date,
                caloriesKcal: 0,
                proteinG: 0,
                carbsG: 0,
                fatG: 0,
                mealCount: 0
            )
        }
    }

    private var weekDayPoints: [NNWeekDayPoint] {
        let points = effectivePoints
        let lastIndex = points.count - 1
        return points.enumerated().map { index, point in
            NNWeekDayPoint(
                id: point.localDate,
                label: point.date.formatted(.dateTime.weekday(.abbreviated)),
                kcal: point.caloriesKcal,
                isToday: index == lastIndex
            )
        }
    }

    private var macroAverages: (protein: Double, carbs: Double, fat: Double) {
        let points = effectivePoints
        let priorCompleted = points.dropLast().filter { $0.mealCount > 0 }
        let loggedAny = points.filter { $0.mealCount > 0 }
        let sample = priorCompleted.isEmpty ? loggedAny : Array(priorCompleted)
        guard !sample.isEmpty else {
            return (0, 0, 0)
        }

        let divisor = Double(sample.count)
        let protein = sample.reduce(0.0) { $0 + $1.proteinG } / divisor
        let carbs = sample.reduce(0.0) { $0 + $1.carbsG } / divisor
        let fat = sample.reduce(0.0) { $0 + $1.fatG } / divisor
        return (protein, carbs, fat)
    }

    private var weeklyNutrientSummary: (loggedDayCount: Int, rows: [WeeklyNutrientRow]) {
        let completedMeals = store.weekMeals.filter { !$0.isDeleted && $0.aiStatus != .pending }
        let loggedDays = Set(completedMeals.map(\.localDate))
        guard !loggedDays.isEmpty else {
            return (0, [])
        }

        let divisor = Double(loggedDays.count)
        let totals = NutritionSnapshot.sum(completedMeals.map(\.totalNutrition))

        let fiberAvg = (totals.fiberG ?? 0) / divisor
        let sodiumAvg = (totals.sodiumMg ?? 0) / divisor
        let potassiumAvg = (totals.potassiumMg ?? 0) / divisor
        let ironAvg = (totals.ironMg ?? 0) / divisor
        let satFatAvg = (totals.saturatedFatG ?? 0) / divisor

        let rows: [WeeklyNutrientRow] = [
            WeeklyNutrientRow(
                id: "fiber",
                label: "Fiber",
                average: fiberAvg,
                reference: 28,
                formattedAverage: NNFormatting.grams(fiberAvg),
                formattedReference: "28 g"
            ),
            WeeklyNutrientRow(
                id: "sodium",
                label: "Sodium",
                average: sodiumAvg,
                reference: 2_300,
                formattedAverage: "\(NNFormatting.kcal(sodiumAvg)) mg",
                formattedReference: "2,300 mg"
            ),
            WeeklyNutrientRow(
                id: "potassium",
                label: "Potassium",
                average: potassiumAvg,
                reference: 3_400,
                formattedAverage: "\(NNFormatting.kcal(potassiumAvg)) mg",
                formattedReference: "3,400 mg"
            ),
            WeeklyNutrientRow(
                id: "iron",
                label: "Iron",
                average: ironAvg,
                reference: 18,
                formattedAverage: "\(formatOneDecimalOrWhole(ironAvg)) mg",
                formattedReference: "18 mg"
            ),
            WeeklyNutrientRow(
                id: "sat_fat",
                label: "Sat. fat",
                average: satFatAvg,
                reference: 20,
                formattedAverage: NNFormatting.grams(satFatAvg),
                formattedReference: "20 g"
            ),
        ]

        return (loggedDays.count, rows)
    }

    private var dateRangeSubtitle: String? {
        guard let first = effectivePoints.first?.date,
              let last = effectivePoints.last?.date
        else {
            return nil
        }

        let calendar = Calendar.current
        let firstMonth = calendar.component(.month, from: first)
        let lastMonth = calendar.component(.month, from: last)
        let firstDay = calendar.component(.day, from: first)
        let lastDay = calendar.component(.day, from: last)

        if firstMonth == lastMonth {
            let monthName = last.formatted(.dateTime.month(.wide))
            return "\(firstDay) \u{2013} \(lastDay) \(monthName)"
        }

        let startLabel = first.formatted(.dateTime.day().month(.abbreviated))
        let endLabel = last.formatted(.dateTime.day().month(.abbreviated))
        return "\(startLabel) \u{2013} \(endLabel)"
    }

    // MARK: - Helpers & Actions

    @MainActor
    private func loadWeekPhotos() async {
        let sorted = store.weekMeals
            .filter { !$0.isDeleted }
            .sorted {
                if $0.eatenAt != $1.eatenAt { return $0.eatenAt > $1.eatenAt }
                return $0.createdAt > $1.createdAt
            }

        let localResult: (entries: [WeekPhotoEntry], missing: [(meal: Meal, photoId: UUID)]) = await Task.detached(priority: .userInitiated) {
            var entries: [WeekPhotoEntry] = []
            var missing: [(meal: Meal, photoId: UUID)] = []
            for meal in sorted {
                if let primaryData = AppPhotoStorage.loadPrimaryPhotoData(for: meal) {
                    entries.append(WeekPhotoEntry(meal: meal, imageData: primaryData))
                } else if let firstPhotoId = meal.photoIds.first {
                    missing.append((meal, firstPhotoId))
                }
            }
            return (entries, missing)
        }.value

        guard !Task.isCancelled else { return }
        weekPhotoEntries = localResult.entries

        guard store.isSignedIn, !store.isOffline, !localResult.missing.isEmpty else { return }

        var entriesByMealId: [UUID: WeekPhotoEntry] = Dictionary(
            uniqueKeysWithValues: localResult.entries.map { ($0.meal.id, $0) }
        )

        for candidate in localResult.missing {
            guard !Task.isCancelled else { break }
            guard !attemptedCloudPhotoIds.contains(candidate.photoId) else { continue }
            attemptedCloudPhotoIds.insert(candidate.photoId)

            do {
                let downloaded = try await store.downloadMealPhotoFromCloud(photoId: candidate.photoId)
                guard !downloaded.isEmpty else { continue }

                let mealId = candidate.meal.id
                let photoId = candidate.photoId
                await Task.detached(priority: .utility) {
                    AppPhotoStorage.saveSinglePhoto(
                        downloaded,
                        photoId: photoId,
                        forMealId: mealId
                    )
                }.value

                guard !Task.isCancelled else { break }
                entriesByMealId[mealId] = WeekPhotoEntry(meal: candidate.meal, imageData: downloaded)
                weekPhotoEntries = sorted.compactMap { entriesByMealId[$0.id] }
            } catch is CancellationError {
                attemptedCloudPhotoIds.remove(candidate.photoId)
                break
            } catch {
                if Task.isCancelled {
                    attemptedCloudPhotoIds.remove(candidate.photoId)
                    break
                }
                continue
            }
        }
    }

    private func applyAdaptiveTarget(_ suggestedKcal: Int) {
        store.targets.caloriesKcal = suggestedKcal
        appliedSuggestedKcal = suggestedKcal
        Task {
            await store.refreshAdaptiveEnergyEstimate()
        }
    }

    private func formattedWeeklyWeightTrend(_ weeklyChangeKg: Double) -> String {
        guard weeklyChangeKg.isFinite else { return "Steady" }
        if abs(weeklyChangeKg) < 0.05 {
            return "Steady"
        }
        let sign = weeklyChangeKg > 0 ? "+" : "-"
        let magnitude = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), abs(weeklyChangeKg))
        return "\(sign)\(magnitude) kg/wk"
    }

    private func formattedLatestWeight(_ kg: Double) -> String {
        guard kg.isFinite, kg > 0 else { return "Apple Health" }
        let value = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), kg)
        return "Latest \(value) kg"
    }

    private func formatOneDecimalOrWhole(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let rounded = (value * 10.0).rounded() / 10.0
        if rounded == rounded.rounded() {
            return NNFormatting.kcal(Int(rounded))
        }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
    }
}

private struct WeekPhotoEntry: Identifiable, Sendable {
    var id: UUID { meal.id }
    let meal: Meal
    let imageData: Data
}

private struct WeeklyNutrientRow: Identifiable, Sendable {
    let id: String
    let label: String
    let average: Double
    let reference: Double
    let formattedAverage: String
    let formattedReference: String
}
