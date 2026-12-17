import PhotosUI
import SwiftUI
import UIKit
import NomNomShared
import NomNomCore
import NomNomDesignSystem

/// Manual-first unified meal composer and full meal entry editor supporting required meal category,
/// optional exact time eaten with assumed meal intervals and snack time-of-day, live catalog search,
/// manual custom/item editing, unified multi-photo + multi-barcode + description AI fusion,
/// offline pending photo saving, and adaptive dual-pane layout.
public struct CaptureView: View {
    private let store: NomNomAppStore
    private let initialMode: CaptureMode
    private let editingMeal: Meal?
    private let focusAddItemOnAppear: Bool
    private let originalPhotoIds: [UUID]
    private let enteredAt: Date
    private let onClose: () -> Void
    private let onOpenReview: (ReviewDraft) -> Void
    private let onSelectFood: (ServingSelectionContext) -> Void
    private let onSavedMeal: (Meal) -> Void
    private let onSavedPendingMeal: (Meal) -> Void

    // Core meal draft state
    @State private var title: String
    @State private var mealType: MealType
    @State private var eatenDate: Date
    @State private var hasExactTime: Bool
    @State private var exactClockTime: Date
    @State private var snackPeriod: SnackPeriod
    @State private var notes: String
    @State private var photos: [MealPhotoAttachment]
    @State private var analyzedPhotoIds: Set<UUID>
    @State private var attachedBarcodes: [FoodItem]
    @State private var aiUsedBarcodeIds: Set<UUID> = []
    @State private var items: [ReviewItemDraft]
    @State private var sauces: [ReviewSauceDraft]
    @State private var aiWarnings: [String] = []

    // Search / describe & AI estimation state
    @State private var mealDescription: String
    @State private var searchResults: [FoodItem] = []
    @State private var isSearchingFoods: Bool = false
    @State private var isEstimatingAI: Bool = false
    @State private var aiErrorMessage: String?

    // Provenance tracking for accurate captureMethod resolution
    @State private var usedPhotoAI: Bool
    @State private var usedTextAI: Bool
    @State private var barcodeItemIds: Set<UUID>
    @State private var labelItemIds: Set<UUID>

    // Photo library picker, camera & voice dictation controllers
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var cameraController = CameraCaptureController()
    @State private var voiceController = VoiceDictationController()
    @State private var newlyCapturedPhotoIds: Set<UUID> = []

    // UI expansion & presentation state
    @State private var expandedItemID: UUID?
    @State private var isSaucesExpanded: Bool = false
    @State private var activeCaptureModal: CaptureModal?
    @State private var activeComposerSheet: ComposerSheet?
    @State private var pendingSheet: ComposerSheet?
    @State private var hasHandledInitialMode: Bool = false
    @State private var hasHandledFocusAddItem: Bool = false

    // Save state
    @State private var isSaving: Bool = false
    @State private var saveErrorMessage: String?

