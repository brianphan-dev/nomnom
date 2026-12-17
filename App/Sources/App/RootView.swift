import Foundation
import SwiftUI
import UIKit
#if canImport(WidgetKit)
import WidgetKit
#endif
import NomNomCore
import NomNomDesignSystem
import NomNomShared

public struct RootView: View {
    public let store: NomNomAppStore

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var activeFullScreenRoute: FullScreenRoute?
    @State private var activeSheetRoute: SheetRoute?
    @State private var pendingFullScreenRoute: FullScreenRoute?
    @State private var pendingSheetRoute: SheetRoute?
    @State private var pendingIncomingURL: URL?

    private static let maxSharedMealFileBytes = 5 * 1024 * 1024

    @State private var selectedMealId: UUID?
    @State private var hasAppliedLaunchCameraPreference = false
    @State private var showManualAppleRevocationDialog = false
    @State private var lastActiveCalendarDay: String = NomNomAppStore.localDateString(for: Date())

    @State private var activeToast: ToastNotice?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var attemptedPendingMealIds: Set<UUID> = []
    @State private var analyzingMealIds: Set<UUID> = []
    @State private var pendingMealErrors: [UUID: String] = [:]
    @State private var isProcessingPendingMeals = false
    @State private var pendingProcessingTask: Task<Void, Never>?
    @State private var isDrainingExternalHandoffs = false
    @State private var needsAnotherHandoffDrain = false

    private var pendingAutoAnalyzeKey: String {
        let ids = store.todayMeals
            .filter { $0.aiStatus == .pending }
            .map { $0.id.uuidString }
            .joined(separator: ",")
        return "\(store.isSignedIn)-\(store.isOffline)-\(ids)"
    }

