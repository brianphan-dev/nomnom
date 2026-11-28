import Foundation
import SwiftUI
import NomNomCore
import NomNomDesignSystem
import NomNomShared

public struct RootView: View {
    public let store: NomNomAppStore

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var activeFullScreenRoute: FullScreenRoute?
    @State private var activeSheetRoute: SheetRoute?
    @State private var pendingFullScreenRoute: FullScreenRoute?
    @State private var pendingSheetRoute: SheetRoute?

    @State private var selectedMealId: UUID?
    @State private var hasAppliedLaunchCameraPreference = false

    @State private var activeToast: ToastNotice?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var attemptedPendingMealIds: Set<UUID> = []
    @State private var analyzingMealIds: Set<UUID> = []
    @State private var isProcessingPendingMeals = false
    @State private var pendingProcessingTask: Task<Void, Never>?

    private var pendingAutoAnalyzeKey: String {
        let ids = store.todayMeals
            .filter { $0.aiStatus == .pending }
            .map { $0.id.uuidString }
            .joined(separator: ",")
        return "\(store.isSignedIn)-\(store.isOffline)-\(ids)"
    }

    public init(store: NomNomAppStore) {
        self.store = store
    }

    public var body: some View {
        GeometryReader { proxy in
            let layoutClass = NNLayoutClass.resolve(
                size: proxy.size,
                horizontalSizeClass: horizontalSizeClass
            )

            Group {
                if store.isSignedIn {
                    signedInContent(layoutClass: layoutClass)
                } else {
                    SignInView(store: store)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(NNColor.bgApp.ignoresSafeArea())
            .environment(\.nnLayoutClass, layoutClass)
            .onChange(of: store.isSignedIn, initial: true) { _, isSignedIn in
                if isSignedIn {
                    applyLaunchCameraPreferenceIfNeeded(layoutClass: layoutClass)
                } else {
                    resetSessionPresentationState()
                }
            }
            .onChange(of: layoutClass.isDualPane) { _, isDualPane in
                if isDualPane, case .mealDetail = activeSheetRoute {
                    activeSheetRoute = nil
                }
            }
            .onChange(of: store.selectedLocalDate) { _, _ in
                pruneSelectedMealIfMissing()
            }
            .onChange(of: store.todayMeals.map(\.id)) { _, _ in
                pruneSelectedMealIfMissing()
            }
            .onChange(of: store.isOffline) { wasOffline, isOffline in
                if wasOffline && !isOffline {
                    attemptedPendingMealIds.removeAll()
                    schedulePendingMealProcessing()
                }
            }
            .onChange(of: pendingAutoAnalyzeKey, initial: true) { _, _ in
                schedulePendingMealProcessing()
            }
        }
    }

    // MARK: - Signed-In Shell

    @ViewBuilder
    private func signedInContent(layoutClass: NNLayoutClass) -> some View {
        ZStack(alignment: .top) {
            if layoutClass.isDualPane {
                NNDualPaneContainer {
                    todayPane(layoutClass: layoutClass)
                } right: {
                    if let selectedMealId,
                       let meal = store.todayMeals.first(where: { $0.id == selectedMealId })
                    {
                        MealDetailView(
                            store: store,
                            meal: meal,
                            embedded: true,
                            showCloseButton: true,
                            isAnalyzingExternally: analyzingMealIds.contains(meal.id),
                            onClose: {
                                withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
                                    self.selectedMealId = nil
                                }
                            },
                            onEdit: { mealToEdit in
                                presentEditMeal(mealToEdit, layoutClass: layoutClass)
                            },
                            onDeleted: {
                                handleDeletedMeal()
                            }
                        )
                        .id(meal.id)
                    } else {
                        WeekTrendPane(store: store)
                    }
                }
            } else {
                todayPane(layoutClass: layoutClass)
            }

            if let toast = activeToast {
                NNBanner(
                    tone: toast.tone,
                    icon: toast.icon,
                    title: toast.title,
                    message: toast.message
                )
                .background(
                    NNColor.surfaceCard,
                    in: RoundedRectangle(cornerRadius: NNRadius.banner, style: .continuous)
                )
                .nnShadow(.float)
                .frame(maxWidth: 440)
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s3)
                .onTapGesture {
                    dismissToast()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(20)
            }
        }
        .fullScreenCover(item: $activeFullScreenRoute, onDismiss: drainPendingPresentations) { route in
            fullScreenDestination(for: route, layoutClass: layoutClass)
                .environment(\.nnLayoutClass, layoutClass)
        }
        .sheet(item: $activeSheetRoute, onDismiss: handleSheetDismissed) { route in
            sheetDestination(for: route, layoutClass: layoutClass)
                .environment(\.nnLayoutClass, layoutClass)
        }
    }

    private func todayPane(layoutClass: NNLayoutClass) -> some View {
        TodayView(
            store: store,
            selectedMealId: layoutClass.isDualPane ? selectedMealId : nil,
            analyzingMealIds: analyzingMealIds,
            onSelectMeal: { meal in
                withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
                    selectedMealId = meal.id
                }
                if !layoutClass.isDualPane {
                    activeSheetRoute = .mealDetail(meal.id)
                }
            },
            onOpenCapture: { mode in
                presentCapture(mode: mode, layoutClass: layoutClass)
            },
            onOpenSettings: {
                activeSheetRoute = .settings
            },
            onOpenImport: {
                activeSheetRoute = .importHistory
            }
        )
    }