    @FocusState private var isDescriptionFocused: Bool
    @Environment(\.nnLayoutClass) private var layoutClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        store: NomNomAppStore,
        initialMode: CaptureMode = .manual,
        editingMeal: Meal? = nil,
        focusAddItemOnAppear: Bool = false,
        onClose: @escaping () -> Void,
        onOpenReview: @escaping (ReviewDraft) -> Void,
        onSelectFood: @escaping (ServingSelectionContext) -> Void,
        onSavedMeal: @escaping (Meal) -> Void,
        onSavedPendingMeal: @escaping (Meal) -> Void
    ) {
        self.store = store
        self.initialMode = initialMode
        self.editingMeal = editingMeal
        self.focusAddItemOnAppear = focusAddItemOnAppear
        self.onClose = onClose
        self.onOpenReview = onOpenReview
        self.onSelectFood = onSelectFood
        self.onSavedMeal = onSavedMeal
        self.onSavedPendingMeal = onSavedPendingMeal

        if let editingMeal {
            let tz = TimeZone(identifier: editingMeal.timezoneId) ?? .current
            let loadedPhotos = AppPhotoStorage.loadPhotos(for: editingMeal)
            let savedPendingContext = editingMeal.aiStatus == .pending
                ? PendingAIContextStorage.load(forMealId: editingMeal.id)
                : nil
            let draft = ReviewDraft.from(meal: editingMeal, photos: loadedPhotos)
            let editingHasExactTime = !MealTimeSchedule.isAssumedInterval(editingMeal.eatenAt, timeZone: tz)
            let editingSnackPeriod = MealTimeSchedule.snackPeriod(for: editingMeal.eatenAt, timeZone: tz)
            self.originalPhotoIds = editingMeal.photoIds.isEmpty ? loadedPhotos.map(\.id) : editingMeal.photoIds
            self.enteredAt = editingMeal.createdAt
            if let savedPendingContext {
                self._title = State(initialValue: savedPendingContext.hasCustomTitle ? draft.title : "")
                self._mealDescription = State(initialValue: savedPendingContext.description ?? "")
                self._attachedBarcodes = State(initialValue: savedPendingContext.attachedBarcodes)
            } else {
                self._title = State(initialValue: draft.title)
                let trimmedDraftTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let lowerTitle = trimmedDraftTitle.lowercased()
                let isPlaceholderTitle = lowerTitle == "pending plate"
                    || lowerTitle == "meal photo"
                    || lowerTitle == "analyzing meal\u{2026}"
                    || lowerTitle == "analyzing meal..."
                if editingMeal.aiStatus == .pending,
                   draft.items.isEmpty,
                   !trimmedDraftTitle.isEmpty,
                   !isPlaceholderTitle
                {
                    self._mealDescription = State(initialValue: draft.title)
                } else {
                    self._mealDescription = State(initialValue: "")
                }
                self._attachedBarcodes = State(initialValue: [])
            }
            self._mealType = State(initialValue: draft.mealType)
            self._eatenDate = State(initialValue: editingMeal.eatenAt)
            self._hasExactTime = State(initialValue: editingHasExactTime)
            self._exactClockTime = State(initialValue: editingMeal.eatenAt)
            self._snackPeriod = State(initialValue: editingSnackPeriod)
            self._notes = State(initialValue: draft.notes ?? "")
            self._photos = State(initialValue: draft.photos)
            self._analyzedPhotoIds = State(
                initialValue: (editingMeal.aiStatus != .pending && !draft.items.isEmpty)
                    ? Set(draft.photos.map(\.id))
                    : []
            )
            self._items = State(initialValue: draft.items)
            self._sauces = State(initialValue: draft.sauces)
            self._usedPhotoAI = State(initialValue: editingMeal.captureMethod == .photoAI)
            self._usedTextAI = State(initialValue: editingMeal.captureMethod == .manualAI)
            self._barcodeItemIds = State(
                initialValue: editingMeal.captureMethod == .barcode ? Set(draft.items.map(\.id)) : []
            )
            self._labelItemIds = State(
                initialValue: editingMeal.captureMethod == .labelOCR ? Set(draft.items.map(\.id)) : []
            )
            self._expandedItemID = State(initialValue: draft.items.first(where: \.needsCheck)?.id)
            self._hasHandledInitialMode = State(initialValue: true)
        } else {
            let now = Date()
            self.originalPhotoIds = []
            self.enteredAt = now
            self._title = State(initialValue: "")
            self._mealDescription = State(initialValue: "")
            self._attachedBarcodes = State(initialValue: [])
            self._mealType = State(initialValue: MealType.defaultForCurrentTime(now))
            self._eatenDate = State(initialValue: store.selectedDate)
            self._hasExactTime = State(initialValue: false)
            self._exactClockTime = State(initialValue: now)
            self._snackPeriod = State(initialValue: SnackPeriod.defaultForCurrentTime(now))
            self._notes = State(initialValue: "")
            self._photos = State(initialValue: [])
            self._analyzedPhotoIds = State(initialValue: [])
            self._items = State(initialValue: [])
            self._sauces = State(initialValue: [])
            self._usedPhotoAI = State(initialValue: false)
            self._usedTextAI = State(initialValue: false)
            self._barcodeItemIds = State(initialValue: [])
            self._labelItemIds = State(initialValue: [])
            self._expandedItemID = State(initialValue: nil)
            self._hasHandledInitialMode = State(initialValue: false)
        }
    }

    // MARK: - Computed State

    nonisolated internal static func photosForAIEstimate(
        allPhotos: [MealPhotoAttachment],
        analyzedPhotoIds: Set<UUID>,
        isIncrementalAdd: Bool
    ) -> [MealPhotoAttachment] {
        guard isIncrementalAdd else { return allPhotos }
        return allPhotos.filter { !analyzedPhotoIds.contains($0.id) }
    }

    nonisolated internal static func shouldQueueBackgroundAIOnCreate(
        isEditing: Bool,
        trimmedTitle: String,
        trimmedDescription: String,
        hasPhotos: Bool,
        hasAttachedBarcodes: Bool,
        hasItems: Bool,
        includedSauceCount: Int,
        usedPhotoAI: Bool,
        usedTextAI: Bool
    ) -> Bool {
        guard !isEditing, !usedPhotoAI, !usedTextAI else { return false }
        let hasExplicitAISignals = !trimmedDescription.isEmpty || hasPhotos || hasAttachedBarcodes
        let isTitleOnlyEmptyMeal = !hasItems && includedSauceCount == 0 && !trimmedTitle.isEmpty
        return hasExplicitAISignals || isTitleOnlyEmptyMeal
    }

    nonisolated internal static func shouldPreservePendingOnEdit(
        editingMealAIStatus: AIStatus?,
        hasItems: Bool,
        includedSauceCount: Int,
        hasPhotos: Bool,
        trimmedTitle: String,
        trimmedDescription: String,
        hasAttachedBarcodes: Bool
    ) -> Bool {
        guard editingMealAIStatus == .pending, !hasItems, includedSauceCount == 0 else {
            return false
        }
        return hasPhotos
            || !trimmedDescription.isEmpty
            || !trimmedTitle.isEmpty
            || hasAttachedBarcodes
    }

    nonisolated internal static func resolvedAIStatusOnSave(
        editingMealAIStatus: AIStatus?,
        hasFinalItems: Bool,
        includedSauceCount: Int,
        hasPhotos: Bool,
        trimmedTitle: String,
        trimmedDescription: String,
        hasAttachedBarcodes: Bool,
        usedPhotoAI: Bool,
        usedTextAI: Bool
    ) -> AIStatus {
        if shouldPreservePendingOnEdit(
            editingMealAIStatus: editingMealAIStatus,
            hasItems: hasFinalItems,
            includedSauceCount: includedSauceCount,
            hasPhotos: hasPhotos,
            trimmedTitle: trimmedTitle,
            trimmedDescription: trimmedDescription,
            hasAttachedBarcodes: hasAttachedBarcodes
        ) {
            return .pending
        }
        if !hasFinalItems && hasPhotos {
            return .pending
        }
        if !hasFinalItems {
            return .none
        }
        if usedPhotoAI || usedTextAI {
            return .analyzed
        }
        return .none
    }

    private var isEditing: Bool {
        editingMeal != nil
    }

    private var isIncrementalAddMode: Bool {
        isEditing && !items.isEmpty
    }

    private var unanalyzedPhotos: [MealPhotoAttachment] {
        Self.photosForAIEstimate(
            allPhotos: photos,
            analyzedPhotoIds: analyzedPhotoIds,
            isIncrementalAdd: true
        )
    }

    private var resolvedEatenAt: Date {
        if hasExactTime {
            return MealTimeSchedule.combine(day: eatenDate, clockTime: exactClockTime)
        }
        return MealTimeSchedule.assumedDate(
            on: eatenDate,
            mealType: mealType,
            snackPeriod: snackPeriod
        )
    }

    private var assumedIntervalSubtitle: String {
        switch mealType {
        case .breakfast:
            "Assumed morning interval"
        case .lunch:
            "Assumed midday interval"
        case .dinner:
            "Assumed evening interval"
        case .snack:
            "Grouped as \(snackPeriod.displayTitle.lowercased())"
        }
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedDescription: String {
        mealDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedSearchQuery: ParsedServingQuery {
        ServingQueryParser.parse(trimmedDescription)
    }

    private var trimmedNotes: String {
        notes.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var totalNutrition: NutritionSnapshot {
        let itemTotals = items.map(\.scaledNutrition)
        let sauceTotals = sauces.filter(\.isIncluded).map(\.nutrition)
        return NutritionSnapshot.sum(itemTotals + sauceTotals)
    }

    private var pendingFallbackBarcodes: [FoodItem] {
        if items.isEmpty {
            return attachedBarcodes
        }
        return attachedBarcodes.filter { !aiUsedBarcodeIds.contains($0.id) }
    }

    private var effectiveTotalNutritionForSave: NutritionSnapshot {
        let fallbackTotals = pendingFallbackBarcodes.map { food in
            let serving = defaultServing(for: food)
            return food.nutrition(for: serving, quantity: 1.0)
        }
        return totalNutrition.adding(NutritionSnapshot.sum(fallbackTotals))
    }

    private var includedSauceCount: Int {
        sauces.filter(\.isIncluded).count
    }

    private var includedSauceKcal: Double {
        sauces.filter(\.isIncluded).reduce(0) { $0 + $1.nutrition.caloriesKcal }
    }

    private var canEstimateWithAI: Bool {
        if isIncrementalAddMode {
            return !trimmedDescription.isEmpty
                || !unanalyzedPhotos.isEmpty
                || !pendingFallbackBarcodes.isEmpty
        }
        return !trimmedDescription.isEmpty
            || !photos.isEmpty
            || !attachedBarcodes.isEmpty
            || (items.isEmpty && !trimmedTitle.isEmpty)
    }

    private var shouldQueueBackgroundAIOnCreate: Bool {
        Self.shouldQueueBackgroundAIOnCreate(
            isEditing: isEditing,
            trimmedTitle: trimmedTitle,
            trimmedDescription: trimmedDescription,
            hasPhotos: !photos.isEmpty,
            hasAttachedBarcodes: !attachedBarcodes.isEmpty,
            hasItems: !items.isEmpty,
            includedSauceCount: includedSauceCount,
            usedPhotoAI: usedPhotoAI,
            usedTextAI: usedTextAI
        )
    }

    private var shouldPreservePendingOnEdit: Bool {
        isEditing && Self.shouldPreservePendingOnEdit(
            editingMealAIStatus: editingMeal?.aiStatus,
            hasItems: !items.isEmpty,
            includedSauceCount: includedSauceCount,
            hasPhotos: !photos.isEmpty,
            trimmedTitle: trimmedTitle,
            trimmedDescription: trimmedDescription,
            hasAttachedBarcodes: !attachedBarcodes.isEmpty
        )
    }

    private var aiFusionCaption: String? {
        if !isEditing {
            guard shouldQueueBackgroundAIOnCreate else { return nil }
            if store.isOffline {
                return "Offline \u{00B7} Your entry will be analyzed automatically once you're back online."
            }

            var signals: [String] = []
            if !trimmedDescription.isEmpty {
                signals.append("your description")
            } else if items.isEmpty && includedSauceCount == 0 && !trimmedTitle.isEmpty {
                signals.append("your meal title")
            }
            if !photos.isEmpty {
                signals.append(photos.count == 1 ? "1 photo" : "\(photos.count) photos")
            }
            if !attachedBarcodes.isEmpty {
                signals.append(
                    attachedBarcodes.count == 1
                        ? "1 barcode"
                        : "\(attachedBarcodes.count) barcodes"
                )
            }

            switch signals.count {
            case 0:
                return nil
            case 1:
                if !trimmedDescription.isEmpty {
                    return "AI will estimate your meal from your description in the background after you log."
                }
                if !photos.isEmpty {
                    return "AI will analyze \(signals[0]) in the background after you log."
                }
                if !attachedBarcodes.isEmpty {
                    return "AI will estimate serving sizes from \(signals[0]) in the background after you log."
                }
                return "AI will estimate your meal from your title in the background after you log."
            case 2:
                return "AI will combine \(signals[0]) and \(signals[1]) in the background after you log."
            default:
                let head = signals.dropLast().joined(separator: ", ")
                let tail = signals.last ?? ""
                return "AI will combine \(head), and \(tail) in the background after you log."
            }
        }

        if isIncrementalAddMode {
            guard canEstimateWithAI else { return nil }
            let newPhotos = unanalyzedPhotos
            let newBarcodes = pendingFallbackBarcodes

            if newPhotos.isEmpty && newBarcodes.isEmpty {
                return "Add with AI will estimate and append only your new item(s) without replacing existing items."
            }

            var signals: [String] = []
            if !trimmedDescription.isEmpty {
                signals.append("your description")
            }
            if !newPhotos.isEmpty {
                signals.append(newPhotos.count == 1 ? "1 new photo" : "\(newPhotos.count) new photos")
            }
            if !newBarcodes.isEmpty {
                signals.append(
                    newBarcodes.count == 1
                        ? "1 new barcode"
                        : "\(newBarcodes.count) new barcodes"
                )
            }

            let signalPhrase: String
            switch signals.count {
            case 1:
                signalPhrase = signals[0]
            case 2:
                signalPhrase = "\(signals[0]) and \(signals[1])"
            default:
                let head = signals.dropLast().joined(separator: ", ")
                let tail = signals.last ?? ""
                signalPhrase = "\(head), and \(tail)"
            }
            return "Add with AI will use \(signalPhrase) to estimate and append only your new item(s) without replacing existing items."
        }

        guard !photos.isEmpty || !attachedBarcodes.isEmpty else { return nil }
        var signals: [String] = []
        if !trimmedDescription.isEmpty {
            signals.append("your description")
        }
        if !photos.isEmpty {
            signals.append(photos.count == 1 ? "1 photo" : "\(photos.count) photos")
        }
        if !attachedBarcodes.isEmpty {
            signals.append(
                attachedBarcodes.count == 1
                    ? "1 scanned barcode"
                    : "\(attachedBarcodes.count) scanned barcodes"
            )
        }

        switch signals.count {
        case 0:
            return nil
        case 1:
            if !photos.isEmpty {
                return "AI will analyze \(signals[0]) to estimate the meal and serving sizes."
            }
            return "AI will use \(signals[0]) to estimate the meal and serving sizes."
        case 2:
            return "AI will combine \(signals[0]) and \(signals[1]) to estimate serving sizes."
        default:
            let head = signals.dropLast().joined(separator: ", ")
            let tail = signals.last ?? ""
            return "AI will combine \(head), and \(tail) to estimate serving sizes."
        }
    }

    private var isPendingPhotoOnlySave: Bool {
        items.isEmpty && pendingFallbackBarcodes.isEmpty && includedSauceCount == 0 && !photos.isEmpty
    }

    private var canSave: Bool {
        !items.isEmpty
            || !attachedBarcodes.isEmpty
            || includedSauceCount > 0
            || !photos.isEmpty
            || !trimmedTitle.isEmpty
            || !trimmedDescription.isEmpty
    }

    private var saveButtonIcon: NNIcon? {
        shouldQueueBackgroundAIOnCreate ? .sparkle : nil
    }

    private var saveButtonTitle: String {
        if isEditing {
            if shouldPreservePendingOnEdit
                || isPendingPhotoOnlySave
                || (items.isEmpty && pendingFallbackBarcodes.isEmpty && includedSauceCount == 0)
            {
                return "Save changes"
            }
            let totalKcal = effectiveTotalNutritionForSave.caloriesKcal
            return "Save changes \u{00B7} \(NNFormatting.kcalWithUnit(totalKcal))"
        }
        if shouldQueueBackgroundAIOnCreate {
            return "Log meal"
        }
        if !items.isEmpty || includedSauceCount > 0 {
            return "Log meal \u{00B7} \(NNFormatting.kcalWithUnit(totalNutrition.caloriesKcal))"
        }
        return "Log meal"
    }

    private var combinedWarnings: [String] {
        var messages: [String] = []
        var seen = Set<String>()

        for warning in aiWarnings {
            let trimmed = warning.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                messages.append(trimmed)
            }
        }

        let total = totalNutrition
        if total.caloriesKcal > 0 || total.proteinG > 0 || total.carbsG > 0 || total.fatG > 0 {
            let validation = AtwaterValidator.validate(total)
            for warning in validation.warnings where seen.insert(warning).inserted {
                messages.append(warning)
            }
        }

        return messages
    }

    private func resolvedCaptureMethod(
        for finalItems: [ReviewItemDraft],
        extraBarcodeIds: Set<UUID> = [],
        extraLabelIds: Set<UUID> = []
    ) -> CaptureMethod {
        let activeItemIds = Set(finalItems.map(\.id))
        let allBarcodeIds = barcodeItemIds.union(extraBarcodeIds)
        let allLabelIds = labelItemIds.union(extraLabelIds)
        let activeBarcodes = activeItemIds.intersection(allBarcodeIds).count
        let activeLabels = activeItemIds.intersection(allLabelIds).count

        if usedPhotoAI || isPendingPhotoOnlySave {
            return .photoAI
        }
        if usedTextAI {
            return .manualAI
        }
        if !finalItems.isEmpty && activeBarcodes == finalItems.count {
            return .barcode
        }
        if !finalItems.isEmpty && activeLabels == finalItems.count {
            return .labelOCR
        }
        if let existingMethod = editingMeal?.captureMethod {
            if existingMethod == .importedMFP || existingMethod == .importedHealthKit {
                return existingMethod
            }
            if existingMethod == .photoAI && !photos.isEmpty {
                return .photoAI
            }
        }
        return .manualDB
    }

    private var quickRepeatRecipes: [Recipe] {
        Array(
            store.recipes
                .filter {
                    !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && !$0.items.isEmpty
                }
                .prefix(4)
        )
    }

    private var quickRepeatRecentMeals: [Meal] {
        var seenTitles = Set<String>()
        var results: [Meal] = []
        for meal in store.recentMealsList {
            guard meal.aiStatus != .pending, !meal.items.isEmpty else { continue }
            let trimmed = meal.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard seenTitles.insert(key).inserted else { continue }
            results.append(meal)
            if results.count >= 6 { break }
        }
        return results
    }

    private var shouldShowQuickRepeatStrip: Bool {
        !isEditing
            && items.isEmpty
            && trimmedDescription.isEmpty
            && photos.isEmpty
            && attachedBarcodes.isEmpty
            && (!quickRepeatRecipes.isEmpty || !quickRepeatRecentMeals.isEmpty)
    }

    // MARK: - Body

    public var body: some View {
        Group {
            if layoutClass.isDualPane {
                dualPaneLayout
            } else {
                singleColumnLayout
            }
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .onDisappear {
            voiceController.stop()
        }
        .task {
            await handleInitialModeIfNeeded()
            await handleFocusAddItemIfNeeded()
        }
        .task(id: mealDescription) {
            await performDebouncedSearch(query: mealDescription)
        }
        .onChange(of: isDescriptionFocused) { _, focused in
            if focused && voiceController.isRecording {
                voiceController.stop()
            }
        }
        .onChange(of: selectedPhotoItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            voiceController.stop()
            Task {
                await handlePickedLibraryItems(newItems)
            }
        }
        .fullScreenCover(item: $activeCaptureModal, onDismiss: drainPendingSheet) { modal in
            captureModalContent(for: modal)
        }
        .sheet(item: $activeComposerSheet, onDismiss: drainPendingSheet) { sheet in
            composerSheetContent(for: sheet)
                .presentationDragIndicator(.hidden)
        }
    }

    // MARK: - Layouts

    private var singleColumnLayout: some View {
        VStack(spacing: 0) {
            composerNavBar
                .padding(.top, NNSpacing.s2)

            ScrollView {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    requiredDetailsCard
                    searchAndDescribeCard

                    if shouldShowQuickRepeatStrip {
                        quickRepeatStrip
                    }

                    if !combinedWarnings.isEmpty {
                        warningsBanner
                    }

                    itemsSection

                    if !sauces.isEmpty {
                        saucesSection
                    }

                    notesCard

                    if let saveErrorMessage {
                        NNBanner(
                            tone: .info,
                            icon: .info,
                            title: "Couldn't save meal",
                            message: saveErrorMessage
                        )
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s3)
                .padding(.bottom, NNSpacing.s6)
            }
            .scrollDismissesKeyboard(.interactively)

            saveFooterBar
        }
    }

    private var dualPaneLayout: some View {
        NNDualPaneContainer {
            VStack(spacing: 0) {
                composerNavBar
                    .padding(.top, NNSpacing.s2)

                ScrollView {
                    VStack(alignment: .leading, spacing: NNSpacing.s4) {
                        requiredDetailsCard
                        searchAndDescribeCard

                        if shouldShowQuickRepeatStrip {
                            quickRepeatStrip
                        }

                        notesCard

                        if let saveErrorMessage {
                            NNBanner(
                                tone: .info,
                                icon: .info,
                                title: "Couldn't save meal",
                                message: saveErrorMessage
                            )
                        }
                    }
                    .padding(.horizontal, NNSpacing.screenMargin)
                    .padding(.top, NNSpacing.s3)
                    .padding(.bottom, NNSpacing.s6)
                }
                .scrollDismissesKeyboard(.interactively)

                saveFooterBar
            }
        } right: {
            ScrollView {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    dualPaneTotalsCard

                    if !combinedWarnings.isEmpty {
                        warningsBanner
                    }

                    itemsSection

                    if !sauces.isEmpty {
                        saucesSection
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s5)
                .padding(.bottom, NNSpacing.s8)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    // MARK: - Nav Bar

    private var composerNavBar: some View {
        NNNavBar(
            title: isEditing ? "Edit meal" : "Log meal",
            leading: {
                NNIconButton(
                    icon: .close,
                    label: "Close",
                    variant: .filled,
                    size: 36,
                    iconSize: 16,
                    weight: .bold
                ) {
                    voiceController.stop()
                    onClose()
                }
            },
            trailing: {
                if let remaining = store.quotaRemaining, remaining <= 3 {
                    NNBadge(
                        remaining == 1 ? "1 AI left" : "\(remaining) AI left",
                        tone: .neutral,
                        icon: .sparkle
                    )
                }
            }
        )
    }

    // MARK: - Card 1: Meal Category, Date & Optional Time

    private var requiredDetailsCard: some View {
        NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                TextField(
                    "",
                    text: $title,
                    prompt: Text("Meal title (e.g. Salmon rice bowl)").foregroundStyle(NNColor.textTertiary)
                )
                .font(NNFont.title2)
                .tracking(NNTextStyle.title2.tracking)
                .foregroundStyle(NNColor.textPrimary)
                .textFieldStyle(.plain)
                .submitLabel(.done)
                .accessibilityLabel("Meal title")

                Rectangle()
                    .fill(NNColor.borderHairline)
                    .frame(height: 1)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Meal \u{00B7} Required")
                        .nnOverlineStyle()

                    NNSegmentedControl(
                        options: MealType.allCases.map { NNSegmentOption(value: $0, label: $0.displayName) },
                        selection: $mealType,
                        size: .sm
                    )
                }

                if mealType == .snack && !hasExactTime {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Time of day")
                            .nnOverlineStyle()

                        NNSegmentedControl(
                            options: SnackPeriod.allCases.map { NNSegmentOption(value: $0, label: $0.shortLabel) },
                            selection: $snackPeriod,
                            size: .sm
                        )
                    }
                    .transition(.opacity)
                }

                Rectangle()
                    .fill(NNColor.borderHairline)
                    .frame(height: 1)

                HStack(alignment: .center, spacing: NNSpacing.s3) {
                    Text("Date")
                        .nnOverlineStyle()

                    Spacer(minLength: 8)

                    DatePicker(
                        "",
                        selection: $eatenDate,
                        displayedComponents: [.date]
                    )
                    .datePickerStyle(.compact)
                    .tint(NNColor.ink)
                    .labelsHidden()
                    .accessibilityLabel("Date")
                }

                VStack(alignment: .leading, spacing: NNSpacing.s2) {
                    Text("Time eaten \u{00B7} Optional")
                        .nnOverlineStyle()

                    HStack(alignment: .center, spacing: NNSpacing.s3) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Specify exact time")
                                .nnTextStyle(.subhead)
                                .foregroundStyle(NNColor.textPrimary)

                            if !hasExactTime {
                                Text(assumedIntervalSubtitle)
                                    .nnTextStyle(.caption)
                                    .foregroundStyle(NNColor.textSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        NNSwitch(isOn: $hasExactTime, label: "Specify exact time")
                    }

                    if hasExactTime {
                        HStack(alignment: .center, spacing: NNSpacing.s3) {
                            Text("Clock time")
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)

                            Spacer(minLength: 8)

                            DatePicker(
                                "",
                                selection: $exactClockTime,
                                displayedComponents: [.hourAndMinute]
                            )
                            .datePickerStyle(.compact)
                            .tint(NNColor.ink)
                            .labelsHidden()
                            .accessibilityLabel("Exact time eaten")
                        }
                        .transition(.opacity)
                    }

                    if isEditing
                        || !Calendar.current.isDate(eatenDate, inSameDayAs: enteredAt)
                        || (hasExactTime && abs(resolvedEatenAt.timeIntervalSince(enteredAt)) > 120)
                    {
                        Text("Entered at \(enteredAt.formatted(date: .abbreviated, time: .shortened))")
                            .nnTextStyle(.caption)
                            .foregroundStyle(NNColor.textTertiary)
                    }
                }
            }
            .animation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durFast), value: mealType)
            .animation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durFast), value: hasExactTime)
        }
    }

    // MARK: - Card 2: Unified Search, Describe, Photos & Barcodes + AI Estimate

    private var searchAndDescribeCard: some View {
        let shouldShowCatalog = (!trimmedDescription.isEmpty || isDescriptionFocused) && !voiceController.isRecording
        let visibleResults = Array(searchResults.prefix(trimmedDescription.isEmpty ? 5 : 6))
        let searchPrompt = isIncrementalAddMode
            ? "Search foods or describe an item to add"
            : "Search foods or describe your meal"
        let hasPendingMedia = isIncrementalAddMode
            ? (!unanalyzedPhotos.isEmpty || !pendingFallbackBarcodes.isEmpty)
            : (!photos.isEmpty || !attachedBarcodes.isEmpty)
        let aiButtonTitle: String = if isIncrementalAddMode {
            isEstimatingAI ? "Adding\u{2026}" : "Add with AI"
        } else {
            isEstimatingAI ? "Estimating\u{2026}" : "Re-estimate with AI"
        }
        let parsedQuery = parsedSearchQuery
        let previewQuantity = parsedQuery.quantity ?? 1.0

        return NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                HStack(alignment: .center, spacing: NNSpacing.s2) {
                    Text(isIncrementalAddMode ? "Add another item" : "Search or describe meal")
                        .nnOverlineStyle()
                    Spacer(minLength: 8)
                    if isSearchingFoods {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    if !photos.isEmpty {
                        NNBadge(
                            photos.count == 1 ? "1 photo" : "\(photos.count) photos",
                            tone: .neutral,
                            icon: .image
                        )
                    }
                    if !attachedBarcodes.isEmpty {
                        NNBadge(
                            attachedBarcodes.count == 1 ? "1 barcode" : "\(attachedBarcodes.count) barcodes",
                            tone: .info,
                            icon: .barcode
                        )
                    }
                }

                HStack(alignment: .top, spacing: 10) {
                    NNIconView(.search, size: 18, weight: .regular, color: NNColor.textTertiary)
                        .padding(.top, 2)

                    TextField(
                        "",
                        text: $mealDescription,
                        prompt: Text(searchPrompt).foregroundStyle(NNColor.textTertiary),
                        axis: .vertical
                    )
                    .nnTextStyle(.body)
                    .foregroundStyle(NNColor.textPrimary)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .focused($isDescriptionFocused)
                    .accessibilityLabel(searchPrompt)

                    if !mealDescription.isEmpty {
                        Button {
                            voiceController.stop()
                            mealDescription = ""
                        } label: {
                            NNIconView(.clearCircle, size: 18, weight: .fill, color: NNColor.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                        .accessibilityLabel("Clear description")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    NNColor.fill1,
                    in: RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous)
                        .strokeBorder(
                            voiceController.isRecording
                                ? NNColor.accent
                                : (isDescriptionFocused ? NNColor.ink : .clear),
                            lineWidth: 1.5
                        )
                }
                .animation(NNMotion.easeStandard(duration: NNMotion.durFast), value: isDescriptionFocused)
                .animation(NNMotion.easeStandard(duration: NNMotion.durFast), value: voiceController.isRecording)

                if voiceController.isRecording {
                    voiceListeningBar
                }

                if let voiceError = voiceController.errorMessage, !voiceError.isEmpty {
                    NNBanner(
                        tone: .info,
                        icon: .info,
                        title: "Voice dictation",
                        message: voiceError
                    )
                }

                if trimmedDescription.isEmpty
                    && !isDescriptionFocused
                    && !hasPendingMedia
                    && !voiceController.isRecording
                {
                    Text(
                        isIncrementalAddMode
                            ? "e.g. 1 fried egg, half avocado, side salad"
                            : "e.g. 2 eggs, toast with butter, iced latte"
                    )
                    .nnTextStyle(.caption)
                    .foregroundStyle(NNColor.textTertiary)
                    .padding(.horizontal, 2)
                }

                quickAttachControls

                if !photos.isEmpty {
                    attachedPhotosStrip
                }

                if !attachedBarcodes.isEmpty {
                    attachedBarcodesList
                }

                if let aiFusionCaption {
                    Text(aiFusionCaption)
                        .nnTextStyle(.caption)
                        .foregroundStyle(NNColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                }

                if isEditing {
                    HStack(spacing: NNSpacing.s2) {
                        NNButton("Custom item", variant: .secondary, size: .sm, icon: .plus) {
                            voiceController.stop()
                            isDescriptionFocused = false
                            activeComposerSheet = .newItem
                        }

                        NNButton(
                            aiButtonTitle,
                            variant: .secondary,
                            size: .sm,
                            icon: .sparkle,
                            fullWidth: true,
                            loading: isEstimatingAI
                        ) {
                            voiceController.stop()
                            isDescriptionFocused = false
                            Task {
                                await runAIEstimate()
                            }
                        }
                        .disabled(!canEstimateWithAI || isEstimatingAI)
                    }
                } else {
                    HStack(spacing: NNSpacing.s2) {
                        NNButton("Custom item", variant: .secondary, size: .sm, icon: .plus) {
                            voiceController.stop()
                            isDescriptionFocused = false
                            activeComposerSheet = .newItem
                        }
                        Spacer(minLength: 0)
                    }
                }

                if isEstimatingAI {
                    estimatingShimmerBlock
                }

                if let aiErrorMessage {
                    NNBanner(
                        tone: .info,
                        icon: .info,
                        title: isIncrementalAddMode ? "Couldn't add item" : "Couldn't estimate meal",
                        message: aiErrorMessage
                    )
                } else if isEditing && store.isOffline && !photos.isEmpty && items.isEmpty && attachedBarcodes.isEmpty {
                    NNBanner(
                        tone: .neutral,
                        icon: .cloudOffline,
                        title: "Offline",
                        message: "Save now as Pending AI analysis, or add items from your offline catalog."
                    )
                }

                if shouldShowCatalog {
                    Rectangle()
                        .fill(NNColor.borderHairline)
                        .frame(height: 1)

                    VStack(alignment: .leading, spacing: NNSpacing.s2) {
                        HStack {
                            Text(trimmedDescription.isEmpty ? "Recent & staples" : "Catalog matches")
                                .nnOverlineStyle()
                            Spacer()
                            if isDescriptionFocused {
                                Button("Done") {
                                    isDescriptionFocused = false
                                }
                                .font(NNFont.sans(size: 12, weight: .medium, relativeTo: .caption))
                                .foregroundStyle(NNColor.textSecondary)
                                .buttonStyle(.plain)
                            }
                        }

                        if visibleResults.isEmpty {
                            Text(emptyCatalogHintText)
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)
                                .padding(.vertical, 4)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(visibleResults.enumerated()), id: \.element.id) { index, food in
                                    let serving = defaultServing(for: food)
                                    let servingKcal = food.nutrition(for: serving, quantity: previewQuantity).caloriesKcal
                                    let servingSubtitle: String = if let parsedQuantity = parsedQuery.quantity {
                                        NNFormatting.metadataLine(
                                            food.brand,
                                            "\(NNFormatting.multiplier(parsedQuantity)) \(serving.label)"
                                        )
                                    } else {
                                        NNFormatting.metadataLine(food.brand, serving.label)
                                    }
                                    NNListRow(
                                        title: food.name,
                                        subtitle: servingSubtitle,
                                        value: NNFormatting.kcalWithUnit(servingKcal),
                                        monospacedValue: true,
                                        chevron: true,
                                        showSeparator: index > 0,
                                        action: {
                                            voiceController.stop()
                                            isDescriptionFocused = false
                                            activeComposerSheet = .serving(
                                                ServingSelectionContext(
                                                    foodItem: food,
                                                    mealType: mealType,
                                                    captureMethod: .manualDB,
                                                    eatenAt: resolvedEatenAt,
                                                    initialQuantity: previewQuantity
                                                )
                                            )
                                        }
                                    )
                                }
                            }
                            .background(
                                NNColor.fill1.opacity(0.6),
                                in: RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private var voiceListeningBar: some View {
        let pulseScale: CGFloat = reduceMotion ? 1.0 : (1.0 + CGFloat(voiceController.audioLevel) * 0.65)
        return HStack(spacing: NNSpacing.s2) {
            ZStack {
                Circle()
                    .fill(NNColor.accent.opacity(0.28))
                    .frame(width: 18, height: 18)
                    .scaleEffect(pulseScale)
                    .animation(
                        reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durFast),
                        value: voiceController.audioLevel
                    )

                Circle()
                    .fill(NNColor.accent)
                    .frame(width: 8, height: 8)
            }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)

            Text("Listening\u{2026}")
                .nnTextStyle(.subhead)
                .foregroundStyle(NNColor.textPrimary)

            Spacer(minLength: 8)

            NNButton("Done", variant: .primary, size: .sm) {
                voiceController.stop()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            NNColor.accentSoft,
            in: RoundedRectangle(cornerRadius: NNRadius.r16, style: .continuous)
        )
        .transition(.opacity)
    }

    private var quickRepeatStrip: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            Text("Quick repeat")
                .nnOverlineStyle()
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: NNSpacing.s2) {
                    ForEach(quickRepeatRecipes) { recipe in
                        quickRepeatChipButton(
                            title: recipe.name,
                            subtitle: "1 srv \u{00B7} \(NNFormatting.kcalWithUnit(recipe.nutritionPerServing.caloriesKcal))",
                            accessibilityHint: "Adds one serving of \(recipe.name) to this meal"
                        ) {
                            applyQuickRepeatRecipe(recipe)
                        }
                    }

                    ForEach(quickRepeatRecentMeals) { meal in
                        quickRepeatChipButton(
                            title: meal.title,
                            subtitle: NNFormatting.kcalWithUnit(meal.totalNutrition.caloriesKcal),
                            accessibilityHint: "Adds items from \(meal.title) to this meal"
                        ) {
                            applyQuickRepeatMeal(meal)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .transition(.opacity)
    }

    private func quickRepeatChipButton(
        title: String,
        subtitle: String,
        accessibilityHint: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .nnTextStyle(.subhead)
                    .foregroundStyle(NNColor.textPrimary)
                    .lineLimit(1)

                Text(subtitle)
                    .nnTextStyle(.numSm)
                    .foregroundStyle(NNColor.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: 220, alignment: .leading)
            .background(
                NNColor.surfaceCard,
                in: RoundedRectangle(cornerRadius: NNRadius.r16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NNRadius.r16, style: .continuous)
                    .strokeBorder(NNColor.borderHairline, lineWidth: 1)
            }
        }
        .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))
        .accessibilityHint(accessibilityHint)
    }

    private var quickAttachControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: NNSpacing.s2) {
                addPhotoButton(fullWidth: false)
                    .fixedSize(horizontal: true, vertical: false)
                libraryPickerButton(fullWidth: false)
                    .fixedSize(horizontal: true, vertical: false)
                scanBarcodeButton(fullWidth: false)
                    .fixedSize(horizontal: true, vertical: false)
                voiceButton(fullWidth: false)
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(spacing: NNSpacing.s2) {
                HStack(spacing: NNSpacing.s2) {
                    addPhotoButton(fullWidth: true)
                    libraryPickerButton(fullWidth: true)
                }
                HStack(spacing: NNSpacing.s2) {
                    scanBarcodeButton(fullWidth: true)
                    voiceButton(fullWidth: true)
                }
            }
        }
    }

    private func addPhotoButton(fullWidth: Bool) -> some View {
        NNButton("Add photo", variant: .secondary, size: .sm, icon: .camera, fullWidth: fullWidth) {
            voiceController.stop()
            isDescriptionFocused = false
            activeCaptureModal = .camera(autoDismissOnFirstSnap: true)
        }
    }

    private func libraryPickerButton(fullWidth: Bool) -> some View {
        let icon = NNIconView(.photoLibrary, size: 16, weight: .bold, color: NNColor.textPrimary)
        return PhotosPicker(
            selection: $selectedPhotoItems,
            maxSelectionCount: 6,
            matching: .images,
            photoLibrary: .shared()
        ) {
            HStack(spacing: 6) {
                icon
                Text("Library")
                    .font(NNFont.sans(size: 14, weight: .semibold, relativeTo: .callout))
                    .tracking(-0.01 * 14)
                    .lineLimit(1)
            }
            .foregroundStyle(NNColor.textPrimary)
            .padding(.horizontal, 14)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: NNSpacing.controlSm)
            .background(NNColor.fill1, in: Capsule())
        }
        .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))
        .accessibilityLabel("Choose from photo library")
    }

    private func scanBarcodeButton(fullWidth: Bool) -> some View {
        NNButton("Scan barcode", variant: .secondary, size: .sm, icon: .barcode, fullWidth: fullWidth) {
            voiceController.stop()
            isDescriptionFocused = false
            activeCaptureModal = .barcode
        }
    }

    private func voiceButton(fullWidth: Bool) -> some View {
        NNButton(
            voiceController.isRecording ? "Stop" : "Voice",
            variant: voiceController.isRecording ? .accent : .secondary,
            size: .sm,
            icon: .mic,
            iconWeight: voiceController.isRecording ? .fill : .bold,
            fullWidth: fullWidth
        ) {
            toggleVoiceDictation()
        }
        .accessibilityLabel(voiceController.isRecording ? "Stop voice dictation" : "Dictate meal with voice")
    }

    private var attachedPhotosStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: NNSpacing.s2) {
                ForEach(photos) { attachment in
                    ZStack(alignment: .topTrailing) {
                        NNMealPhoto(
                            imageData: attachment.jpegData,
                            size: 76,
                            cornerRadius: NNRadius.r16
                        )

                        Button {
                            removePhoto(id: attachment.id)
                        } label: {
                            NNIconView(.close, size: 10, weight: .bold, color: NNColor.onPhoto)
                                .frame(width: 22, height: 22)
                                .background(Color.black.opacity(0.65), in: Circle())
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove photo")
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var attachedBarcodesList: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            ForEach(attachedBarcodes) { food in
                attachedBarcodeRow(for: food)
            }
        }
    }

    private func attachedBarcodeRow(for food: FoodItem) -> some View {
        let isUsedInAI = aiUsedBarcodeIds.contains(food.id)
        let brandText = food.brand?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(alignment: .top, spacing: NNSpacing.s2) {
                NNIconView(.barcode, size: 16, weight: .regular, color: NNColor.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(NNColor.fill1, in: RoundedRectangle(cornerRadius: NNRadius.r8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(food.name)
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textPrimary)
                        .lineLimit(2)

                    if let brandText, !brandText.isEmpty {
                        Text(brandText)
                            .nnTextStyle(.caption)
                            .foregroundStyle(NNColor.textSecondary)
                            .lineLimit(1)
                    }

                    Text(barcodeServingSummary(for: food))
                        .nnTextStyle(.numSm)
                        .foregroundStyle(NNColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                NNIconButton(
                    icon: .close,
                    label: "Remove \(food.name)",
                    variant: .filled,
                    size: 28,
                    iconSize: 11,
                    weight: .bold
                ) {
                    removeAttachedBarcode(id: food.id)
                }
            }

            HStack(spacing: NNSpacing.s2) {
                NNButton("Add directly", variant: .secondary, size: .sm, icon: .plus) {
                    voiceController.stop()
                    isDescriptionFocused = false
                    openServingSheet(forAttachedBarcode: food)
                }

                if isUsedInAI {
                    NNBadge("Used in AI estimate", tone: .positive, icon: .check)
                }

                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(
            NNColor.surfaceCard,
            in: RoundedRectangle(cornerRadius: NNRadius.r16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NNRadius.r16, style: .continuous)
                .strokeBorder(NNColor.borderHairline, lineWidth: 1)
        }
    }

    private var estimatingShimmerBlock: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(spacing: NNSpacing.s2) {
                NNIconView(.sparkle, size: 15, weight: .fill, color: NNColor.accentText)
                Text(isIncrementalAddMode ? "Estimating new item\u{2026}" : "Estimating meal")
                    .nnTextStyle(.subhead)
                    .foregroundStyle(NNColor.textPrimary)
            }

            shimmerBar(widthFraction: 0.82)
            shimmerBar(widthFraction: 0.60)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NNColor.fill1,
            in: RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous)
        )
    }

    private func shimmerBar(widthFraction: CGFloat) -> some View {
        GeometryReader { proxy in
            Capsule()
                .fill(NNColor.fill2)
                .nnShimmer(baseColor: NNColor.fill1, highlightColor: NNColor.fill2)
                .clipShape(Capsule())
                .frame(width: proxy.size.width * widthFraction)
        }
        .frame(height: 12)
    }

    // MARK: - Card 3: Items in This Meal & Sauces

    private var warningsBanner: some View {
        NNBanner(
            tone: .info,
            icon: .info,
            title: "Estimate note",
            message: combinedWarnings.joined(separator: " ")
        )
    }

    private var dualPaneTotalsCard: some View {
        let totals = totalNutrition

        return NNCard(padding: .lg) {
            VStack(alignment: .leading, spacing: NNSpacing.s4) {
                HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(NNFormatting.kcal(totals.caloriesKcal))
                            .nnTextStyle(.numLg)
                            .foregroundStyle(NNColor.textPrimary)
                        Text("kcal")
                            .nnTextStyle(.subhead)
                            .foregroundStyle(NNColor.textSecondary)
                    }

                    Spacer(minLength: 8)

                    NNMacroLine(
                        protein: totals.proteinG,
                        carbs: totals.carbsG,
                        fat: totals.fatG,
                        size: .md
                    )
                }

                HStack(spacing: 14) {
                    NNMacroBar(
                        macro: .protein,
                        value: totals.proteinG,
                        target: Double(store.targets.proteinG)
                    )
                    NNMacroBar(
                        macro: .carbs,
                        value: totals.carbsG,
                        target: Double(store.targets.carbsG)
                    )
                    NNMacroBar(
                        macro: .fat,
                        value: totals.fatG,
                        target: Double(store.targets.fatG)
                    )
                }
            }
        }
    }

    private var itemsSection: some View {
        let totals = totalNutrition

        return VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text(items.isEmpty ? "Items" : "Items \u{00B7} \(items.count)")
                    .nnOverlineStyle()
                Spacer()
                if !items.isEmpty {
                    Text("Tap to adjust or edit")
                        .nnOverlineStyle()
                }
            }
            .padding(.horizontal, 4)

            if items.isEmpty {
                NNCard(tone: .outline, padding: .md) {
                    VStack(alignment: .leading, spacing: NNSpacing.s3) {
                        HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s3) {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text("0")
                                    .nnTextStyle(.numMd)
                                    .foregroundStyle(NNColor.textPrimary)
                                Text("kcal")
                                    .nnTextStyle(.footnote)
                                    .foregroundStyle(NNColor.textSecondary)
                            }
                            Spacer(minLength: 8)
                            NNMacroLine(protein: 0, carbs: 0, fat: 0, size: .sm)
                        }

                        Text(emptyItemsHintText)
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                NNCard(padding: .none) {
                    VStack(spacing: 0) {
                        if !layoutClass.isDualPane {
                            HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s3) {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Text(NNFormatting.kcal(totals.caloriesKcal))
                                        .nnTextStyle(.numLg)
                                        .foregroundStyle(NNColor.textPrimary)
                                    Text("kcal")
                                        .nnTextStyle(.subhead)
                                        .foregroundStyle(NNColor.textSecondary)
                                }

                                Spacer(minLength: 8)

                                NNMacroLine(
                                    protein: totals.proteinG,
                                    carbs: totals.carbsG,
                                    fat: totals.fatG,
                                    size: .md
                                )
                            }
                            .padding(.horizontal, NNSpacing.s4)
                            .padding(.vertical, 14)

                            Rectangle()
                                .fill(NNColor.borderHairline)
                                .frame(height: 1)
                        }

                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            VStack(spacing: 0) {
                                NNFoodItemRow(
                                    name: item.displayName,
                                    serving: item.portionSubtitle,
                                    kcal: item.baseNutrition.caloriesKcal,
                                    confidence: item.confidence,
                                    multiplier: item.portionMultiplier,
                                    onMultiplier: { newMultiplier in
                                        updateMultiplier(for: item.id, multiplier: newMultiplier)
                                    },
                                    expanded: expandedItemID == item.id,
                                    onToggle: {
                                        expandedItemID = (expandedItemID == item.id) ? nil : item.id
                                    },
                                    showSeparator: index > 0
                                )

                                if expandedItemID == item.id {
                                    HStack(spacing: 4) {
                                        NNButton("Edit", variant: .ghost, size: .sm, icon: .manual) {
                                            voiceController.stop()
                                            activeComposerSheet = .editItem(item)
                                        }
                                        NNButton("Remove", variant: .ghost, size: .sm, icon: .trash) {
                                            removeItem(id: item.id)
                                        }
                                        Spacer(minLength: 4)
                                        NNMacroLine(
                                            protein: item.scaledNutrition.proteinG,
                                            carbs: item.scaledNutrition.carbsG,
                                            fat: item.scaledNutrition.fatG,
                                            size: .sm
                                        )
                                    }
                                    .padding(.leading, NNSpacing.s4 - 8)
                                    .padding(.trailing, NNSpacing.s4)
                                    .padding(.bottom, 12)
                                    .transition(.opacity)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var saucesSection: some View {
        NNCard(padding: .none) {
            VStack(spacing: 0) {
                Button {
                    withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
                        isSaucesExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 10) {
                        Text("Sauces, oils & seasonings")
                            .nnTextStyle(.headline)
                            .foregroundStyle(NNColor.textPrimary)
                            .lineLimit(1)

                        Spacer(minLength: 8)

                        Text(
                            NNFormatting.extrasSummary(
                                count: includedSauceCount,
                                addedKcal: includedSauceKcal
                            )
                        )
                        .nnTextStyle(.numSm)
                        .foregroundStyle(NNColor.textSecondary)

                        NNIconView(
                            isSaucesExpanded ? .caretUp : .caretDown,
                            size: 13,
                            weight: .bold,
                            color: NNColor.textTertiary
                        )
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, NNSpacing.s4)
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sauces, oils and seasonings")

                if isSaucesExpanded {
                    Rectangle()
                        .fill(NNColor.borderHairline)
                        .frame(height: 1)
                        .padding(.horizontal, NNSpacing.s4)

                    VStack(spacing: 0) {
                        ForEach(sauces) { sauce in
                            NNCheckbox(
                                isChecked: bindingForSauce(id: sauce.id),
                                label: sauce.name,
                                description: sauce.estimatedGrams.map { "~\(NNFormatting.grams($0))" },
                                trailing: "+\(NNFormatting.kcal(sauce.nutrition.caloriesKcal))",
                                dimUnchecked: true
                            )
                        }
                    }
                    .padding(.horizontal, NNSpacing.s4)
                    .padding(.vertical, NNSpacing.s2)
                    .transition(.opacity)
                }
            }
        }
    }

    // MARK: - Card 5: Notes

    private var notesCard: some View {
        NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                Text("Notes")
                    .nnOverlineStyle()

                TextField(
                    "",
                    text: $notes,
                    prompt: Text("Optional notes (cooking oil, restaurant, context)").foregroundStyle(NNColor.textTertiary),
                    axis: .vertical
                )
                .nnTextStyle(.body)
                .foregroundStyle(NNColor.textPrimary)
                .lineLimit(2...5)
                .textFieldStyle(.plain)
                .padding(12)
                .background(NNColor.fill1, in: RoundedRectangle(cornerRadius: NNRadius.r16, style: .continuous))
                .accessibilityLabel("Meal notes")
            }
        }
    }

    // MARK: - Bottom Save Bar

    private var emptyCatalogHintText: String {
        if isIncrementalAddMode {
            return trimmedDescription.isEmpty
                ? "No saved foods yet. Tap Custom item or Add with AI above."
                : "No catalog match. Tap Add with AI or Custom item above."
        }
        if isEditing {
            return trimmedDescription.isEmpty
                ? "No saved foods yet. Tap Custom item or Re-estimate with AI above."
                : "No catalog match. Tap Re-estimate with AI or Custom item above."
        }
        return trimmedDescription.isEmpty
            ? "No saved foods yet. Describe your meal, attach a photo or barcode, or tap Custom item."
            : "No catalog match. Tap Log meal below to estimate with AI, or tap Custom item."
    }

    private var emptyItemsHintText: String {
        if isEditing {
            return !attachedBarcodes.isEmpty
                ? "Tap Re-estimate with AI to size from your description or photos, or tap Add directly on a barcode."
                : "Add items by searching above, scanning a barcode, entering a custom item, or re-estimating with AI."
        }
        if !attachedBarcodes.isEmpty {
            return "Tap Log meal below to estimate portions in the background, or tap Add directly on a barcode."
        }
        if shouldQueueBackgroundAIOnCreate {
            return "Nutrition will be estimated in the background when you tap Log meal below."
        }
        return "Search foods above, enter a custom item, or describe your meal with photos or barcodes."
    }

    private var saveFooterBar: some View {
        VStack(spacing: 0) {
            NNButton(
                saveButtonTitle,
                variant: .accent,
                size: .lg,
                icon: saveButtonIcon,
                fullWidth: true,
                loading: isSaving
            ) {
                voiceController.stop()
                isDescriptionFocused = false
                Task {
                    await saveMeal()
                }
            }
            .disabled(!canSave || isSaving || isEstimatingAI)
        }
        .padding(.horizontal, NNSpacing.screenMargin)
        .padding(.top, NNSpacing.s3)
        .padding(.bottom, NNSpacing.s4)
        .background(NNColor.bgApp)
    }

    // MARK: - Modal & Sheet Builders

    @ViewBuilder
    private func captureModalContent(for modal: CaptureModal) -> some View {
        switch modal {
        case let .camera(autoDismissOnFirstSnap):
            ComposerCameraModal(
                controller: cameraController,
                attachedPhotos: photos,
                autoDismissOnFirstSnap: autoDismissOnFirstSnap,
                onCapturedPhotos: { jpegs, shouldDismiss, isFromCamera in
                    guard !jpegs.isEmpty else { return }
                    let attachments = jpegs.map { MealPhotoAttachment(jpegData: $0) }
                    photos.append(contentsOf: attachments)
                    if isFromCamera {
                        newlyCapturedPhotoIds.formUnion(attachments.map(\.id))
                    }
                    aiErrorMessage = nil
                    if shouldDismiss {
                        activeCaptureModal = nil
                    }
                },
                onClose: {
                    activeCaptureModal = nil
                }
            )

        case .barcode:
            ComposerBarcodeModal(
                store: store,
                attachedCount: attachedBarcodes.count,
                onFoundFood: { foodItem in
                    attachBarcodeFood(foodItem)
                    activeCaptureModal = nil
                },
                onOpenLabelEntry: { barcode in
                    pendingSheet = .labelEntry(barcode: barcode)
                    activeCaptureModal = nil
                },
                onClose: {
                    activeCaptureModal = nil
                }
            )
        }
    }

    @ViewBuilder
    private func composerSheetContent(for sheet: ComposerSheet) -> some View {
        switch sheet {
        case let .serving(context):
            ServingSheetView(
                store: store,
                context: context,
                onClose: {
                    activeComposerSheet = nil
                },
                onAddItem: { entryItem in
                    appendEntryItem(entryItem, captureMethod: context.captureMethod)
                    if attachedBarcodes.contains(where: { $0.id == context.foodItem.id }) {
                        removeAttachedBarcode(id: context.foodItem.id)
                    }
                    mealDescription = ""
                    activeComposerSheet = nil
                }
            )
            .presentationDetents([.large])

        case let .labelEntry(barcode):
            ComposerNutritionLabelSheet(
                store: store,
                initialBarcode: barcode,
                onClose: {
                    activeComposerSheet = nil
                },
                onCreateFood: { createdFood in
                    Task {
                        try? await store.store.saveFoodItem(createdFood, enqueueSync: true)
                        attachBarcodeFood(createdFood)
                        activeComposerSheet = nil
                    }
                }
            )
            .presentationDetents([.large])

        case .newItem:
            ItemEditorSheet(
                item: nil,
                onSave: { created in
                    items.append(created)
                    expandedItemID = created.id
                    activeComposerSheet = nil
                },
                onClose: {
                    activeComposerSheet = nil
                }
            )
            .presentationDetents([.large])

        case let .editItem(item):
            ItemEditorSheet(
                item: item,
                onSave: { updated in
                    if let idx = items.firstIndex(where: { $0.id == updated.id }) {
                        items[idx] = updated
                    }
                    activeComposerSheet = nil
                },
                onDelete: {
                    let targetId = item.id
                    activeComposerSheet = nil
                    removeItem(id: targetId)
                },
                onClose: {
                    activeComposerSheet = nil
                }
            )
            .presentationDetents([.large])
        }
    }

    // MARK: - Actions & Logic

    private func handleInitialModeIfNeeded() async {
        guard !hasHandledInitialMode, editingMeal == nil else { return }
        hasHandledInitialMode = true

        switch initialMode {
        case .manual:
            break
        case .photo:
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            activeCaptureModal = .camera(autoDismissOnFirstSnap: true)
        case .barcode:
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            activeCaptureModal = .barcode
        }
    }

    private func handleFocusAddItemIfNeeded() async {
        guard focusAddItemOnAppear, !hasHandledFocusAddItem else { return }
        hasHandledFocusAddItem = true
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled,
              !voiceController.isRecording,
              activeCaptureModal == nil,
              activeComposerSheet == nil
        else { return }
        isDescriptionFocused = true
    }

    private func drainPendingSheet() {
        guard activeCaptureModal == nil, activeComposerSheet == nil, let next = pendingSheet else {
            return
        }
        pendingSheet = nil
        activeComposerSheet = next
    }

    private func appendEntryItem(_ entryItem: MealEntryItem, captureMethod: CaptureMethod) {
        let draftItem = ReviewItemDraft.from(entryItem: entryItem)
        items.append(draftItem)
        expandedItemID = draftItem.id

        if captureMethod == .barcode {
            barcodeItemIds.insert(draftItem.id)
        } else if captureMethod == .labelOCR {
            labelItemIds.insert(draftItem.id)
        }
    }

    private func attachBarcodeFood(_ food: FoodItem) {
        let normalizedCode = food.barcode?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existingIndex = attachedBarcodes.firstIndex(where: { existing in
            if existing.id == food.id {
                return true
            }
            if let normalizedCode, !normalizedCode.isEmpty,
               let existingCode = existing.barcode?.trimmingCharacters(in: .whitespacesAndNewlines),
               existingCode == normalizedCode
            {
                return true
            }
            return false
        }) {
            let previousId = attachedBarcodes[existingIndex].id
            aiUsedBarcodeIds.remove(previousId)
            attachedBarcodes[existingIndex] = food
        } else {
            withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
                attachedBarcodes.append(food)
            }
        }
        aiErrorMessage = nil
    }

    private func removeAttachedBarcode(id: UUID) {
        withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
            attachedBarcodes.removeAll { $0.id == id }
            aiUsedBarcodeIds.remove(id)
        }
    }

    private func openServingSheet(forAttachedBarcode food: FoodItem) {
        let method: CaptureMethod = food.source == .labelOCR ? .labelOCR : .barcode
        activeComposerSheet = .serving(
            ServingSelectionContext(
                foodItem: food,
                mealType: mealType,
                captureMethod: method,
                eatenAt: resolvedEatenAt
            )
        )
    }

    private func barcodeServingSummary(for food: FoodItem) -> String {
        let serving = defaultServing(for: food)
        let nutrition = food.nutrition(for: serving, quantity: 1.0)
        let kcalText = NNFormatting.kcalWithUnit(nutrition.caloriesKcal)
        let macroText = NNFormatting.macroCompact(
            p: nutrition.proteinG,
            c: nutrition.carbsG,
            f: nutrition.fatG
        )
        let servingText = formattedServingWithGrams(serving)
        return NNFormatting.metadataLine(kcalText, macroText, servingText)
    }

    private func formattedServingWithGrams(_ serving: ServingOption) -> String {
        let trimmedLabel = serving.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmedLabel.lowercased()
        let roundedGrams = Int(serving.gramWeight.rounded())
        if lower.contains("\(roundedGrams) g") || lower.contains("\(roundedGrams)g") {
            return trimmedLabel
        }
        return "\(trimmedLabel) (\(NNFormatting.grams(roundedGrams)))"
    }

    private func makeDefaultDraftItem(from food: FoodItem) -> ReviewItemDraft {
        let serving = defaultServing(for: food)
        let nutrition = food.nutrition(for: serving, quantity: 1.0)
        return ReviewItemDraft(
            foodItemId: food.id,
            displayName: food.name,
            brand: food.brand,
            servingLabel: serving.label,
            quantity: 1.0,
            gramWeight: serving.gramWeight,
            portionMultiplier: 1.0,
            confidence: 1.0,
            baseNutrition: nutrition
        )
    }

    private func handlePickedLibraryItems(_ pickerItems: [PhotosPickerItem]) async {
        defer { selectedPhotoItems = [] }
        var added: [MealPhotoAttachment] = []
        var failedCount = 0

        for pickerItem in pickerItems {
            if let rawData = try? await pickerItem.loadTransferable(type: Data.self),
               !rawData.isEmpty
            {
                let jpegData = await Task.detached(priority: .userInitiated) {
                    AppPhotoStorage.compressForArchival(rawData)
                }.value
                if !jpegData.isEmpty {
                    added.append(MealPhotoAttachment(jpegData: jpegData))
                } else {
                    failedCount += 1
                }
            } else {
                failedCount += 1
            }
        }

        if !added.isEmpty {
            photos.append(contentsOf: added)
            aiErrorMessage = nil
        }
        if failedCount > 0 {
            aiErrorMessage = failedCount == 1
                ? "Could not load one selected photo."
                : "Could not load \(failedCount) selected photos."
        }
    }

    private func toggleVoiceDictation() {
        if voiceController.isRecording {
            voiceController.stop()
            return
        }
        isDescriptionFocused = false
        aiErrorMessage = nil
        let prefix = mealDescription
        Task {
            await voiceController.start(initialText: prefix) { updated in
                mealDescription = updated
            }
        }
    }

    private func applyQuickRepeatRecipe(_ recipe: Recipe) {
        voiceController.stop()
        isDescriptionFocused = false
        let scaledItems = recipe.makeMealItems(servingsEaten: 1.0)
        applyQuickRepeatEntryItems(
            scaledItems,
            suggestedTitle: recipe.name,
            suggestedNotes: recipe.notes,
            regenerateIds: false
        )
    }

    private func applyQuickRepeatMeal(_ sourceMeal: Meal) {
        voiceController.stop()
        isDescriptionFocused = false
        applyQuickRepeatEntryItems(
            sourceMeal.items,
            suggestedTitle: sourceMeal.title,
            suggestedNotes: nil,
            regenerateIds: true
        )
    }

    private func applyQuickRepeatEntryItems(
        _ entryItems: [MealEntryItem],
        suggestedTitle: String,
        suggestedNotes: String?,
        regenerateIds: Bool
    ) {
        var nextItems: [ReviewItemDraft] = []
        var nextSauces: [ReviewSauceDraft] = []

        for entryItem in entryItems {
            var draft = ReviewItemDraft.from(entryItem: entryItem)
            if regenerateIds {
                draft.id = UUID()
            }
            nextItems.append(draft)

            for ingredient in entryItem.ingredients where ingredient.isOptionalEstimate {
                nextSauces.append(
                    ReviewSauceDraft(
                        id: regenerateIds ? UUID() : ingredient.id,
                        name: ingredient.name,
                        estimatedGrams: ingredient.estimatedGrams,
                        nutrition: ingredient.nutrition,
                        isIncluded: ingredient.isIncluded
                    )
                )
            }
        }

        withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
            items.append(contentsOf: nextItems)
            if !nextSauces.isEmpty {
                var existingNames = Set(sauces.map { $0.name.lowercased() })
                for sauce in nextSauces where existingNames.insert(sauce.name.lowercased()).inserted {
                    sauces.append(sauce)
                }
            }
            if trimmedTitle.isEmpty {
                title = suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if trimmedNotes.isEmpty,
               let suggestedNotes = suggestedNotes?.trimmingCharacters(in: .whitespacesAndNewlines),
               !suggestedNotes.isEmpty
            {
                notes = suggestedNotes
            }
            aiErrorMessage = nil
        }
    }

    private func removePhoto(id: UUID) {
        withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
            photos.removeAll { $0.id == id }
            newlyCapturedPhotoIds.remove(id)
            analyzedPhotoIds.remove(id)
        }
    }

    private func performDebouncedSearch(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = ServingQueryParser.parse(trimmed)
        if !trimmed.isEmpty {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
        }

        isSearchingFoods = true
        defer { isSearchingFoods = false }

        do {
            let matches = try await store.searchFoods(parsed.searchQuery)
            guard !Task.isCancelled else { return }
            searchResults = matches
        } catch {
            guard !Task.isCancelled else { return }
            searchResults = []
        }
    }

    private func formatAIPosixNumber(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let rounded = (value * 10.0).rounded() / 10.0
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
    }

    private func formatNutritionFactsForAI(_ nutrition: NutritionSnapshot) -> String {
        var fields: [String] = [
            "kcal=\(formatAIPosixNumber(nutrition.caloriesKcal))",
            "protein_g=\(formatAIPosixNumber(nutrition.proteinG))",
            "carbs_g=\(formatAIPosixNumber(nutrition.carbsG))",
            "fat_g=\(formatAIPosixNumber(nutrition.fatG))",
        ]
        if let fiber = nutrition.fiberG {
            fields.append("fiber_g=\(formatAIPosixNumber(fiber))")
        }
        if let sugar = nutrition.sugarG {
            fields.append("sugar_g=\(formatAIPosixNumber(sugar))")
        }
        if let sodium = nutrition.sodiumMg {
            fields.append("sodium_mg=\(formatAIPosixNumber(sodium))")
        }
        return fields.joined(separator: ", ")
    }

    private func buildCombinedAIContext(incrementalAdd: Bool = false) -> String {
        var parts: [String] = []

        let mealCategoryText: String
        if mealType == .snack && !hasExactTime {
            mealCategoryText = snackPeriod.displayTitle
        } else if hasExactTime {
            let clockText = exactClockTime.formatted(date: .omitted, time: .shortened)
            mealCategoryText = "\(mealType.displayName) (\(clockText))"
        } else {
            mealCategoryText = mealType.displayName
        }
        parts.append("Meal category: \(mealCategoryText)")

        let effectiveDescription: String
        if !trimmedDescription.isEmpty {
            effectiveDescription = trimmedDescription
        } else if !incrementalAdd && items.isEmpty && !trimmedTitle.isEmpty {
            effectiveDescription = trimmedTitle
        } else {
            effectiveDescription = ""
        }

        if !effectiveDescription.isEmpty {
            if incrementalAdd {
                parts.append("New item(s) to add: \(effectiveDescription)")
            } else {
                parts.append("Meal description: \(effectiveDescription)")
            }
        }

        if !incrementalAdd, !trimmedNotes.isEmpty {
            parts.append("Notes: \(trimmedNotes)")
        }

        let barcodesToInclude = incrementalAdd ? pendingFallbackBarcodes : attachedBarcodes
        if !barcodesToInclude.isEmpty {
            var barcodeLines: [String] = ["Scanned barcode products (verified nutrition facts):"]
            for food in barcodesToInclude {
                var headerParts: [String] = [food.name]
                if let brand = food.brand?.trimmingCharacters(in: .whitespacesAndNewlines), !brand.isEmpty {
                    headerParts.append("brand: \(brand)")
                }
                if let barcode = food.barcode?.trimmingCharacters(in: .whitespacesAndNewlines), !barcode.isEmpty {
                    headerParts.append("barcode: \(barcode)")
                }

                let per100g = formatNutritionFactsForAI(food.nutritionPer100g)
                let serving = defaultServing(for: food)
                let perServing = formatNutritionFactsForAI(food.nutrition(for: serving, quantity: 1.0))
                let servingGrams = formatAIPosixNumber(serving.gramWeight)

                barcodeLines.append(
                    "- \(headerParts.joined(separator: " | "))\n  Per 100 g: \(per100g)\n  Default serving (\(serving.label), \(servingGrams) g): \(perServing)"
                )
            }
            parts.append(barcodeLines.joined(separator: "\n"))
        }

        if incrementalAdd {
            parts.append(
                "The user is ADDING new item(s) to an already-logged meal. Estimate ONLY the newly described item(s), newly attached photo(s), or newly scanned barcode(s) — do NOT repeat or re-estimate the already-logged items."
            )
        } else {
            parts.append(
                "Use the user's description, all attached photo(s), and the verified nutrition facts of the scanned barcode product(s) TOGETHER to identify the meal and estimate realistic serving sizes. When a food matches a scanned barcode product, calculate its nutrition directly from that product's verified values scaled to the portion shown in the photo(s) or described by the user."
            )
        }

        if !items.isEmpty {
            let existingSummary = items.map { item -> String in
                let detail = NNFormatting.metadataLine(item.brand, item.servingLabel)
                return detail.isEmpty ? item.displayName : "\(item.displayName) (\(detail))"
            }.joined(separator: "; ")
            parts.append("Already-added items (do not duplicate these): \(existingSummary)")
        }

        if let staplesBlock = PendingMealAnalyzer.recentStaplesContext(
            recentMeals: store.recentMealsList,
            recipes: store.recipes,
            excludingMealId: editingMeal?.id,
            maxEntries: 6,
            maxCharacters: 480
        ) {
            parts.append(staplesBlock)
        }

        return PendingMealAnalyzer.capAIContext(parts.joined(separator: "\n\n"))
    }

    private func runAIEstimate() async {
        guard !isEstimatingAI, canEstimateWithAI else { return }
        voiceController.stop()
        aiErrorMessage = nil
        isEstimatingAI = true
        defer { isEstimatingAI = false }

        let incrementalAdd = isIncrementalAddMode
        let photosToSend = Self.photosForAIEstimate(
            allPhotos: photos,
            analyzedPhotoIds: analyzedPhotoIds,
            isIncrementalAdd: incrementalAdd
        )
        let barcodesToInclude = incrementalAdd ? pendingFallbackBarcodes : attachedBarcodes
        let barcodeIdsIncluded = barcodesToInclude.map(\.id)
        let combinedContext = buildCombinedAIContext(incrementalAdd: incrementalAdd)

        do {
            let response: AnalyzeMealResponse
            if !photosToSend.isEmpty {
                response = try await store.analyzePhotos(
                    jpegs: photosToSend.map(\.jpegData),
                    hint: combinedContext,
                    mealTypeHint: mealType
                )
                analyzedPhotoIds.formUnion(photosToSend.map(\.id))
                usedPhotoAI = true
            } else {
                response = try await store.estimateTextMeal(
                    combinedContext,
                    mealTypeHint: mealType
                )
                usedTextAI = true
            }

            let mergedDraft = ReviewDraft.from(
                response: response,
                photos: photos,
                captureMethod: !photosToSend.isEmpty ? .photoAI : .manualAI,
                mealType: mealType,
                eatenAt: resolvedEatenAt,
                hint: combinedContext,
                notes: trimmedNotes.isEmpty ? nil : trimmedNotes,
                existingItems: items
            )

            let previousIds = Set(items.map(\.id))
            items = mergedDraft.items
            aiUsedBarcodeIds.formUnion(barcodeIdsIncluded)

            var existingSauceNames = Set(sauces.map { $0.name.lowercased() })
            for sauce in mergedDraft.sauces {
                let key = sauce.name.lowercased()
                if existingSauceNames.insert(key).inserted {
                    sauces.append(sauce)
                }
            }

            if !response.warnings.isEmpty {
                var existingWarnings = Set(aiWarnings)
                for warning in response.warnings where existingWarnings.insert(warning).inserted {
                    aiWarnings.append(warning)
                }
            }

            let suggested = response.suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedTitle.isEmpty, !suggested.isEmpty {
                title = suggested
            }

            if incrementalAdd {
                mealDescription = ""
            }

            let newlyAdded = items.filter { !previousIds.contains($0.id) }
            if let needsCheckItem = newlyAdded.first(where: \.needsCheck) {
                expandedItemID = needsCheckItem.id
            } else if let firstNew = newlyAdded.first, expandedItemID == nil || incrementalAdd {
                expandedItemID = firstNew.id
            }
        } catch {
            aiErrorMessage = error.localizedDescription
        }
    }

    private func updateMultiplier(for id: UUID, multiplier: Double) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].portionMultiplier = multiplier
    }

    private func removeItem(id: UUID) {
        withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
            items.removeAll { $0.id == id }
            barcodeItemIds.remove(id)
            labelItemIds.remove(id)
            if expandedItemID == id {
                expandedItemID = nil
            }
        }
    }

    private func bindingForSauce(id: UUID) -> Binding<Bool> {
        Binding(
            get: {
                sauces.first(where: { $0.id == id })?.isIncluded ?? false
            },
            set: { newValue in
                guard let idx = sauces.firstIndex(where: { $0.id == id }) else { return }
                sauces[idx].isIncluded = newValue
            }
        )
    }

    private func pendingTitleForBackgroundAI() -> String {
        if !trimmedTitle.isEmpty {
            return trimmedTitle
        }
        if !trimmedDescription.isEmpty {
            let firstLine = trimmedDescription
                .components(separatedBy: .newlines)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? trimmedDescription
            if firstLine.count <= 48 {
                return firstLine
            }
            return String(firstLine.prefix(47)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
        }
        if let firstBarcode = attachedBarcodes.first?.name.trimmingCharacters(in: .whitespacesAndNewlines),
           !firstBarcode.isEmpty
        {
            return firstBarcode
        }
        return "Meal photo"
    }

    private func resolvedTitleForSave(items finalItems: [ReviewItemDraft]) -> String {
        if !trimmedTitle.isEmpty {
            return trimmedTitle
        }
        if finalItems.count == 1 {
            return finalItems[0].displayName
        }
        if finalItems.count == 2 {
            return "\(finalItems[0].displayName) & \(finalItems[1].displayName)"
        }
        if finalItems.count > 2 {
            return "\(finalItems[0].displayName) + \(finalItems.count - 1) more"
        }
        if !trimmedDescription.isEmpty {
            let firstLine = trimmedDescription
                .components(separatedBy: .newlines)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? trimmedDescription
            if firstLine.count <= 48 {
                return firstLine
            }
            return String(firstLine.prefix(47)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
        }
        if !photos.isEmpty {
            return "Meal photo"
        }
        return mealType.displayName
    }

    private func resolvedNotesForSave(resolvedTitle: String, items finalItems: [ReviewItemDraft]) -> String? {
        if !trimmedNotes.isEmpty {
            return trimmedNotes
        }
        if finalItems.isEmpty && !trimmedDescription.isEmpty && trimmedDescription != resolvedTitle {
            return trimmedDescription
        }
        return nil
    }

    private func autoSaveCapturedPhotosIfNeeded() {
        guard store.autoSavePhotosToLibrary else { return }
        let jpegsToSave = photos
            .filter { newlyCapturedPhotoIds.contains($0.id) }
            .map(\.jpegData)
        guard !jpegsToSave.isEmpty else { return }
        newlyCapturedPhotoIds.removeAll()
        Task {
            await PhotoLibrarySaver.saveMealPhotos(jpegsToSave)
        }
    }

    private func uploadSavedPhotosToCloudIfOnline(
        _ savedPhotos: [MealPhotoAttachment],
        mealId: UUID
    ) {
        guard !savedPhotos.isEmpty, store.isSignedIn, !store.isOffline else { return }
        let appStore = store
        let attachments = savedPhotos
        Task { @MainActor in
            for attachment in attachments where !attachment.jpegData.isEmpty {
                try? await appStore.uploadMealPhotoToCloud(
                    photoId: attachment.id,
                    jpegData: attachment.jpegData,
                    mealId: mealId
                )
            }
        }
    }

    private func saveMeal() async {
        guard !isSaving, canSave else { return }
        voiceController.stop()
        isSaving = true
        saveErrorMessage = nil
        defer { isSaving = false }

        if shouldQueueBackgroundAIOnCreate {
            let effectiveEatenAt = resolvedEatenAt
            let finalTitle = pendingTitleForBackgroundAI()
            let finalNotes = trimmedNotes.isEmpty ? nil : trimmedNotes
            let effectiveDescription: String? = !trimmedDescription.isEmpty
                ? trimmedDescription
                : (items.isEmpty && !trimmedTitle.isEmpty ? trimmedTitle : nil)
            let captureMethod: CaptureMethod = !photos.isEmpty
                ? .photoAI
                : (!attachedBarcodes.isEmpty ? .barcode : .manualAI)

            let draft = ReviewDraft(
                editingMealId: nil,
                originalCreatedAt: nil,
                title: finalTitle,
                mealType: mealType,
                eatenAt: effectiveEatenAt,
                hasExactTime: hasExactTime,
                snackPeriod: snackPeriod,
                captureMethod: captureMethod,
                photos: photos,
                items: items,
                sauces: sauces,
                warnings: aiWarnings,
                userHint: effectiveDescription,
                notes: finalNotes
            )

            var meal = draft.toMeal(
                localDate: NomNomAppStore.localDateString(for: effectiveEatenAt),
                eatenAt: effectiveEatenAt,
                mealId: nil
            )
            meal.aiStatus = .pending
            meal.captureMethod = captureMethod

            AppPhotoStorage.savePhotos(
                photos,
                forMealId: meal.id,
                previousPhotoIds: originalPhotoIds
            )

            let pendingContext = PendingAIContext(
                mealId: meal.id,
                description: effectiveDescription,
                notes: finalNotes,
                attachedBarcodes: attachedBarcodes,
                combinedPromptContext: buildCombinedAIContext(),
                hasCustomTitle: !trimmedTitle.isEmpty
            )
            PendingAIContextStorage.save(pendingContext)

            do {
                try await store.logMeal(meal)
                autoSaveCapturedPhotosIfNeeded()
                uploadSavedPhotosToCloudIfOnline(photos, mealId: meal.id)
                onSavedPendingMeal(meal)
            } catch {
                PendingAIContextStorage.delete(forMealId: meal.id)
                saveErrorMessage = error.localizedDescription
            }
            return
        }

        let preservePendingOnEdit = shouldPreservePendingOnEdit
        let fallbackBarcodes = preservePendingOnEdit ? [] : pendingFallbackBarcodes
        var fallbackItems: [ReviewItemDraft] = []
        var extraBarcodeIds: Set<UUID> = []
        var extraLabelIds: Set<UUID> = []

        for food in fallbackBarcodes {
            let draftItem = makeDefaultDraftItem(from: food)
            fallbackItems.append(draftItem)
            if food.source == .labelOCR {
                extraLabelIds.insert(draftItem.id)
            } else {
                extraBarcodeIds.insert(draftItem.id)
            }
            var updatedFood = food
            updatedFood.lastUsedAt = Date()
            try? await store.store.saveFoodItem(updatedFood, enqueueSync: false)
        }

        let finalItems = items + fallbackItems
        let effectiveEatenAt = resolvedEatenAt
        let finalTitle = preservePendingOnEdit
            ? pendingTitleForBackgroundAI()
            : resolvedTitleForSave(items: finalItems)
        let finalNotes = preservePendingOnEdit
            ? (trimmedNotes.isEmpty ? nil : trimmedNotes)
            : resolvedNotesForSave(resolvedTitle: finalTitle, items: finalItems)
        let captureMethod: CaptureMethod = preservePendingOnEdit
            ? (!photos.isEmpty ? .photoAI : (!attachedBarcodes.isEmpty ? .barcode : .manualAI))
            : resolvedCaptureMethod(
                for: finalItems,
                extraBarcodeIds: extraBarcodeIds,
                extraLabelIds: extraLabelIds
            )
        let effectivePendingDescription: String? = !trimmedDescription.isEmpty
            ? trimmedDescription
            : (finalItems.isEmpty && !trimmedTitle.isEmpty ? trimmedTitle : nil)

        let draft = ReviewDraft(
            editingMealId: editingMeal?.id,
            originalCreatedAt: editingMeal?.createdAt,
            title: finalTitle,
            mealType: mealType,
            eatenAt: effectiveEatenAt,
            hasExactTime: hasExactTime,
            snackPeriod: snackPeriod,
            captureMethod: captureMethod,
            photos: photos,
            items: finalItems,
            sauces: sauces,
            warnings: aiWarnings,
            userHint: effectivePendingDescription,
            notes: finalNotes
        )

        var meal = draft.toMeal(
            localDate: NomNomAppStore.localDateString(for: effectiveEatenAt),
            eatenAt: effectiveEatenAt,
            mealId: editingMeal?.id
        )

        meal.aiStatus = Self.resolvedAIStatusOnSave(
            editingMealAIStatus: editingMeal?.aiStatus,
            hasFinalItems: !meal.items.isEmpty,
            includedSauceCount: includedSauceCount,
            hasPhotos: !photos.isEmpty,
            trimmedTitle: trimmedTitle,
            trimmedDescription: trimmedDescription,
            hasAttachedBarcodes: !attachedBarcodes.isEmpty,
            usedPhotoAI: usedPhotoAI,
            usedTextAI: usedTextAI
        )

        AppPhotoStorage.savePhotos(
            photos,
            forMealId: meal.id,
            previousPhotoIds: originalPhotoIds
        )

        if meal.aiStatus == .pending {
            let pendingContext = PendingAIContext(
                mealId: meal.id,
                description: effectivePendingDescription,
                notes: trimmedNotes.isEmpty ? nil : trimmedNotes,
                attachedBarcodes: attachedBarcodes,
                combinedPromptContext: buildCombinedAIContext(),
                hasCustomTitle: !trimmedTitle.isEmpty
            )
            PendingAIContextStorage.save(pendingContext)
        } else {
            PendingAIContextStorage.delete(forMealId: meal.id)
        }

        do {
            if isEditing {
                try await store.updateMeal(meal)
            } else {
                try await store.logMeal(meal)
            }
            autoSaveCapturedPhotosIfNeeded()

            if meal.aiStatus == .pending {
                uploadSavedPhotosToCloudIfOnline(photos, mealId: meal.id)
                onSavedPendingMeal(meal)
            } else {
                let appStore = store
                let photosToUpload = photos
                let mealId = meal.id
                Task { @MainActor in
                    guard appStore.isSignedIn, !appStore.isOffline else { return }
                    _ = try? await appStore.syncNow()
                    for attachment in photosToUpload where !attachment.jpegData.isEmpty {
                        try? await appStore.uploadMealPhotoToCloud(
                            photoId: attachment.id,
                            jpegData: attachment.jpegData,
                            mealId: mealId
                        )
                    }
                }
                onSavedMeal(meal)
            }
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }

    private func defaultServing(for item: FoodItem) -> ServingOption {
        if let explicit = item.servingOptions.first(where: \.isDefault) {
            return explicit
        }
        if let first = item.servingOptions.first {
            return first
        }
        return ServingOption(label: "100 g", gramWeight: 100, isDefault: true)
    }
}

// MARK: - Modal & Sheet Descriptors

private enum CaptureModal: Identifiable {
    case camera(autoDismissOnFirstSnap: Bool)
    case barcode

    var id: String {
        switch self {
        case let .camera(autoDismiss): "camera-\(autoDismiss)"
        case .barcode: "barcode"
        }
    }
}

private enum ComposerSheet: Identifiable {
    case serving(ServingSelectionContext)
    case labelEntry(barcode: String?)
    case newItem
    case editItem(ReviewItemDraft)

    var id: String {
        switch self {
        case let .serving(context): "serving-\(context.id.uuidString)"
        case let .labelEntry(barcode): "label-\(barcode ?? "none")"
        case .newItem: "new-item"
        case let .editItem(item): "edit-\(item.id.uuidString)"
        }
    }
}

// MARK: - Camera Attachment Modal

private struct ComposerCameraModal: View {
    let controller: CameraCaptureController
    let attachedPhotos: [MealPhotoAttachment]
    let autoDismissOnFirstSnap: Bool
    let onCapturedPhotos: ([Data], Bool, Bool) -> Void
    let onClose: () -> Void

    @State private var isCapturing: Bool = false
    @State private var pickedLibraryItems: [PhotosPickerItem] = []
    @State private var captureErrorMessage: String? = nil

    var body: some View {
        ZStack(alignment: .top) {
            CameraPreviewView(controller: controller)

            VStack(spacing: 0) {
                HStack(spacing: NNSpacing.s3) {
                    NNIconButton(
                        icon: .close,
                        label: "Close camera",
                        variant: .glass,
                        size: 40,
                        action: onClose
                    )

                    Spacer(minLength: 0)

                    if !attachedPhotos.isEmpty {
                        Text(attachedPhotos.count == 1 ? "1 photo attached" : "\(attachedPhotos.count) photos attached")
                            .nnTextStyle(.caption)
                            .foregroundStyle(NNColor.onPhoto)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().fill(Color.black.opacity(0.35)))
                            .environment(\.colorScheme, .dark)
                    }

                    Spacer(minLength: 0)

                    if !controller.isSimulatorFallback {
                        NNIconButton(
                            icon: controller.isFlashEnabled ? .flash : .flashOff,
                            label: controller.isFlashEnabled ? "Turn flash off" : "Turn flash on",
                            variant: .glass,
                            size: 40,
                            weight: controller.isFlashEnabled ? .fill : .regular
                        ) {
                            controller.toggleFlash()
                        }
                    } else {
                        Color.clear
                            .frame(width: 40, height: 40)
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s2)

                Spacer(minLength: 0)

                if let captureErrorMessage {
                    NNBanner(
                        tone: .info,
                        icon: .info,
                        title: "Camera unavailable",
                        message: captureErrorMessage
                    )
                    .background(
                        NNColor.surfaceCard,
                        in: RoundedRectangle(cornerRadius: NNRadius.banner, style: .continuous)
                    )
                    .nnShadow(.float)
                    .padding(.horizontal, NNSpacing.screenMargin)
                    .padding(.bottom, NNSpacing.s3)
                    .onTapGesture {
                        self.captureErrorMessage = nil
                    }
                }

                HStack(spacing: 0) {
                    let photoLibraryIcon = NNIconView(.photoLibrary, size: 22, weight: .regular, color: NNColor.onPhoto)
                    PhotosPicker(
                        selection: $pickedLibraryItems,
                        maxSelectionCount: 6,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        photoLibraryIcon
                            .frame(width: 48, height: 48)
                            .background {
                                Circle()
                                    .fill(.ultraThinMaterial)
                                    .overlay(Circle().fill(NNColor.glassFill))
                            }
                            .environment(\.colorScheme, .dark)
                    }
                    .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.iconPressScale))
                    .accessibilityLabel("Photo library")
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        Task {
                            await captureNow()
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .strokeBorder(NNColor.onPhoto, lineWidth: 3.5)
                                .frame(width: NNSpacing.shutter, height: NNSpacing.shutter)

                            Circle()
                                .fill(NNColor.accent)
                                .frame(width: NNSpacing.shutter - 12, height: NNSpacing.shutter - 12)
                        }
                        .contentShape(Circle())
                    }
                    .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.shutterPressScale))
                    .disabled(isCapturing)
                    .accessibilityLabel("Take photo")

                    Group {
                        if !attachedPhotos.isEmpty {
                            Button(action: onClose) {
                                HStack(spacing: 6) {
                                    if let latest = attachedPhotos.last {
                                        NNMealPhoto(
                                            imageData: latest.jpegData,
                                            size: 28,
                                            cornerRadius: NNRadius.r8
                                        )
                                    }
                                    Text("Done")
                                        .font(NNFont.sans(size: 14, weight: .semibold, relativeTo: .callout))
                                        .foregroundStyle(NNColor.stone950)
                                }
                                .padding(.leading, 6)
                                .padding(.trailing, 14)
                                .frame(height: 40)
                                .background(NNColor.stone0, in: Capsule())
                            }
                            .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))
                            .accessibilityLabel("Done adding photos")
                        } else {
                            Color.clear
                                .frame(width: 48, height: 48)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.bottom, NNSpacing.s6)
            }
        }
        .background(NNColor.viewfinder.ignoresSafeArea())
        .onChange(of: pickedLibraryItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            Task {
                await handlePickedItems(newItems)
            }
        }
    }

    private func captureNow() async {
        guard !isCapturing else { return }
        isCapturing = true
        captureErrorMessage = nil
        defer { isCapturing = false }

        guard let rawJPEG = await controller.capturePhoto(), !rawJPEG.isEmpty else {
            captureErrorMessage = "Could not capture photo. Check camera permission and try again."
            return
        }

        let compressed = await Task.detached(priority: .userInitiated) {
            AppPhotoStorage.compressForArchival(rawJPEG)
        }.value
        guard !compressed.isEmpty else {
            captureErrorMessage = "Could not capture photo. Check camera permission and try again."
            return
        }
        onCapturedPhotos([compressed], autoDismissOnFirstSnap, true)
    }

    private func handlePickedItems(_ items: [PhotosPickerItem]) async {
        defer { pickedLibraryItems = [] }
        captureErrorMessage = nil
        var jpegs: [Data] = []
        for item in items {
            if let raw = try? await item.loadTransferable(type: Data.self), !raw.isEmpty {
                let compressed = await Task.detached(priority: .userInitiated) {
                    AppPhotoStorage.compressForArchival(raw)
                }.value
                if !compressed.isEmpty {
                    jpegs.append(compressed)
                }
            }
        }
        if !jpegs.isEmpty {
            onCapturedPhotos(jpegs, true, false)
        }
    }
}