    private var quickSummaryRefreshKey: String {
        let mealTokens = store.todayMeals
            .map { "\($0.id.uuidString)-\($0.updatedAt.timeIntervalSince1970)-\($0.aiStatus.rawValue)" }
            .joined(separator: ",")
        return "\(store.selectedLocalDate)|\(store.targets.caloriesKcal)-\(store.targets.proteinG)-\(store.targets.carbsG)-\(store.targets.fatG)|\(mealTokens)"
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
                    showManualAppleRevocationDialog = false
                    syncQuickSummaryCache()
                    drainExternalHandoffs(layoutClass: layoutClass)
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
            .onChange(of: quickSummaryRefreshKey, initial: true) { _, _ in
                syncQuickSummaryCache()
            }
            .task(id: quickSummaryRefreshKey) {
                if store.selectedLocalDate == NomNomAppStore.localDateString(for: Date()) {
                    syncQuickSummaryCache()
                } else {
                    await NomNomQuickSummaryCache.refreshToday(from: store)
                    reloadWidgetTimelines()
                }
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
            .onOpenURL { url in
                handleIncomingURL(url, layoutClass: layoutClass)
            }
            .onReceive(NotificationCenter.default.publisher(for: .nomnomOpenLogMeal)) { _ in
                _ = NomNomQuickSummaryCache.consumeOpenLogMealRequest()
                presentComposerFromExternalTrigger(layoutClass: layoutClass)
            }
            .onReceive(NotificationCenter.default.publisher(for: .nomnomQuickLogQueued)) { _ in
                drainExternalHandoffs(layoutClass: layoutClass)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    handleDidBecomeActive(layoutClass: layoutClass)
                }
            }
            .task {
                drainExternalHandoffs(layoutClass: layoutClass)
            }
            .nnDialog(
                isPresented: $showManualAppleRevocationDialog,
                title: "Account deleted",
                message: "Your diary and synced meals have been deleted. To finish disconnecting Sign in with Apple, open iOS Settings, tap your Apple Account, choose Sign in with Apple, select nomnom, and tap Stop Using Apple Account.",
                actions: [
                    NNDialogAction(label: "Done", variant: .primary) {
                        showManualAppleRevocationDialog = false
                    },
                ]
            )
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
                            externalAnalyzeErrorMessage: pendingMealErrors[meal.id],
                            onAnalyzePendingMeal: { mealToAnalyze in
                                retryPendingMeal(mealToAnalyze)
                            },
                            onClose: {
                                withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
                                    self.selectedMealId = nil
                                }
                            },
                            onEdit: { mealToEdit in
                                presentEditMeal(mealToEdit, layoutClass: layoutClass)
                            },
                            onAddItem: { mealToEdit in
                                presentEditMeal(mealToEdit, focusAddItem: true, layoutClass: layoutClass)
                            },
                            onDeleted: {
                                handleDeletedMeal()
                            },
                            onLogAgain: { loggedMeal in
                                handleLoggedAgainMeal(loggedMeal, layoutClass: layoutClass)
                            },
                            onSavedRecipe: { recipe in
                                handleSavedRecipe(recipe)
                            }
                        )
                        .id(meal.id)
                    } else {
                        WeekTrendPane(
                            store: store,
                            onSelectDay: { date in
                                selectDayFromWeek(date, dismissWeekSheet: false)
                            },
                            onSelectMeal: { meal in
                                selectMealFromWeek(meal, dismissWeekSheet: false, layoutClass: layoutClass)
                            }
                        )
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
            },
            onOpenWeek: {
                if NomNomAppStore.localDateString(for: store.weekAnchorDate) != store.selectedLocalDate {
                    let anchorDate = store.selectedDate
                    Task { @MainActor in
                        try? await store.setWeekAnchorDate(anchorDate)
                    }
                }
                activeSheetRoute = .weekTrend
            }
        )
    }

    // MARK: - Modal Destinations

    @ViewBuilder
    private func fullScreenDestination(for route: FullScreenRoute, layoutClass: NNLayoutClass) -> some View {
        switch route {
        case let .capture(mode):
            captureDestination(mode: mode, editingMeal: nil, layoutClass: layoutClass)

        case let .editMeal(meal, focusAddItem):
            captureDestination(
                mode: .manual,
                editingMeal: meal,
                focusAddItem: focusAddItem,
                layoutClass: layoutClass
            )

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

        case let .editMeal(meal, focusAddItem):
            captureDestination(
                mode: .manual,
                editingMeal: meal,
                focusAddItem: focusAddItem,
                layoutClass: layoutClass
            )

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
            if let meal = store.todayMeals.first(where: { $0.id == mealId })
                ?? store.weekMeals.first(where: { $0.id == mealId })
            {
                MealDetailView(
                    store: store,
                    meal: meal,
                    embedded: false,
                    showCloseButton: true,
                    isAnalyzingExternally: analyzingMealIds.contains(meal.id),
                    externalAnalyzeErrorMessage: pendingMealErrors[meal.id],
                    onAnalyzePendingMeal: { mealToAnalyze in
                        retryPendingMeal(mealToAnalyze)
                    },
                    onClose: {
                        selectedMealId = nil
                        activeSheetRoute = nil
                    },
                    onEdit: { mealToEdit in
                        queueEditMealAfterDismiss(mealToEdit, layoutClass: layoutClass)
                        activeSheetRoute = nil
                    },
                    onAddItem: { mealToEdit in
                        queueEditMealAfterDismiss(mealToEdit, focusAddItem: true, layoutClass: layoutClass)
                        activeSheetRoute = nil
                    },
                    onDeleted: {
                        activeSheetRoute = nil
                        handleDeletedMeal()
                    },
                    onLogAgain: { loggedMeal in
                        activeSheetRoute = nil
                        handleLoggedAgainMeal(loggedMeal, layoutClass: layoutClass)
                    },
                    onSavedRecipe: { recipe in
                        handleSavedRecipe(recipe)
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
                },
                onOpenRecipes: {
                    pendingSheetRoute = .recipes
                    activeSheetRoute = nil
                },
                onOpenImportShare: {
                    pendingSheetRoute = .importShare(code: nil, payload: nil)
                    activeSheetRoute = nil
                },
                onDeletedAccount: { receipt in
                    handleAccountDeleted(receipt)
                },
                onSignedOut: {
                    handleSignedOut()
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

        case .weekTrend:
            WeekTrendPane(
                store: store,
                onSelectDay: { date in
                    selectDayFromWeek(date, dismissWeekSheet: true)
                },
                onSelectMeal: { meal in
                    selectMealFromWeek(meal, dismissWeekSheet: true, layoutClass: layoutClass)
                },
                onClose: {
                    activeSheetRoute = nil
                }
            )

        case .recipes:
            RecipeBuilderSheet(
                store: store,
                initialRecipe: nil,
                onLoggedMeal: { meal in
                    activeSheetRoute = nil
                    handleSavedMeal(meal, wasEdit: false, layoutClass: layoutClass)
                },
                onClose: {
                    activeSheetRoute = nil
                }
            )

        case let .importShare(code, payload):
            SharedMealImportSheet(
                store: store,
                initialCode: code,
                initialPayload: payload,
                onImportedMeal: { meal in
                    activeSheetRoute = nil
                    handleSavedMeal(meal, wasEdit: false, layoutClass: layoutClass)
                },
                onClose: {
                    activeSheetRoute = nil
                }
            )
        }
    }

    private func captureDestination(
        mode: CaptureMode,
        editingMeal: Meal? = nil,
        focusAddItem: Bool = false,
        layoutClass: NNLayoutClass
    ) -> some View {
        CaptureView(
            store: store,
            initialMode: mode,
            editingMeal: editingMeal,
            focusAddItemOnAppear: focusAddItem,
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
                pendingMealErrors.removeValue(forKey: meal.id)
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

    private func presentEditMeal(
        _ meal: Meal,
        focusAddItem: Bool = false,
        layoutClass: NNLayoutClass
    ) {
        if useSheetForCapture(layoutClass) {
            activeSheetRoute = .editMeal(meal, focusAddItem: focusAddItem)
        } else {
            activeFullScreenRoute = .editMeal(meal, focusAddItem: focusAddItem)
        }
    }

    private func queueCaptureAfterDismiss(mode: CaptureMode, layoutClass: NNLayoutClass) {
        if useSheetForCapture(layoutClass) {
            pendingSheetRoute = .capture(mode)
        } else {
            pendingFullScreenRoute = .capture(mode)
        }
    }

    private func queueEditMealAfterDismiss(
        _ meal: Meal,
        focusAddItem: Bool = false,
        layoutClass: NNLayoutClass
    ) {
        if useSheetForCapture(layoutClass) {
            pendingSheetRoute = .editMeal(meal, focusAddItem: focusAddItem)
        } else {
            pendingFullScreenRoute = .editMeal(meal, focusAddItem: focusAddItem)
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

    private func handleLoggedAgainMeal(_ meal: Meal, layoutClass: NNLayoutClass) {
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
            title: "Logged again",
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

    private func handleSavedRecipe(_ recipe: Recipe) {
        let trimmedName = recipe.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = trimmedName.isEmpty
            ? "Available in Recipes for quick logging."
            : "\(trimmedName) is available in Recipes."
        showToast(
            title: "Saved as recipe",
            message: message,
            tone: .accent,
            icon: .checkCircle
        )
    }

    private func selectDayFromWeek(_ date: Date, dismissWeekSheet: Bool) {
        selectedMealId = nil
        if dismissWeekSheet {
            activeSheetRoute = nil
            Task { @MainActor in
                try? await store.selectDate(date, keepWeekWindow: false)
            }
        } else {
            Task { @MainActor in
                try? await store.selectDate(date, keepWeekWindow: true)
            }
        }
    }

    private func selectMealFromWeek(
        _ meal: Meal,
        dismissWeekSheet: Bool,
        layoutClass: NNLayoutClass
    ) {
        let openMealDetail: @MainActor () -> Void = {
            withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
                selectedMealId = meal.id
            }
            if dismissWeekSheet {
                if !layoutClass.isDualPane {
                    pendingSheetRoute = .mealDetail(meal.id)
                }
                activeSheetRoute = nil
            } else if !layoutClass.isDualPane {
                activeSheetRoute = .mealDetail(meal.id)
            }
        }

        if meal.localDate != store.selectedLocalDate {
            Task { @MainActor in
                try? await store.selectDate(meal.eatenAt, keepWeekWindow: !dismissWeekSheet)
                openMealDetail()
            }
        } else {
            openMealDetail()
        }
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
        guard activeFullScreenRoute == nil,
              activeSheetRoute == nil,
              pendingFullScreenRoute == nil,
              pendingSheetRoute == nil
        else {
            return
        }
        if store.openToCamera {
            presentCapture(mode: .photo, layoutClass: layoutClass)
        }
    }

    // MARK: - Quick Summary Cache, Deep Links & External Handoffs

    private func syncQuickSummaryCache() {
        NomNomQuickSummaryCache.update(from: store)
        reloadWidgetTimelines()
    }

    private func reloadWidgetTimelines() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    private var isCaptureCurrentlyPresented: Bool {
        switch activeFullScreenRoute {
        case .capture, .editMeal:
            return true
        default:
            break
        }
        switch activeSheetRoute {
        case .capture, .editMeal:
            return true
        default:
            return false
        }
    }

    private func presentSheetOrQueue(_ route: SheetRoute) {
        if activeFullScreenRoute != nil {
            pendingSheetRoute = route
            activeFullScreenRoute = nil
        } else if activeSheetRoute != nil {
            pendingSheetRoute = route
            activeSheetRoute = nil
        } else {
            activeSheetRoute = route
        }
    }

    private func presentComposerFromExternalTrigger(layoutClass: NNLayoutClass) {
        guard store.isSignedIn else {
            NomNomQuickSummaryCache.markOpenLogMealRequested()
            return
        }
        guard !isCaptureCurrentlyPresented else { return }

        if activeFullScreenRoute != nil {
            queueCaptureAfterDismiss(mode: .manual, layoutClass: layoutClass)
            activeFullScreenRoute = nil
        } else if activeSheetRoute != nil {
            queueCaptureAfterDismiss(mode: .manual, layoutClass: layoutClass)
            activeSheetRoute = nil
        } else {
            presentCapture(mode: .manual, layoutClass: layoutClass)
        }
    }

    private func handleIncomingURL(_ url: URL, layoutClass: NNLayoutClass) {
        guard store.isSignedIn else {
            pendingIncomingURL = url
            return
        }

        if url.isFileURL {
            importSharedMealFile(at: url)
            return
        }

        guard url.scheme?.lowercased() == "nomnom" else { return }
        let host = url.host?.lowercased() ?? ""
        let pathSegments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }

        if host == "log-meal" || (host.isEmpty && pathSegments.first?.lowercased() == "log-meal") {
            presentComposerFromExternalTrigger(layoutClass: layoutClass)
            return
        }

        if host == "share" || (host.isEmpty && pathSegments.first?.lowercased() == "share") {
            let pathCode: String? = if host == "share" {
                pathSegments.first
            } else {
                pathSegments.dropFirst().first
            }
            let queryCode = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name.lowercased() == "code" })?
                .value
            let cleaned = (pathCode ?? queryCode)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            let resolvedCode = (cleaned?.isEmpty == false) ? cleaned : nil
            presentSheetOrQueue(.importShare(code: resolvedCode, payload: nil))
        }
    }

    private func importSharedMealFile(at url: URL) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let reportedFileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            ?? ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue)
        if let reportedFileSize, reportedFileSize > Self.maxSharedMealFileBytes {
            showToast(
                title: "Shared meal file too large",
                message: "Shared meal files must be 5 MB or smaller.",
                tone: .check,
                icon: .info
            )
            return
        }

        do {
            let data = try Data(contentsOf: url)
            guard data.count <= Self.maxSharedMealFileBytes else {
                showToast(
                    title: "Shared meal file too large",
                    message: "Shared meal files must be 5 MB or smaller.",
                    tone: .check,
                    icon: .info
                )
                return
            }
            let payload = try NomNomJSON.makeDecoder().decode(MealSharePayload.self, from: data)
            presentSheetOrQueue(.importShare(code: nil, payload: payload))
        } catch {
            showToast(
                title: "Could not open shared meal",
                message: "This file does not contain a valid shared meal.",
                tone: .check,
                icon: .info
            )
        }
    }

    private func handleDidBecomeActive(layoutClass: NNLayoutClass) {
        let today = NomNomAppStore.localDateString(for: Date())
        let previousActiveDay = lastActiveCalendarDay
        lastActiveCalendarDay = today

        let shouldAdvanceToToday = today != previousActiveDay
            && store.selectedLocalDate == previousActiveDay

        drainExternalHandoffs(layoutClass: layoutClass)

        guard store.isSignedIn else { return }

        attemptedPendingMealIds.removeAll()

        Task { @MainActor in
            let online = await store.reconcileConnectivity()
            guard store.isSignedIn else { return }

            if shouldAdvanceToToday {
                try? await store.selectDate(Date())
            }
            syncQuickSummaryCache()

            if online && !store.isOffline {
                if store.syncStatus != .syncing {
                    _ = try? await store.syncNow()
                }
                schedulePendingMealProcessing()
                await store.syncPendingPhotoUploads { photoId in
                    AppPhotoStorage.loadPhotoData(photoId: photoId)
                }
            } else {
                schedulePendingMealProcessing()
            }
        }
    }

    private func handleSignedOut() {
        LocalAppDataCleaner.clearAllLocalFilesAndCaches()
        resetSessionPresentationState()
    }

    private func handleAccountDeleted(_ receipt: AccountDeletionReceipt) {
        LocalAppDataCleaner.clearAllLocalFilesAndCaches()
        resetSessionPresentationState()
        if receipt.requiresManualAppleRevocation {
            showManualAppleRevocationDialog = true
        }
    }

    private func drainExternalHandoffs(layoutClass: NNLayoutClass) {
        guard store.isSignedIn else { return }

        if let queuedURL = pendingIncomingURL {
            pendingIncomingURL = nil
            handleIncomingURL(queuedURL, layoutClass: layoutClass)
        }

        if NomNomQuickSummaryCache.consumeOpenLogMealRequest() {
            presentComposerFromExternalTrigger(layoutClass: layoutClass)
        }

        if isDrainingExternalHandoffs {
            needsAnotherHandoffDrain = true
            return
        }

        isDrainingExternalHandoffs = true
        Task { @MainActor in
            defer { isDrainingExternalHandoffs = false }

            repeat {
                needsAnotherHandoffDrain = false
                await drainPendingQuickLogsAndShares()
            } while needsAnotherHandoffDrain && store.isSignedIn && !Task.isCancelled
        }
    }

    @MainActor
    private func drainPendingQuickLogsAndShares() async {
        let quickLoggedMeals = await drainPendingQuickLogs()
        let sharedMeals = await drainShareExtensionHandoffs()
        let ingestedMeals = quickLoggedMeals + sharedMeals

        guard !ingestedMeals.isEmpty else { return }

        if let latestMeal = ingestedMeals.last,
           latestMeal.localDate != store.selectedLocalDate
        {
            try? await store.selectDate(latestMeal.eatenAt)
        }

        syncQuickSummaryCache()

        if store.isOffline {
            showToast(
                title: "Saved offline",
                message: "We'll analyze your logged meal as soon as you're back online.",
                tone: .neutral,
                icon: .pending
            )
        } else {
            let detail = ingestedMeals.count == 1
                ? "Estimating nutrition in the background\u{2026}"
                : "Estimating \(ingestedMeals.count) meals in the background\u{2026}"
            showToast(
                title: "Logged",
                message: detail,
                tone: .accent,
                icon: .sparkle
            )
        }

        await processPendingMealsIfOnline()
    }

    @MainActor
    private func drainPendingQuickLogs() async -> [Meal] {
        let entries = NomNomQuickSummaryCache.consumePendingQuickLogs()
        guard !entries.isEmpty else { return [] }

        var loggedMeals: [Meal] = []
        for entry in entries {
            let trimmed = entry.description.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let eatenAt = MealTimeSchedule.exactDate(entry.loggedAt)
            let localDate = NomNomAppStore.localDateString(for: eatenAt)
            let meal = Meal(
                id: entry.id,
                localDate: localDate,
                eatenAt: eatenAt,
                timezoneId: TimeZone.current.identifier,
                mealType: entry.mealType,
                title: trimmed,
                notes: nil,
                captureMethod: .manualAI,
                aiStatus: .pending,
                items: [],
                photoIds: [],
                createdAt: entry.loggedAt,
                updatedAt: Date()
            )

            let context = PendingAIContext(
                mealId: meal.id,
                description: trimmed,
                notes: nil,
                attachedBarcodes: [],
                combinedPromptContext: PendingMealAnalyzer.capAIContext(
                    "Meal category: \(entry.mealType.displayName)\n\nMeal description: \(trimmed)"
                ),
                hasCustomTitle: false
            )
            PendingAIContextStorage.save(context)

            do {
                try await store.logMeal(meal)
                attemptedPendingMealIds.remove(meal.id)
                loggedMeals.append(meal)
            } catch {
                PendingAIContextStorage.delete(forMealId: meal.id)
            }
        }

        return loggedMeals
    }

    @MainActor
    private func drainShareExtensionHandoffs() async -> [Meal] {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: NomNomQuickSummaryCache.appGroupSuiteName
        ) else {
            return []
        }

        let pendingDir = containerURL.appendingPathComponent("PendingShares", isDirectory: true)
        guard let fileURLs = try? FileManager.default.contentsOfDirectory(
            at: pendingDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let jsonURLs = fileURLs
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !jsonURLs.isEmpty else { return [] }

        let nomnomDecoder = NomNomJSON.makeDecoder()
        let fallbackDecoder = JSONDecoder()
        var loggedMeals: [Meal] = []

        for jsonURL in jsonURLs {
            guard let data = try? Data(contentsOf: jsonURL), !data.isEmpty else {
                try? FileManager.default.removeItem(at: jsonURL)
                continue
            }

            let decodedItem: ShareExtensionHandoffItem? =
                (try? nomnomDecoder.decode(ShareExtensionHandoffItem.self, from: data))
                ?? (try? fallbackDecoder.decode(ShareExtensionHandoffItem.self, from: data))

            guard let item = decodedItem else {
                try? FileManager.default.removeItem(at: jsonURL)
                continue
            }

            var attachments: [MealPhotoAttachment] = []
            var sourcePhotoURLs: [URL] = []

            for rawFilename in item.photoFilenames {
                let safeFilename = URL(fileURLWithPath: rawFilename).lastPathComponent
                guard !safeFilename.isEmpty else { continue }

                let primaryURL = pendingDir.appendingPathComponent(safeFilename)
                let nestedURL = pendingDir
                    .appendingPathComponent("Photos", isDirectory: true)
                    .appendingPathComponent(safeFilename)

                let resolvedURL: URL? = if FileManager.default.fileExists(atPath: primaryURL.path) {
                    primaryURL
                } else if FileManager.default.fileExists(atPath: nestedURL.path) {
                    nestedURL
                } else {
                    nil
                }

                guard let photoURL = resolvedURL,
                      let photoData = try? Data(contentsOf: photoURL),
                      !photoData.isEmpty
                else {
                    continue
                }

                let compressedData = await Task.detached(priority: .userInitiated) {
                    AppPhotoStorage.compressForArchival(photoData)
                }.value
                let stem = photoURL.deletingPathExtension().lastPathComponent
                let photoId = UUID(uuidString: stem) ?? UUID()
                attachments.append(MealPhotoAttachment(id: photoId, jpegData: compressedData))
                sourcePhotoURLs.append(photoURL)
            }

            let trimmedDescription = item.description?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasDescription = trimmedDescription?.isEmpty == false

            guard !attachments.isEmpty || hasDescription else {
                try? FileManager.default.removeItem(at: jsonURL)
                continue
            }

            let resolvedMealType = item.mealType ?? MealType.defaultForCurrentTime(item.createdAt)
            let eatenAt = MealTimeSchedule.exactDate(item.createdAt)
            let localDate = NomNomAppStore.localDateString(for: eatenAt)
            let mealTitle = hasDescription ? (trimmedDescription ?? "Meal photo") : "Meal photo"
            let captureMethod: CaptureMethod = attachments.isEmpty ? .manualAI : .photoAI

            let meal = Meal(
                id: item.id,
                localDate: localDate,
                eatenAt: eatenAt,
                timezoneId: TimeZone.current.identifier,
                mealType: resolvedMealType,
                title: mealTitle,
                notes: nil,
                captureMethod: captureMethod,
                aiStatus: .pending,
                items: [],
                photoIds: attachments.map(\.id),
                createdAt: item.createdAt,
                updatedAt: Date()
            )

            if !attachments.isEmpty {
                AppPhotoStorage.savePhotos(attachments, forMealId: meal.id)
            }

            var promptParts = ["Meal category: \(resolvedMealType.displayName)"]
            if let trimmedDescription, !trimmedDescription.isEmpty {
                promptParts.append("Meal description: \(trimmedDescription)")
            }

            let context = PendingAIContext(
                mealId: meal.id,
                description: hasDescription ? trimmedDescription : nil,
                notes: nil,
                attachedBarcodes: [],
                combinedPromptContext: PendingMealAnalyzer.capAIContext(
                    promptParts.joined(separator: "\n\n")
                ),
                hasCustomTitle: false
            )
            PendingAIContextStorage.save(context)

            do {
                try await store.logMeal(meal)
                attemptedPendingMealIds.remove(meal.id)
                loggedMeals.append(meal)

                try? FileManager.default.removeItem(at: jsonURL)
                for photoURL in sourcePhotoURLs {
                    try? FileManager.default.removeItem(at: photoURL)
                }

                if !attachments.isEmpty, store.isSignedIn, !store.isOffline {
                    let appStore = store
                    let mealId = meal.id
                    let photosToUpload = attachments
                    Task { @MainActor in
                        for attachment in photosToUpload where !attachment.jpegData.isEmpty {
                            try? await appStore.uploadMealPhotoToCloud(
                                photoId: attachment.id,
                                jpegData: attachment.jpegData,
                                mealId: mealId
                            )
                        }
                    }
                }
            } catch {
                PendingAIContextStorage.delete(forMealId: meal.id)
                AppPhotoStorage.deletePhotos(for: meal)
            }
        }

        return loggedMeals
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
        pendingMealErrors.removeAll()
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

        pendingProcessingTask = Task { @MainActor in
            defer { pendingProcessingTask = nil }
            await processPendingMealsIfOnline()
        }
    }

    private func retryPendingMeal(_ meal: Meal) {
        guard store.isSignedIn, !analyzingMealIds.contains(meal.id) else { return }
        attemptedPendingMealIds.remove(meal.id)
        pendingMealErrors.removeValue(forKey: meal.id)
        analyzingMealIds.insert(meal.id)

        Task { @MainActor in
            var handedOff = false
            defer {
                if !handedOff {
                    analyzingMealIds.remove(meal.id)
                }
            }

            if store.isOffline {
                let online = await store.reconcileConnectivity()
                guard online, !store.isOffline else {
                    pendingMealErrors[meal.id] = "Still offline. Check your connection and try again."
                    return
                }
            }

            handedOff = true
            await analyzeSinglePendingMeal(meal, alreadyClaimed: true)
        }
    }

    @MainActor
    private func processPendingMealsIfOnline() async {
        guard store.isSignedIn, !store.isOffline, !isProcessingPendingMeals else { return }

        isProcessingPendingMeals = true
        defer { isProcessingPendingMeals = false }

        let maxConcurrency = 2
        let appStore = store

        while !Task.isCancelled, store.isSignedIn, !store.isOffline {
            let fetchedPending: [Meal]
            if let allPending = try? await store.allPendingMeals(limit: 25) {
                fetchedPending = allPending
            } else {
                fetchedPending = store.todayMeals.filter { $0.aiStatus == .pending }
            }

            let candidates = fetchedPending.filter {
                $0.aiStatus == .pending
                    && !attemptedPendingMealIds.contains($0.id)
                    && !analyzingMealIds.contains($0.id)
            }
            guard !candidates.isEmpty else { break }

            var inFlightIds: Set<UUID> = []
            defer {
                analyzingMealIds.subtract(inFlightIds)
            }

            await withTaskGroup(of: PendingMealRunOutcome.self) { group in
                var iterator = candidates.makeIterator()

                while inFlightIds.count < maxConcurrency, let nextMeal = iterator.next() {
                    guard !Task.isCancelled, store.isSignedIn, !store.isOffline else { break }
                    guard !analyzingMealIds.contains(nextMeal.id) else { continue }
                    attemptedPendingMealIds.insert(nextMeal.id)
                    analyzingMealIds.insert(nextMeal.id)
                    pendingMealErrors.removeValue(forKey: nextMeal.id)
                    inFlightIds.insert(nextMeal.id)

                    group.addTask {
                        await Self.runBackgroundProtectedAnalysis(
                            for: nextMeal,
                            store: appStore
                        )
                    }
                }

                while let outcome = await group.next() {
                    inFlightIds.remove(outcome.mealId)
                    analyzingMealIds.remove(outcome.mealId)
                    applyPendingAnalysisOutcome(outcome)

                    while inFlightIds.count < maxConcurrency, let nextMeal = iterator.next() {
                        guard !Task.isCancelled, store.isSignedIn, !store.isOffline else { break }
                        guard !analyzingMealIds.contains(nextMeal.id) else { continue }
                        attemptedPendingMealIds.insert(nextMeal.id)
                        analyzingMealIds.insert(nextMeal.id)
                        pendingMealErrors.removeValue(forKey: nextMeal.id)
                        inFlightIds.insert(nextMeal.id)

                        group.addTask {
                            await Self.runBackgroundProtectedAnalysis(
                                for: nextMeal,
                                store: appStore
                            )
                        }
                    }
                }
            }
        }
    }

    @MainActor
    private func analyzeSinglePendingMeal(_ pendingMeal: Meal, alreadyClaimed: Bool = false) async {
        if !alreadyClaimed {
            guard !analyzingMealIds.contains(pendingMeal.id) else { return }
            analyzingMealIds.insert(pendingMeal.id)
        }
        attemptedPendingMealIds.insert(pendingMeal.id)
        pendingMealErrors.removeValue(forKey: pendingMeal.id)
        defer { analyzingMealIds.remove(pendingMeal.id) }

        let outcome = await Self.runBackgroundProtectedAnalysis(for: pendingMeal, store: store)
        applyPendingAnalysisOutcome(outcome)
    }

    @MainActor
    private func applyPendingAnalysisOutcome(_ outcome: PendingMealRunOutcome) {
        switch outcome.result {
        case let .success(analyzed):
            pendingMealErrors.removeValue(forKey: outcome.mealId)
            if analyzed.aiStatus == .analyzed {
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
            }
        case .failure(.cancelled):
            // Leave meal pending cleanly; foreground resume will retry automatically.
            break
        case let .failure(.message(errorMessage)):
            // Leave meal pending and surface error so user can inspect and retry.
            pendingMealErrors[outcome.mealId] = errorMessage
        }
    }

    @MainActor
    private static func runBackgroundProtectedAnalysis(
        for pendingMeal: Meal,
        store: NomNomAppStore
    ) async -> PendingMealRunOutcome {
        let bgToken = PendingAIBackgroundTaskToken()
        let workTask = Task { @MainActor in
            try await PendingMealAnalyzer.analyze(meal: pendingMeal, store: store)
        }
        bgToken.begin(name: "nomnom.pendingAI") {
            workTask.cancel()
        }
        defer { bgToken.end() }

        do {
            let analyzed = try await withTaskCancellationHandler {
                try await workTask.value
            } onCancel: {
                workTask.cancel()
            }
            return PendingMealRunOutcome(mealId: pendingMeal.id, result: .success(analyzed))
        } catch is CancellationError {
            return PendingMealRunOutcome(mealId: pendingMeal.id, result: .failure(.cancelled))
        } catch {
            if Task.isCancelled || workTask.isCancelled {
                return PendingMealRunOutcome(mealId: pendingMeal.id, result: .failure(.cancelled))
            }
            return PendingMealRunOutcome(
                mealId: pendingMeal.id,
                result: .failure(.message(error.localizedDescription))
            )
        }
    }
}

private enum PendingRunFailure: Error, Sendable {
    case cancelled
    case message(String)
}

private struct PendingMealRunOutcome: Sendable {
    let mealId: UUID
    let result: Result<Meal, PendingRunFailure>
}

@MainActor
private final class PendingAIBackgroundTaskToken {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var onExpire: (@MainActor () -> Void)?

    func begin(name: String, onExpire: @escaping @MainActor () -> Void) {
        end()
        self.onExpire = onExpire
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in
                self?.handleExpiration()
            }
        }
    }

    private func handleExpiration() {
        let expireHandler = onExpire
        onExpire = nil
        expireHandler?()
        end()
    }

    func end() {
        onExpire = nil
        guard identifier != .invalid else { return }
        let taskId = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(taskId)
    }
}

