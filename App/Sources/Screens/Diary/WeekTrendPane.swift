import Foundation
import SwiftUI
import UIKit
import NomNomCore
import NomNomDesignSystem
import NomNomShared

public enum TrendPeriodScope: String, Hashable, Sendable, CaseIterable {
    case week
    case month
    case year
}

public struct WeekTrendPane: View {
    public let store: NomNomAppStore
    public let onSelectDay: ((Date) -> Void)?
    public let onSelectMeal: (Meal) -> Void
    public let onClose: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var scope: TrendPeriodScope = .week
    @State private var viewedMonthYear: Int
    @State private var viewedMonth: Int
    @State private var viewedYear: Int

    @State private var earliestLoggedYear: Int?
    @State private var earliestLoggedMonth: Int?
    @State private var monthSnapshot: MonthTrendSnapshot?
    @State private var yearSnapshot: YearTrendSnapshot?

    @State private var inspectedDayId: String?
    @State private var inspectedMonthId: String?
    @State private var weekPhotoEntries: [TrendPhotoEntry] = []
    @State private var monthPhotoEntries: [TrendPhotoEntry] = []
    @State private var attemptedCloudPhotoIds: Set<UUID> = []
    @State private var appliedSuggestedKcal: Int?

    private static let scopeOptions: [NNSegmentOption<TrendPeriodScope>] = [
        NNSegmentOption(value: .week, label: "Week"),
        NNSegmentOption(value: .month, label: "Month"),
        NNSegmentOption(value: .year, label: "Year"),
    ]

    private static let shortMonthLabels: [String] = [
        "J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D",
    ]

    public init(
        store: NomNomAppStore,
        onSelectDay: ((Date) -> Void)? = nil,
        onSelectMeal: @escaping (Meal) -> Void = { _ in },
        onClose: (() -> Void)? = nil
    ) {
        self.store = store
        self.onSelectDay = onSelectDay
        self.onSelectMeal = onSelectMeal
        self.onClose = onClose

        let gregorian = Self.gregorianCalendar(from: .current)
        let components = gregorian.dateComponents([.year, .month], from: store.selectedDate)
        let initialYear = components.year ?? 2026
        let initialMonth = components.month ?? 1
        self._viewedMonthYear = State(initialValue: initialYear)
        self._viewedMonth = State(initialValue: initialMonth)
        self._viewedYear = State(initialValue: initialYear)
    }

    private var isSheetMode: Bool {
        onClose != nil
    }

    private var currentYearMonth: (year: Int, month: Int) {
        let gregorian = Self.gregorianCalendar(from: .current)
        let comps = gregorian.dateComponents([.year, .month], from: Date())
        return (year: comps.year ?? viewedYear, month: comps.month ?? viewedMonth)
    }

    private var earliestLoggedYearMonth: (year: Int, month: Int)? {
        guard let earliestLoggedYear, let earliestLoggedMonth else { return nil }
        return (year: earliestLoggedYear, month: earliestLoggedMonth)
    }

    private var isViewingCurrentWeek: Bool {
        Calendar.current.isDateInToday(store.weekAnchorDate)
    }

    private var isViewingCurrentMonth: Bool {
        let current = currentYearMonth
        return viewedMonthYear == current.year && viewedMonth == current.month
    }

    private var isViewingCurrentYear: Bool {
        viewedYear == currentYearMonth.year
    }

    private var canStepNextWeek: Bool {
        Self.canStepNextWeek(
            anchorDate: store.weekAnchorDate,
            selectedDate: store.selectedDate
        )
    }

    private var canStepPreviousMonth: Bool {
        if let earliest = earliestLoggedYearMonth {
            return (viewedMonthYear, viewedMonth) > (earliest.year, earliest.month)
        }
        return viewedMonthYear > 1 || viewedMonth > 1
    }

    private var canStepNextMonth: Bool {
        let current = currentYearMonth
        return (viewedMonthYear, viewedMonth) < (current.year, current.month)
    }

    private var canStepPreviousYear: Bool {
        if let earliestLoggedYear {
            return viewedYear > earliestLoggedYear
        }
        return viewedYear > 1
    }

    private var canStepNextYear: Bool {
        viewedYear < currentYearMonth.year
    }

    private var headerTitle: String {
        switch scope {
        case .week:
            return Self.headerTitle(anchorDate: store.weekAnchorDate)
        case .month:
            return Self.monthHeaderTitle(year: viewedMonthYear, month: viewedMonth)
        case .year:
            return Self.yearHeaderTitle(year: viewedYear)
        }
    }

    private var activeMonthSnapshot: MonthTrendSnapshot? {
        guard let monthSnapshot,
              monthSnapshot.year == viewedMonthYear,
              monthSnapshot.month == viewedMonth
        else {
            return nil
        }
        return monthSnapshot
    }

    private var activeYearSnapshot: YearTrendSnapshot? {
        guard let yearSnapshot, yearSnapshot.year == viewedYear else {
            return nil
        }
        return yearSnapshot
    }

    private var activeSelectedDayId: String? {
        if !isSheetMode,
           effectivePoints.contains(where: { $0.localDate == store.selectedLocalDate })
        {
            return store.selectedLocalDate
        }
        if let inspectedDayId,
           effectivePoints.contains(where: { $0.localDate == inspectedDayId })
        {
            return inspectedDayId
        }
        return nil
    }

