import Foundation
import SwiftUI

// MARK: - NNMonthDayCell

/// Single day cell displayed inside `NNMonthCalendarTrend`.
public struct NNMonthDayCell: Identifiable, Sendable, Hashable {
    public let id: String
    public let dayNumber: Int
    public let fullDateLabel: String
    public let kcal: Double
    public let proteinG: Double?
    public let carbsG: Double?
    public let fatG: Double?
    public let mealCount: Int
    public let isToday: Bool
    public let isFuture: Bool

    public init(
        id: String,
        dayNumber: Int,
        fullDateLabel: String,
        kcal: Double,
        proteinG: Double? = nil,
        carbsG: Double? = nil,
        fatG: Double? = nil,
        mealCount: Int = 0,
        isToday: Bool = false,
        isFuture: Bool = false
    ) {
        self.id = id
        self.dayNumber = dayNumber
        self.fullDateLabel = fullDateLabel
        self.kcal = kcal
        self.proteinG = proteinG
        self.carbsG = carbsG
        self.fatG = fatG
        self.mealCount = mealCount
        self.isToday = isToday
        self.isFuture = isFuture
    }
}

// MARK: - NNMonthCalendarTrend

/// Calm, tactile Monday-first monthly calendar heatmap + daily-average macro bars matching `NNWeekTrend`.
///
/// Uses nomnom's calm stone/persimmon palette with zero red states; text on solid `NNColor.accent`
/// is always `NNColor.onAccent` (`stone950` ink), never white.
public struct NNMonthCalendarTrend: View {
    /// Target-relative calorie intensity tier for a monthly calendar day cell.
    public enum IntensityTier: String, Sendable, Hashable, CaseIterable {
        case none
        case light
        case onTarget
        case high
    }

    /// Monday-first single-letter weekday column headers.
    public nonisolated static let weekdayHeaders: [String] = ["M", "T", "W", "T", "F", "S", "S"]

