import Foundation
import SwiftUI
import UIKit
import NomNomCore
import NomNomDesignSystem
import NomNomShared

public struct MealDetailView: View {
    public let store: NomNomAppStore
    public let meal: Meal
    public let embedded: Bool
    public let showCloseButton: Bool
    public let isAnalyzingExternally: Bool
    public let externalAnalyzeErrorMessage: String?
    public let onAnalyzePendingMeal: ((Meal) -> Void)?
    public let onClose: () -> Void
    public let onEdit: (Meal) -> Void
    public let onAddItem: ((Meal) -> Void)?
    public let onDeleted: () -> Void
    public let onLogAgain: (Meal) -> Void
    public let onSavedRecipe: (Recipe) -> Void

    @State private var photos: [MealPhotoAttachment] = []
    @State private var attemptedCloudPhotoIds: Set<UUID> = []
    @State private var isLoadingCloudPhotos = false
    @State private var showDeleteConfirmation = false
    @State private var showSaveRecipeConfirmation = false
    @State private var isDeleting = false
    @State private var deleteErrorMessage: String?
    @State private var isAnalyzing = false
    @State private var analyzeErrorMessage: String?
    @State private var isLoggingAgain = false
    @State private var isSavingRecipe = false
    @State private var isCreatingShare = false
    @State private var actionBanner: MealDetailActionBanner?
    @State private var activeSharePresentation: MealDetailSharePresentation?

    public init(
        store: NomNomAppStore,
        meal: Meal,
        embedded: Bool = false,
        showCloseButton: Bool = true,
        isAnalyzingExternally: Bool = false,
        externalAnalyzeErrorMessage: String? = nil,
        onAnalyzePendingMeal: ((Meal) -> Void)? = nil,
        onClose: @escaping () -> Void,
        onEdit: @escaping (Meal) -> Void = { _ in },
        onAddItem: ((Meal) -> Void)? = nil,
        onDeleted: @escaping () -> Void,
        onLogAgain: @escaping (Meal) -> Void = { _ in },
        onSavedRecipe: @escaping (Recipe) -> Void = { _ in }
    ) {
        self.store = store
        self.meal = meal
        self.embedded = embedded
        self.showCloseButton = showCloseButton
        self.isAnalyzingExternally = isAnalyzingExternally
        self.externalAnalyzeErrorMessage = externalAnalyzeErrorMessage
        self.onAnalyzePendingMeal = onAnalyzePendingMeal
        self.onClose = onClose
        self.onEdit = onEdit
        self.onAddItem = onAddItem
        self.onDeleted = onDeleted
        self.onLogAgain = onLogAgain
        self.onSavedRecipe = onSavedRecipe
    }

    private var currentMeal: Meal {
        store.todayMeals.first(where: { $0.id == meal.id })
            ?? store.weekMeals.first(where: { $0.id == meal.id })
            ?? meal
    }

    private var isPending: Bool {
        currentMeal.aiStatus == .pending
    }

    private var activelyAnalyzing: Bool {
        isAnalyzing || isAnalyzingExternally
    }

    private var displayedAnalyzeErrorMessage: String? {
        if let local = analyzeErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !local.isEmpty
        {
            return local
        }
        if let external = externalAnalyzeErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !external.isEmpty
        {
            return external
        }
        return nil
    }

    private var totals: NutritionSnapshot {
        currentMeal.totalNutrition
    }

    private var mealSubtitle: String {
        let parts = MealTimeSchedule.displayParts(for: currentMeal, includeDateIfNotToday: true)
        return NNFormatting.metadataLine(parts.category, parts.time)
    }

    private var shouldShowLoggedAtNote: Bool {
        let tz = TimeZone(identifier: currentMeal.timezoneId) ?? .current
        return MealTimeSchedule.isAssumedInterval(currentMeal.eatenAt, timeZone: tz)
            || abs(currentMeal.eatenAt.timeIntervalSince(currentMeal.createdAt)) > 120
    }

    private var formattedLoggedAt: String {
        if Calendar.current.isDateInToday(currentMeal.createdAt),
           Calendar.current.isDateInToday(currentMeal.eatenAt)
        {
            return currentMeal.createdAt.formatted(date: .omitted, time: .shortened)
        }
        return currentMeal.createdAt.formatted(date: .abbreviated, time: .shortened)
    }