    private var activeSelectedMonthDayId: String? {
        if !isSheetMode,
           effectiveMonthPoints.contains(where: { $0.localDate == store.selectedLocalDate })
        {
            return store.selectedLocalDate
        }
        if let inspectedDayId,
           effectiveMonthPoints.contains(where: { $0.localDate == inspectedDayId })
        {
            return inspectedDayId
        }
        return nil
    }

    private var activeSelectedMonthId: String? {
        guard let inspectedMonthId,
              effectiveYearPoints.contains(where: { $0.id == inspectedMonthId })
        else {
            return nil
        }
        return inspectedMonthId
    }

    private var weekHelperNote: String? {
        if !isSheetMode {
            return "Tap any bar to view that day on the left, or tap a meal to see its breakdown."
        }
        return activeSelectedDayId == nil
            ? "Tap a bar to inspect a day, or tap it again to jump straight to its meals."
            : nil
    }

    private var monthHelperNote: String? {
        if !isSheetMode {
            return "Tap any day to view its meals on the left."
        }
        return activeSelectedMonthDayId == nil
            ? "Tap any day to inspect macros, or tap again to open its meals."
            : nil
    }

    private var yearHelperNote: String? {
        guard activeSelectedMonthId == nil else { return nil }
        if let earliestLoggedYear, earliestLoggedYear < currentYearMonth.year {
            return "Tap any month to inspect its daily average, or tap again to open that month \u{00B7} History back to \(earliestLoggedYear)."
        }
        return "Tap any month to inspect its daily average, or tap again to open that month."
    }

    private var viewedMonthKey: String {
        "\(viewedMonthYear)-\(viewedMonth)"
    }

    public var body: some View {
        VStack(spacing: 0) {
            NNNavBar(
                largeTitle: headerTitle,
                subtitle: nil,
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

            NNSegmentedControl(
                options: Self.scopeOptions,
                selection: $scope,
                size: .sm
            )
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.top, NNSpacing.s1)
            .padding(.bottom, NNSpacing.s2)

            periodNavigationRow

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    switch scope {
                    case .week:
                        weekScopeContent
                    case .month:
                        monthScopeContent
                    case .year:
                        yearScopeContent
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s3)
                .padding(.bottom, NNSpacing.s8)
            }
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .task(id: boundsRefreshKey) {
            await loadLoggedDateBounds()
        }
        .task(id: monthLoadKey) {
            guard scope == .month else { return }
            let targetYear = viewedMonthYear
            let targetMonth = viewedMonth
            if let loaded = try? await store.loadMonthTrend(year: targetYear, month: targetMonth),
               !Task.isCancelled,
               viewedMonthYear == targetYear,
               viewedMonth == targetMonth
            {
                monthSnapshot = loaded
            }
        }
        .task(id: yearLoadKey) {
            guard scope == .year else { return }
            let targetYear = viewedYear
            if let loaded = try? await store.loadYearTrend(year: targetYear),
               !Task.isCancelled,
               viewedYear == targetYear
            {
                yearSnapshot = loaded
            }
        }
        .task(id: weekPhotoSignature) {
            guard scope == .week else { return }
            await loadPhotos(for: store.weekMeals, target: .week)
        }
        .task(id: monthPhotoSignature) {
            guard scope == .month else { return }
            await loadPhotos(for: monthPhotoMeals, target: .month)
        }
        .task(id: adaptiveRefreshKey) {
            await store.refreshAdaptiveEnergyEstimate()
        }
        .onChange(of: scope) { oldScope, newScope in
            handleScopeChange(from: oldScope, to: newScope)
        }
        .onChange(of: store.weekAnchorDate) { _, newAnchor in
            clearInspectedDayIfOutsideWeek(endingAt: newAnchor)
        }
        .onChange(of: viewedMonthKey) { _, _ in
            clearInspectedDayIfOutsideMonth(year: viewedMonthYear, month: viewedMonth)
        }
        .onChange(of: viewedYear) { _, _ in
            inspectedMonthId = nil
        }
        .onChange(of: store.isOffline) { wasOffline, isOffline in
            if wasOffline && !isOffline {
                attemptedCloudPhotoIds.removeAll()
            }
        }
    }

    // MARK: - Scope Content Views

    @ViewBuilder
    private var weekScopeContent: some View {
        let weeklySummary = weeklyNutrientSummary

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
            helperNote: weekHelperNote,
            selectedDayId: activeSelectedDayId,
            openDayLabel: isSheetMode ? "Open day" : nil,
            onSelectDay: { day in
                handleBarTap(day)
            },
            onOpenDay: isSheetMode ? { day in
                openDay(day)
            } : nil
        )

        if !weekPhotoEntries.isEmpty {
            visualDiarySection(entries: weekPhotoEntries)
        }

        nutrientsSection(
            title: "Weekly nutrients",
            subtitle: "7-day daily avg",
            loggedDayCount: weeklySummary.loggedDayCount,
            averages: weeklySummary.averages,
            emptyMessage: "Log meals this week to see daily averages for fiber, sodium, potassium, iron, and saturated fat."
        )