    // MARK: - Modal Destinations

    @ViewBuilder
    private func fullScreenDestination(for route: FullScreenRoute, layoutClass: NNLayoutClass) -> some View {
        switch route {
        case let .capture(mode):
            captureDestination(mode: mode, editingMeal: nil, layoutClass: layoutClass)

        case let .editMeal(meal):
            captureDestination(mode: .manual, editingMeal: meal, layoutClass: layoutClass)

        case let .review(draft):
            ReviewView(
                store: store,
                draft: draft,
                onBack: {
                    if let editingId = draft.editingMealId,
                       let existingMeal = store.todayMeals.first(where: { $0.id == editingId })
                    {
                        queueEditMealAfterDismiss(existingMeal, layoutClass: layoutClass)
                    } else {
                        queueCaptureAfterDismiss(mode: .photo, layoutClass: layoutClass)
                    }
                    activeFullScreenRoute = nil
                },
                onSaved: { meal in
                    activeFullScreenRoute = nil
                    handleSavedMeal(meal, wasEdit: draft.isEditingExistingMeal, layoutClass: layoutClass)
                }
            )
        }
    }

    @ViewBuilder
    private func sheetDestination(for route: SheetRoute, layoutClass: NNLayoutClass) -> some View {
        switch route {
        case let .capture(mode):
            captureDestination(mode: mode, editingMeal: nil, layoutClass: layoutClass)

        case let .editMeal(meal):
            captureDestination(mode: .manual, editingMeal: meal, layoutClass: layoutClass)

        case let .serving(context):
            ServingSheetView(
                store: store,
                context: context,
                onClose: {
                    activeSheetRoute = nil
                },
                onSaved: { meal in
                    activeSheetRoute = nil
                    handleSavedMeal(meal, wasEdit: false, layoutClass: layoutClass)
                }
            )

        case let .mealDetail(mealId):
            if let meal = store.todayMeals.first(where: { $0.id == mealId }) {
                MealDetailView(
                    store: store,
                    meal: meal,
                    embedded: false,
                    showCloseButton: true,
                    isAnalyzingExternally: analyzingMealIds.contains(meal.id),
                    onClose: {
                        selectedMealId = nil
                        activeSheetRoute = nil
                    },
                    onEdit: { mealToEdit in
                        queueEditMealAfterDismiss(mealToEdit, layoutClass: layoutClass)
                        activeSheetRoute = nil
                    },
                    onDeleted: {
                        activeSheetRoute = nil
                        handleDeletedMeal()
                    }
                )
            } else {
                Color.clear
                    .onAppear {
                        selectedMealId = nil
                        activeSheetRoute = nil
                    }
            }

        case .settings:
            SettingsView(
                store: store,
                onClose: {
                    activeSheetRoute = nil
                },
                onOpenImport: {
                    pendingSheetRoute = .importHistory
                    activeSheetRoute = nil
                }
            )

        case .importHistory:
            ImportView(
                store: store,
                onClose: {
                    activeSheetRoute = nil
                },
                onCompleted: { summary in
                    activeSheetRoute = nil
                    handleImportCompleted(summary)
                }
            )
        }
    }

    private func captureDestination(
        mode: CaptureMode,
        editingMeal: Meal? = nil,
        layoutClass: NNLayoutClass
    ) -> some View {
        CaptureView(
            store: store,
            initialMode: mode,
            editingMeal: editingMeal,
            onClose: {
                dismissCapture()
            },
            onOpenReview: { draft in
                pendingFullScreenRoute = .review(draft)
                dismissCapture()
            },
            onSelectFood: { context in
                pendingSheetRoute = .serving(context)
                dismissCapture()
            },
            onSavedMeal: { savedMeal in
                dismissCapture()
                handleSavedMeal(savedMeal, wasEdit: editingMeal != nil, layoutClass: layoutClass)
            },
            onSavedPendingMeal: { meal in
                dismissCapture()
                attemptedPendingMealIds.remove(meal.id)
                if meal.localDate != store.selectedLocalDate {
                    Task {
                        try? await store.selectDate(meal.eatenAt)
                        if layoutClass.isDualPane {
                            selectedMealId = meal.id
                        }
                        schedulePendingMealProcessing()
                    }
                } else {
                    if layoutClass.isDualPane {
                        selectedMealId = meal.id
                    }
                    schedulePendingMealProcessing()
                }
                if store.isOffline {
                    showToast(
                        title: "Saved offline",
                        message: "We'll analyze this meal as soon as you're back online.",
                        tone: .neutral,
                        icon: .pending
                    )
                } else {
                    showToast(
                        title: "Logged",
                        message: "Estimating nutrition in the background\u{2026}",
                        tone: .accent,
                        icon: .sparkle
                    )
                }
            }
        )
    }

