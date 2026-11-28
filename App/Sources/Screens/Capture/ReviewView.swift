import SwiftUI
import NomNomShared
import NomNomCore
import NomNomDesignSystem

/// Meal estimate review & verification screen supporting optional exact time eaten with assumed meal
/// intervals and snack time-of-day, notes, multi-photo gallery, per-item portion multipliers,
/// inline manual item editing, collapsible sauces/oils, calm Atwater validation,
/// and adaptive dual-pane layout on iPhone Duo unfolded and iPad.
public struct ReviewView: View {
    private let store: NomNomAppStore
    private let originalPhotoIds: [UUID]
    private let enteredAt: Date
    private let onBack: () -> Void
    private let onSaved: (Meal) -> Void

    @State private var draft: ReviewDraft
    @State private var eatenDate: Date
    @State private var hasExactTime: Bool
    @State private var exactClockTime: Date
    @State private var snackPeriod: SnackPeriod
    @State private var expandedItemID: UUID?
    @State private var isSaucesExpanded: Bool = false
    @State private var isSaving: Bool = false
    @State private var saveErrorMessage: String?
    @State private var showAddItemSheet: Bool = false
    @State private var showCustomItemEditor: Bool = false
    @State private var editingItem: ReviewItemDraft?

    @Environment(\.nnLayoutClass) private var layoutClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        store: NomNomAppStore,
        draft: ReviewDraft,
        onBack: @escaping () -> Void,
        onSaved: @escaping (Meal) -> Void
    ) {
        self.store = store
        self.originalPhotoIds = draft.isEditingExistingMeal ? draft.photos.map(\.id) : []
        self.enteredAt = draft.originalCreatedAt ?? Date()
        self._draft = State(initialValue: draft)
        self._eatenDate = State(initialValue: draft.eatenAt)
        self._hasExactTime = State(initialValue: draft.hasExactTime)
        self._exactClockTime = State(initialValue: draft.eatenAt)
        self._snackPeriod = State(initialValue: draft.snackPeriod)
        self._expandedItemID = State(initialValue: draft.items.first(where: \.needsCheck)?.id)
        self.onBack = onBack
        self.onSaved = onSaved
    }

    private var resolvedEatenAt: Date {
        if hasExactTime {
            return MealTimeSchedule.combine(day: eatenDate, clockTime: exactClockTime)
        }
        return MealTimeSchedule.assumedDate(
            on: eatenDate,
            mealType: draft.mealType,
            snackPeriod: snackPeriod
        )
    }

    private var assumedIntervalSubtitle: String {
        switch draft.mealType {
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

    private var notesBinding: Binding<String> {
        Binding(
            get: { draft.notes ?? "" },
            set: { newValue in
                draft.notes = newValue
            }
        )
    }

    private var combinedWarnings: [String] {
        var messages: [String] = []
        var seen = Set<String>()

        for warning in draft.warnings {
            let trimmed = warning.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                messages.append(trimmed)
            }
        }

        let total = draft.totalNutrition
        if total.caloriesKcal > 0 || total.proteinG > 0 || total.carbsG > 0 || total.fatG > 0 {
            let validation = AtwaterValidator.validate(total)
            for warning in validation.warnings where seen.insert(warning).inserted {
                messages.append(warning)
            }
        }

        return messages
    }

    private var canSave: Bool {
        !draft.items.isEmpty
            || draft.includedSauceCount > 0
            || !draft.photos.isEmpty
            || !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var saveButtonTitle: String {
        let totalKcal = draft.totalNutrition.caloriesKcal
        if draft.isEditingExistingMeal {
            if draft.items.isEmpty && !draft.photos.isEmpty {
                return "Save changes"
            }
            return "Save changes \u{00B7} \(NNFormatting.kcalWithUnit(totalKcal))"
        }
        if draft.items.isEmpty && draft.includedSauceCount == 0 && !draft.photos.isEmpty {
            return "Save photo (pending AI)"
        }
        return NNFormatting.saveButtonTitle(kcal: totalKcal)
    }

    public var body: some View {
        Group {
            if layoutClass.isDualPane {
                dualPaneLayout
            } else {
                singleColumnLayout
            }
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .onChange(of: eatenDate) { _, _ in
            syncScheduleToDraft()
        }
        .onChange(of: hasExactTime) { _, _ in
            syncScheduleToDraft()
        }
        .onChange(of: exactClockTime) { _, _ in
            syncScheduleToDraft()
        }
        .onChange(of: snackPeriod) { _, _ in
            syncScheduleToDraft()
        }
        .onChange(of: draft.mealType) { _, _ in
            syncScheduleToDraft()
        }
        .sheet(isPresented: $showAddItemSheet) {
            ReviewAddItemSheet(store: store) { addedItem in
                draft.items.append(addedItem)
                expandedItemID = addedItem.id
                showAddItemSheet = false
            } onClose: {
                showAddItemSheet = false
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.hidden)
        }
        .sheet(isPresented: $showCustomItemEditor) {
            ItemEditorSheet(
                item: nil,
                onSave: { created in
                    draft.items.append(created)
                    expandedItemID = created.id
                    showCustomItemEditor = false
                },
                onClose: {
                    showCustomItemEditor = false
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
        }
        .sheet(item: $editingItem) { item in
            ItemEditorSheet(
                item: item,
                onSave: { updated in
                    if let idx = draft.items.firstIndex(where: { $0.id == updated.id }) {
                        draft.items[idx] = updated
                    }
                    editingItem = nil
                },
                onDelete: {
                    let targetId = item.id
                    editingItem = nil
                    removeItem(id: targetId)
                },
                onClose: {
                    editingItem = nil
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
        }
    }

    // MARK: - Single-Column Layout (iPhone & Duo Folded)

    private var singleColumnLayout: some View {
        VStack(spacing: 0) {
            reviewNavBar
                .padding(.top, NNSpacing.s2)

            ScrollView {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    if !draft.photos.isEmpty {
                        photoGallerySection(heroHeight: 164)
                    }

                    reviewHeaderSection

                    if !combinedWarnings.isEmpty {
                        warningsBanner
                    }

                    if let saveErrorMessage {
                        NNBanner(
                            tone: .info,
                            icon: .info,
                            title: "Couldn't save meal",
                            message: saveErrorMessage
                        )
                    }

                    reviewItemsSection

                    if !draft.sauces.isEmpty {
                        reviewSaucesSection
                    }

                    notesSection
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s4)
                .padding(.bottom, NNSpacing.s6)
            }
            .scrollDismissesKeyboard(.interactively)

            saveFooterBar
        }
    }

    // MARK: - Adaptive Dual-Pane Layout (iPhone Duo Unfolded & iPad)

    private var dualPaneLayout: some View {
        NNDualPaneContainer {
            VStack(spacing: 0) {
                reviewNavBar
                    .padding(.top, NNSpacing.s2)

                ScrollView {
                    VStack(alignment: .leading, spacing: NNSpacing.s4) {
                        if !draft.photos.isEmpty {
                            photoGallerySection(heroHeight: 168)
                        }

                        reviewHeaderSection

                        notesSection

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
                    .padding(.top, NNSpacing.s4)
                    .padding(.bottom, NNSpacing.s6)
                }
                .scrollDismissesKeyboard(.interactively)

                saveFooterBar
            }
        } right: {
            ScrollView {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    if !combinedWarnings.isEmpty {
                        warningsBanner
                    }

                    reviewItemsSection

                    if !draft.sauces.isEmpty {
                        reviewSaucesSection
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s5)
                .padding(.bottom, NNSpacing.s8)
            }
        }
    }

    // MARK: - Subsections

    private var reviewNavBar: some View {
        NNNavBar(
            title: draft.isEditingExistingMeal ? "Edit meal" : "Review",
            leading: {
                NNIconButton(
                    icon: .back,
                    label: "Back",
                    variant: .filled,
                    size: 36,
                    iconSize: 16,
                    weight: .bold,
                    action: onBack
                )
            },
            trailing: {
                if !draft.isEditingExistingMeal && draft.captureMethod == .photoAI {
                    NNButton("Retake", variant: .ghost, size: .sm, action: onBack)
                }
            }
        )
    }

    @ViewBuilder
    private func photoGallerySection(heroHeight: CGFloat) -> some View {
        if draft.photos.count == 1, let photo = draft.photos.first {
            ZStack(alignment: .topTrailing) {
                NNMealPhoto(
                    imageData: photo.jpegData,
                    size: nil,
                    cornerRadius: NNRadius.card
                )
                .frame(maxWidth: .infinity)
                .frame(height: heroHeight)

                Button {
                    removePhoto(id: photo.id)
                } label: {
                    NNIconView(.close, size: 12, weight: .bold, color: NNColor.onPhoto)
                        .frame(width: 28, height: 28)
                        .background(Color.black.opacity(0.6), in: Circle())
                        .padding(10)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove photo")
            }
        } else {
            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                HStack {
                    Text("Photos")
                        .nnOverlineStyle()
                    Spacer()
                    NNBadge("\(draft.photos.count) attached", tone: .neutral, icon: .image)
                }
                .padding(.horizontal, 4)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: NNSpacing.s2) {
                        ForEach(draft.photos) { photo in
                            ZStack(alignment: .topTrailing) {
                                NNMealPhoto(
                                    imageData: photo.jpegData,
                                    size: nil,
                                    cornerRadius: NNRadius.r20
                                )
                                .frame(width: 156, height: 132)

                                Button {
                                    removePhoto(id: photo.id)
                                } label: {
                                    NNIconView(.close, size: 11, weight: .bold, color: NNColor.onPhoto)
                                        .frame(width: 24, height: 24)
                                        .background(Color.black.opacity(0.65), in: Circle())
                                        .padding(6)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove photo")
                            }
                        }
                    }
                }
            }
        }
    }

    private var reviewHeaderSection: some View {
        let totals = draft.totalNutrition

        return NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                HStack(spacing: NNSpacing.s2) {
                    TextField(
                        "",
                        text: $draft.title,
                        prompt: Text("Meal title").foregroundStyle(NNColor.textTertiary)
                    )
                    .font(NNFont.title2)
                    .tracking(NNTextStyle.title2.tracking)
                    .foregroundStyle(NNColor.textPrimary)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Meal title")

                    NNIconView(.manual, size: 16, weight: .regular, color: NNColor.textTertiary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Meal \u{00B7} Required")
                        .nnOverlineStyle()

                    NNSegmentedControl(
                        options: MealType.allCases.map { NNSegmentOption(value: $0, label: $0.displayName) },
                        selection: $draft.mealType,
                        size: .sm
                    )
                }

                if draft.mealType == .snack && !hasExactTime {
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

                    if draft.isEditingExistingMeal
                        || !Calendar.current.isDate(eatenDate, inSameDayAs: enteredAt)
                        || (hasExactTime && abs(resolvedEatenAt.timeIntervalSince(enteredAt)) > 120)
                    {
                        Text("Entered at \(enteredAt.formatted(date: .abbreviated, time: .shortened))")
                            .nnTextStyle(.caption)
                            .foregroundStyle(NNColor.textTertiary)
                    }
                }

                Rectangle()
                    .fill(NNColor.borderHairline)
                    .frame(height: 1)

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
            }
            .animation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durFast), value: draft.mealType)
            .animation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durFast), value: hasExactTime)
        }
    }

    private var warningsBanner: some View {
        NNBanner(
            tone: .info,
            icon: .info,
            title: "Estimate note",
            message: combinedWarnings.joined(separator: " ")
        )
    }

    private var reviewItemsSection: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack {
                Text("On the plate")
                    .nnOverlineStyle()
                Spacer()
                Text("Tap to adjust or edit")
                    .nnOverlineStyle()
            }
            .padding(.horizontal, 4)

            if draft.items.isEmpty {
                NNCard(tone: .outline, padding: .md) {
                    Text("No items on this plate yet. Add a catalog food or a custom item below.")
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textSecondary)
                }
            } else {
                NNCard(padding: .none) {
                    VStack(spacing: 0) {
                        ForEach(Array(draft.items.enumerated()), id: \.element.id) { index, item in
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
                                    HStack(spacing: NNSpacing.s2) {
                                        NNButton("Edit", variant: .ghost, size: .sm, icon: .manual) {
                                            editingItem = item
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
                                    .padding(.horizontal, NNSpacing.s4)
                                    .padding(.leading, -8)
                                    .padding(.top, -10)
                                    .padding(.bottom, 12)
                                    .transition(.opacity)
                                }
                            }
                        }
                    }
                }
            }

            HStack(spacing: NNSpacing.s2) {
                NNButton("Add from catalog", variant: .secondary, size: .sm, icon: .search) {
                    showAddItemSheet = true
                }
                NNButton("Custom item", variant: .secondary, size: .sm, icon: .plus) {
                    showCustomItemEditor = true
                }
            }
            .padding(.top, 4)
        }
    }

    private var reviewSaucesSection: some View {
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
                                count: draft.includedSauceCount,
                                addedKcal: draft.includedSauceKcal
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
                        ForEach(draft.sauces) { sauce in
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

    private var notesSection: some View {
        NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                Text("Notes")
                    .nnOverlineStyle()

                TextField(
                    "",
                    text: notesBinding,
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

    private var saveFooterBar: some View {
        VStack(spacing: 0) {
            NNButton(
                saveButtonTitle,
                variant: .accent,
                size: .lg,
                fullWidth: true,
                loading: isSaving,
                action: {
                    Task {
                        await saveMeal()
                    }
                }
            )
            .disabled(!canSave)
        }
        .padding(.horizontal, NNSpacing.screenMargin)
        .padding(.top, NNSpacing.s3)
        .padding(.bottom, NNSpacing.s4)
        .background(NNColor.bgApp)
    }

    // MARK: - State Mutations

    private func updateMultiplier(for id: UUID, multiplier: Double) {
        guard let idx = draft.items.firstIndex(where: { $0.id == id }) else { return }
        draft.items[idx].portionMultiplier = multiplier
    }

    private func removeItem(id: UUID) {
        withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
            draft.items.removeAll { $0.id == id }
            if expandedItemID == id {
                expandedItemID = nil
            }
        }
    }

    private func removePhoto(id: UUID) {
        withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
            draft.photos.removeAll { $0.id == id }
        }
    }

    private func bindingForSauce(id: UUID) -> Binding<Bool> {
        Binding(
            get: {
                draft.sauces.first(where: { $0.id == id })?.isIncluded ?? false
            },
            set: { newValue in
                guard let idx = draft.sauces.firstIndex(where: { $0.id == id }) else { return }
                draft.sauces[idx].isIncluded = newValue
            }
        )
    }

    private func syncScheduleToDraft() {
        draft.hasExactTime = hasExactTime
        draft.snackPeriod = snackPeriod
        draft.eatenAt = resolvedEatenAt
    }

    private func saveMeal() async {
        guard !isSaving, canSave else { return }
        isSaving = true
        saveErrorMessage = nil
        defer { isSaving = false }

        syncScheduleToDraft()
        let meal = draft.toMeal()
        AppPhotoStorage.savePhotos(
            draft.photos,
            forMealId: meal.id,
            previousPhotoIds: originalPhotoIds
        )

        do {
            if draft.isEditingExistingMeal {
                try await store.updateMeal(meal)
            } else {
                try await store.logMeal(meal)
            }
            Task {
                if store.isSignedIn && !store.isOffline {
                    _ = try? await store.syncNow()
                }
            }
            onSaved(meal)
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - Add Missing Item Sheet

private struct ReviewAddItemSheet: View {
    let store: NomNomAppStore
    let onAdd: (ReviewItemDraft) -> Void
    let onClose: () -> Void

    @State private var query: String = ""
    @State private var results: [FoodItem] = []

    var body: some View {
        VStack(spacing: 0) {
            NNSheetHeader(title: "Add from catalog", showGrabber: true) {
                NNIconButton(icon: .close, label: "Close", variant: .filled, size: 36, action: onClose)
            }
            .padding(.top, NNSpacing.s3)
            .padding(.horizontal, NNSpacing.screenMargin)

            ScrollView {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    NNTextField(
                        "Search foods",
                        text: $query,
                        icon: .search,
                        clearable: true,
                        surface: .card
                    )

                    if results.isEmpty {
                        Text("No matching foods found in your catalog.")
                            .nnTextStyle(.subhead)
                            .foregroundStyle(NNColor.textSecondary)
                            .padding(.horizontal, 4)
                    } else {
                        NNCard(padding: .none) {
                            VStack(spacing: 0) {
                                ForEach(Array(results.enumerated()), id: \.element.id) { index, food in
                                    let serving = food.servingOptions.first(where: \.isDefault)
                                        ?? food.servingOptions.first
                                        ?? ServingOption(label: "100 g", gramWeight: 100, isDefault: true)
                                    let nutrition = food.nutrition(for: serving, quantity: 1.0)
                                    NNListRow(
                                        title: food.name,
                                        subtitle: NNFormatting.metadataLine(food.brand, serving.label),
                                        value: NNFormatting.kcalWithUnit(nutrition.caloriesKcal),
                                        monospacedValue: true,
                                        chevron: true,
                                        showSeparator: index > 0,
                                        action: {
                                            let item = ReviewItemDraft(
                                                foodItemId: food.id,
                                                displayName: food.name,
                                                brand: food.brand,
                                                servingLabel: serving.label,
                                                gramWeight: serving.gramWeight,
                                                portionMultiplier: 1.0,
                                                confidence: 1.0,
                                                baseNutrition: nutrition
                                            )
                                            onAdd(item)
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.vertical, NNSpacing.s3)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .task(id: query) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
            }
            if let matches = try? await store.searchFoods(trimmed) {
                guard !Task.isCancelled else { return }
                results = matches
            }
        }
    }
}