        adaptiveEnergySection
    }

    @ViewBuilder
    private var monthScopeContent: some View {
        let avgNutrition = activeMonthSnapshot?.averageDailyNutrition ?? .zero

        NNMonthCalendarTrend(
            days: monthDayCells,
            leadingEmptyDays: Self.mondayFirstLeadingEmptyDays(
                year: viewedMonthYear,
                month: viewedMonth,
                calendar: Calendar.current
            ),
            targetKcal: Double(store.targets.caloriesKcal),
            averageDailyKcal: avgNutrition.caloriesKcal,
            loggedDayCount: activeMonthSnapshot?.loggedDayCount ?? 0,
            daysInMonth: effectiveMonthPoints.count,
            averageProtein: NNMacroProgress(
                value: avgNutrition.proteinG,
                target: Double(store.targets.proteinG)
            ),
            averageCarbs: NNMacroProgress(
                value: avgNutrition.carbsG,
                target: Double(store.targets.carbsG)
            ),
            averageFat: NNMacroProgress(
                value: avgNutrition.fatG,
                target: Double(store.targets.fatG)
            ),
            selectedDayId: activeSelectedMonthDayId,
            openDayLabel: isSheetMode ? "Open day" : nil,
            helperNote: monthHelperNote,
            onSelectDay: { cell in
                handleMonthDayTap(cell)
            },
            onOpenDay: isSheetMode ? { cell in
                openMonthDay(cell)
            } : nil
        )

        if !monthPhotoEntries.isEmpty {
            visualDiarySection(entries: monthPhotoEntries)
        }

        nutrientsSection(
            title: "Monthly nutrients",
            subtitle: "Daily avg",
            loggedDayCount: activeMonthSnapshot?.loggedDayCount ?? 0,
            averages: avgNutrition,
            emptyMessage: "Log meals this month to see daily averages for fiber, sodium, potassium, iron, and saturated fat."
        )

        if isViewingCurrentMonth {
            adaptiveEnergySection
        }
    }

    @ViewBuilder
    private var yearScopeContent: some View {
        let avgNutrition = activeYearSnapshot?.averageDailyNutrition ?? .zero

        NNYearTrend(
            months: yearMonthPoints,
            targetKcal: Double(store.targets.caloriesKcal),
            averageDailyKcal: avgNutrition.caloriesKcal,
            loggedDayCount: activeYearSnapshot?.loggedDayCount ?? 0,
            totalMealCount: activeYearSnapshot?.totalMealCount ?? 0,
            averageProtein: NNMacroProgress(
                value: avgNutrition.proteinG,
                target: Double(store.targets.proteinG)
            ),
            averageCarbs: NNMacroProgress(
                value: avgNutrition.carbsG,
                target: Double(store.targets.carbsG)
            ),
            averageFat: NNMacroProgress(
                value: avgNutrition.fatG,
                target: Double(store.targets.fatG)
            ),
            selectedMonthId: activeSelectedMonthId,
            openMonthLabel: "Open month",
            helperNote: yearHelperNote,
            onSelectMonth: { point in
                handleYearMonthTap(point)
            },
            onOpenMonth: { point in
                openYearMonth(point)
            }
        )

        nutrientsSection(
            title: "Yearly nutrients",
            subtitle: "Daily avg",
            loggedDayCount: activeYearSnapshot?.loggedDayCount ?? 0,
            averages: avgNutrition,
            emptyMessage: "Log meals in \(viewedYear) to see daily averages for fiber, sodium, potassium, iron, and saturated fat."
        )
    }

    // MARK: - Period Navigation Row

    private var periodNavigationRow: some View {
        HStack(spacing: NNSpacing.s2) {
            if let subtitle = periodNavigationSubtitle {
                Text(subtitle)
                    .nnTextStyle(.subhead)
                    .foregroundStyle(NNColor.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            Spacer(minLength: NNSpacing.s2)

            switch scope {
            case .week:
                if !isViewingCurrentWeek {
                    NNButton("This week", variant: .secondary, size: .sm) {
                        jumpToCurrentWeek()
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                HStack(spacing: 6) {
                    NNIconButton(
                        icon: .back,
                        label: "Previous week",
                        variant: .filled,
                        size: 32,
                        iconSize: 13,
                        weight: .bold
                    ) {
                        stepWeek(by: -1)
                    }

                    NNIconButton(
                        icon: .chevronRight,
                        label: "Next week",
                        variant: .filled,
                        size: 32,
                        iconSize: 13,
                        weight: .bold
                    ) {
                        stepWeek(by: 1)
                    }
                    .disabled(!canStepNextWeek)
                }

            case .month:
                if !isViewingCurrentMonth {
                    NNButton("This month", variant: .secondary, size: .sm) {
                        jumpToCurrentMonth()
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                HStack(spacing: 6) {
                    NNIconButton(
                        icon: .back,
                        label: "Previous month",
                        variant: .filled,
                        size: 32,
                        iconSize: 13,
                        weight: .bold
                    ) {
                        stepMonth(by: -1)
                    }
                    .disabled(!canStepPreviousMonth)

                    NNIconButton(
                        icon: .chevronRight,
                        label: "Next month",
                        variant: .filled,
                        size: 32,
                        iconSize: 13,
                        weight: .bold
                    ) {
                        stepMonth(by: 1)
                    }
                    .disabled(!canStepNextMonth)
                }

            case .year:
                if !isViewingCurrentYear {
                    NNButton("This year", variant: .secondary, size: .sm) {
                        jumpToCurrentYear()
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                HStack(spacing: 6) {
                    NNIconButton(
                        icon: .back,
                        label: "Previous year",
                        variant: .filled,
                        size: 32,
                        iconSize: 13,
                        weight: .bold
                    ) {
                        stepYear(by: -1)
                    }
                    .disabled(!canStepPreviousYear)

                    NNIconButton(
                        icon: .chevronRight,
                        label: "Next year",
                        variant: .filled,
                        size: 32,
                        iconSize: 13,
                        weight: .bold
                    ) {
                        stepYear(by: 1)
                    }
                    .disabled(!canStepNextYear)
                }
            }
        }
        .padding(.horizontal, NNSpacing.screenMargin)
        .padding(.top, 2)
        .padding(.bottom, NNSpacing.s1)
    }

    private var periodNavigationSubtitle: String? {
        switch scope {
        case .week:
            return dateRangeSubtitle
        case .month:
            return Self.formattedMonthTitle(year: viewedMonthYear, month: viewedMonth)
        case .year:
            return String(viewedYear)
        }
    }

    // MARK: - Visual Diary Strip

    private func visualDiarySection(entries: [TrendPhotoEntry]) -> some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Visual diary")
                    .nnOverlineStyle()
                Spacer()
                Text("\(entries.count) \(entries.count == 1 ? "photo" : "photos")")
                    .nnOverlineStyle()
            }
            .padding(.horizontal, NNSpacing.s1)

            NNCard(padding: .md) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: NNSpacing.s3) {
                        ForEach(entries) { entry in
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

    // MARK: - Shared Nutrients Card

    private func nutrientsSection(
        title: String,
        subtitle: String,
        loggedDayCount: Int,
        averages: NutritionSnapshot,
        emptyMessage: String
    ) -> some View {
        let rows = nutrientRows(from: averages)

        return VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .nnOverlineStyle()
                Spacer()
                Text(subtitle)
                    .nnOverlineStyle()
            }
            .padding(.horizontal, NNSpacing.s1)

            NNCard(padding: .md) {
                if loggedDayCount == 0 {
                    Text(emptyMessage)
                        .nnTextStyle(.footnote)
                        .foregroundStyle(NNColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: NNSpacing.s3) {
                        ForEach(rows) { row in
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
                            "Averaged across \(loggedDayCount) logged \(loggedDayCount == 1 ? "day" : "days") \u{00B7} reference daily amounts"
                        )
                        .nnTextStyle(.caption)
                        .foregroundStyle(NNColor.textTertiary)
                        .padding(.top, NNSpacing.s1)
                    }
                }
            }
        }
    }

    private func nutrientRows(from averages: NutritionSnapshot) -> [TrendNutrientRow] {
        let fiberAvg = averages.fiberG ?? 0
        let sodiumAvg = averages.sodiumMg ?? 0
        let potassiumAvg = averages.potassiumMg ?? 0
        let ironAvg = averages.ironMg ?? 0
        let satFatAvg = averages.saturatedFatG ?? 0

        return [
            TrendNutrientRow(
                id: "fiber",
                label: "Fiber",
                average: fiberAvg,
                reference: 28,
                formattedAverage: NNFormatting.grams(fiberAvg),
                formattedReference: "28 g"
            ),
            TrendNutrientRow(
                id: "sodium",
                label: "Sodium",
                average: sodiumAvg,
                reference: 2_300,
                formattedAverage: "\(NNFormatting.kcal(sodiumAvg)) mg",
                formattedReference: "2,300 mg"
            ),
            TrendNutrientRow(
                id: "potassium",
                label: "Potassium",
                average: potassiumAvg,
                reference: 3_400,
                formattedAverage: "\(NNFormatting.kcal(potassiumAvg)) mg",
                formattedReference: "3,400 mg"
            ),
            TrendNutrientRow(
                id: "iron",
                label: "Iron",
                average: ironAvg,
                reference: 18,
                formattedAverage: "\(formatOneDecimalOrWhole(ironAvg)) mg",
                formattedReference: "18 mg"
            ),
            TrendNutrientRow(
                id: "sat_fat",
                label: "Sat. fat",
                average: satFatAvg,
                reference: 20,
                formattedAverage: NNFormatting.grams(satFatAvg),
                formattedReference: "20 g"
            ),
        ]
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

    // MARK: - Task Keys & Derived Trend Data

    private var diaryMutationKey: String {
        let todayStamp = store.todayMeals.map { $0.updatedAt.timeIntervalSince1970 }.max() ?? 0
        let weekStamp = store.weekMeals.map { $0.updatedAt.timeIntervalSince1970 }.max() ?? 0
        let syncStamp = store.lastSyncedAt?.timeIntervalSince1970 ?? 0
        return "\(store.todayMeals.count)-\(todayStamp)-\(store.weekMeals.count)-\(weekStamp)-\(syncStamp)"
    }

    private var boundsRefreshKey: String {
        "\(store.isSignedIn)-\(diaryMutationKey)"
    }

    private var monthLoadKey: String {
        "\(scope == .month)-\(viewedMonthYear)-\(viewedMonth)-\(diaryMutationKey)"
    }

    private var yearLoadKey: String {
        "\(scope == .year)-\(viewedYear)-\(diaryMutationKey)"
    }

    private var weekPhotoSignature: String {
        let mealsKey = store.weekMeals
            .map { "\($0.id.uuidString)-\($0.updatedAt.timeIntervalSince1970)-\($0.photoIds.count)-\($0.photoIds.first?.uuidString ?? "")" }
            .joined(separator: "|")
        return "\(scope == .week)-\(store.isSignedIn)-\(store.isOffline)|\(mealsKey)"
    }

    private var monthPhotoMeals: [Meal] {
        activeMonthSnapshot?.photoMeals ?? []
    }

    private var monthPhotoSignature: String {
        let mealsKey = monthPhotoMeals
            .map { "\($0.id.uuidString)-\($0.updatedAt.timeIntervalSince1970)-\($0.photoIds.count)-\($0.photoIds.first?.uuidString ?? "")" }
            .joined(separator: "|")
        return "\(scope == .month)-\(viewedMonthYear)-\(viewedMonth)-\(store.isSignedIn)-\(store.isOffline)|\(mealsKey)"
    }

    private var adaptiveRefreshKey: String {
        "\(store.selectedLocalDate)-\(store.healthKitEnabled)-\(store.targets.caloriesKcal)-\(store.weekMeals.count)"
    }

    private var effectivePoints: [DayCaloriePoint] {
        if !store.weekCalories.isEmpty {
            return store.weekCalories
        }

        let calendar = Calendar.current
        let anchorStart = calendar.startOfDay(for: store.weekAnchorDate)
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

    private var effectiveMonthPoints: [DayCaloriePoint] {
        if let activeMonthSnapshot {
            return activeMonthSnapshot.days
        }
        return Self.emptyMonthPoints(year: viewedMonthYear, month: viewedMonth)
    }

    private var effectiveYearPoints: [MonthCaloriePoint] {
        if let activeYearSnapshot {
            return activeYearSnapshot.months
        }
        return Self.emptyYearPoints(year: viewedYear)
    }

    private var weekDayPoints: [NNWeekDayPoint] {
        let calendar = Calendar.current
        let referenceDate = Date()
        return effectivePoints.map { point in
            NNWeekDayPoint(
                id: point.localDate,
                label: point.date.formatted(.dateTime.weekday(.abbreviated)),
                kcal: point.caloriesKcal,
                isToday: calendar.isDateInToday(point.date),
                fullDateLabel: Self.formattedFullDateLabel(
                    for: point.date,
                    referenceDate: referenceDate,
                    calendar: calendar
                ),
                proteinG: point.proteinG,
                carbsG: point.carbsG,
                fatG: point.fatG,
                mealCount: point.mealCount
            )
        }
    }

    private var monthDayCells: [NNMonthDayCell] {
        let calendar = Calendar.current
        let gregorian = Self.gregorianCalendar(from: calendar)
        let referenceDate = Date()
        let todayStart = calendar.startOfDay(for: referenceDate)

        return effectiveMonthPoints.map { point in
            NNMonthDayCell(
                id: point.localDate,
                dayNumber: gregorian.component(.day, from: point.date),
                fullDateLabel: Self.formattedFullDateLabel(
                    for: point.date,
                    referenceDate: referenceDate,
                    calendar: calendar
                ),
                kcal: point.caloriesKcal,
                proteinG: point.proteinG,
                carbsG: point.carbsG,
                fatG: point.fatG,
                mealCount: point.mealCount,
                isToday: calendar.isDateInToday(point.date),
                isFuture: calendar.startOfDay(for: point.date) > todayStart
            )
        }
    }

    private var yearMonthPoints: [NNYearMonthPoint] {
        let current = currentYearMonth
        return effectiveYearPoints.map { point in
            let shortLabel = (1...12).contains(point.month)
                ? Self.shortMonthLabels[point.month - 1]
                : String(point.month)
            return NNYearMonthPoint(
                id: point.id,
                month: point.month,
                shortLabel: shortLabel,
                fullMonthLabel: Self.formattedMonthTitle(year: point.year, month: point.month),
                averageKcal: point.averageCaloriesKcal,
                averageProteinG: point.averageProteinG,
                averageCarbsG: point.averageCarbsG,
                averageFatG: point.averageFatG,
                loggedDayCount: point.loggedDayCount,
                daysInMonth: point.daysInMonth,
                mealCount: point.mealCount,
                isCurrentMonth: point.year == current.year && point.month == current.month
            )
        }
    }

    private var macroAverages: (protein: Double, carbs: Double, fat: Double) {
        let calendar = Calendar.current
        let points = effectivePoints
        let priorCompleted = points.filter { !calendar.isDateInToday($0.date) && $0.mealCount > 0 }
        let loggedAny = points.filter { $0.mealCount > 0 }
        let sample = priorCompleted.isEmpty ? loggedAny : priorCompleted
        guard !sample.isEmpty else {
            return (0, 0, 0)
        }

        let divisor = Double(sample.count)
        let protein = sample.reduce(0.0) { $0 + $1.proteinG } / divisor
        let carbs = sample.reduce(0.0) { $0 + $1.carbsG } / divisor
        let fat = sample.reduce(0.0) { $0 + $1.fatG } / divisor
        return (protein, carbs, fat)
    }

    private var weeklyNutrientSummary: (loggedDayCount: Int, averages: NutritionSnapshot) {
        let completedMeals = store.weekMeals.filter { !$0.isDeleted && $0.aiStatus != .pending }
        let loggedDays = Set(completedMeals.map(\.localDate))
        guard !loggedDays.isEmpty else {
            return (0, .zero)
        }

        let totals = NutritionSnapshot.sum(completedMeals.map(\.totalNutrition))
        let averages = totals.scaled(by: 1.0 / Double(loggedDays.count))
        return (loggedDays.count, averages)
    }

    private var dateRangeSubtitle: String? {
        guard let first = effectivePoints.first?.date,
              let last = effectivePoints.last?.date
        else {
            return nil
        }

        return Self.formattedDateRange(first: first, last: last)
    }

    // MARK: - Formatting & Window Helpers

    nonisolated private static func gregorianCalendar(from base: Calendar = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = base.timeZone
        return calendar
    }

    nonisolated private static func emptyMonthPoints(
        year: Int,
        month: Int,
        calendar: Calendar = .current
    ) -> [DayCaloriePoint] {
        let gregorian = gregorianCalendar(from: calendar)
        guard (1...9999).contains(year),
              (1...12).contains(month),
              let firstRaw = gregorian.date(from: DateComponents(year: year, month: month, day: 1)),
              let dayRange = gregorian.range(of: .day, in: .month, for: firstRaw)
        else {
            return []
        }

        let firstOfMonth = gregorian.startOfDay(for: firstRaw)
        return dayRange.compactMap { day -> DayCaloriePoint? in
            let dayDate: Date
            if day == 1 {
                dayDate = firstOfMonth
            } else if let shifted = gregorian.date(byAdding: .day, value: day - 1, to: firstOfMonth) {
                dayDate = gregorian.startOfDay(for: shifted)
            } else {
                return nil
            }
            return DayCaloriePoint(
                localDate: String(format: "%04d-%02d-%02d", year, month, day),
                date: dayDate,
                caloriesKcal: 0,
                proteinG: 0,
                carbsG: 0,
                fatG: 0,
                mealCount: 0
            )
        }
    }

    nonisolated private static func emptyYearPoints(
        year: Int,
        calendar: Calendar = .current
    ) -> [MonthCaloriePoint] {
        let gregorian = gregorianCalendar(from: calendar)
        guard (1...9999).contains(year) else { return [] }

        return (1...12).compactMap { month -> MonthCaloriePoint? in
            guard let firstRaw = gregorian.date(from: DateComponents(year: year, month: month, day: 1)),
                  let dayRange = gregorian.range(of: .day, in: .month, for: firstRaw)
            else {
                return nil
            }
            return MonthCaloriePoint(
                year: year,
                month: month,
                date: gregorian.startOfDay(for: firstRaw),
                averageCaloriesKcal: 0,
                averageProteinG: 0,
                averageCarbsG: 0,
                averageFatG: 0,
                loggedDayCount: 0,
                daysInMonth: dayRange.count,
                mealCount: 0
            )
        }
    }

    nonisolated internal static func parseYearMonth(from localDate: String) -> (year: Int, month: Int)? {
        let trimmed = localDate.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...9999).contains(year),
              (1...12).contains(month),
              (1...31).contains(day)
        else {
            return nil
        }
        return (year: year, month: month)
    }

    nonisolated internal static func mondayFirstLeadingEmptyDays(
        year: Int,
        month: Int,
        calendar: Calendar = .current
    ) -> Int {
        let gregorian = gregorianCalendar(from: calendar)
        guard (1...9999).contains(year),
              (1...12).contains(month),
              let firstOfMonth = gregorian.date(
                  from: DateComponents(year: year, month: month, day: 1, hour: 12)
              )
        else {
            return 0
        }
        let weekday = gregorian.component(.weekday, from: firstOfMonth)
        return (weekday + 5) % 7
    }

    nonisolated internal static func stepMonth(
        year: Int,
        month: Int,
        by delta: Int
    ) -> (year: Int, month: Int) {
        let clampedMonth = min(12, max(1, month))
        let totalMonths = (year * 12) + (clampedMonth - 1) + delta
        let safeTotal = max(12, totalMonths)
        let newYear = safeTotal / 12
        let newMonth = (safeTotal % 12) + 1
        return (year: newYear, month: newMonth)
    }

    nonisolated internal static func monthHeaderTitle(
        year: Int,
        month: Int,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let gregorian = gregorianCalendar(from: calendar)
        let comps = gregorian.dateComponents([.year, .month], from: referenceDate)
        guard let currentYear = comps.year, let currentMonth = comps.month else {
            return "Month"
        }
        if year == currentYear && month == currentMonth {
            return "This month"
        }
        let lastMonth = stepMonth(year: currentYear, month: currentMonth, by: -1)
        if year == lastMonth.year && month == lastMonth.month {
            return "Last month"
        }
        return "Month"
    }

    nonisolated internal static func yearHeaderTitle(
        year: Int,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let gregorian = gregorianCalendar(from: calendar)
        let currentYear = gregorian.component(.year, from: referenceDate)
        if year == currentYear {
            return "This year"
        }
        if year == currentYear - 1 {
            return "Last year"
        }
        return "Year"
    }

    nonisolated internal static func formattedMonthTitle(
        year: Int,
        month: Int,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let gregorian = gregorianCalendar(from: calendar)
        guard (1...9999).contains(year),
              (1...12).contains(month),
              let date = gregorian.date(
                  from: DateComponents(year: year, month: month, day: 1, hour: 12)
              )
        else {
            return String(format: "%04d-%02d", year, month)
        }
        let style = Date.FormatStyle(locale: locale, calendar: gregorian, timeZone: gregorian.timeZone)
            .month(.wide)
            .year()
        return date.formatted(style)
    }

    nonisolated internal static func headerTitle(
        anchorDate: Date,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let anchorDay = calendar.startOfDay(for: anchorDate)
        let today = calendar.startOfDay(for: referenceDate)
        if calendar.isDate(anchorDay, inSameDayAs: today) {
            return "This week"
        }
        if let lastWeekDay = calendar.date(byAdding: .day, value: -7, to: today),
           calendar.isDate(anchorDay, inSameDayAs: lastWeekDay)
        {
            return "Last week"
        }
        return "Week"
    }

    nonisolated internal static func canStepNextWeek(
        anchorDate: Date,
        selectedDate: Date,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        let anchorDay = calendar.startOfDay(for: anchorDate)
        let maxAnchorDay = max(
            calendar.startOfDay(for: referenceDate),
            calendar.startOfDay(for: selectedDate)
        )
        return anchorDay < maxAnchorDay
    }

    nonisolated internal static func formattedDateRange(
        first: Date,
        last: Date,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let currentYear = calendar.component(.year, from: referenceDate)
        let firstYear = calendar.component(.year, from: first)
        let lastYear = calendar.component(.year, from: last)
        let firstMonth = calendar.component(.month, from: first)
        let lastMonth = calendar.component(.month, from: last)
        let firstDay = calendar.component(.day, from: first)
        let lastDay = calendar.component(.day, from: last)

        let includeYear = firstYear != currentYear || lastYear != currentYear
        let monthStyle = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)

        if firstYear == lastYear && firstMonth == lastMonth {
            if includeYear {
                let monthAbbrev = last.formatted(monthStyle.month(.abbreviated))
                return "\(firstDay) \u{2013} \(lastDay) \(monthAbbrev) \(lastYear)"
            }
            let monthWide = last.formatted(monthStyle.month(.wide))
            return "\(firstDay) \u{2013} \(lastDay) \(monthWide)"
        }

        let firstMonthAbbrev = first.formatted(monthStyle.month(.abbreviated))
        let lastMonthAbbrev = last.formatted(monthStyle.month(.abbreviated))

        if firstYear == lastYear {
            if includeYear {
                return "\(firstDay) \(firstMonthAbbrev) \u{2013} \(lastDay) \(lastMonthAbbrev) \(lastYear)"
            }
            return "\(firstDay) \(firstMonthAbbrev) \u{2013} \(lastDay) \(lastMonthAbbrev)"
        }

        return "\(firstDay) \(firstMonthAbbrev) \(firstYear) \u{2013} \(lastDay) \(lastMonthAbbrev) \(lastYear)"
    }

    nonisolated internal static func formattedFullDateLabel(
        for date: Date,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let dateYear = calendar.component(.year, from: date)
        let currentYear = calendar.component(.year, from: referenceDate)
        let baseStyle = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.abbreviated)
            .month(.abbreviated)
            .day()
        if dateYear != currentYear {
            return date.formatted(baseStyle.year())
        }
        return date.formatted(baseStyle)
    }

    // MARK: - Helpers & Actions

    private func handleScopeChange(from oldScope: TrendPeriodScope, to newScope: TrendPeriodScope) {
        let gregorian = Self.gregorianCalendar(from: .current)
        if oldScope == .week, newScope == .month, monthSnapshot == nil {
            let comps = gregorian.dateComponents([.year, .month], from: store.weekAnchorDate)
            if let year = comps.year, let month = comps.month {
                viewedMonthYear = year
                viewedMonth = month
            }
        } else if oldScope == .month, newScope == .year, yearSnapshot == nil {
            viewedYear = viewedMonthYear
        } else if oldScope == .week, newScope == .year, yearSnapshot == nil {
            let year = gregorian.component(.year, from: store.weekAnchorDate)
            viewedYear = year
        }
    }

    private func handleBarTap(_ day: NNWeekDayPoint) {
        guard let point = effectivePoints.first(where: { $0.localDate == day.id }) else {
            return
        }

        UISelectionFeedbackGenerator().selectionChanged()

        if isSheetMode {
            if inspectedDayId == day.id {
                onSelectDay?(point.date)
            } else {
                withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
                    inspectedDayId = day.id
                }
            }
        } else {
            withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
                inspectedDayId = day.id
            }
            onSelectDay?(point.date)
        }
    }

    private func openDay(_ day: NNWeekDayPoint) {
        guard let point = effectivePoints.first(where: { $0.localDate == day.id }) else {
            return
        }
        onSelectDay?(point.date)
    }

    private func handleMonthDayTap(_ cell: NNMonthDayCell) {
        guard let point = effectiveMonthPoints.first(where: { $0.localDate == cell.id }) else {
            return
        }

        UISelectionFeedbackGenerator().selectionChanged()

        if isSheetMode {
            if inspectedDayId == cell.id {
                onSelectDay?(point.date)
            } else {
                withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
                    inspectedDayId = cell.id
                }
            }
        } else {
            withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
                inspectedDayId = cell.id
            }
            onSelectDay?(point.date)
        }
    }

    private func openMonthDay(_ cell: NNMonthDayCell) {
        guard let point = effectiveMonthPoints.first(where: { $0.localDate == cell.id }) else {
            return
        }
        onSelectDay?(point.date)
    }

    private func handleYearMonthTap(_ point: NNYearMonthPoint) {
        if inspectedMonthId == point.id {
            openYearMonth(point)
        } else {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
                inspectedMonthId = point.id
            }
        }
    }

    private func openYearMonth(_ point: NNYearMonthPoint) {
        let source = effectiveYearPoints.first(where: { $0.id == point.id })
        openMonthFromYear(
            year: source?.year ?? viewedYear,
            month: source?.month ?? point.month
        )
    }

    private func openMonthFromYear(year: Int, month: Int) {
        UISelectionFeedbackGenerator().selectionChanged()
        viewedMonthYear = year
        viewedMonth = month
        inspectedDayId = nil
        withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
            scope = .month
        }
    }

    private func stepWeek(by weeks: Int) {
        Task { @MainActor in
            try? await store.stepWeek(by: weeks)
        }
    }

    private func jumpToCurrentWeek() {
        inspectedDayId = nil
        Task { @MainActor in
            try? await store.setWeekAnchorDate(Date())
        }
    }

    private func stepMonth(by delta: Int) {
        if delta > 0 && !canStepNextMonth { return }
        if delta < 0 && !canStepPreviousMonth { return }
        let stepped = Self.stepMonth(year: viewedMonthYear, month: viewedMonth, by: delta)
        viewedMonthYear = stepped.year
        viewedMonth = stepped.month
        inspectedDayId = nil
    }

    private func jumpToCurrentMonth() {
        let current = currentYearMonth
        viewedMonthYear = current.year
        viewedMonth = current.month
        inspectedDayId = nil
    }

    private func stepYear(by delta: Int) {
        if delta > 0 && !canStepNextYear { return }
        if delta < 0 && !canStepPreviousYear { return }
        viewedYear = max(1, viewedYear + delta)
        inspectedMonthId = nil
    }

    private func jumpToCurrentYear() {
        viewedYear = currentYearMonth.year
        inspectedMonthId = nil
    }

    private func clearInspectedDayIfOutsideWeek(endingAt anchorDate: Date) {
        guard let inspectedDayId else { return }
        let calendar = Calendar.current
        let anchorStart = calendar.startOfDay(for: anchorDate)
        let windowDates = Set((-6...0).compactMap { offset -> String? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: anchorStart) else {
                return nil
            }
            return NomNomAppStore.localDateString(for: date)
        })
        if !windowDates.contains(inspectedDayId) {
            self.inspectedDayId = nil
        }
    }

    private func clearInspectedDayIfOutsideMonth(year: Int, month: Int) {
        guard let inspectedDayId else { return }
        let prefix = String(format: "%04d-%02d-", year, month)
        if !inspectedDayId.hasPrefix(prefix) {
            self.inspectedDayId = nil
        }
    }

    @MainActor
    private func loadLoggedDateBounds() async {
        do {
            let bounds = try await store.loggedDateBounds()
            guard !Task.isCancelled else { return }
            if let earliest = bounds.earliest, let parsed = Self.parseYearMonth(from: earliest) {
                earliestLoggedYear = parsed.year
                earliestLoggedMonth = parsed.month
            } else {
                earliestLoggedYear = nil
                earliestLoggedMonth = nil
            }
        } catch {
            // Retain previously fetched bounds on transient error or cancellation.
        }
    }

    private enum PhotoTarget {
        case week
        case month
    }

    private func setPhotoEntries(_ entries: [TrendPhotoEntry], for target: PhotoTarget) {
        switch target {
        case .week:
            weekPhotoEntries = entries
        case .month:
            monthPhotoEntries = entries
        }
    }

    @MainActor
    private func loadPhotos(for rawMeals: [Meal], target: PhotoTarget) async {
        let sorted = rawMeals
            .filter { !$0.isDeleted }
            .sorted {
                if $0.eatenAt != $1.eatenAt { return $0.eatenAt > $1.eatenAt }
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString > $1.id.uuidString
            }

        guard !sorted.isEmpty else {
            setPhotoEntries([], for: target)
            return
        }

        let localResult: (entries: [TrendPhotoEntry], missing: [(meal: Meal, photoId: UUID)]) = await Task.detached(priority: .userInitiated) {
            var entries: [TrendPhotoEntry] = []
            var missing: [(meal: Meal, photoId: UUID)] = []
            for meal in sorted {
                if let primaryData = AppPhotoStorage.loadPrimaryPhotoData(for: meal) {
                    entries.append(TrendPhotoEntry(meal: meal, imageData: primaryData))
                } else if let firstPhotoId = meal.photoIds.first {
                    missing.append((meal, firstPhotoId))
                }
            }
            return (entries, missing)
        }.value

        guard !Task.isCancelled else { return }
        setPhotoEntries(localResult.entries, for: target)

        guard store.isSignedIn, !store.isOffline, !localResult.missing.isEmpty else { return }

        var entriesByMealId: [UUID: TrendPhotoEntry] = Dictionary(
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
                entriesByMealId[mealId] = TrendPhotoEntry(meal: candidate.meal, imageData: downloaded)
                setPhotoEntries(sorted.compactMap { entriesByMealId[$0.id] }, for: target)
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

private struct TrendPhotoEntry: Identifiable, Sendable {
    var id: UUID { meal.id }
    let meal: Meal
    let imageData: Data
}

private struct TrendNutrientRow: Identifiable, Sendable {
    let id: String
    let label: String
    let average: Double
    let reference: Double
    let formattedAverage: String
    let formattedReference: String
}