// MARK: - Modal Route Descriptors

private enum FullScreenRoute: Identifiable, Sendable {
    case capture(CaptureMode)
    case editMeal(Meal, focusAddItem: Bool = false)
    case review(ReviewDraft)

    var id: String {
        switch self {
        case let .capture(mode): "capture-\(mode.rawValue)"
        case let .editMeal(meal, focusAddItem): "edit-meal-\(meal.id.uuidString)-\(focusAddItem)"
        case let .review(draft): "review-\(draft.id.uuidString)"
        }
    }
}

private enum SheetRoute: Identifiable, Sendable {
    case capture(CaptureMode)
    case editMeal(Meal, focusAddItem: Bool = false)
    case serving(ServingSelectionContext)
    case mealDetail(UUID)
    case settings
    case importHistory
    case weekTrend
    case recipes
    case importShare(code: String?, payload: MealSharePayload?)

    var id: String {
        switch self {
        case let .capture(mode): "sheet-capture-\(mode.rawValue)"
        case let .editMeal(meal, focusAddItem): "sheet-edit-meal-\(meal.id.uuidString)-\(focusAddItem)"
        case let .serving(context): "serving-\(context.id.uuidString)"
        case let .mealDetail(mealId): "meal-\(mealId.uuidString)"
        case .settings: "settings"
        case .importHistory: "import-history"
        case .weekTrend: "week-trend"
        case .recipes: "recipes"
        case let .importShare(code, payload):
            "import-share-\(code ?? "")-\(payload?.shareCode ?? "")-\(payload?.title ?? "")-\(payload?.createdAt.timeIntervalSince1970 ?? 0)"
        }
    }
}

