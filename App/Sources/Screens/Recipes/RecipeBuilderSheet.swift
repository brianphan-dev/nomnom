import Foundation
import PhotosUI
import SwiftUI
import UIKit
import NomNomCore
import NomNomDesignSystem
import NomNomShared

/// Multi-serving recipe library, AI recipe ingredient extractor, manual recipe editor,
/// 1-tap serving logger, and household recipe sharer.
public struct RecipeBuilderSheet: View {
    public let store: NomNomAppStore
    public let initialRecipe: Recipe?
    public let onLoggedMeal: (Meal) -> Void
    public let onClose: () -> Void

    private static let quickServingChoices: [Double] = [0.5, 1.0, 1.5, 2.0]

    private enum ActiveMode: Equatable {
        case list
        case editor(editingId: UUID?)
    }

    private enum EditorSheetDestination: Identifiable {
        case addCustomItem
        case editItem(MealEntryItem)
        case camera

        var id: String {
            switch self {
            case .addCustomItem: "add-custom-item"
            case let .editItem(item): "edit-item-\(item.id.uuidString)"
            case .camera: "recipe-camera"
            }
        }
    }

    // Mode & list state
    @State private var mode: ActiveMode
    @State private var expandedLogRecipeId: UUID?
    @State private var logServingsCount: Double = 1.0
    @State private var logMealType: MealType = .lunch
    @State private var isLoggingRecipeId: UUID?
    @State private var sharingRecipeId: UUID?
    @State private var pendingDeleteRecipe: Recipe?
    @State private var activeSharePresentation: RecipeSharePresentation?
    @State private var listBanner: RecipeStatusBanner?

    // Editor form state
    @State private var editingCreatedAt: Date = Date()
    @State private var editingPhotoAssetId: UUID?
    @State private var recipeName: String = ""
    @State private var defaultMealType: MealType = .lunch
    @State private var totalServings: Double = 4.0
    @State private var notes: String = ""
    @State private var draftItems: [MealEntryItem] = []

    // AI extraction state
    @State private var aiPromptText: String = ""
    @State private var recipePhotos: [MealPhotoAttachment] = []
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var isExtractingAI: Bool = false
    @State private var aiStatusBanner: RecipeStatusBanner?

    // Editor sheets & save state
    @State private var editorSheet: EditorSheetDestination?
    @State private var isSavingRecipe: Bool = false
    @State private var saveErrorMessage: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        store: NomNomAppStore,
        initialRecipe: Recipe? = nil,
        onLoggedMeal: @escaping (Meal) -> Void = { _ in },
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.initialRecipe = initialRecipe
        self.onLoggedMeal = onLoggedMeal
        self.onClose = onClose