// MARK: - Barcode Scanner Modal

private struct ComposerBarcodeModal: View {
    let store: NomNomAppStore
    let attachedCount: Int
    let onFoundFood: (FoodItem) -> Void
    let onOpenLabelEntry: (String?) -> Void
    let onClose: () -> Void

    @State private var isLookingUp: Bool = false
    @State private var bannerTitle: String?
    @State private var bannerMessage: String?
    @State private var lastSearchedBarcode: String?

    var body: some View {
        ZStack(alignment: .top) {
            BarcodeScannerView(
                isScanning: !isLookingUp && bannerTitle == nil,
                isLookingUp: isLookingUp,
                onDetectedBarcode: { code in
                    Task {
                        await lookupBarcode(code)
                    }
                },
                onOpenLabelEntry: {
                    onOpenLabelEntry(lastSearchedBarcode)
                }
            )

            VStack(spacing: 0) {
                HStack(spacing: NNSpacing.s3) {
                    NNIconButton(
                        icon: .close,
                        label: "Close scanner",
                        variant: .glass,
                        size: 40,
                        action: onClose
                    )

                    Spacer(minLength: 0)

                    VStack(spacing: 4) {
                        Text("Scan barcode")
                            .nnTextStyle(.headline)
                            .foregroundStyle(NNColor.onPhoto)

                        if attachedCount > 0 {
                            Text(attachedCount == 1 ? "1 barcode attached" : "\(attachedCount) barcodes attached")
                                .nnTextStyle(.caption)
                                .foregroundStyle(NNColor.onPhoto)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().fill(Color.black.opacity(0.35)))
                                .environment(\.colorScheme, .dark)
                        }
                    }

                    Spacer(minLength: 0)

                    Color.clear
                        .frame(width: 40, height: 40)
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s2)

                Spacer(minLength: 0)

                if let bannerTitle, let bannerMessage {
                    VStack(alignment: .leading, spacing: NNSpacing.s3) {
                        NNBanner(
                            tone: .info,
                            icon: .info,
                            title: bannerTitle,
                            message: bannerMessage
                        )

                        HStack(spacing: NNSpacing.s2) {
                            NNButton(
                                "Scan or enter label",
                                variant: .accent,
                                size: .sm,
                                icon: .scan,
                                fullWidth: true
                            ) {
                                let code = lastSearchedBarcode
                                self.bannerTitle = nil
                                self.bannerMessage = nil
                                onOpenLabelEntry(code)
                            }

                            NNButton("Dismiss", variant: .secondary, size: .sm) {
                                self.bannerTitle = nil
                                self.bannerMessage = nil
                            }
                        }
                    }
                    .padding(NNSpacing.s3)
                    .background(
                        NNColor.surfaceCard,
                        in: RoundedRectangle(cornerRadius: NNRadius.card, style: .continuous)
                    )
                    .nnShadow(.float)
                    .padding(.horizontal, NNSpacing.screenMargin)
                    .padding(.bottom, NNSpacing.s6)
                } else {
                    HStack {
                        Spacer(minLength: 0)
                        NNChip(
                            "Scan label",
                            icon: .scan,
                            size: .md,
                            tone: .glass
                        ) {
                            onOpenLabelEntry(lastSearchedBarcode)
                        }
                        .environment(\.colorScheme, .dark)
                        .accessibilityLabel("Scan nutrition label")
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, NNSpacing.screenMargin)
                    .padding(.bottom, NNSpacing.s6)
                }
            }
        }
        .background(NNColor.viewfinder.ignoresSafeArea())
    }

    private func lookupBarcode(_ code: String) async {
        let cleaned = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !isLookingUp else { return }

        lastSearchedBarcode = cleaned
        bannerTitle = nil
        bannerMessage = nil
        isLookingUp = true
        defer { isLookingUp = false }

        do {
            let result = try await store.lookupBarcode(cleaned)
            if result.found, let item = result.foodItem {
                onFoundFood(item)
            } else {
                bannerTitle = "Not found in database"
                bannerMessage = "No product matched barcode \(cleaned). Scan or enter the nutrition label to add it to this meal."
            }
        } catch {
            bannerTitle = "Couldn't look up barcode"
            bannerMessage = error.localizedDescription
        }
    }
}