    // MARK: - Navigation Chaining & Helpers

    private func useSheetForCapture(_ layoutClass: NNLayoutClass) -> Bool {
        layoutClass == .dualPane(isDuoUnfolded: false)
    }

    private func presentCapture(mode: CaptureMode, layoutClass: NNLayoutClass) {
        if useSheetForCapture(layoutClass) {
            activeSheetRoute = .capture(mode)
        } else {
            activeFullScreenRoute = .capture(mode)
        }
    }

    private func presentEditMeal(_ meal: Meal, layoutClass: NNLayoutClass) {
        if useSheetForCapture(layoutClass) {
            activeSheetRoute = .editMeal(meal)
        } else {
            activeFullScreenRoute = .editMeal(meal)
        }
    }

    private func queueCaptureAfterDismiss(mode: CaptureMode, layoutClass: NNLayoutClass) {
        if useSheetForCapture(layoutClass) {
            pendingSheetRoute = .capture(mode)
        } else {
            pendingFullScreenRoute = .capture(mode)
        }
    }

    private func queueEditMealAfterDismiss(_ meal: Meal, layoutClass: NNLayoutClass) {
        if useSheetForCapture(layoutClass) {
            pendingSheetRoute = .editMeal(meal)
        } else {
            pendingFullScreenRoute = .editMeal(meal)
        }
    }

    private func dismissCapture() {
        switch activeFullScreenRoute {
        case .capture, .editMeal:
            activeFullScreenRoute = nil
        default:
            break
        }
        switch activeSheetRoute {
        case .capture, .editMeal:
            activeSheetRoute = nil
        default:
            break
        }
    }

    private func handleSheetDismissed() {
        if activeSheetRoute == nil {
            // Keep selectedMealId in sync if the user swiped down on a compact meal sheet.
            if pendingSheetRoute == nil, pendingFullScreenRoute == nil {
                // Only clear selection when not transitioning into dual-pane mode.
                if let selectedMealId,
                   !store.todayMeals.contains(where: { $0.id == selectedMealId })
                {
                    self.selectedMealId = nil
                }
            }
        }
        drainPendingPresentations()
    }

    private func drainPendingPresentations() {
        if let nextFullScreen = pendingFullScreenRoute {
            pendingFullScreenRoute = nil
            activeFullScreenRoute = nextFullScreen
            return
        }
        if let nextSheet = pendingSheetRoute {
            pendingSheetRoute = nil
            activeSheetRoute = nextSheet
        }
    }

    private func pruneSelectedMealIfMissing() {
        if let selectedMealId,
           !store.todayMeals.contains(where: { $0.id == selectedMealId })
        {
            self.selectedMealId = nil
            if case .mealDetail = activeSheetRoute {
                activeSheetRoute = nil
            }
        }
    }

    private func handleSavedMeal(_ meal: Meal, wasEdit: Bool, layoutClass: NNLayoutClass) {
        if meal.localDate != store.selectedLocalDate {
            Task {
                try? await store.selectDate(meal.eatenAt)
                if layoutClass.isDualPane {
                    selectedMealId = meal.id
                }
            }
        } else if layoutClass.isDualPane {
            selectedMealId = meal.id
        }

        let summary = NNFormatting.metadataLine(
            meal.title,
            NNFormatting.kcalWithUnit(meal.totalNutrition.caloriesKcal)
        )
        showToast(
            title: wasEdit ? "Changes saved" : "Saved to diary",
            message: summary,
            tone: .accent,
            icon: .checkCircle
        )

        if store.isSignedIn, !store.isOffline {
            Task {
                _ = try? await store.syncNow()
            }
        }
    }

    private func handleDeletedMeal() {
        selectedMealId = nil
        showToast(
            title: "Meal deleted",
            message: "Removed from your diary.",
            tone: .neutral,
            icon: .trash
        )
    }