        if let initialRecipe {
            self._mode = State(initialValue: .editor(editingId: initialRecipe.id))
            self._editingCreatedAt = State(initialValue: initialRecipe.createdAt)
            self._editingPhotoAssetId = State(initialValue: initialRecipe.photoAssetId)
            self._recipeName = State(initialValue: initialRecipe.name)
            self._defaultMealType = State(initialValue: initialRecipe.defaultMealType)
            self._totalServings = State(
                initialValue: min(12.0, max(1.0, initialRecipe.effectiveTotalServings.rounded()))
            )
            self._notes = State(initialValue: initialRecipe.notes ?? "")
            self._draftItems = State(initialValue: initialRecipe.items)
        } else {
            self._mode = State(initialValue: .list)
        }
    }

    public var body: some View {
        Group {
            switch mode {
            case .list:
                recipeListScreen
            case let .editor(editingId):
                recipeEditorScreen(editingId: editingId)
            }
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .sheet(item: $activeSharePresentation) { presentation in
            RecipeShareSheet(
                presentation: presentation,
                onClose: { activeSharePresentation = nil }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.hidden)
        }
        .sheet(item: $editorSheet) { destination in
            switch destination {
            case .addCustomItem:
                ItemEditorSheet(
                    item: nil,
                    onSave: { draft in
                        draftItems.append(Self.entryItem(from: draft, existingIngredients: []))
                        editorSheet = nil
                    },
                    onClose: { editorSheet = nil }
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)

            case let .editItem(existing):
                ItemEditorSheet(
                    item: ReviewItemDraft.from(entryItem: existing),
                    onSave: { updatedDraft in
                        let updated = Self.entryItem(
                            from: updatedDraft,
                            existingIngredients: existing.ingredients
                        )
                        if let index = draftItems.firstIndex(where: { $0.id == existing.id }) {
                            draftItems[index] = updated
                        }
                        editorSheet = nil
                    },
                    onDelete: {
                        draftItems.removeAll { $0.id == existing.id }
                        editorSheet = nil
                    },
                    onClose: { editorSheet = nil }
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)

            case .camera:
                RecipeCameraCaptureSheet(
                    onCaptured: { jpegData in
                        if recipePhotos.count < 6 {
                            recipePhotos.append(MealPhotoAttachment(jpegData: jpegData))
                        }
                        editorSheet = nil
                    },
                    onClose: { editorSheet = nil }
                )
            }
        }
        .nnDialog(
            isPresented: Binding(
                get: { pendingDeleteRecipe != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingDeleteRecipe = nil
                    }
                }
            ),
            title: "Delete this recipe?",
            message: pendingDeleteRecipe.map {
                "This removes \"\($0.name)\" from your saved recipes. Meals already logged remain in your diary."
            },
            actions: [
                NNDialogAction(label: "Delete recipe", variant: .destructive) {
                    if let target = pendingDeleteRecipe {
                        pendingDeleteRecipe = nil
                        Task {
                            await performDeleteRecipe(target)
                        }
                    }
                },
                NNDialogAction(label: "Cancel", variant: .secondary) {
                    pendingDeleteRecipe = nil
                },
            ]
        )
        .onChange(of: selectedPhotoItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            Task {
                await handlePickedLibraryItems(newItems)
            }
        }
    }

    // MARK: - Saved Recipes List Screen

    private var recipeListScreen: some View {
        VStack(spacing: 0) {
            NNSheetHeader(title: "Recipes", showGrabber: true) {
                HStack(spacing: NNSpacing.s2) {
                    NNIconButton(
                        icon: .plus,
                        label: "New recipe",
                        variant: .accent,
                        size: 36,
                        iconSize: 16,
                        weight: .bold
                    ) {
                        openNewRecipeEditor()
                    }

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
            .padding(.top, NNSpacing.s3)
            .padding(.horizontal, NNSpacing.screenMargin)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    if let listBanner {
                        NNBanner(
                            tone: listBanner.tone,
                            icon: listBanner.icon,
                            title: listBanner.title,
                            message: listBanner.message
                        )
                    }

                    if store.recipes.isEmpty {
                        emptyRecipesCard
                    } else {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Saved recipes")
                                .nnOverlineStyle()
                            Spacer()
                            Text("\(store.recipes.count)")
                                .nnOverlineStyle()
                        }
                        .padding(.horizontal, NNSpacing.s1)

                        ForEach(store.recipes) { recipe in
                            recipeRowCard(recipe)
                        }
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s2)
                .padding(.bottom, NNSpacing.s8)
            }
        }
    }

    private var emptyRecipesCard: some View {
        NNCard(tone: .outline, padding: .lg) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                Text("No saved recipes yet")
                    .nnTextStyle(.title2)
                    .foregroundStyle(NNColor.textPrimary)

                Text("Save multi-serving batches once, then log any number of servings in a tap or share them with your household.")
                    .nnTextStyle(.subhead)
                    .foregroundStyle(NNColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                NNButton(
                    "New recipe",
                    variant: .accent,
                    size: .md,
                    icon: .plus
                ) {
                    openNewRecipeEditor()
                }
                .padding(.top, NNSpacing.s1)
            }
        }
    }

    private func recipeRowCard(_ recipe: Recipe) -> some View {
        let perServing = recipe.nutritionPerServing
        let isExpandedForLog = expandedLogRecipeId == recipe.id
        let isLogging = isLoggingRecipeId == recipe.id
        let isSharing = sharingRecipeId == recipe.id
        let meta = NNFormatting.metadataLine(
            recipe.defaultMealType.displayName,
            Self.formatServingsLabel(recipe.effectiveTotalServings),
            "\(recipe.items.count) \(recipe.items.count == 1 ? "item" : "items")"
        )

        return NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                HStack(alignment: .top, spacing: NNSpacing.s3) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(recipe.name)
                            .nnTextStyle(.headline)
                            .foregroundStyle(NNColor.textPrimary)
                            .lineLimit(2)

                        Text(meta)
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .trailing, spacing: 0) {
                        Text(NNFormatting.kcal(perServing.caloriesKcal))
                            .nnTextStyle(.numMd)
                            .foregroundStyle(NNColor.textPrimary)
                        Text("kcal / srv")
                            .font(NNFont.sans(size: 11, weight: .regular, relativeTo: .caption2))
                            .foregroundStyle(NNColor.textTertiary)
                    }
                }

                NNMacroLine(
                    protein: perServing.proteinG,
                    carbs: perServing.carbsG,
                    fat: perServing.fatG,
                    size: .sm
                )

                HStack(spacing: NNSpacing.s2) {
                    NNButton(
                        isExpandedForLog ? "Cancel" : "Log",
                        variant: isExpandedForLog ? .secondary : .primary,
                        size: .sm,
                        icon: isExpandedForLog ? .close : .plus
                    ) {
                        withAnimation(reduceMotion ? nil : NNMotion.easeStandard) {
                            if isExpandedForLog {
                                expandedLogRecipeId = nil
                            } else {
                                expandedLogRecipeId = recipe.id
                                logServingsCount = 1.0
                                logMealType = recipe.defaultMealType
                            }
                        }
                    }

                    NNButton(
                        "Share",
                        variant: .secondary,
                        size: .sm,
                        icon: .exportArchive,
                        loading: isSharing
                    ) {
                        Task {
                            await performShareRecipe(recipe)
                        }
                    }

                    Spacer(minLength: 4)

                    NNIconButton(
                        icon: .manual,
                        label: "Edit \(recipe.name)",
                        variant: .filled,
                        size: 32,
                        iconSize: 14
                    ) {
                        openEditRecipeEditor(recipe)
                    }

                    NNIconButton(
                        icon: .trash,
                        label: "Delete \(recipe.name)",
                        variant: .filled,
                        size: 32,
                        iconSize: 14
                    ) {
                        pendingDeleteRecipe = recipe
                    }
                }

                if isExpandedForLog {
                    let scaled = perServing.scaled(by: logServingsCount)

                    VStack(alignment: .leading, spacing: NNSpacing.s3) {
                        Rectangle()
                            .fill(NNColor.borderHairline)
                            .frame(height: 1)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Servings to log")
                                .nnOverlineStyle()

                            NNSegmentedControl(
                                options: Self.quickServingChoices.map { count in
                                    NNSegmentOption(
                                        value: count,
                                        label: Self.formatCompactNumber(count)
                                    )
                                },
                                selection: $logServingsCount,
                                size: .sm,
                                numeric: true
                            )
                        }

                        NNSegmentedControl(
                            options: MealType.allCases.map { type in
                                NNSegmentOption(value: type, label: type.displayName)
                            },
                            selection: $logMealType,
                            size: .sm
                        )

                        HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s2) {
                            Text(NNFormatting.kcalWithUnit(scaled.caloriesKcal))
                                .nnTextStyle(.numSm)
                                .foregroundStyle(NNColor.textPrimary)
                            Spacer(minLength: 8)
                            NNMacroLine(
                                protein: scaled.proteinG,
                                carbs: scaled.carbsG,
                                fat: scaled.fatG,
                                size: .sm
                            )
                        }

                        NNButton(
                            "Log \(Self.formatServingsLabel(logServingsCount)) \u{00B7} \(NNFormatting.kcalWithUnit(scaled.caloriesKcal))",
                            variant: .accent,
                            size: .md,
                            fullWidth: true,
                            loading: isLogging
                        ) {
                            Task {
                                await performLogRecipe(
                                    recipe,
                                    servings: logServingsCount,
                                    mealType: logMealType
                                )
                            }
                        }
                    }
                    .transition(.opacity)
                }
            }
        }
    }

    // MARK: - Recipe Editor Screen

    private var draftWholeBatchNutrition: NutritionSnapshot {
        NutritionSnapshot.sum(draftItems.map(\.effectiveNutrition))
    }

    private var draftPerServingNutrition: NutritionSnapshot {
        let safeServings = max(totalServings, 0.25)
        return draftWholeBatchNutrition.scaled(by: 1.0 / safeServings)
    }

    private var trimmedRecipeName: String {
        recipeName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedAIPrompt: String {
        aiPromptText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSaveDraftRecipe: Bool {
        !trimmedRecipeName.isEmpty && !draftItems.isEmpty
    }

    private func recipeEditorScreen(editingId: UUID?) -> some View {
        let isEditing = editingId != nil
        let perServing = draftPerServingNutrition
        let wholeBatch = draftWholeBatchNutrition
        let ctaLabel: String = {
            let base = isEditing ? "Save changes" : "Save recipe"
            guard canSaveDraftRecipe else { return base }
            return "\(base) \u{00B7} \(NNFormatting.kcal(perServing.caloriesKcal)) kcal/srv"
        }()

        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Capsule()
                        .fill(NNColor.fill2)
                        .frame(width: 36, height: 5)
                    Spacer()
                }
                .padding(.bottom, 12)

                HStack(alignment: .center, spacing: NNSpacing.s2) {
                    NNIconButton(
                        icon: .back,
                        label: "Back to recipes",
                        variant: .filled,
                        size: 36,
                        iconSize: 15,
                        weight: .bold
                    ) {
                        mode = .list
                    }

                    Text(isEditing ? "Edit recipe" : "New recipe")
                        .nnTextStyle(.title2)
                        .foregroundStyle(NNColor.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)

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
                .padding(.bottom, 8)
            }
            .padding(.top, NNSpacing.s3)
            .padding(.horizontal, NNSpacing.screenMargin)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    batchVsServingCard(perServing: perServing, wholeBatch: wholeBatch)
                    recipeDetailsCard
                    extractWithAICard
                    ingredientsEditorSection

                    if let saveErrorMessage, !saveErrorMessage.isEmpty {
                        NNBanner(
                            tone: .check,
                            icon: .info,
                            title: "Could not save recipe",
                            message: saveErrorMessage
                        )
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s2)
                .padding(.bottom, NNSpacing.s6)
            }
            .scrollDismissesKeyboard(.interactively)

            VStack(spacing: 0) {
                NNButton(
                    ctaLabel,
                    variant: .accent,
                    size: .lg,
                    fullWidth: true,
                    loading: isSavingRecipe
                ) {
                    Task {
                        await performSaveDraftRecipe(editingId: editingId)
                    }
                }
                .disabled(!canSaveDraftRecipe)
            }
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.top, NNSpacing.s3)
            .padding(.bottom, NNSpacing.s5)
            .background(NNColor.bgApp)
        }
    }

    private func batchVsServingCard(
        perServing: NutritionSnapshot,
        wholeBatch: NutritionSnapshot
    ) -> some View {
        NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                HStack(alignment: .center, spacing: NNSpacing.s2) {
                    Text("Per serving")
                        .nnOverlineStyle()
                    Spacer(minLength: 8)
                    NNBadge("1 of \(Self.formatServingsLabel(totalServings))", tone: .neutral)
                }

                HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(NNFormatting.kcal(perServing.caloriesKcal))
                            .nnTextStyle(.numLg)
                            .foregroundStyle(NNColor.textPrimary)
                        Text("kcal")
                            .nnTextStyle(.subhead)
                            .foregroundStyle(NNColor.textSecondary)
                    }

                    Spacer(minLength: 8)

                    NNMacroLine(
                        protein: perServing.proteinG,
                        carbs: perServing.carbsG,
                        fat: perServing.fatG,
                        size: .md
                    )
                }

                Rectangle()
                    .fill(NNColor.borderHairline)
                    .frame(height: 1)

                HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s2) {
                    Text("Whole batch")
                        .nnOverlineStyle()

                    Spacer(minLength: 8)

                    Text(NNFormatting.kcalWithUnit(wholeBatch.caloriesKcal))
                        .nnTextStyle(.numSm)
                        .foregroundStyle(NNColor.textPrimary)

                    NNMacroLine(
                        protein: wholeBatch.proteinG,
                        carbs: wholeBatch.carbsG,
                        fat: wholeBatch.fatG,
                        size: .sm
                    )
                }
            }
        }
    }

    private var recipeDetailsCard: some View {
        NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                Text("Recipe details")
                    .nnOverlineStyle()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Name")
                        .nnTextStyle(.footnote)
                        .foregroundStyle(NNColor.textSecondary)
                    NNTextField("e.g. Weeknight chicken chili", text: $recipeName, clearable: true, surface: .fill)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Default meal")
                        .nnTextStyle(.footnote)
                        .foregroundStyle(NNColor.textSecondary)
                    NNSegmentedControl(
                        options: MealType.allCases.map { type in
                            NNSegmentOption(value: type, label: type.displayName)
                        },
                        selection: $defaultMealType,
                        size: .sm
                    )
                }

                HStack(spacing: NNSpacing.s3) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Total servings")
                            .font(NNFont.sans(size: 16, weight: .medium, relativeTo: .callout))
                            .foregroundStyle(NNColor.textPrimary)
                        Text(Self.formatServingsLabel(totalServings))
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                    }

                    Spacer(minLength: 8)

                    NNStepper(
                        value: $totalServings,
                        step: 1.0,
                        in: 1.0...12.0,
                        label: "Total servings",
                        formatter: { "\(Int($0.rounded()))" }
                    )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Notes (optional)")
                        .nnTextStyle(.footnote)
                        .foregroundStyle(NNColor.textSecondary)
                    NNTextField("Prep or portion notes", text: $notes, clearable: true, surface: .fill)
                }
            }
        }
    }

    private var extractWithAICard: some View {
        NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                HStack(alignment: .center, spacing: NNSpacing.s2) {
                    Text("Extract with AI")
                        .nnOverlineStyle()
                    Spacer(minLength: 8)
                    Text("Text or photo")
                        .nnTextStyle(.caption)
                        .foregroundStyle(NNColor.textTertiary)
                }

                TextField(
                    "",
                    text: $aiPromptText,
                    prompt: Text("Describe or paste ingredients, e.g. 500g chicken, 2 cups rice, 1 tbsp olive oil")
                        .foregroundStyle(NNColor.textTertiary),
                    axis: .vertical
                )
                .lineLimit(3...6)
                .nnTextStyle(.subhead)
                .foregroundStyle(NNColor.textPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    NNColor.fill1,
                    in: RoundedRectangle(cornerRadius: NNRadius.r16, style: .continuous)
                )

                HStack(spacing: NNSpacing.s2) {
                    NNButton(
                        "Snap photo",
                        variant: .secondary,
                        size: .sm,
                        icon: .camera,
                        fullWidth: true
                    ) {
                        editorSheet = .camera
                    }

                    PhotosPicker(
                        selection: $selectedPhotoItems,
                        maxSelectionCount: 4,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        HStack(spacing: 6) {
                            NNIconView(.photoLibrary, size: 15, weight: .bold, color: NNColor.textPrimary)
                            Text("Photo library")
                                .font(NNFont.sans(size: 14, weight: .semibold, relativeTo: .callout))
                                .tracking(-0.01 * 14)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .frame(height: NNSpacing.controlSm)
                        .background(NNColor.fill1, in: Capsule())
                    }
                    .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))
                }

                if !recipePhotos.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: NNSpacing.s2) {
                            ForEach(recipePhotos) { photo in
                                ZStack(alignment: .topTrailing) {
                                    NNMealPhoto(
                                        imageData: photo.jpegData,
                                        size: 68,
                                        cornerRadius: NNRadius.r12,
                                        accessibilityLabel: "Recipe photo"
                                    )

                                    Button {
                                        recipePhotos.removeAll { $0.id == photo.id }
                                    } label: {
                                        NNIconView(.close, size: 10, weight: .bold, color: NNColor.onInk)
                                            .frame(width: 22, height: 22)
                                            .background(NNColor.ink, in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .offset(x: 4, y: -4)
                                    .accessibilityLabel("Remove photo")
                                }
                                .padding(.top, 4)
                                .padding(.trailing, 4)
                            }
                        }
                    }
                }

                if let aiStatusBanner {
                    NNBanner(
                        tone: aiStatusBanner.tone,
                        icon: aiStatusBanner.icon,
                        title: aiStatusBanner.title,
                        message: aiStatusBanner.message
                    )
                }

                NNButton(
                    isExtractingAI ? "Extracting\u{2026}" : "Extract with AI",
                    variant: .primary,
                    size: .md,
                    icon: .sparkle,
                    fullWidth: true,
                    loading: isExtractingAI
                ) {
                    Task {
                        await performAIExtraction()
                    }
                }
                .disabled(trimmedAIPrompt.isEmpty && recipePhotos.isEmpty)
            }
        }
    }

    private var ingredientsEditorSection: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(alignment: .center) {
                Text("Ingredients")
                    .nnOverlineStyle()
                if !draftItems.isEmpty {
                    Text("\u{00B7} \(draftItems.count)")
                        .nnOverlineStyle()
                }
                Spacer()
                Button {
                    editorSheet = .addCustomItem
                } label: {
                    HStack(spacing: 4) {
                        NNIconView(.plus, size: 12, weight: .bold, color: NNColor.accentText)
                        Text("Add custom")
                            .font(NNFont.sans(size: 13, weight: .semibold, relativeTo: .footnote))
                            .foregroundStyle(NNColor.accentText)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, NNSpacing.s1)

            if draftItems.isEmpty {
                NNCard(tone: .outline, padding: .md) {
                    VStack(alignment: .leading, spacing: NNSpacing.s2) {
                        Text("No ingredients yet")
                            .nnTextStyle(.headline)
                            .foregroundStyle(NNColor.textPrimary)
                        Text("Extract ingredients with AI above or add custom items manually.")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        NNButton(
                            "Add custom ingredient",
                            variant: .secondary,
                            size: .sm,
                            icon: .plus
                        ) {
                            editorSheet = .addCustomItem
                        }
                        .padding(.top, NNSpacing.s1)
                    }
                }
            } else {
                NNCard(padding: .none) {
                    VStack(spacing: 0) {
                        ForEach(Array(draftItems.enumerated()), id: \.element.id) { index, item in
                            draftIngredientRow(item, showSeparator: index > 0)
                        }

                        Rectangle()
                            .fill(NNColor.borderHairline)
                            .frame(height: 1)
                            .padding(.horizontal, NNSpacing.s4)

                        Button {
                            editorSheet = .addCustomItem
                        } label: {
                            HStack(spacing: 8) {
                                NNIconView(.plus, size: 15, weight: .bold, color: NNColor.textPrimary)
                                Text("Add custom ingredient")
                                    .font(NNFont.sans(size: 15, weight: .medium, relativeTo: .subheadline))
                                    .foregroundStyle(NNColor.textPrimary)
                                Spacer()
                            }
                            .padding(.horizontal, NNSpacing.s4)
                            .frame(height: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func draftIngredientRow(_ item: MealEntryItem, showSeparator: Bool) -> some View {
        let nutrition = item.effectiveNutrition
        let gramsText = item.gramWeight.map { NNFormatting.grams($0 * item.portionMultiplier) }
        let subtitle = NNFormatting.metadataLine(item.brand, item.servingLabel, gramsText)

        return VStack(spacing: 0) {
            if showSeparator {
                Rectangle()
                    .fill(NNColor.borderHairline)
                    .frame(height: 1)
                    .padding(.horizontal, NNSpacing.s4)
            }

            HStack(alignment: .center, spacing: NNSpacing.s2) {
                Button {
                    editorSheet = .editItem(item)
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.displayName)
                                .font(NNFont.sans(size: 15, weight: .medium, relativeTo: .callout))
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)

                            if !subtitle.isEmpty {
                                Text(subtitle)
                                    .nnTextStyle(.footnote)
                                    .foregroundStyle(NNColor.textSecondary)
                                    .lineLimit(1)
                            }

                            NNMacroLine(
                                protein: nutrition.proteinG,
                                carbs: nutrition.carbsG,
                                fat: nutrition.fatG,
                                size: .sm
                            )
                            .padding(.top, 2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .trailing, spacing: 0) {
                            Text(NNFormatting.kcal(nutrition.caloriesKcal))
                                .nnTextStyle(.numSm)
                                .foregroundStyle(NNColor.textPrimary)
                            Text("kcal")
                                .font(NNFont.sans(size: 11, weight: .regular, relativeTo: .caption2))
                                .foregroundStyle(NNColor.textTertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                NNIconButton(
                    icon: .trash,
                    label: "Remove \(item.displayName)",
                    variant: .plain,
                    size: 32,
                    iconSize: 14
                ) {
                    draftItems.removeAll { $0.id == item.id }
                }
            }
            .padding(.vertical, 12)
            .padding(.leading, NNSpacing.s4)
            .padding(.trailing, NNSpacing.s2)
        }
    }

    // MARK: - Actions

    private func openNewRecipeEditor() {
        editingCreatedAt = Date()
        editingPhotoAssetId = nil
        recipeName = ""
        defaultMealType = MealType.defaultForCurrentTime()
        totalServings = 4.0
        notes = ""
        draftItems = []
        aiPromptText = ""
        recipePhotos = []
        aiStatusBanner = nil
        saveErrorMessage = nil
        mode = .editor(editingId: nil)
    }

    private func openEditRecipeEditor(_ recipe: Recipe) {
        editingCreatedAt = recipe.createdAt
        editingPhotoAssetId = recipe.photoAssetId
        recipeName = recipe.name
        defaultMealType = recipe.defaultMealType
        totalServings = min(12.0, max(1.0, recipe.effectiveTotalServings.rounded()))
        notes = recipe.notes ?? ""
        draftItems = recipe.items
        aiPromptText = ""
        recipePhotos = []
        aiStatusBanner = nil
        saveErrorMessage = nil
        mode = .editor(editingId: recipe.id)
    }

    private func handlePickedLibraryItems(_ pickerItems: [PhotosPickerItem]) async {
        defer { selectedPhotoItems = [] }
        for pickerItem in pickerItems {
            guard recipePhotos.count < 6 else { break }
            if let rawData = try? await pickerItem.loadTransferable(type: Data.self),
               !rawData.isEmpty
            {
                let jpegData = await Task.detached(priority: .userInitiated) {
                    AppPhotoStorage.compressForArchival(rawData)
                }.value
                if !jpegData.isEmpty {
                    recipePhotos.append(MealPhotoAttachment(jpegData: jpegData))
                }
            }
        }
    }

    private func performAIExtraction() async {
        guard !isExtractingAI else { return }
        let prompt = trimmedAIPrompt
        guard !prompt.isEmpty || !recipePhotos.isEmpty else { return }

        isExtractingAI = true
        aiStatusBanner = nil
        defer { isExtractingAI = false }

        do {
            let response: AnalyzeMealResponse
            if !recipePhotos.isEmpty {
                response = try await store.analyzePhotos(
                    jpegs: recipePhotos.map(\.jpegData),
                    hint: prompt.isEmpty ? nil : prompt,
                    mealTypeHint: defaultMealType
                )
            } else {
                response = try await store.estimateTextMeal(
                    prompt,
                    mealTypeHint: defaultMealType
                )
            }

            let extracted = response.items.map { $0.toMealEntryItem() }
            guard !extracted.isEmpty else {
                aiStatusBanner = RecipeStatusBanner(
                    tone: .check,
                    icon: .info,
                    title: "No ingredients detected",
                    message: "Try describing quantities more clearly or add ingredients manually below."
                )
                return
            }

            draftItems.append(contentsOf: extracted)
            if trimmedRecipeName.isEmpty, !response.suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                recipeName = response.suggestedTitle
            }
            if let suggestedMealType = response.suggestedMealType, draftItems.count == extracted.count {
                defaultMealType = suggestedMealType
            }

            aiPromptText = ""
            recipePhotos = []
            aiStatusBanner = RecipeStatusBanner(
                tone: .accent,
                icon: .checkCircle,
                title: "Ingredients extracted",
                message: "Added \(extracted.count) \(extracted.count == 1 ? "ingredient" : "ingredients"). Tap any item below to adjust."
            )
        } catch {
            aiStatusBanner = RecipeStatusBanner(
                tone: .check,
                icon: .info,
                title: "Could not extract recipe",
                message: error.localizedDescription
            )
        }
    }

    private func performSaveDraftRecipe(editingId: UUID?) async {
        guard !isSavingRecipe, canSaveDraftRecipe else { return }
        isSavingRecipe = true
        saveErrorMessage = nil
        defer { isSavingRecipe = false }

        let cleanedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let recipe = Recipe(
            id: editingId ?? UUID(),
            name: trimmedRecipeName,
            defaultMealType: defaultMealType,
            totalServings: max(1.0, totalServings),
            notes: cleanedNotes.isEmpty ? nil : cleanedNotes,
            photoAssetId: editingPhotoAssetId,
            items: draftItems,
            createdAt: editingId == nil ? Date() : editingCreatedAt,
            updatedAt: Date()
        )

        do {
            try await store.saveRecipe(recipe)
            listBanner = RecipeStatusBanner(
                tone: .accent,
                icon: .checkCircle,
                title: editingId == nil ? "Recipe saved" : "Recipe updated",
                message: "\(recipe.name) \u{00B7} \(NNFormatting.kcalWithUnit(recipe.nutritionPerServing.caloriesKcal)) per serving."
            )
            mode = .list
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }

    private func performLogRecipe(_ recipe: Recipe, servings: Double, mealType: MealType) async {
        guard isLoggingRecipeId == nil else { return }
        isLoggingRecipeId = recipe.id
        listBanner = nil
        defer { isLoggingRecipeId = nil }

        do {
            let eatenAt = MealTimeSchedule.assumedDate(
                on: store.selectedDate,
                mealType: mealType,
                snackPeriod: SnackPeriod.defaultForCurrentTime()
            )
            let localDate = NomNomAppStore.localDateString(for: eatenAt)
            let meal = recipe.toMeal(
                servingsEaten: servings,
                mealType: mealType,
                eatenAt: eatenAt,
                localDate: localDate
            )
            try await store.logMeal(meal)

            if store.isSignedIn, !store.isOffline {
                Task {
                    _ = try? await store.syncNow()
                }
            }

            expandedLogRecipeId = nil
            onLoggedMeal(meal)
        } catch {
            listBanner = RecipeStatusBanner(
                tone: .check,
                icon: .info,
                title: "Could not log recipe",
                message: error.localizedDescription
            )
        }
    }

    private func performShareRecipe(_ recipe: Recipe) async {
        guard sharingRecipeId == nil else { return }
        sharingRecipeId = recipe.id
        listBanner = nil
        defer { sharingRecipeId = nil }

        let payload: MealSharePayload
        do {
            payload = try await store.createRecipeShare(from: recipe)
        } catch {
            payload = MealSharePayload(
                shareCode: nil,
                creatorName: store.currentUser?.displayName,
                title: recipe.name,
                mealType: recipe.defaultMealType,
                notes: recipe.notes,
                servingsCount: recipe.effectiveTotalServings,
                items: recipe.items,
                createdAt: Date(),
                expiresAt: nil
            )
        }

        do {
            let fileURL = try Self.writeRecipeShareFile(payload: payload)
            activeSharePresentation = RecipeSharePresentation(
                payload: payload,
                fileURL: fileURL
            )
        } catch {
            listBanner = RecipeStatusBanner(
                tone: .check,
                icon: .info,
                title: "Could not prepare share file",
                message: error.localizedDescription
            )
        }
    }

    private func performDeleteRecipe(_ recipe: Recipe) async {
        listBanner = nil
        do {
            try await store.deleteRecipe(id: recipe.id)
            if expandedLogRecipeId == recipe.id {
                expandedLogRecipeId = nil
            }
            listBanner = RecipeStatusBanner(
                tone: .neutral,
                icon: .trash,
                title: "Recipe deleted",
                message: "Removed \"\(recipe.name)\" from your saved recipes."
            )
        } catch {
            listBanner = RecipeStatusBanner(
                tone: .check,
                icon: .info,
                title: "Could not delete recipe",
                message: error.localizedDescription
            )
        }
    }

    // MARK: - Formatting & Conversion Helpers

    private static func entryItem(
        from draft: ReviewItemDraft,
        existingIngredients: [IngredientEstimate]
    ) -> MealEntryItem {
        MealEntryItem(
            id: draft.id,
            mealId: nil,
            foodItemId: draft.foodItemId,
            displayName: draft.displayName,
            brand: draft.brand,
            servingLabel: draft.servingLabel,
            quantity: draft.quantity,
            gramWeight: draft.gramWeight,
            portionMultiplier: draft.portionMultiplier,
            confidence: draft.confidence,
            nutrition: draft.baseNutrition,
            ingredients: existingIngredients
        )
    }

    private static func formatCompactNumber(_ value: Double) -> String {
        guard value.isFinite else { return "1" }
        let rounded = (value * 100.0).rounded() / 100.0
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        if (rounded * 10.0).rounded() == rounded * 10.0 {
            return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
        }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), rounded)
    }

    private static func formatServingsLabel(_ servings: Double) -> String {
        let formatted = formatCompactNumber(servings)
        let isSingular = abs(servings - 1.0) < 0.001
        return isSingular ? "\(formatted) serving" : "\(formatted) servings"
    }

    private static func writeRecipeShareFile(payload: MealSharePayload) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-shares", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let slug = payload.title
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .prefix(5)
            .joined(separator: "-")
        let baseName = slug.isEmpty ? "shared-recipe" : slug
        let url = directory.appendingPathComponent("\(baseName).nomnommeal")

        let data = try NomNomJSON.makeEncoder(prettyPrinted: true).encode(payload)
        try data.write(to: url, options: .atomic)
        return url
    }
}

// MARK: - Private Supporting Types & Sheets

private struct RecipeStatusBanner: Equatable, Sendable {
    let tone: NNBannerTone
    let icon: NNIcon
    let title: String
    let message: String
}

private struct RecipeSharePresentation: Identifiable, Sendable {
    let id = UUID()
    let payload: MealSharePayload
    let fileURL: URL
}

private struct RecipeShareSheet: View {
    let presentation: RecipeSharePresentation
    let onClose: () -> Void

    @State private var copiedCode = false

    private var shareMessage: String {
        if let code = presentation.payload.shareCode, !code.isEmpty {
            return "Import \"\(presentation.payload.title)\" in nomnom with code \(code) or open the attached file."
        }
        return "Open this file in nomnom to import \"\(presentation.payload.title)\"."
    }

    var body: some View {
        let perServing = presentation.payload.nutritionPerServing
        let servingsText: String = {
            let rounded = (presentation.payload.servingsCount * 10.0).rounded() / 10.0
            let num = rounded == rounded.rounded()
                ? String(Int(rounded))
                : String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
            return abs(rounded - 1.0) < 0.001 ? "1 serving" : "\(num) servings"
        }()

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: NNSpacing.s4) {
                NNSheetHeader(title: "Share recipe", showGrabber: true) {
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

                NNCard(padding: .md) {
                    VStack(alignment: .leading, spacing: NNSpacing.s2) {
                        HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s2) {
                            Text(presentation.payload.title)
                                .nnTextStyle(.headline)
                                .foregroundStyle(NNColor.textPrimary)
                            Spacer(minLength: 8)
                            NNBadge(servingsText, tone: .neutral)
                        }

                        HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s3) {
                            Text("\(NNFormatting.kcal(perServing.caloriesKcal)) kcal / srv")
                                .nnTextStyle(.numSm)
                                .foregroundStyle(NNColor.textPrimary)

                            Spacer(minLength: 8)

                            NNMacroLine(
                                protein: perServing.proteinG,
                                carbs: perServing.carbsG,
                                fat: perServing.fatG,
                                size: .sm
                            )
                        }
                    }
                }

                if let code = presentation.payload.shareCode, !code.isEmpty {
                    NNCard(tone: .sunken, padding: .lg) {
                        VStack(alignment: .center, spacing: NNSpacing.s3) {
                            Text("Household code")
                                .nnOverlineStyle()

                            Text(code)
                                .font(NNFont.mono(size: 34, weight: .semibold, relativeTo: .largeTitle))
                                .tracking(6)
                                .foregroundStyle(NNColor.textPrimary)
                                .textSelection(.enabled)

                            Text("Family members can enter this code and pick the exact portion they ate.")
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)

                            NNButton(
                                copiedCode ? "Code copied" : "Copy code",
                                variant: .secondary,
                                size: .md,
                                icon: copiedCode ? .check : .markdown,
                                fullWidth: true
                            ) {
                                UIPasteboard.general.string = code
                                copiedCode = true
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    NNBanner(
                        tone: .neutral,
                        icon: .cloudOffline,
                        title: "Offline share ready",
                        message: "Share the .nomnommeal file directly via AirDrop or Messages. Household codes require an online connection."
                    )
                }

                ShareLink(
                    item: presentation.fileURL,
                    subject: Text(presentation.payload.title),
                    message: Text(shareMessage)
                ) {
                    HStack(spacing: 8) {
                        NNIconView(.exportArchive, size: 18, weight: .bold, color: NNColor.onInk)
                        Text("Share .nomnommeal file")
                            .font(NNFont.sans(size: 16, weight: .semibold, relativeTo: .callout))
                            .tracking(-0.01 * 16)
                            .foregroundStyle(NNColor.onInk)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: NNSpacing.controlLg)
                    .background(NNColor.ink, in: Capsule())
                }
                .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))

                Text("Send directly over AirDrop or Messages to another iPhone with nomnom.")
                    .nnTextStyle(.caption)
                    .foregroundStyle(NNColor.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.top, NNSpacing.s3)
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.bottom, NNSpacing.s6)
        }
        .background(NNColor.bgApp.ignoresSafeArea())
    }
}

private struct RecipeCameraCaptureSheet: View {
    let onCaptured: (Data) -> Void
    let onClose: () -> Void

    @State private var controller = CameraCaptureController()
    @State private var isCapturing = false
    @State private var captureErrorMessage: String?

    var body: some View {
        ZStack {
            CameraPreviewView(controller: controller)

            VStack {
                HStack {
                    NNIconButton(
                        icon: .close,
                        label: "Close camera",
                        variant: .glass,
                        size: 40,
                        iconSize: 16,
                        weight: .bold,
                        action: onClose
                    )

                    Spacer()

                    if !controller.isSimulatorFallback {
                        NNIconButton(
                            icon: controller.isFlashEnabled ? .flash : .flashOff,
                            label: controller.isFlashEnabled ? "Turn flash off" : "Turn flash on",
                            variant: .glass,
                            size: 40,
                            iconSize: 17,
                            weight: .bold
                        ) {
                            controller.toggleFlash()
                        }
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s4)

                Spacer()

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

                Button {
                    guard !isCapturing else { return }
                    isCapturing = true
                    captureErrorMessage = nil
                    Task {
                        defer { isCapturing = false }
                        if let rawData = await controller.capturePhoto(), !rawData.isEmpty {
                            let compressed = await Task.detached(priority: .userInitiated) {
                                AppPhotoStorage.compressForArchival(rawData)
                            }.value
                            if !compressed.isEmpty {
                                onCaptured(compressed)
                            } else {
                                captureErrorMessage = "Could not capture photo. Check camera permission and try again."
                            }
                        } else {
                            captureErrorMessage = "Could not capture photo. Check camera permission and try again."
                        }
                    }
                } label: {
                    ZStack {
                        Circle()
                            .strokeBorder(NNColor.onPhoto, lineWidth: 4)
                            .frame(width: NNSpacing.shutter, height: NNSpacing.shutter)

                        Circle()
                            .fill(NNColor.onPhoto)
                            .frame(width: 58, height: 58)
                    }
                }
                .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.shutterPressScale))
                .disabled(isCapturing)
                .accessibilityLabel("Capture recipe photo")
                .padding(.bottom, NNSpacing.s8)
            }
        }
        .background(NNColor.viewfinder.ignoresSafeArea())
    }
}