    public var body: some View {
        VStack(spacing: 0) {
            NNNavBar(
                largeTitle: currentMeal.title,
                subtitle: mealSubtitle,
                leading: {
                    if showCloseButton {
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
                },
                trailing: {
                    if isPending {
                        if activelyAnalyzing {
                            NNBadge("Analyzing\u{2026}", tone: .info, icon: .sparkle)
                        } else {
                            NNBadge("Pending AI analysis", tone: .pending, icon: .pending)
                        }
                    } else {
                        NNBadge(method: currentMeal.captureMethod.nnLoggingMethod)
                    }

                    NNIconButton(
                        icon: .manual,
                        label: "Edit meal",
                        variant: .filled,
                        size: 36
                    ) {
                        onEdit(currentMeal)
                    }
                    .disabled(isDeleting || activelyAnalyzing)
                }
            )
            .padding(.top, NNSpacing.s2)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    photoGallerySection

                    if isPending {
                        if activelyAnalyzing {
                            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                                NNBanner(
                                    tone: .info,
                                    icon: .sparkle,
                                    title: "Analyzing meal\u{2026}",
                                    message: "Estimating portions and nutrition in the background."
                                )

                                NNCard(padding: .md) {
                                    HStack(spacing: NNSpacing.s3) {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(NNColor.accentText)

                                        Text("Estimating nutrition\u{2026}")
                                            .nnTextStyle(.subhead)
                                            .foregroundStyle(NNColor.textSecondary)

                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                        } else if store.isOffline {
                            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                                NNBanner(
                                    tone: .neutral,
                                    icon: .cloudOffline,
                                    title: "Saved on this device",
                                    message: "We'll analyze this meal as soon as you're back online."
                                )

                                if let errorMessage = displayedAnalyzeErrorMessage {
                                    NNBanner(
                                        tone: .check,
                                        icon: .info,
                                        title: "Could not analyze meal",
                                        message: errorMessage
                                    )
                                }

                                NNButton(
                                    "Try analyzing now",
                                    variant: .secondary,
                                    size: .md,
                                    icon: .sparkle,
                                    fullWidth: true,
                                    loading: false
                                ) {
                                    triggerPendingMealAnalysis()
                                }
                                .disabled(isDeleting || activelyAnalyzing)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                                NNBanner(
                                    tone: .info,
                                    icon: .sparkle,
                                    title: "Pending AI analysis",
                                    message: "Ready to estimate nutrition from your photo, description, and barcodes."
                                )

                                if let errorMessage = displayedAnalyzeErrorMessage {
                                    NNBanner(
                                        tone: .check,
                                        icon: .info,
                                        title: "Could not analyze meal",
                                        message: errorMessage
                                    )
                                }

                                NNButton(
                                    "Analyze now",
                                    variant: .primary,
                                    size: .md,
                                    icon: .sparkle,
                                    fullWidth: true,
                                    loading: false
                                ) {
                                    triggerPendingMealAnalysis()
                                }
                                .disabled(isDeleting || activelyAnalyzing)
                            }
                        }

                        if shouldShowLoggedAtNote {
                            loggedTimestampNote
                        }
                    } else {
                        nutritionSummaryCard

                        if shouldShowLoggedAtNote {
                            loggedTimestampNote
                        }

                        itemsBreakdownSection

                        if !microValues.isEmpty {
                            micronutrientsSection
                        }
                    }

                    if let notes = currentMeal.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !notes.isEmpty
                    {
                        notesSection(notes)
                    }

                    if let deleteErrorMessage, !deleteErrorMessage.isEmpty {
                        NNBanner(
                            tone: .check,
                            icon: .info,
                            title: "Could not delete meal",
                            message: deleteErrorMessage
                        )
                    }

                    if let actionBanner {
                        NNBanner(
                            tone: actionBanner.tone,
                            icon: actionBanner.icon,
                            title: actionBanner.title,
                            message: actionBanner.message
                        )
                    }

                    if !isPending && !currentMeal.items.isEmpty {
                        quickActionRow
                    }

                    VStack(spacing: NNSpacing.s2) {
                        NNButton(
                            "Edit meal",
                            variant: .secondary,
                            size: .md,
                            icon: .manual,
                            fullWidth: true
                        ) {
                            onEdit(currentMeal)
                        }
                        .disabled(isDeleting || activelyAnalyzing)

                        NNButton(
                            "Delete meal",
                            variant: .destructive,
                            size: .md,
                            icon: .trash,
                            fullWidth: true,
                            loading: isDeleting
                        ) {
                            showDeleteConfirmation = true
                        }
                        .disabled(activelyAnalyzing)
                    }
                    .padding(.top, NNSpacing.s2)
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s4)
                .padding(.bottom, NNSpacing.s8)
            }
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .task(id: photoLoadKey) {
            await loadMealPhotos()
        }
        .onChange(of: store.isOffline) { wasOffline, isOffline in
            if wasOffline && !isOffline {
                attemptedCloudPhotoIds.removeAll()
            }
        }
        .sheet(item: $activeSharePresentation) { presentation in
            MealDetailShareSheet(
                presentation: presentation,
                onClose: { activeSharePresentation = nil }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.hidden)
        }
        .nnDialog(
            isPresented: $showSaveRecipeConfirmation,
            title: "Save as a recipe?",
            message: "Creates a reusable 1-serving recipe from \"\(currentMeal.title)\" so you can log it anytime.",
            actions: [
                NNDialogAction(label: "Save recipe", variant: .primary) {
                    showSaveRecipeConfirmation = false
                    Task {
                        await performSaveRecipe()
                    }
                },
                NNDialogAction(label: "Cancel", variant: .secondary) {
                    showSaveRecipeConfirmation = false
                },
            ]
        )
        .nnDialog(
            isPresented: $showDeleteConfirmation,
            title: "Delete this meal?",
            message: "This removes \"\(currentMeal.title)\" from your diary on this device and across sync.",
            actions: [
                NNDialogAction(label: "Delete meal", variant: .destructive) {
                    confirmDelete()
                },
                NNDialogAction(label: "Cancel", variant: .secondary) {
                    showDeleteConfirmation = false
                },
            ]
        )
    }

    // MARK: - Sections

    @ViewBuilder
    private var photoGallerySection: some View {
        let height: CGFloat = embedded ? 156 : 204

        if photos.count > 1 {
            ZStack(alignment: .topTrailing) {
                TabView {
                    ForEach(photos) { attachment in
                        NNMealPhoto(
                            imageData: attachment.jpegData,
                            size: nil,
                            cornerRadius: NNRadius.card,
                            tone: .light,
                            dashedBorder: isPending
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                        .clipShape(RoundedRectangle(cornerRadius: NNRadius.card, style: .continuous))
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .clipShape(RoundedRectangle(cornerRadius: NNRadius.card, style: .continuous))

                HStack(spacing: 4) {
                    NNIconView(.photoLibrary, size: 11, weight: .bold, color: NNColor.onPhoto)
                    Text("\(photos.count) photos")
                        .nnTextStyle(.caption)
                        .foregroundStyle(NNColor.onPhoto)
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay(Capsule().fill(NNColor.scrim))
                }
                .padding(NNSpacing.s3)
                .allowsHitTesting(false)
            }
        } else if let primary = photos.first {
            NNMealPhoto(
                imageData: primary.jpegData,
                size: nil,
                cornerRadius: NNRadius.card,
                tone: .light,
                dashedBorder: isPending
            )
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: NNRadius.card, style: .continuous))
        } else if isLoadingCloudPhotos && !currentMeal.photoIds.isEmpty {
            NNMealPhoto(
                imageData: nil,
                size: nil,
                cornerRadius: NNRadius.card,
                label: "Loading photo\u{2026}",
                tone: .light,
                dashedBorder: isPending
            )
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: NNRadius.card, style: .continuous))
        } else if isPending && !currentMeal.photoIds.isEmpty {
            NNMealPhoto(
                imageData: nil,
                size: nil,
                cornerRadius: NNRadius.card,
                label: "Meal photo",
                tone: .light,
                dashedBorder: true
            )
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: NNRadius.card, style: .continuous))
        }
    }

    private var loggedTimestampNote: some View {
        HStack(spacing: 6) {
            NNIconView(.pending, size: 13, weight: .regular, color: NNColor.textTertiary)
            Text("Logged \(formattedLoggedAt)")
                .nnTextStyle(.footnote)
                .foregroundStyle(NNColor.textTertiary)
        }
        .padding(.horizontal, NNSpacing.s1)
    }

    private var nutritionSummaryCard: some View {
        NNCard {
            VStack(alignment: .leading, spacing: NNSpacing.s4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(NNFormatting.kcal(totals.caloriesKcal))
                        .nnTextStyle(.numLg)
                        .foregroundStyle(NNColor.textPrimary)
                    Text("kcal")
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textSecondary)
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

    private var itemsBreakdownSection: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            HStack(alignment: .center, spacing: NNSpacing.s2) {
                Text(currentMeal.items.isEmpty ? "Items" : "Items \u{00B7} \(currentMeal.items.count)")
                    .nnOverlineStyle()
                Spacer(minLength: NNSpacing.s2)
                if !isPending, let onAddItem {
                    NNButton("Add item", variant: .secondary, size: .sm, icon: .plus) {
                        onAddItem(currentMeal)
                    }
                    .disabled(isDeleting || activelyAnalyzing)
                }
            }
            .padding(.horizontal, NNSpacing.s1)

            NNCard(padding: .none) {
                if currentMeal.items.isEmpty {
                    Text("No itemized breakdown recorded.")
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textSecondary)
                        .padding(NNSpacing.s4)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(currentMeal.items.enumerated()), id: \.element.id) { index, item in
                            itemRow(item, showSeparator: index > 0)
                        }
                    }
                }
            }
        }
    }

    private func itemRow(_ item: MealEntryItem, showSeparator: Bool) -> some View {
        let scaledBaseKcal = item.nutrition.scaled(by: item.portionMultiplier).caloriesKcal
        let hasCustomMultiplier = abs(item.portionMultiplier - 1.0) > 0.001
        let includedExtras = item.ingredients.filter { $0.isOptionalEstimate && $0.isIncluded }

        return VStack(alignment: .leading, spacing: 0) {
            if showSeparator {
                Rectangle()
                    .fill(NNColor.borderHairline)
                    .frame(height: 1)
                    .padding(.horizontal, NNSpacing.s4)
            }

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName)
                        .font(NNFont.sans(size: 16, weight: .medium, relativeTo: .callout))
                        .tracking(-0.01 * 16)
                        .foregroundStyle(NNColor.textPrimary)

                    let subtitle = itemSubtitle(for: item)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if hasCustomMultiplier {
                    Text(NNFormatting.multiplier(item.portionMultiplier))
                        .font(NNFont.mono(size: 12, weight: .medium, relativeTo: .caption))
                        .foregroundStyle(NNColor.accentText)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(NNColor.accentSoft, in: Capsule())
                }

                VStack(alignment: .trailing, spacing: 0) {
                    Text(NNFormatting.kcal(scaledBaseKcal))
                        .nnTextStyle(.numSm)
                        .foregroundStyle(NNColor.textPrimary)
                    Text("kcal")
                        .font(NNFont.sans(size: 11, weight: .regular, relativeTo: .caption2))
                        .foregroundStyle(NNColor.textTertiary)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, NNSpacing.s4)

            if !includedExtras.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sauces and oils")
                        .nnOverlineStyle()

                    ForEach(includedExtras) { extra in
                        HStack(spacing: 8) {
                            Text(extraLabel(for: extra))
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Text("+\(NNFormatting.kcalWithUnit(extra.nutrition.caloriesKcal))")
                                .nnTextStyle(.numXs)
                                .foregroundStyle(NNColor.textSecondary)
                        }
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(
                    NNColor.fill1,
                    in: RoundedRectangle(cornerRadius: NNRadius.r16, style: .continuous)
                )
                .padding(.horizontal, NNSpacing.s4)
                .padding(.bottom, NNSpacing.s3)
            }
        }
    }

    private var micronutrientsSection: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            Text("Nutrients")
                .nnOverlineStyle()
                .padding(.horizontal, NNSpacing.s1)

            NNCard {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 14),
                        GridItem(.flexible(), spacing: 14),
                        GridItem(.flexible(), spacing: 14),
                    ],
                    alignment: .leading,
                    spacing: 12
                ) {
                    ForEach(microValues) { micro in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(micro.label)
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)
                            Text(micro.value)
                                .nnTextStyle(.numSm)
                                .foregroundStyle(NNColor.textPrimary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func notesSection(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: NNSpacing.s2) {
            Text("Notes")
                .nnOverlineStyle()
                .padding(.horizontal, NNSpacing.s1)

            NNCard {
                Text(notes)
                    .nnTextStyle(.subhead)
                    .foregroundStyle(NNColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var quickActionRow: some View {
        let disabled = isDeleting || activelyAnalyzing

        return HStack(spacing: NNSpacing.s2) {
            compactActionTile(
                title: "Log again",
                icon: .plus,
                loading: isLoggingAgain
            ) {
                Task {
                    await performLogAgain()
                }
            }
            .disabled(disabled || isLoggingAgain)

            compactActionTile(
                title: "Save recipe",
                icon: .markdown,
                loading: isSavingRecipe
            ) {
                showSaveRecipeConfirmation = true
            }
            .disabled(disabled || isSavingRecipe)

            compactActionTile(
                title: "Share",
                icon: .exportArchive,
                loading: isCreatingShare
            ) {
                Task {
                    await performCreateShare()
                }
            }
            .disabled(disabled || isCreatingShare)
        }
    }

    private func compactActionTile(
        title: String,
        icon: NNIcon,
        loading: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                if loading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(NNColor.textPrimary)
                        .frame(height: 18)
                } else {
                    NNIconView(icon, size: 18, weight: .regular, color: NNColor.textPrimary)
                        .frame(height: 18)
                }

                Text(title)
                    .font(NNFont.sans(size: 13, weight: .medium, relativeTo: .footnote))
                    .foregroundStyle(NNColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .background(
                NNColor.fill1,
                in: RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous))
        }
        .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))
        .opacity(loading ? 0.6 : 1.0)
    }

    // MARK: - Formatting & Actions

    private func itemSubtitle(for item: MealEntryItem) -> String {
        let gramsPart: String? = item.gramWeight.map { grams in
            NNFormatting.grams(grams * item.portionMultiplier)
        }
        return NNFormatting.metadataLine(item.brand, item.servingLabel, gramsPart)
    }

    private func extraLabel(for extra: IngredientEstimate) -> String {
        let gramsPart = extra.estimatedGrams.map { NNFormatting.grams($0) }
        return NNFormatting.metadataLine(extra.name, gramsPart)
    }

    private var microValues: [NNMicroValue] {
        var list: [NNMicroValue] = []
        if let fiber = totals.fiberG {
            list.append(NNMicroValue(label: "Fiber", value: NNFormatting.grams(fiber)))
        }
        if let sugar = totals.sugarG {
            list.append(NNMicroValue(label: "Sugar", value: NNFormatting.grams(sugar)))
        }
        if let sodium = totals.sodiumMg {
            list.append(NNMicroValue(label: "Sodium", value: "\(NNFormatting.kcal(sodium)) mg"))
        }
        if let satFat = totals.saturatedFatG {
            list.append(NNMicroValue(label: "Sat. fat", value: NNFormatting.grams(satFat)))
        }
        if let potassium = totals.potassiumMg {
            list.append(NNMicroValue(label: "Potassium", value: "\(NNFormatting.kcal(potassium)) mg"))
        }
        if let iron = totals.ironMg {
            list.append(NNMicroValue(label: "Iron", value: "\(NNFormatting.kcal(iron)) mg"))
        }
        return list
    }

    private var photoLoadKey: String {
        let photoIdsKey = currentMeal.photoIds.map(\.uuidString).joined(separator: ",")
        return "\(currentMeal.id.uuidString)-\(currentMeal.updatedAt.timeIntervalSince1970)-\(photoIdsKey)-\(store.isSignedIn)-\(store.isOffline)"
    }

    @MainActor
    private func loadMealPhotos() async {
        let targetMeal = currentMeal
        let localPhotos = await Task.detached(priority: .userInitiated) {
            AppPhotoStorage.loadPhotos(for: targetMeal)
        }.value

        guard !Task.isCancelled else { return }
        photos = localPhotos

        guard store.isSignedIn, !store.isOffline, !targetMeal.photoIds.isEmpty else { return }

        var byId: [UUID: MealPhotoAttachment] = Dictionary(
            uniqueKeysWithValues: localPhotos.map { ($0.id, $0) }
        )
        let missingPhotoIds = targetMeal.photoIds.filter {
            byId[$0] == nil && !attemptedCloudPhotoIds.contains($0)
        }
        guard !missingPhotoIds.isEmpty else { return }

        isLoadingCloudPhotos = true
        defer { isLoadingCloudPhotos = false }

        for photoId in missingPhotoIds {
            guard !Task.isCancelled else { break }
            guard !attemptedCloudPhotoIds.contains(photoId) else { continue }
            attemptedCloudPhotoIds.insert(photoId)

            do {
                let downloaded = try await store.downloadMealPhotoFromCloud(photoId: photoId)
                guard !downloaded.isEmpty else { continue }

                let targetMealId = targetMeal.id
                await Task.detached(priority: .utility) {
                    AppPhotoStorage.saveSinglePhoto(
                        downloaded,
                        photoId: photoId,
                        forMealId: targetMealId
                    )
                }.value

                guard !Task.isCancelled else { break }
                byId[photoId] = MealPhotoAttachment(id: photoId, jpegData: downloaded)

                var ordered: [MealPhotoAttachment] = []
                var seen = Set<UUID>()
                for id in targetMeal.photoIds {
                    if let attachment = byId[id] {
                        ordered.append(attachment)
                        seen.insert(id)
                    }
                }
                for attachment in localPhotos where !seen.contains(attachment.id) {
                    ordered.append(attachment)
                }
                photos = ordered
            } catch is CancellationError {
                attemptedCloudPhotoIds.remove(photoId)
                break
            } catch {
                if Task.isCancelled {
                    attemptedCloudPhotoIds.remove(photoId)
                    break
                }
                continue
            }
        }
    }

    private func triggerPendingMealAnalysis() {
        guard !activelyAnalyzing else { return }
        analyzeErrorMessage = nil
        if let onAnalyzePendingMeal {
            onAnalyzePendingMeal(currentMeal)
        } else {
            Task {
                await analyzePendingMeal()
            }
        }
    }

    private func analyzePendingMeal() async {
        guard !activelyAnalyzing else { return }
        isAnalyzing = true
        analyzeErrorMessage = nil
        defer { isAnalyzing = false }

        if store.isOffline {
            let online = await store.reconcileConnectivity()
            guard online, !store.isOffline else {
                analyzeErrorMessage = "Still offline. Check your connection and try again."
                return
            }
        }

        do {
            _ = try await PendingMealAnalyzer.analyze(meal: currentMeal, store: store)
        } catch {
            analyzeErrorMessage = error.localizedDescription
        }
    }

    private func performLogAgain() async {
        guard !isLoggingAgain else { return }
        isLoggingAgain = true
        actionBanner = nil
        defer { isLoggingAgain = false }

        do {
            let now = Date()
            let mealType = MealType.defaultForCurrentTime(now)
            let eatenAt = MealTimeSchedule.assumedDate(
                on: now,
                mealType: mealType,
                snackPeriod: SnackPeriod.defaultForCurrentTime(now)
            )

            var newMeal = try await store.logMealAgain(
                currentMeal,
                mealType: mealType,
                eatenAt: eatenAt
            )

            let sourceMeal = currentMeal
            let diskPhotos = await Task.detached(priority: .userInitiated) {
                AppPhotoStorage.loadPhotos(for: sourceMeal)
            }.value
            let sourcePhotos = diskPhotos.isEmpty ? photos : diskPhotos

            var copiedPhotos: [MealPhotoAttachment] = []
            if !sourcePhotos.isEmpty {
                copiedPhotos = sourcePhotos.map { attachment in
                    MealPhotoAttachment(id: UUID(), jpegData: attachment.jpegData)
                }
                let photosToSave = copiedPhotos
                let savedMealId = newMeal.id
                await Task.detached(priority: .userInitiated) {
                    AppPhotoStorage.savePhotos(photosToSave, forMealId: savedMealId)
                }.value
                newMeal.photoIds = copiedPhotos.map(\.id)
                try await store.updateMeal(newMeal)
            }

            if store.isSignedIn, !store.isOffline {
                let photosToUpload = copiedPhotos
                let uploadedMealId = newMeal.id
                let appStore = store
                Task {
                    for attachment in photosToUpload {
                        try? await appStore.uploadMealPhotoToCloud(
                            photoId: attachment.id,
                            jpegData: attachment.jpegData,
                            mealId: uploadedMealId
                        )
                    }
                    _ = try? await appStore.syncNow()
                }
            }

            actionBanner = MealDetailActionBanner(
                tone: .accent,
                icon: .checkCircle,
                title: "Logged again",
                message: "\(newMeal.title) added for \(mealType.displayName.lowercased())."
            )
            onLogAgain(newMeal)
        } catch {
            actionBanner = MealDetailActionBanner(
                tone: .check,
                icon: .info,
                title: "Could not log meal again",
                message: error.localizedDescription
            )
        }
    }

    private func performSaveRecipe() async {
        guard !isSavingRecipe else { return }
        isSavingRecipe = true
        actionBanner = nil
        defer { isSavingRecipe = false }

        do {
            let target = currentMeal
            let recipe = Recipe(
                name: target.title,
                defaultMealType: target.mealType,
                totalServings: 1.0,
                notes: target.notes,
                photoAssetId: target.photoIds.first,
                items: target.items
            )
            try await store.saveRecipe(recipe)
            actionBanner = MealDetailActionBanner(
                tone: .accent,
                icon: .checkCircle,
                title: "Saved to recipes",
                message: "\(recipe.name) is ready to reuse from Recipes."
            )
            onSavedRecipe(recipe)
        } catch {
            actionBanner = MealDetailActionBanner(
                tone: .check,
                icon: .info,
                title: "Could not save recipe",
                message: error.localizedDescription
            )
        }
    }

    private func performCreateShare() async {
        guard !isCreatingShare else { return }
        isCreatingShare = true
        actionBanner = nil
        defer { isCreatingShare = false }

        let target = currentMeal
        let payload: MealSharePayload
        do {
            payload = try await store.createMealShare(from: target)
        } catch {
            // Fall back cleanly to a local .nomnommeal payload when offline or unreachable.
            payload = MealSharePayload(
                shareCode: nil,
                creatorName: store.currentUser?.displayName,
                title: target.title,
                mealType: target.mealType,
                notes: target.notes,
                servingsCount: 1.0,
                items: target.items,
                createdAt: Date(),
                expiresAt: nil
            )
        }

        do {
            let fileURL = try Self.writeMealShareFile(payload: payload)
            activeSharePresentation = MealDetailSharePresentation(
                payload: payload,
                fileURL: fileURL
            )
        } catch {
            actionBanner = MealDetailActionBanner(
                tone: .check,
                icon: .info,
                title: "Could not prepare share file",
                message: error.localizedDescription
            )
        }
    }

    private static func writeMealShareFile(payload: MealSharePayload) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-shares", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let slug = payload.title
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .prefix(5)
            .joined(separator: "-")
        let baseName = slug.isEmpty ? "shared-meal" : slug
        let filename = "\(baseName).nomnommeal"
        let url = directory.appendingPathComponent(filename)

        let data = try NomNomJSON.makeEncoder(prettyPrinted: true).encode(payload)
        try data.write(to: url, options: .atomic)
        return url
    }

    private func confirmDelete() {
        guard !isDeleting else { return }
        showDeleteConfirmation = false
        isDeleting = true
        deleteErrorMessage = nil

        Task {
            defer { isDeleting = false }
            do {
                let target = currentMeal
                try await store.deleteMeal(id: target.id)
                AppPhotoStorage.deletePhotos(for: target)
                PendingAIContextStorage.delete(forMealId: target.id)
                if store.isSignedIn, !store.isOffline {
                    Task {
                        _ = try? await store.syncNow()
                    }
                }
                onDeleted()
            } catch {
                deleteErrorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Supporting Types & Inline Share Sheet

private struct MealDetailActionBanner: Equatable, Sendable {
    let tone: NNBannerTone
    let icon: NNIcon
    let title: String
    let message: String
}

private struct MealDetailSharePresentation: Identifiable, Sendable {
    let id = UUID()
    let payload: MealSharePayload
    let fileURL: URL
}

private struct MealDetailShareSheet: View {
    let presentation: MealDetailSharePresentation
    let onClose: () -> Void

    @State private var copiedCode = false

    private var shareMessage: String {
        if let code = presentation.payload.shareCode, !code.isEmpty {
            return "Import \"\(presentation.payload.title)\" in nomnom with code \(code) or open the attached file."
        }
        return "Open this file in nomnom to import \"\(presentation.payload.title)\"."
    }

    var body: some View {
        let totals = presentation.payload.totalNutrition

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: NNSpacing.s4) {
                NNSheetHeader(title: "Share meal", showGrabber: true) {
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
                        Text(presentation.payload.title)
                            .nnTextStyle(.headline)
                            .foregroundStyle(NNColor.textPrimary)

                        HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s3) {
                            Text(NNFormatting.kcalWithUnit(totals.caloriesKcal))
                                .nnTextStyle(.numMd)
                                .foregroundStyle(NNColor.textPrimary)

                            Spacer(minLength: 8)

                            NNMacroLine(
                                protein: totals.proteinG,
                                carbs: totals.carbsG,
                                fat: totals.fatG,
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

                            Text("Anyone in your household can enter this code in nomnom and pick their own portion.")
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