// MARK: - Nutrition Facts Label OCR & Entry Sheet

private struct ComposerNutritionLabelSheet: View {
    let store: NomNomAppStore
    let initialBarcode: String?
    let onClose: () -> Void
    let onCreateFood: (FoodItem) -> Void

    @State private var productName: String = ""
    @State private var brandName: String = ""
    @State private var servingLabel: String = "1 serving"
    @State private var servingGramsText: String = "100"
    @State private var caloriesText: String = ""
    @State private var proteinText: String = ""
    @State private var carbsText: String = ""
    @State private var fatText: String = ""
    @State private var fiberText: String = ""
    @State private var sugarText: String = ""
    @State private var sodiumText: String = ""

    @State private var pickedLabelPhoto: PhotosPickerItem?
    @State private var showLabelCamera: Bool = false
    @State private var labelCameraController = CameraCaptureController()
    @State private var isScanningLabel: Bool = false
    @State private var didScanLabel: Bool = false
    @State private var scanErrorMessage: String?
    @State private var scannedFoodId: UUID?

    private var servingGrams: Double {
        parseDouble(servingGramsText) ?? 0
    }

    private var calories: Double {
        parseDouble(caloriesText) ?? 0
    }

    private var protein: Double {
        parseDouble(proteinText) ?? 0
    }

