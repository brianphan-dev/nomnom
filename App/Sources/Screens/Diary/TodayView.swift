import Foundation
import SwiftUI
import UIKit
import NomNomCore
import NomNomDesignSystem
import NomNomShared

public struct TodayView: View {
    public let store: NomNomAppStore
    public let selectedMealId: UUID?
    public let analyzingMealIds: Set<UUID>
    public let onSelectMeal: (Meal) -> Void
    public let onOpenCapture: (CaptureMode) -> Void
    public let onOpenSettings: () -> Void
    public let onOpenImport: () -> Void
    public let onOpenWeek: () -> Void

    @Environment(\.nnLayoutClass) private var layoutClass
    @State private var showDatePicker = false
    @State private var mealPhotoData: [UUID: Data] = [:]
    @State private var mealPhotoSignatures: [UUID: String] = [:]
    @State private var attemptedCloudPhotoIds: Set<UUID> = []

    public init(
        store: NomNomAppStore,
        selectedMealId: UUID? = nil,
        analyzingMealIds: Set<UUID> = [],
        onSelectMeal: @escaping (Meal) -> Void,
        onOpenCapture: @escaping (CaptureMode) -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenImport: @escaping () -> Void,
        onOpenWeek: @escaping () -> Void = {}
    ) {
        self.store = store
        self.selectedMealId = selectedMealId
        self.analyzingMealIds = analyzingMealIds
        self.onSelectMeal = onSelectMeal
        self.onOpenCapture = onOpenCapture
        self.onOpenSettings = onOpenSettings
        self.onOpenImport = onOpenImport
        self.onOpenWeek = onOpenWeek
    }

    nonisolated public static func chronologicalMeals(_ meals: [Meal]) -> [Meal] {
        meals.sorted {
            if $0.eatenAt != $1.eatenAt { return $0.eatenAt < $1.eatenAt }
            return $0.createdAt < $1.createdAt
        }
    }

    private var sortedMeals: [Meal] {
        Self.chronologicalMeals(store.todayMeals)
    }

    private var isViewingToday: Bool {
        Calendar.current.isDateInToday(store.selectedDate)
    }

    public var body: some View {
        VStack(spacing: 0) {
            NNNavBar(
                largeTitle: headerTitle,
                leading: {
                    NNSyncPill(status: mapSyncStatus(from: store)) {
                        Task {
                            _ = try? await store.syncNow()
                        }
                    }
                },
                trailing: {
                    if !layoutClass.isDualPane {
                        Button(action: onOpenWeek) {
                            Text("Week")
                                .font(NNFont.sans(size: 13, weight: .semibold, relativeTo: .footnote))
                                .foregroundStyle(NNColor.textPrimary)
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .background(NNColor.fill1, in: Capsule())
                        }
                        .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))
                        .accessibilityLabel("Weekly trends")
                    }

                    NNIconButton(
                        icon: .calendar,
                        label: "Pick a date",
                        variant: .filled,
                        size: 36
                    ) {
                        showDatePicker = true
                    }

                    NNIconButton(
                        icon: .settings,
                        label: "Settings",
                        variant: .filled,
                        size: 36,
                        action: onOpenSettings
                    )
                }
            )
            .padding(.top, NNSpacing.s2)

            dateNavigationRow

            if let progress = store.syncProgressText, !progress.isEmpty {
                NNBanner(
                    tone: .neutral,
                    icon: .sparkle,
                    title: "Syncing diary",
                    message: progress
                )
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s2)
                .padding(.bottom, NNSpacing.s1)
                .transition(.opacity)
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    NNDailySummary(
                        kcal: store.todayTotals.caloriesKcal,
                        target: Double(store.targets.caloriesKcal),
                        protein: NNMacroProgress(
                            value: store.todayTotals.proteinG,
                            target: Double(store.targets.proteinG)
                        ),
                        carbs: NNMacroProgress(
                            value: store.todayTotals.carbsG,
                            target: Double(store.targets.carbsG)
                        ),
                        fat: NNMacroProgress(
                            value: store.todayTotals.fatG,
                            target: Double(store.targets.fatG)
                        ),
                        micros: dailyMicros,
                        compact: layoutClass.isCompactCover
                    )