private struct ShareExtensionHandoffItem: Codable, Sendable {
    let id: UUID
    let description: String?
    let mealType: MealType?
    let photoFilenames: [String]
    let createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case id
        case description
        case mealType
        case photoFilenames
        case createdAt
    }

    private enum SnakeCodingKeys: String, CodingKey {
        case mealType = "meal_type"
        case photoFilenames = "photo_filenames"
        case createdAt = "created_at"
    }

    init(from decoder: any Decoder) throws {
        let camel = try decoder.container(keyedBy: CodingKeys.self)
        let snake = try decoder.container(keyedBy: SnakeCodingKeys.self)
        self.id = try camel.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.description = try camel.decodeIfPresent(String.self, forKey: .description)
        self.mealType = try camel.decodeIfPresent(MealType.self, forKey: .mealType)
            ?? snake.decodeIfPresent(MealType.self, forKey: .mealType)
        self.photoFilenames = try camel.decodeIfPresent([String].self, forKey: .photoFilenames)
            ?? snake.decodeIfPresent([String].self, forKey: .photoFilenames)
            ?? []
        self.createdAt = try camel.decodeIfPresent(Date.self, forKey: .createdAt)
            ?? snake.decodeIfPresent(Date.self, forKey: .createdAt)
            ?? Date()
    }
}

private struct ToastNotice: Equatable, Sendable {
    let id = UUID()
    let title: String
    let message: String
    let tone: NNBannerTone
    let icon: NNIcon
}