    private var carbs: Double {
        parseDouble(carbsText) ?? 0
    }

    private var fat: Double {
        parseDouble(fatText) ?? 0
    }

    private var perServingSnapshot: NutritionSnapshot {
        NutritionSnapshot(
            caloriesKcal: max(0, calories),
            proteinG: max(0, protein),
            carbsG: max(0, carbs),
            fatG: max(0, fat),
            fiberG: parseDouble(fiberText).map { max(0, $0) },
            sugarG: parseDouble(sugarText).map { max(0, $0) },
            sodiumMg: parseDouble(sodiumText).map { max(0, $0) }
        )
    }

    private var validationWarnings: [String] {
        guard calories > 0 || protein > 0 || carbs > 0 || fat > 0 else { return [] }
        let result = AtwaterValidator.validate(
            perServingSnapshot,
            gramWeight: servingGrams > 0 ? servingGrams : nil
        )
        return result.warnings
    }

    private var canSubmit: Bool {
        !productName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && servingGrams > 0
            && calories >= 0
            && !caloriesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            NNSheetHeader(title: "Nutrition label", showGrabber: true) {
                NNIconButton(icon: .close, label: "Close", variant: .filled, size: 36, action: onClose)
            }
            .padding(.top, NNSpacing.s3)
            .padding(.horizontal, NNSpacing.screenMargin)

            ScrollView {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    if let initialBarcode, !initialBarcode.isEmpty {
                        HStack(spacing: NNSpacing.s2) {
                            NNBadge("Barcode \(initialBarcode)", tone: .neutral, icon: .barcode)
                            NNBadge("Label", tone: .info, icon: .scan)
                        }
                    }

                    scanLabelPhotoCard

                    if didScanLabel {
                        NNBanner(
                            tone: .info,
                            icon: .checkCircle,
                            title: "Label scanned \u{2014} review values below",
                            message: "Confirm the serving size and nutrients, then tap Save & attach."
                        )
                    }

                    if let scanErrorMessage {
                        NNBanner(
                            tone: .info,
                            icon: .info,
                            title: "Couldn't read label photo",
                            message: scanErrorMessage
                        )
                    }

                    NNCard(padding: .md) {
                        VStack(alignment: .leading, spacing: NNSpacing.s3) {
                            Text("Product")
                                .nnOverlineStyle()

                            NNTextField("Product name", text: $productName, clearable: true, surface: .fill)
                            NNTextField("Brand (optional)", text: $brandName, clearable: true, surface: .fill)

                            HStack(spacing: NNSpacing.s2) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Serving label")
                                        .nnTextStyle(.footnote)
                                        .foregroundStyle(NNColor.textSecondary)
                                    NNTextField("1 bar", text: $servingLabel, clearable: false, surface: .fill)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Serving (g)")
                                        .nnTextStyle(.footnote)
                                        .foregroundStyle(NNColor.textSecondary)
                                    NNTextField("100", text: $servingGramsText, clearable: false, surface: .fill)
                                        .keyboardType(.decimalPad)
                                }
                                .frame(width: 112)
                            }
                        }
                    }