                    mealsSection
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s3)
                .padding(.bottom, layoutClass.isCompactCover ? 116 : 140)
            }
            .refreshable {
                guard store.isSignedIn, !store.isOffline else { return }
                _ = try? await store.syncNow()
            }
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            VStack(spacing: NNSpacing.s2) {
                if let remaining = store.quotaRemaining, remaining <= 3 {
                    quotaPill(remaining: remaining)
                }

                NNCaptureDock(compact: layoutClass.isCompactCover, label: "Log meal") {
                    onOpenCapture(.manual)
                }
            }
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.bottom, layoutClass.isCompactCover ? NNSpacing.s5 : NNSpacing.dockBottomOffset)
        }
        .task(id: mealPhotosTaskKey) {
            await loadMealPhotos(for: sortedMeals)
        }
        .onChange(of: store.isOffline) { wasOffline, isOffline in
            if wasOffline && !isOffline {
                attemptedCloudPhotoIds.removeAll()
            }
        }
        .sheet(isPresented: $showDatePicker) {
            DiaryDatePickerSheet(
                selectedDate: store.selectedDate,
                onSelectDate: { date in
                    showDatePicker = false
                    selectDate(date)
                },
                onClose: {
                    showDatePicker = false
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
        }
    }

    private var dateNavigationRow: some View {
        HStack(spacing: NNSpacing.s2) {
            Button {
                showDatePicker = true
            } label: {
                HStack(spacing: 6) {
                    Text(layoutClass.isCompactCover || !isViewingToday ? compactDateSubtitle : headerSubtitle)
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    NNIconView(.caretDown, size: 11, weight: .bold, color: NNColor.textTertiary)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose date, \(headerSubtitle)")

            Spacer(minLength: NNSpacing.s2)

            if !isViewingToday {
                NNButton("Today", variant: .secondary, size: .sm) {
                    selectDate(Date())
                }
            }

            HStack(spacing: 6) {
                NNIconButton(
                    icon: .back,
                    label: "Previous day",
                    variant: .filled,
                    size: 32,
                    iconSize: 13,
                    weight: .bold
                ) {
                    stepDay(by: -1)
                }

                NNIconButton(
                    icon: .chevronRight,
                    label: "Next day",
                    variant: .filled,
                    size: 32,
                    iconSize: 13,
                    weight: .bold
                ) {
                    stepDay(by: 1)
                }
            }
        }
        .padding(.horizontal, NNSpacing.screenMargin)
        .padding(.top, 2)
        .padding(.bottom, NNSpacing.s1)
    }

    // MARK: - Meals Section

    private var mealsSection: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Meals")
                    .nnOverlineStyle()
                Spacer()
                if !sortedMeals.isEmpty {
                    Text("\(sortedMeals.count) logged")
                        .nnOverlineStyle()
                }
            }
            .padding(.horizontal, NNSpacing.s1)

            if sortedMeals.isEmpty {
                NNCard(tone: .outline, padding: .lg) {
                    VStack(alignment: .leading, spacing: NNSpacing.s2) {
                        Text("Nothing logged yet")
                            .nnTextStyle(.title2)
                            .foregroundStyle(NNColor.textPrimary)

                        Text("Tap Log meal below to describe your meal, add photos, or scan barcodes.")
                            .nnTextStyle(.subhead)
                            .foregroundStyle(NNColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        NNButton(
                            "Import history",
                            variant: .secondary,
                            size: .sm,
                            icon: .importHistory,
                            action: onOpenImport
                        )
                        .padding(.top, NNSpacing.s2)
                    }
                }
            } else {
                NNCard(padding: .custom(NNSpacing.s2)) {
                    VStack(spacing: 0) {
                        ForEach(sortedMeals) { meal in
                            let isPending = meal.aiStatus == .pending
                            let totals = meal.totalNutrition
                            let timeParts = MealTimeSchedule.displayParts(for: meal)
                            NNMealRow(
                                title: meal.title,
                                mealType: timeParts.category,
                                time: timeParts.time,
                                kcal: totals.caloriesKcal,
                                protein: isPending ? nil : totals.proteinG,
                                carbs: isPending ? nil : totals.carbsG,
                                fat: isPending ? nil : totals.fatG,
                                method: meal.captureMethod.nnLoggingMethod,
                                photoData: mealPhotoData[meal.id],
                                pending: isPending,
                                analyzing: analyzingMealIds.contains(meal.id),
                                selected: layoutClass.isDualPane && selectedMealId == meal.id,
                                onTap: { onSelectMeal(meal) }
                            )
                        }
                    }
                }
            }
        }
    }

    private func quotaPill(remaining: Int) -> some View {
        let label = remaining == 1
            ? "1 photo scan left today"
            : "\(remaining) photo scans left today"

        return HStack(spacing: 6) {
            NNIconView(.sparkle, size: 12, weight: .bold, color: NNColor.textSecondary)
            Text(label)
                .nnTextStyle(.caption)
                .foregroundStyle(NNColor.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(NNColor.surfaceChrome))
        }
    }

    // MARK: - Date & Nutrient Formatting

    private var headerTitle: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(store.selectedDate) {
            return "Today"
        }
        if calendar.isDateInYesterday(store.selectedDate) {
            return "Yesterday"
        }
        if calendar.isDateInTomorrow(store.selectedDate) {
            return "Tomorrow"
        }
        return store.selectedDate.formatted(
            .dateTime.weekday(.abbreviated).month(.abbreviated).day()
        )
    }

    private var headerSubtitle: String {
        store.selectedDate.formatted(
            .dateTime.weekday(.wide).month(.wide).day()
        )
    }

    private var compactDateSubtitle: String {
        store.selectedDate.formatted(
            .dateTime.weekday(.abbreviated).month(.abbreviated).day()
        )
    }

    private func selectDate(_ date: Date) {
        Task {
            try? await store.selectDate(date)
        }
    }

    private func stepDay(by delta: Int) {
        if let target = Calendar.current.date(byAdding: .day, value: delta, to: store.selectedDate) {
            selectDate(target)
        }
    }

    private var dailyMicros: [NNMicroValue] {
        guard !sortedMeals.isEmpty else { return [] }
        let totals = store.todayTotals
        var values: [NNMicroValue] = []

        if let fiber = totals.fiberG {
            values.append(NNMicroValue(label: "Fiber", value: NNFormatting.grams(fiber)))
        }
        if let sugar = totals.sugarG {
            values.append(NNMicroValue(label: "Sugar", value: NNFormatting.grams(sugar)))
        }
        if let sodium = totals.sodiumMg {
            values.append(NNMicroValue(label: "Sodium", value: "\(NNFormatting.kcal(sodium)) mg"))
        }
        if let satFat = totals.saturatedFatG {
            values.append(NNMicroValue(label: "Sat. fat", value: NNFormatting.grams(satFat)))
        }
        if let potassium = totals.potassiumMg {
            values.append(NNMicroValue(label: "Potassium", value: "\(NNFormatting.kcal(potassium)) mg"))
        }
        if let iron = totals.ironMg {
            values.append(NNMicroValue(label: "Iron", value: "\(NNFormatting.kcal(iron)) mg"))
        }

        return values
    }

    private var mealPhotosTaskKey: String {
        let mealsKey = sortedMeals
            .map(Self.photoSignature(for:))
            .joined(separator: "|")
        return "\(store.isSignedIn)-\(store.isOffline)|\(mealsKey)"
    }

    private nonisolated static func photoSignature(for meal: Meal) -> String {
        "\(meal.id.uuidString)-\(meal.updatedAt.timeIntervalSince1970)-\(meal.photoIds.count)-\(meal.photoIds.first?.uuidString ?? "")"
    }

    @MainActor
    private func loadMealPhotos(for meals: [Meal]) async {
        let activeIDs = Set(meals.map(\.id))
        var updatedData = mealPhotoData.filter { activeIDs.contains($0.key) }
        var updatedSignatures = mealPhotoSignatures.filter { activeIDs.contains($0.key) }

        var mealsToLoadLocally: [(meal: Meal, signature: String)] = []
        for meal in meals {
            let signature = Self.photoSignature(for: meal)
            if updatedSignatures[meal.id] != signature || (updatedData[meal.id] == nil && !meal.photoIds.isEmpty) {
                mealsToLoadLocally.append((meal, signature))
            }
        }

        if !mealsToLoadLocally.isEmpty {
            let batch = mealsToLoadLocally
            let loadedBatch: [(UUID, String, Data?)] = await Task.detached(priority: .userInitiated) {
                batch.map { entry in
                    let data = AppPhotoStorage.loadPrimaryPhotoData(for: entry.meal)
                    return (entry.meal.id, entry.signature, data)
                }
            }.value

            guard !Task.isCancelled else { return }

            for (mealId, signature, data) in loadedBatch {
                updatedData[mealId] = data
                updatedSignatures[mealId] = signature
            }
        }

        mealPhotoData = updatedData
        mealPhotoSignatures = updatedSignatures

        guard store.isSignedIn, !store.isOffline else { return }

        var missingCloudCandidates: [(mealId: UUID, photoId: UUID)] = []
        for meal in meals {
            guard updatedData[meal.id] == nil,
                  let firstPhotoId = meal.photoIds.first,
                  !attemptedCloudPhotoIds.contains(firstPhotoId)
            else {
                continue
            }
            missingCloudCandidates.append((meal.id, firstPhotoId))
        }

        for candidate in missingCloudCandidates {
            guard !Task.isCancelled else { break }
            guard !attemptedCloudPhotoIds.contains(candidate.photoId) else { continue }
            attemptedCloudPhotoIds.insert(candidate.photoId)
            do {
                let downloaded = try await store.downloadMealPhotoFromCloud(photoId: candidate.photoId)
                guard !downloaded.isEmpty else { continue }
                let photoId = candidate.photoId
                let mealId = candidate.mealId
                await Task.detached(priority: .utility) {
                    AppPhotoStorage.saveSinglePhoto(
                        downloaded,
                        photoId: photoId,
                        forMealId: mealId
                    )
                }.value
                guard !Task.isCancelled else { break }
                if sortedMeals.contains(where: { $0.id == mealId }) {
                    mealPhotoData[mealId] = downloaded
                }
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
}

// MARK: - Calendar Date Picker Sheet

private struct DiaryDatePickerSheet: View {
    @State private var draftDate: Date
    let onSelectDate: (Date) -> Void
    let onClose: () -> Void

    init(
        selectedDate: Date,
        onSelectDate: @escaping (Date) -> Void,
        onClose: @escaping () -> Void
    ) {
        self._draftDate = State(initialValue: selectedDate)
        self.onSelectDate = onSelectDate
        self.onClose = onClose
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: NNSpacing.s4) {
                NNSheetHeader(title: "Choose a date") {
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

                HStack(spacing: NNSpacing.s2) {
                    NNIconButton(
                        icon: .back,
                        label: "Previous day",
                        variant: .filled,
                        size: 36,
                        iconSize: 15,
                        weight: .bold
                    ) {
                        if let prev = Calendar.current.date(byAdding: .day, value: -1, to: draftDate) {
                            onSelectDate(prev)
                        }
                    }

                    NNButton("Today", variant: .secondary, size: .sm, fullWidth: true) {
                        onSelectDate(Date())
                    }

                    NNIconButton(
                        icon: .chevronRight,
                        label: "Next day",
                        variant: .filled,
                        size: 36,
                        iconSize: 15,
                        weight: .bold
                    ) {
                        if let next = Calendar.current.date(byAdding: .day, value: 1, to: draftDate) {
                            onSelectDate(next)
                        }
                    }
                }

                NNCard(padding: .md) {
                    DatePicker(
                        "Diary date",
                        selection: $draftDate,
                        displayedComponents: [.date]
                    )
                    .datePickerStyle(.graphical)
                    .tint(NNColor.ink)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    .onChange(of: draftDate) { oldDate, newDate in
                        if !Calendar.current.isDate(oldDate, inSameDayAs: newDate) {
                            onSelectDate(newDate)
                        }
                    }
                }
            }
            .padding(.top, NNSpacing.s3)
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.bottom, NNSpacing.s6)
        }
        .background(NNColor.bgApp.ignoresSafeArea())
    }
}