    private func handleImportCompleted(_ summary: ImportSummary) {
        let unit = summary.importedCount == 1 ? "meal" : "meals"
        let detail: String
        if summary.skippedCount > 0 {
            detail = "\(NNFormatting.kcal(summary.importedCount)) \(unit) imported from \(summary.source) \u{00B7} \(NNFormatting.kcal(summary.skippedCount)) skipped."
        } else {
            detail = "\(NNFormatting.kcal(summary.importedCount)) \(unit) imported from \(summary.source)."
        }

        showToast(
            title: "Import complete",
            message: detail,
            tone: .info,
            icon: .importHistory
        )

        if store.isSignedIn, !store.isOffline {
            Task {
                _ = try? await store.syncNow()
            }
        }
    }

    private func applyLaunchCameraPreferenceIfNeeded(layoutClass: NNLayoutClass) {
        guard !hasAppliedLaunchCameraPreference else { return }
        hasAppliedLaunchCameraPreference = true
        if store.openToCamera {
            presentCapture(mode: .photo, layoutClass: layoutClass)
        }
    }

    private func resetSessionPresentationState() {
        activeFullScreenRoute = nil
        activeSheetRoute = nil
        pendingFullScreenRoute = nil
        pendingSheetRoute = nil
        selectedMealId = nil
        pendingProcessingTask?.cancel()
        pendingProcessingTask = nil
        analyzingMealIds.removeAll()
        attemptedPendingMealIds.removeAll()
        dismissToast()
    }

    private func showToast(title: String, message: String, tone: NNBannerTone, icon: NNIcon) {
        toastDismissTask?.cancel()
        let notice = ToastNotice(title: title, message: message, tone: tone, icon: icon)
        withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
            activeToast = notice
        }
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            dismissToast()
        }
    }

    private func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
            activeToast = nil
        }
    }

    private func schedulePendingMealProcessing() {
        guard store.isSignedIn, !store.isOffline, !isProcessingPendingMeals, pendingProcessingTask == nil else {
            return
        }
        let hasCandidates = store.todayMeals.contains {
            $0.aiStatus == .pending && !attemptedPendingMealIds.contains($0.id)
        }
        guard hasCandidates else { return }

        pendingProcessingTask = Task { @MainActor in
            defer { pendingProcessingTask = nil }
            await processPendingMealsIfOnline()
        }
    }

    @MainActor
    private func processPendingMealsIfOnline() async {
        guard store.isSignedIn, !store.isOffline, !isProcessingPendingMeals else { return }

        isProcessingPendingMeals = true
        defer { isProcessingPendingMeals = false }

        while !Task.isCancelled, store.isSignedIn, !store.isOffline {
            let candidates = store.todayMeals.filter {
                $0.aiStatus == .pending && !attemptedPendingMealIds.contains($0.id)
            }
            guard !candidates.isEmpty else { break }

            for pendingMeal in candidates {
                guard !Task.isCancelled, store.isSignedIn, !store.isOffline else { break }
                await analyzeSinglePendingMeal(pendingMeal)
            }
        }
    }

    @MainActor
    private func analyzeSinglePendingMeal(_ pendingMeal: Meal) async {
        attemptedPendingMealIds.insert(pendingMeal.id)
        analyzingMealIds.insert(pendingMeal.id)
        defer { analyzingMealIds.remove(pendingMeal.id) }

        do {
            let analyzed = try await PendingMealAnalyzer.analyze(meal: pendingMeal, store: store)
            let summary = NNFormatting.metadataLine(
                analyzed.title,
                NNFormatting.kcalWithUnit(analyzed.totalNutrition.caloriesKcal)
            )
            showToast(
                title: "Analysis complete",
                message: summary,
                tone: .accent,
                icon: .sparkle
            )
        } catch {
            // Leave meal pending so the user can tap Analyze now or retry on reconnect.
        }
    }
}

// MARK: - Modal Route Descriptors

private enum FullScreenRoute: Identifiable, Sendable {
    case capture(CaptureMode)
    case editMeal(Meal)
    case review(ReviewDraft)

    var id: String {
        switch self {
        case let .capture(mode): "capture-\(mode.rawValue)"
        case let .editMeal(meal): "edit-meal-\(meal.id.uuidString)"
        case let .review(draft): "review-\(draft.id.uuidString)"
        }
    }
}

private enum SheetRoute: Identifiable, Sendable {
    case capture(CaptureMode)
    case editMeal(Meal)
    case serving(ServingSelectionContext)
    case mealDetail(UUID)
    case settings
    case importHistory

    var id: String {
        switch self {
        case let .capture(mode): "sheet-capture-\(mode.rawValue)"
        case let .editMeal(meal): "sheet-edit-meal-\(meal.id.uuidString)"
        case let .serving(context): "serving-\(context.id.uuidString)"
        case let .mealDetail(mealId): "meal-\(mealId.uuidString)"
        case .settings: "settings"
        case .importHistory: "import-history"
        }
    }
}

private struct ToastNotice: Equatable, Sendable {
    let id = UUID()
    let title: String
    let message: String
    let tone: NNBannerTone
    let icon: NNIcon
}