    private static let gridColumns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 6),
        count: 7
    )

    public let days: [NNMonthDayCell]
    public let leadingEmptyDays: Int
    public let targetKcal: Double
    public let averageDailyKcal: Double
    public let loggedDayCount: Int
    public let daysInMonth: Int
    public let averageProtein: NNMacroProgress
    public let averageCarbs: NNMacroProgress
    public let averageFat: NNMacroProgress
    public let selectedDayId: String?
    public let openDayLabel: String?
    public let helperNote: String?
    public let onSelectDay: ((NNMonthDayCell) -> Void)?
    public let onOpenDay: ((NNMonthDayCell) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        days: [NNMonthDayCell],
        leadingEmptyDays: Int = 0,
        targetKcal: Double = 2100,
        averageDailyKcal: Double,
        loggedDayCount: Int,
        daysInMonth: Int,
        averageProtein: NNMacroProgress,
        averageCarbs: NNMacroProgress,
        averageFat: NNMacroProgress,
        selectedDayId: String? = nil,
        openDayLabel: String? = nil,
        helperNote: String? = nil,
        onSelectDay: ((NNMonthDayCell) -> Void)? = nil,
        onOpenDay: ((NNMonthDayCell) -> Void)? = nil
    ) {
        self.days = days
        self.leadingEmptyDays = leadingEmptyDays
        self.targetKcal = targetKcal
        self.averageDailyKcal = averageDailyKcal
        self.loggedDayCount = loggedDayCount
        self.daysInMonth = daysInMonth
        self.averageProtein = averageProtein
        self.averageCarbs = averageCarbs
        self.averageFat = averageFat
        self.selectedDayId = selectedDayId
        self.openDayLabel = openDayLabel
        self.helperNote = helperNote
        self.onSelectDay = onSelectDay
        self.onOpenDay = onOpenDay
    }

    // MARK: - Public Static Helpers

    /// Formats a compact calorie label suited to 42–48pt calendar tiles (e.g. `"840"` for `< 1000`, `"2.1k"` for `>= 1000`).
    public nonisolated static func compactCellKcal(_ kcal: Double) -> String {
        guard kcal.isFinite, kcal > 0 else { return "0" }
        let rounded = Int(kcal.rounded())
        if rounded < 1000 {
            return String(rounded)
        }
        let tenths = Int((Double(rounded) / 100.0).rounded())
        if tenths >= 100 {
            let wholeThousands = Int((Double(rounded) / 1000.0).rounded())
            return "\(wholeThousands)k"
        }
        let whole = tenths / 10
        let fraction = tenths % 10
        return "\(whole).\(fraction)k"
    }

    /// Maps a day's logged calories relative to `targetKcal` into a calm heatmap intensity tier.
    ///
    /// - `mealCount <= 0` -> `.none`
    /// - `ratio < 0.65` -> `.light`
    /// - `0.65...1.15` -> `.onTarget`
    /// - `ratio > 1.15` -> `.high`
    public nonisolated static func intensityTier(
        kcal: Double,
        targetKcal: Double,
        mealCount: Int
    ) -> IntensityTier {
        guard mealCount > 0 else { return .none }
        let safeKcal = kcal.isFinite ? max(0, kcal) : 0
        guard targetKcal.isFinite, targetKcal > 0 else {
            return safeKcal > 0 ? .onTarget : .light
        }
        let ratio = safeKcal / targetKcal
        if ratio < 0.65 {
            return .light
        }
        if ratio <= 1.15 {
            return .onTarget
        }
        return .high
    }

    /// Clamps Monday-first leading empty calendar slots to the valid `0...6` range.
    public nonisolated static func clampedLeadingEmptyDays(_ count: Int) -> Int {
        max(0, min(6, count))
    }

    // MARK: - Derived State

    private var safeAverageDailyKcal: Double {
        averageDailyKcal.isFinite ? max(0, averageDailyKcal) : 0
    }

    private var loggedDaysSummary: String {
        "\(max(0, loggedDayCount))/\(max(0, daysInMonth)) days"
    }

    private var clampedLeadingOffset: Int {
        Self.clampedLeadingEmptyDays(leadingEmptyDays)
    }

    internal var selectedDay: NNMonthDayCell? {
        guard let selectedDayId else { return nil }
        return days.first { $0.id == selectedDayId }
    }

    internal var resolvedOpenDayLabel: String {
        if let openDayLabel {
            let trimmed = openDayLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "Open day"
    }

    // MARK: - Body

    public var body: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s4) {
            NNCard {
                VStack(alignment: .leading, spacing: 0) {
                    summaryHeader

                    weekdayHeaderRow
                        .padding(.top, NNSpacing.s4)
                        .padding(.bottom, NNSpacing.s2)

                    calendarGrid

                    intensityLegend
                        .padding(.top, NNSpacing.s3)

                    if let selectedDay {
                        selectedDayStrip(for: selectedDay)
                    }
                }
                .animation(
                    reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durFast),
                    value: selectedDayId
                )
            }

            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Monthly macros")
                        .nnOverlineStyle()
                    Spacer()
                    Text("Daily avg")
                        .nnOverlineStyle()
                }
                .padding(.horizontal, NNSpacing.s1)

                NNCard {
                    HStack(spacing: 14) {
                        NNMacroBar(macro: .protein, value: averageProtein.value, target: averageProtein.target)
                        NNMacroBar(macro: .carbs, value: averageCarbs.value, target: averageCarbs.target)
                        NNMacroBar(macro: .fat, value: averageFat.value, target: averageFat.target)
                    }
                }
            }

            if let helperNote, !helperNote.isEmpty {
                Text(helperNote)
                    .nnTextStyle(.subhead)
                    .foregroundStyle(NNColor.textSecondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - Subviews

    private var summaryHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(NNFormatting.kcal(safeAverageDailyKcal))
                        .nnTextStyle(.numLg)
                        .foregroundStyle(NNColor.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text("avg kcal a day")
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: NNSpacing.s2)

                Text(loggedDaysSummary)
                    .nnTextStyle(.numXs)
                    .foregroundStyle(NNColor.textTertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(NNFormatting.kcal(safeAverageDailyKcal))
                        .nnTextStyle(.numLg)
                        .foregroundStyle(NNColor.textPrimary)
                        .lineLimit(1)
                    Text("avg kcal a day")
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textSecondary)
                        .lineLimit(1)
                }

                Text(loggedDaysSummary)
                    .nnTextStyle(.numXs)
                    .foregroundStyle(NNColor.textTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(NNFormatting.kcal(safeAverageDailyKcal)) avg kcal a day, \(max(0, loggedDayCount)) of \(max(0, daysInMonth)) days logged"
        )
    }

    private var weekdayHeaderRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(Self.weekdayHeaders.enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .nnTextStyle(.caption)
                    .foregroundStyle(NNColor.textTertiary)
                    .frame(maxWidth: .infinity)
                    .lineLimit(1)
            }
        }
        .accessibilityHidden(true)
    }

    private var calendarGrid: some View {
        LazyVGrid(columns: Self.gridColumns, spacing: 6) {
            ForEach(0..<clampedLeadingOffset, id: \.self) { _ in
                Color.clear
                    .frame(height: 46)
                    .accessibilityHidden(true)
            }

            ForEach(days) { cell in
                dayCellButton(for: cell)
            }
        }
    }

    @ViewBuilder
    private func dayCellButton(for cell: NNMonthDayCell) -> some View {
        let selected = isSelected(cell)
        if let onSelectDay {
            Button {
                withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
                    onSelectDay(cell)
                }
            } label: {
                dayCellContent(for: cell, isSelected: selected)
            }
            .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))
            .accessibilityLabel(dayAccessibilityLabel(for: cell))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
        } else {
            dayCellContent(for: cell, isSelected: selected)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(dayAccessibilityLabel(for: cell))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
        }
    }

    private func dayCellContent(for cell: NNMonthDayCell, isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let foreground = cellTextColor(for: cell, isSelected: isSelected)
        let isEmphasized = isSelected || cell.mealCount > 0 || cell.isToday

        return VStack(spacing: 2) {
            Text("\(cell.dayNumber)")
                .font(NNFont.sans(size: 13, weight: isEmphasized ? .semibold : .medium, relativeTo: .footnote))
                .foregroundStyle(foreground)
                .lineLimit(1)

            if shouldShowCellKcal(for: cell) {
                Text(Self.compactCellKcal(cell.kcal))
                    .font(NNFont.mono(size: 9.5, weight: .medium, relativeTo: .caption2))
                    .tracking(-0.02 * 9.5)
                    .foregroundStyle(isSelected ? NNColor.onAccent.opacity(0.85) : foreground.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .background(cellFillColor(for: cell, isSelected: isSelected), in: shape)
        .overlay {
            if cell.isToday && !isSelected {
                shape
                    .strokeBorder(NNColor.accent, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
    }

    private var intensityLegend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                legendItem(label: "None", color: NNColor.fill1.opacity(0.70))
                legendItem(label: "Light", color: NNColor.accentSoft)
                legendItem(label: "On target", color: NNColor.accent.opacity(0.32))
                legendItem(label: "Higher", color: NNColor.accent.opacity(0.55))
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    legendItem(label: "None", color: NNColor.fill1.opacity(0.70))
                    legendItem(label: "Light", color: NNColor.accentSoft)
                }
                HStack(spacing: 12) {
                    legendItem(label: "On target", color: NNColor.accent.opacity(0.32))
                    legendItem(label: "Higher", color: NNColor.accent.opacity(0.55))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Calorie intensity scale: None, Light, On target, Higher")
    }

    private func legendItem(label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .nnTextStyle(.caption)
                .foregroundStyle(NNColor.textTertiary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func selectedDayStrip(for cell: NNMonthDayCell) -> some View {
        let dateText = displayDateLabel(for: cell)
        let mealsText = mealCountLabel(for: cell.mealCount)
        let safeKcal = cell.kcal.isFinite ? max(0, cell.kcal) : 0
        let kcalText = NNFormatting.kcalWithUnit(safeKcal)
        let showMacros = cell.mealCount > 0 && (cell.proteinG != nil || cell.carbsG != nil || cell.fatG != nil)

        return VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(NNColor.borderHairline)
                .frame(height: 1)
                .padding(.top, NNSpacing.s4)
                .padding(.bottom, NNSpacing.s3)

            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                if let onOpenDay {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 0) {
                            selectedHeaderLabels(title: dateText, subtitle: mealsText, fixedHorizontal: true)
                            Spacer(minLength: NNSpacing.s2)
                            openDayButton(for: cell, action: onOpenDay)
                        }

                        VStack(alignment: .leading, spacing: NNSpacing.s2) {
                            selectedHeaderLabels(title: dateText, subtitle: mealsText, fixedHorizontal: false)
                            openDayButton(for: cell, action: onOpenDay)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(dateText)
                                .font(NNFont.sans(size: 15, weight: .semibold, relativeTo: .subheadline))
                                .tracking(-0.15)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            Spacer(minLength: NNSpacing.s2)

                            Text(mealsText)
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        selectedHeaderLabels(title: dateText, subtitle: mealsText, fixedHorizontal: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if showMacros {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(kcalText)
                                .font(NNFont.mono(size: 14, weight: .medium, relativeTo: .subheadline))
                                .tracking(-0.28)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            Spacer(minLength: NNSpacing.s2)

                            NNTrendCompactMacroReadout(
                                protein: cell.proteinG,
                                carbs: cell.carbsG,
                                fat: cell.fatG
                            )
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        VStack(alignment: .leading, spacing: NNSpacing.s1) {
                            Text(kcalText)
                                .font(NNFont.mono(size: 14, weight: .medium, relativeTo: .subheadline))
                                .tracking(-0.28)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)

                            NNTrendCompactMacroReadout(
                                protein: cell.proteinG,
                                carbs: cell.carbsG,
                                fat: cell.fatG
                            )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Text(kcalText)
                        .font(NNFont.mono(size: 14, weight: .medium, relativeTo: .subheadline))
                        .tracking(-0.28)
                        .foregroundStyle(NNColor.textPrimary)
                        .lineLimit(1)
                }
            }
        }
        .transition(.opacity)
    }

    private func selectedHeaderLabels(
        title: String,
        subtitle: String,
        fixedHorizontal: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(NNFont.sans(size: 15, weight: .semibold, relativeTo: .subheadline))
                .tracking(-0.15)
                .foregroundStyle(NNColor.textPrimary)
                .lineLimit(1)
                .fixedSize(horizontal: fixedHorizontal, vertical: false)

            Text(subtitle)
                .nnTextStyle(.footnote)
                .foregroundStyle(NNColor.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: fixedHorizontal, vertical: false)
        }
    }

    private func openDayButton(
        for cell: NNMonthDayCell,
        action: @escaping (NNMonthDayCell) -> Void
    ) -> some View {
        NNButton(
            resolvedOpenDayLabel,
            variant: .secondary,
            size: .sm,
            iconRight: .chevronRight,
            iconWeight: .regular
        ) {
            action(cell)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Cell Styling & Formatting Helpers

    private func isSelected(_ cell: NNMonthDayCell) -> Bool {
        selectedDay?.id == cell.id
    }

    private func cellFillColor(for cell: NNMonthDayCell, isSelected: Bool) -> Color {
        if isSelected {
            return NNColor.accent
        }
        switch Self.intensityTier(kcal: cell.kcal, targetKcal: targetKcal, mealCount: cell.mealCount) {
        case .none:
            return NNColor.fill1.opacity(cell.isFuture ? 0.35 : 0.70)
        case .light:
            return NNColor.accentSoft
        case .onTarget:
            return NNColor.accent.opacity(0.32)
        case .high:
            return NNColor.accent.opacity(0.55)
        }
    }

    private func cellTextColor(for cell: NNMonthDayCell, isSelected: Bool) -> Color {
        if isSelected {
            // Text on solid persimmon is ALWAYS ink (`stone950`), NEVER white.
            return NNColor.onAccent
        }
        if cell.mealCount <= 0 {
            return cell.isFuture ? NNColor.textTertiary.opacity(0.6) : NNColor.textTertiary
        }
        return NNColor.textPrimary
    }

    internal func shouldShowCellKcal(for cell: NNMonthDayCell) -> Bool {
        cell.mealCount > 0 && cell.kcal.isFinite && cell.kcal > 0
    }

    internal func displayDateLabel(for cell: NNMonthDayCell) -> String {
        let trimmed = cell.fullDateLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return "Day \(cell.dayNumber)"
    }

    internal func mealCountLabel(for mealCount: Int) -> String {
        if mealCount <= 0 {
            return "No meals logged"
        }
        return mealCount == 1 ? "1 meal" : "\(mealCount) meals"
    }

    internal func dayAccessibilityLabel(for cell: NNMonthDayCell) -> String {
        let dateLabel = displayDateLabel(for: cell)
        let safeKcal = cell.kcal.isFinite ? max(0, cell.kcal) : 0
        var parts: [String] = [dateLabel]
        if cell.mealCount <= 0 {
            parts.append("no meals logged")
        } else {
            parts.append(NNFormatting.kcalWithUnit(safeKcal))
            parts.append(cell.mealCount == 1 ? "1 meal" : "\(cell.mealCount) meals")
        }
        if cell.isToday && !dateLabel.localizedCaseInsensitiveContains("today") {
            parts.append("today")
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - NNYearMonthPoint

/// Single month column displayed inside `NNYearTrend`.
public struct NNYearMonthPoint: Identifiable, Sendable, Hashable {
    public let id: String
    public let month: Int
    public let shortLabel: String
    public let fullMonthLabel: String
    public let averageKcal: Double
    public let averageProteinG: Double
    public let averageCarbsG: Double
    public let averageFatG: Double
    public let loggedDayCount: Int
    public let daysInMonth: Int
    public let mealCount: Int
    public let isCurrentMonth: Bool

    public init(
        id: String,
        month: Int,
        shortLabel: String,
        fullMonthLabel: String,
        averageKcal: Double,
        averageProteinG: Double = 0,
        averageCarbsG: Double = 0,
        averageFatG: Double = 0,
        loggedDayCount: Int = 0,
        daysInMonth: Int = 30,
        mealCount: Int = 0,
        isCurrentMonth: Bool = false
    ) {
        self.id = id
        self.month = month
        self.shortLabel = shortLabel
        self.fullMonthLabel = fullMonthLabel
        self.averageKcal = averageKcal
        self.averageProteinG = averageProteinG
        self.averageCarbsG = averageCarbsG
        self.averageFatG = averageFatG
        self.loggedDayCount = loggedDayCount
        self.daysInMonth = daysInMonth
        self.mealCount = mealCount
        self.isCurrentMonth = isCurrentMonth
    }
}

// MARK: - NNYearTrend

/// 12-month calorie average bar chart + dashed target line + yearly daily-average macro bars matching `NNWeekTrend`.
public struct NNYearTrend: View {
    public let months: [NNYearMonthPoint]
    public let targetKcal: Double
    public let averageDailyKcal: Double
    public let loggedDayCount: Int
    public let totalMealCount: Int
    public let averageProtein: NNMacroProgress
    public let averageCarbs: NNMacroProgress
    public let averageFat: NNMacroProgress
    public let selectedMonthId: String?
    public let openMonthLabel: String?
    public let helperNote: String?
    public let onSelectMonth: ((NNYearMonthPoint) -> Void)?
    public let onOpenMonth: ((NNYearMonthPoint) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        months: [NNYearMonthPoint],
        targetKcal: Double = 2100,
        averageDailyKcal: Double,
        loggedDayCount: Int,
        totalMealCount: Int,
        averageProtein: NNMacroProgress,
        averageCarbs: NNMacroProgress,
        averageFat: NNMacroProgress,
        selectedMonthId: String? = nil,
        openMonthLabel: String? = nil,
        helperNote: String? = nil,
        onSelectMonth: ((NNYearMonthPoint) -> Void)? = nil,
        onOpenMonth: ((NNYearMonthPoint) -> Void)? = nil
    ) {
        self.months = months
        self.targetKcal = targetKcal
        self.averageDailyKcal = averageDailyKcal
        self.loggedDayCount = loggedDayCount
        self.totalMealCount = totalMealCount
        self.averageProtein = averageProtein
        self.averageCarbs = averageCarbs
        self.averageFat = averageFat
        self.selectedMonthId = selectedMonthId
        self.openMonthLabel = openMonthLabel
        self.helperNote = helperNote
        self.onSelectMonth = onSelectMonth
        self.onOpenMonth = onOpenMonth
    }

    // MARK: - Public Static Helpers

    /// Formats the trailing yearly logged-day summary (`"1 day logged"` / `"286 days logged"`).
    public nonisolated static func loggedDaysSummary(loggedDayCount: Int) -> String {
        let count = max(0, loggedDayCount)
        return "\(count) \(count == 1 ? "day" : "days") logged"
    }

    /// Formats a month's logged-day count for the inspection strip (`"29/31 days"` or `"No meals logged"`).
    public nonisolated static func monthLoggedDaysLabel(loggedDayCount: Int, daysInMonth: Int) -> String {
        let safeLogged = max(0, loggedDayCount)
        if safeLogged == 0 {
            return "No meals logged"
        }
        return "\(safeLogged)/\(max(0, daysInMonth)) days"
    }

    // MARK: - Derived State

    private var safeAverageDailyKcal: Double {
        averageDailyKcal.isFinite ? max(0, averageDailyKcal) : 0
    }

    internal var selectedMonth: NNYearMonthPoint? {
        guard let selectedMonthId else { return nil }
        return months.first { $0.id == selectedMonthId }
    }

    private var hasActiveSelection: Bool {
        selectedMonth != nil
    }

    internal var resolvedOpenMonthLabel: String {
        if let openMonthLabel {
            let trimmed = openMonthLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "Open month"
    }

    internal var chartMaxKcal: Double {
        let highest = months.compactMap { $0.averageKcal.isFinite ? max(0, $0.averageKcal) : nil }.max() ?? 0
        let safeTarget = targetKcal.isFinite ? max(0, targetKcal) : 0
        return max(highest, safeTarget, 1) * 1.08
    }

    private var headerAccessibilityLabel: String {
        let safeLogged = max(0, loggedDayCount)
        let safeMeals = max(0, totalMealCount)
        let base = "\(NNFormatting.kcal(safeAverageDailyKcal)) avg kcal a day, \(Self.loggedDaysSummary(loggedDayCount: safeLogged))"
        if safeMeals > 0 {
            return "\(base), \(safeMeals) \(safeMeals == 1 ? "meal" : "meals")"
        }
        return base
    }

    // MARK: - Body

    public var body: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s4) {
            NNCard {
                VStack(alignment: .leading, spacing: 0) {
                    summaryHeader

                    yearBarChart
                        .padding(.top, 24)

                    if let selectedMonth {
                        selectedMonthStrip(for: selectedMonth)
                    }
                }
                .animation(
                    reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durFast),
                    value: selectedMonthId
                )
            }

            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Yearly macros")
                        .nnOverlineStyle()
                    Spacer()
                    Text("Daily avg")
                        .nnOverlineStyle()
                }
                .padding(.horizontal, NNSpacing.s1)

                NNCard {
                    HStack(spacing: 14) {
                        NNMacroBar(macro: .protein, value: averageProtein.value, target: averageProtein.target)
                        NNMacroBar(macro: .carbs, value: averageCarbs.value, target: averageCarbs.target)
                        NNMacroBar(macro: .fat, value: averageFat.value, target: averageFat.target)
                    }
                }
            }

            if let helperNote, !helperNote.isEmpty {
                Text(helperNote)
                    .nnTextStyle(.subhead)
                    .foregroundStyle(NNColor.textSecondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - Subviews

    private var summaryHeader: some View {
        let loggedLabel = Self.loggedDaysSummary(loggedDayCount: loggedDayCount)

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(NNFormatting.kcal(safeAverageDailyKcal))
                        .nnTextStyle(.numLg)
                        .foregroundStyle(NNColor.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text("avg kcal a day")
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: NNSpacing.s2)

                Text(loggedLabel)
                    .nnTextStyle(.numXs)
                    .foregroundStyle(NNColor.textTertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(NNFormatting.kcal(safeAverageDailyKcal))
                        .nnTextStyle(.numLg)
                        .foregroundStyle(NNColor.textPrimary)
                        .lineLimit(1)
                    Text("avg kcal a day")
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textSecondary)
                        .lineLimit(1)
                }

                Text(loggedLabel)
                    .nnTextStyle(.numXs)
                    .foregroundStyle(NNColor.textTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(headerAccessibilityLabel)
    }

    private var yearBarChart: some View {
        let chartHeight: CGFloat = 130
        let safeTarget = targetKcal.isFinite ? max(0, targetKcal) : 0
        let targetRatio = CGFloat(min(1.0, max(0.0, safeTarget / chartMaxKcal)))
        let targetOffsetFromBottom = chartHeight * targetRatio

        return HStack(alignment: .top, spacing: 5) {
            ForEach(months) { month in
                monthColumn(for: month, chartHeight: chartHeight)
            }
        }
        .overlay(alignment: .top) {
            ZStack(alignment: .bottom) {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(NNFormatting.kcal(safeTarget))
                        .nnTextStyle(.numXs)
                        .foregroundStyle(NNColor.textTertiary)
                    NNTrendDashedHorizontalRule()
                        .stroke(
                            NNColor.borderStrong,
                            style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                        )
                        .frame(height: 1)
                }
                .offset(y: -targetOffsetFromBottom)
            }
            .frame(height: chartHeight, alignment: .bottom)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func monthColumn(for point: NNYearMonthPoint, chartHeight: CGFloat) -> some View {
        let selected = isSelected(point)
        if let onSelectMonth {
            Button {
                withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
                    onSelectMonth(point)
                }
            } label: {
                monthColumnContent(for: point, chartHeight: chartHeight)
            }
            .buttonStyle(NNTrendBarButtonStyle())
            .accessibilityLabel(monthAccessibilityLabel(for: point))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
        } else {
            monthColumnContent(for: point, chartHeight: chartHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(monthAccessibilityLabel(for: point))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
        }
    }

    private func monthColumnContent(for point: NNYearMonthPoint, chartHeight: CGFloat) -> some View {
        let safeKcal = point.averageKcal.isFinite ? max(0, point.averageKcal) : 0
        let barRatio = CGFloat(min(1.0, max(0.0, safeKcal / chartMaxKcal)))
        let barHeight = max(4, chartHeight * barRatio)

        return VStack(spacing: 8) {
            ZStack(alignment: .bottom) {
                Color.clear
                UnevenRoundedRectangle(
                    topLeadingRadius: 7,
                    bottomLeadingRadius: 3,
                    bottomTrailingRadius: 3,
                    topTrailingRadius: 7,
                    style: .continuous
                )
                .fill(barFillColor(for: point))
                .opacity(barOpacity(for: point))
                .frame(maxWidth: .infinity)
                .frame(height: barHeight)
            }
            .frame(height: chartHeight, alignment: .bottom)

            monthLabelView(for: point)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private func monthLabelView(for point: NNYearMonthPoint) -> some View {
        let selected = isSelected(point)
        let showCurrentMonthDot = hasActiveSelection && !selected && point.isCurrentMonth
        let reserveIndicatorSlot = onSelectMonth != nil || hasActiveSelection

        return VStack(spacing: 4) {
            Text(point.shortLabel)
                .font(
                    selected
                        ? NNFont.sans(size: 12, weight: .semibold, relativeTo: .caption)
                        : NNFont.caption
                )
                .foregroundStyle(selected ? NNColor.textPrimary : NNColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            if reserveIndicatorSlot {
                ZStack {
                    if selected {
                        Capsule()
                            .fill(NNColor.accent)
                            .frame(width: 10, height: 3)
                    } else if showCurrentMonthDot {
                        Circle()
                            .fill(NNColor.accent)
                            .frame(width: 4, height: 4)
                    }
                }
                .frame(height: 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func selectedMonthStrip(for point: NNYearMonthPoint) -> some View {
        let monthText = displayMonthLabel(for: point)
        let loggedText = Self.monthLoggedDaysLabel(
            loggedDayCount: point.loggedDayCount,
            daysInMonth: point.daysInMonth
        )
        let safeAvgKcal = point.averageKcal.isFinite ? max(0, point.averageKcal) : 0
        let kcalText = "\(NNFormatting.kcal(safeAvgKcal)) avg kcal/day"
        let showMacros = point.loggedDayCount > 0

        return VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(NNColor.borderHairline)
                .frame(height: 1)
                .padding(.top, NNSpacing.s4)
                .padding(.bottom, NNSpacing.s3)

            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                if let onOpenMonth {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 0) {
                            selectedHeaderLabels(title: monthText, subtitle: loggedText, fixedHorizontal: true)
                            Spacer(minLength: NNSpacing.s2)
                            openMonthButton(for: point, action: onOpenMonth)
                        }

                        VStack(alignment: .leading, spacing: NNSpacing.s2) {
                            selectedHeaderLabels(title: monthText, subtitle: loggedText, fixedHorizontal: false)
                            openMonthButton(for: point, action: onOpenMonth)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(monthText)
                                .font(NNFont.sans(size: 15, weight: .semibold, relativeTo: .subheadline))
                                .tracking(-0.15)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            Spacer(minLength: NNSpacing.s2)

                            Text(loggedText)
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        selectedHeaderLabels(title: monthText, subtitle: loggedText, fixedHorizontal: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if showMacros {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(kcalText)
                                .font(NNFont.mono(size: 14, weight: .medium, relativeTo: .subheadline))
                                .tracking(-0.28)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            Spacer(minLength: NNSpacing.s2)

                            NNTrendCompactMacroReadout(
                                protein: point.averageProteinG,
                                carbs: point.averageCarbsG,
                                fat: point.averageFatG
                            )
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        VStack(alignment: .leading, spacing: NNSpacing.s1) {
                            Text(kcalText)
                                .font(NNFont.mono(size: 14, weight: .medium, relativeTo: .subheadline))
                                .tracking(-0.28)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)

                            NNTrendCompactMacroReadout(
                                protein: point.averageProteinG,
                                carbs: point.averageCarbsG,
                                fat: point.averageFatG
                            )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Text(kcalText)
                        .font(NNFont.mono(size: 14, weight: .medium, relativeTo: .subheadline))
                        .tracking(-0.28)
                        .foregroundStyle(NNColor.textPrimary)
                        .lineLimit(1)
                }
            }
        }
        .transition(.opacity)
    }

    private func selectedHeaderLabels(
        title: String,
        subtitle: String,
        fixedHorizontal: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(NNFont.sans(size: 15, weight: .semibold, relativeTo: .subheadline))
                .tracking(-0.15)
                .foregroundStyle(NNColor.textPrimary)
                .lineLimit(1)
                .fixedSize(horizontal: fixedHorizontal, vertical: false)

            Text(subtitle)
                .nnTextStyle(.footnote)
                .foregroundStyle(NNColor.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: fixedHorizontal, vertical: false)
        }
    }

    private func openMonthButton(
        for point: NNYearMonthPoint,
        action: @escaping (NNYearMonthPoint) -> Void
    ) -> some View {
        NNButton(
            resolvedOpenMonthLabel,
            variant: .secondary,
            size: .sm,
            iconRight: .chevronRight,
            iconWeight: .regular
        ) {
            action(point)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Bar Styling & Formatting Helpers

    private func isSelected(_ point: NNYearMonthPoint) -> Bool {
        selectedMonth?.id == point.id
    }

    private func barFillColor(for point: NNYearMonthPoint) -> Color {
        if hasActiveSelection {
            return isSelected(point) ? NNColor.accent : NNColor.fill2
        }
        return point.isCurrentMonth ? NNColor.accent : NNColor.fill2
    }

    internal func barOpacity(for point: NNYearMonthPoint) -> Double {
        if hasActiveSelection && !isSelected(point) {
            return 0.72
        }
        return 1.0
    }

    internal func displayMonthLabel(for point: NNYearMonthPoint) -> String {
        let trimmed = point.fullMonthLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return point.shortLabel
    }

    internal func monthAccessibilityLabel(for point: NNYearMonthPoint) -> String {
        let monthLabel = displayMonthLabel(for: point)
        let safeKcal = point.averageKcal.isFinite ? max(0, point.averageKcal) : 0
        let safeLogged = max(0, point.loggedDayCount)
        let safeDays = max(0, point.daysInMonth)
        var parts: [String] = [monthLabel]
        if safeLogged == 0 {
            parts.append("no meals logged")
        } else {
            parts.append("\(NNFormatting.kcal(safeKcal)) avg kcal a day")
            parts.append("\(safeLogged) of \(safeDays) days logged")
        }
        if point.isCurrentMonth {
            parts.append("current month")
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Shared Private Helpers

private struct NNTrendCompactMacroReadout: View {
    let protein: Double?
    let carbs: Double?
    let fat: Double?

    var body: some View {
        HStack(spacing: 6) {
            macroSegment(letter: "P", value: protein, color: NNColor.macroProteinText)
            Text("\u{00B7}")
                .font(NNFont.mono(size: 12, weight: .regular, relativeTo: .caption))
                .foregroundStyle(NNColor.textTertiary)
            macroSegment(letter: "C", value: carbs, color: NNColor.macroCarbsText)
            Text("\u{00B7}")
                .font(NNFont.mono(size: 12, weight: .regular, relativeTo: .caption))
                .foregroundStyle(NNColor.textTertiary)
            macroSegment(letter: "F", value: fat, color: NNColor.macroFatText)
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(macroAccessibilityLabel)
    }

    private func macroSegment(letter: String, value: Double?, color: Color) -> some View {
        HStack(spacing: 2) {
            Text(letter)
                .font(NNFont.mono(size: 12, weight: .semibold, relativeTo: .caption))
                .foregroundStyle(color)
            Text(formattedMacroValue(value))
                .font(NNFont.mono(size: 12, weight: .medium, relativeTo: .caption))
                .tracking(-0.24)
                .foregroundStyle(NNColor.textSecondary)
        }
        .lineLimit(1)
    }

    private func formattedMacroValue(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "–" }
        return String(Int(value.rounded()))
    }

    private var macroAccessibilityLabel: String {
        func part(_ name: String, _ value: Double?) -> String {
            guard let value, value.isFinite else { return "\(name) none" }
            return "\(name) \(NNFormatting.grams(value))"
        }
        return "\(part("Protein", protein)), \(part("Carbs", carbs)), \(part("Fat", fat))"
    }
}

private struct NNTrendBarButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(
                configuration.isPressed && !reduceMotion ? 0.96 : 1.0,
                anchor: .bottom
            )
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(
                reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durFast),
                value: configuration.isPressed
            )
    }
}

private struct NNTrendDashedHorizontalRule: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}
