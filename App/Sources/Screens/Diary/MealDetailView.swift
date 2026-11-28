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
    public let onClose: () -> Void
    public let onEdit: (Meal) -> Void
    public let onDeleted: () -> Void

    @State private var photos: [MealPhotoAttachment] = []
    @State private var showDeleteConfirmation = false
    @State private var isDeleting = false
    @State private var deleteErrorMessage: String?
    @State private var isAnalyzing = false
    @State private var analyzeErrorMessage: String?

    public init(
        store: NomNomAppStore,
        meal: Meal,
        embedded: Bool = false,
        showCloseButton: Bool = true,
        isAnalyzingExternally: Bool = false,
        onClose: @escaping () -> Void,
        onEdit: @escaping (Meal) -> Void = { _ in },
        onDeleted: @escaping () -> Void
    ) {
        self.store = store
        self.meal = meal
        self.embedded = embedded
        self.showCloseButton = showCloseButton
        self.isAnalyzingExternally = isAnalyzingExternally
        self.onClose = onClose
        self.onEdit = onEdit
        self.onDeleted = onDeleted
    }

    private var currentMeal: Meal {
        store.todayMeals.first(where: { $0.id == meal.id }) ?? meal
    }

    private var isPending: Bool {
        currentMeal.aiStatus == .pending
    }

    private var activelyAnalyzing: Bool {
        isAnalyzing || isAnalyzingExternally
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
                        if store.isOffline {
                            NNBanner(
                                tone: .neutral,
                                icon: .cloudOffline,
                                title: "Saved on this device",
                                message: "We'll analyze this meal as soon as you're back online."
                            )
                        } else if activelyAnalyzing {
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
                        } else {
                            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                                NNBanner(
                                    tone: .info,
                                    icon: .sparkle,
                                    title: "Pending AI analysis",
                                    message: "Ready to estimate nutrition from your photo, description, and barcodes."
                                )

                                if let analyzeErrorMessage, !analyzeErrorMessage.isEmpty {
                                    NNBanner(
                                        tone: .check,
                                        icon: .info,
                                        title: "Could not analyze meal",
                                        message: analyzeErrorMessage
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
                                    Task {
                                        await analyzePendingMeal()
                                    }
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
        .task(id: "\(currentMeal.id.uuidString)-\(currentMeal.updatedAt.timeIntervalSince1970)-\(currentMeal.photoIds.count)") {
            loadMealPhotos()
        }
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
            HStack {
                Text("Items")
                    .nnOverlineStyle()
                Spacer()
                if !currentMeal.items.isEmpty {
                    Text("\(currentMeal.items.count)")
                        .nnOverlineStyle()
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

    private func loadMealPhotos() {
        photos = AppPhotoStorage.loadPhotos(for: currentMeal)
    }

    private func analyzePendingMeal() async {
        guard !activelyAnalyzing else { return }
        isAnalyzing = true
        analyzeErrorMessage = nil
        defer { isAnalyzing = false }

        do {
            _ = try await PendingMealAnalyzer.analyze(meal: currentMeal, store: store)
        } catch {
            analyzeErrorMessage = error.localizedDescription
        }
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