                    NNCard(padding: .md) {
                        VStack(alignment: .leading, spacing: NNSpacing.s3) {
                            Text("Per serving")
                                .nnOverlineStyle()

                            HStack(spacing: NNSpacing.s2) {
                                numericField(title: "Calories (kcal)", placeholder: "240", text: $caloriesText)
                                numericField(title: "Protein (g)", placeholder: "12", text: $proteinText)
                            }

                            HStack(spacing: NNSpacing.s2) {
                                numericField(title: "Carbs (g)", placeholder: "26", text: $carbsText)
                                numericField(title: "Fat (g)", placeholder: "9", text: $fatText)
                            }

                            Rectangle()
                                .fill(NNColor.borderHairline)
                                .frame(height: 1)

                            Text("Optional details")
                                .nnOverlineStyle()

                            HStack(spacing: NNSpacing.s2) {
                                numericField(title: "Fiber (g)", placeholder: "3", text: $fiberText)
                                numericField(title: "Sugar (g)", placeholder: "8", text: $sugarText)
                            }

                            numericField(title: "Sodium (mg)", placeholder: "180", text: $sodiumText)
                        }
                    }

                    if !validationWarnings.isEmpty {
                        NNBanner(
                            tone: .info,
                            icon: .info,
                            title: "Check label numbers",
                            message: validationWarnings.joined(separator: " ")
                        )
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.vertical, NNSpacing.s3)
            }
            .scrollDismissesKeyboard(.interactively)

            VStack(spacing: 0) {
                NNButton(
                    canSubmit
                        ? "Save & attach \u{00B7} \(NNFormatting.kcalWithUnit(calories))"
                        : "Enter label values",
                    variant: .accent,
                    size: .lg,
                    fullWidth: true,
                    action: createFoodItem
                )
                .disabled(!canSubmit || isScanningLabel)
            }
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.top, NNSpacing.s3)
            .padding(.bottom, NNSpacing.s5)
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .onChange(of: pickedLabelPhoto) { _, newItem in
            guard let newItem else { return }
            Task {
                await handlePickedLabelPhoto(newItem)
            }
        }
        .fullScreenCover(isPresented: $showLabelCamera) {
            ComposerCameraModal(
                controller: labelCameraController,
                attachedPhotos: [],
                autoDismissOnFirstSnap: true,
                onCapturedPhotos: { jpegs, _, _ in
                    showLabelCamera = false
                    if let first = jpegs.first {
                        Task {
                            await scanLabelPhoto(first)
                        }
                    }
                },
                onClose: {
                    showLabelCamera = false
                }
            )
        }
    }

    private var scanLabelPhotoCard: some View {
        NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                Text("Scan label photo")
                    .nnOverlineStyle()

                Text("Take a photo of a Nutrition Facts panel or pick one from your library to fill in values automatically.")
                    .nnTextStyle(.footnote)
                    .foregroundStyle(NNColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: NNSpacing.s2) {
                        takeLabelPhotoButton(fullWidth: true)
                        labelLibraryPickerButton(fullWidth: true)
                    }

                    VStack(spacing: NNSpacing.s2) {
                        takeLabelPhotoButton(fullWidth: true)
                        labelLibraryPickerButton(fullWidth: true)
                    }
                }

                if isScanningLabel {
                    HStack(spacing: NNSpacing.s2) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Reading nutrition label\u{2026}")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    private func takeLabelPhotoButton(fullWidth: Bool) -> some View {
        NNButton(
            "Take label photo",
            variant: .secondary,
            size: .sm,
            icon: .camera,
            fullWidth: fullWidth,
            loading: isScanningLabel
        ) {
            showLabelCamera = true
        }
        .disabled(isScanningLabel)
    }

    private func labelLibraryPickerButton(fullWidth: Bool) -> some View {
        let icon = NNIconView(.photoLibrary, size: 16, weight: .bold, color: NNColor.textPrimary)
        return PhotosPicker(
            selection: $pickedLabelPhoto,
            matching: .images,
            photoLibrary: .shared()
        ) {
            HStack(spacing: 6) {
                icon
                Text("Photo library")
                    .font(NNFont.sans(size: 14, weight: .semibold, relativeTo: .callout))
                    .tracking(-0.01 * 14)
                    .lineLimit(1)
            }
            .foregroundStyle(NNColor.textPrimary)
            .padding(.horizontal, 14)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: NNSpacing.controlSm)
            .background(NNColor.fill1, in: Capsule())
        }
        .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))
        .disabled(isScanningLabel)
        .opacity(isScanningLabel ? 0.38 : 1.0)
        .accessibilityLabel("Choose nutrition label photo from library")
    }

    private func numericField(title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .nnTextStyle(.footnote)
                .foregroundStyle(NNColor.textSecondary)
            NNTextField(placeholder, text: text, clearable: false, surface: .fill)
                .keyboardType(.decimalPad)
        }
    }

    private func handlePickedLabelPhoto(_ item: PhotosPickerItem) async {
        defer { pickedLabelPhoto = nil }
        guard let raw = try? await item.loadTransferable(type: Data.self), !raw.isEmpty else {
            scanErrorMessage = "Could not load the selected photo. Try another photo or enter the values below."
            return
        }
        let jpegData = await Task.detached(priority: .userInitiated) {
            AppPhotoStorage.compressForArchival(raw)
        }.value
        await scanLabelPhoto(jpegData)
    }

    private func scanLabelPhoto(_ jpegData: Data) async {
        guard !isScanningLabel, !jpegData.isEmpty else { return }
        isScanningLabel = true
        scanErrorMessage = nil
        didScanLabel = false
        defer { isScanningLabel = false }

        do {
            let response = try await store.parseNutritionLabel(
                jpegData: jpegData,
                barcode: initialBarcode
            )
            applyParsedLabel(response)
        } catch {
            scanErrorMessage = error.localizedDescription
        }
    }

    private func applyParsedLabel(_ response: ParseNutritionLabelResponse) {
        let food = response.foodItem
        let serving = food.servingOptions.first(where: \.isDefault)
            ?? food.servingOptions.first
            ?? ServingOption(label: "100 g", gramWeight: 100, isDefault: true)
        let perServing = food.nutrition(for: serving, quantity: 1.0)

        let trimmedName = food.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            productName = trimmedName
        }
        if let parsedBrand = food.brand?.trimmingCharacters(in: .whitespacesAndNewlines),
           !parsedBrand.isEmpty
        {
            brandName = parsedBrand
        }
        let trimmedServing = serving.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedServing.isEmpty {
            servingLabel = trimmedServing
        }
        if serving.gramWeight.isFinite, serving.gramWeight > 0 {
            servingGramsText = formatEditableNumber(serving.gramWeight)
        }

        caloriesText = formatEditableNumber(perServing.caloriesKcal)
        proteinText = formatEditableNumber(perServing.proteinG)
        carbsText = formatEditableNumber(perServing.carbsG)
        fatText = formatEditableNumber(perServing.fatG)
        fiberText = perServing.fiberG.map(formatEditableNumber) ?? ""
        sugarText = perServing.sugarG.map(formatEditableNumber) ?? ""
        sodiumText = perServing.sodiumMg.map(formatEditableNumber) ?? ""

        scannedFoodId = food.id
        didScanLabel = true
        scanErrorMessage = nil
    }

    private func formatEditableNumber(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        let clamped = max(0, value)
        let rounded = (clamped * 10.0).rounded() / 10.0
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
    }

    private func parseDouble(_ raw: String) -> Double? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else {
            return nil
        }
        return value
    }

    private func createFoodItem() {
        let trimmedName = productName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, servingGrams > 0 else { return }

        let trimmedBrand = brandName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedServing = servingLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedServingLabel = trimmedServing.isEmpty ? "\(Int(servingGrams.rounded())) g" : trimmedServing

        let per100g = perServingSnapshot.scaled(by: 100.0 / servingGrams)
        var options: [ServingOption] = [
            ServingOption(label: resolvedServingLabel, gramWeight: servingGrams, isDefault: true),
        ]
        if abs(servingGrams - 100.0) > 0.5 {
            options.append(ServingOption(label: "100 g", gramWeight: 100, isDefault: false))
        }

        let cleanedBarcode = initialBarcode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let item = FoodItem(
            id: scannedFoodId ?? UUID(),
            name: trimmedName,
            brand: trimmedBrand.isEmpty ? nil : trimmedBrand,
            barcode: cleanedBarcode?.isEmpty == false ? cleanedBarcode : nil,
            source: .labelOCR,
            nutritionPer100g: per100g,
            servingOptions: options,
            lastUsedAt: now,
            createdAt: now,
            updatedAt: now
        )
        onCreateFood(item)
    }
}
