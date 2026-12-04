import Foundation
import SwiftUI
import UIKit
import NomNomCore
import NomNomDesignSystem
import NomNomShared

/// Imports a meal or multi-serving recipe shared by a household member via either
/// a 6-character lookup code (`GET /v1/shares/:code`) or a `.nomnommeal` file payload,
/// letting the recipient choose their own portion and meal category before saving.
public struct SharedMealImportSheet: View {
    public let store: NomNomAppStore
    public let initialCode: String?
    public let initialPayload: MealSharePayload?
    public let onImportedMeal: (Meal) -> Void
    public let onClose: () -> Void

    @State private var codeInput: String
    @State private var loadedPayload: MealSharePayload?
    @State private var portionMultiplier: Double = 1.0
    @State private var selectedMealType: MealType
    @State private var snackPeriod: SnackPeriod
    @State private var isLookingUp: Bool = false
    @State private var lookupErrorMessage: String?
    @State private var isSaving: Bool = false
    @State private var saveErrorMessage: String?
    @State private var hasAutoLookedUp: Bool = false

    @FocusState private var isCodeFieldFocused: Bool

    public init(
        store: NomNomAppStore,
        initialCode: String? = nil,
        initialPayload: MealSharePayload? = nil,
        onImportedMeal: @escaping (Meal) -> Void = { _ in },
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.initialCode = initialCode
        self.initialPayload = initialPayload
        self.onImportedMeal = onImportedMeal
        self.onClose = onClose

        let sanitizedCode = Self.normalizeCode(initialCode ?? "")
        self._codeInput = State(initialValue: sanitizedCode)
        self._loadedPayload = State(initialValue: initialPayload)
        self._selectedMealType = State(
            initialValue: initialPayload?.mealType ?? MealType.defaultForCurrentTime()
        )
        self._snackPeriod = State(initialValue: SnackPeriod.defaultForCurrentTime())
    }

    private var normalizedCode: String {
        Self.normalizeCode(codeInput)
    }

    public var body: some View {
        VStack(spacing: 0) {
            NNSheetHeader(
                title: loadedPayload == nil ? "Import shared meal" : "Shared meal",
                showGrabber: true
            ) {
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
            .padding(.top, NNSpacing.s3)
            .padding(.horizontal, NNSpacing.screenMargin)

            if let payload = loadedPayload {
                reviewPayloadBody(payload)
            } else {
                codeLookupBody
            }
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .task {
            if loadedPayload == nil, !hasAutoLookedUp, normalizedCode.count == 6 {
                hasAutoLookedUp = true
                await performCodeLookup()
            }
        }
    }

    // MARK: - Mode 1: Code Lookup

    private var codeLookupBody: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: NNSpacing.s4) {
                NNCard(padding: .lg) {
                    VStack(alignment: .leading, spacing: NNSpacing.s4) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Household code")
                                .nnOverlineStyle()
                            Text("Enter the 6-character code from someone sharing a meal or recipe.")
                                .nnTextStyle(.subhead)
                                .foregroundStyle(NNColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        TextField(
                            "",
                            text: $codeInput,
                            prompt: Text("K7M4P9").foregroundStyle(NNColor.textTertiary)
                        )
                        .font(NNFont.mono(size: 30, weight: .semibold, relativeTo: .title))
                        .tracking(6)
                        .multilineTextAlignment(.center)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled(true)
                        .keyboardType(.asciiCapable)
                        .submitLabel(.search)
                        .foregroundStyle(NNColor.textPrimary)
                        .focused($isCodeFieldFocused)
                        .onChange(of: codeInput) { _, newValue in
                            let cleaned = Self.normalizeCode(newValue)
                            if cleaned != newValue {
                                codeInput = cleaned
                            }
                        }
                        .onSubmit {
                            Task {
                                await performCodeLookup()
                            }
                        }
                        .padding(.horizontal, NNSpacing.s4)
                        .frame(height: 64)
                        .background(
                            NNColor.fill1,
                            in: RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous)
                                .strokeBorder(isCodeFieldFocused ? NNColor.ink : .clear, lineWidth: 1.5)
                        }

                        if let lookupErrorMessage, !lookupErrorMessage.isEmpty {
                            NNBanner(
                                tone: .check,
                                icon: .info,
                                title: "Could not find shared meal",
                                message: lookupErrorMessage
                            )
                        }

                        NNButton(
                            isLookingUp ? "Looking up\u{2026}" : "Look up",
                            variant: .primary,
                            size: .lg,
                            icon: .search,
                            fullWidth: true,
                            loading: isLookingUp
                        ) {
                            isCodeFieldFocused = false
                            Task {
                                await performCodeLookup()
                            }
                        }
                        .disabled(normalizedCode.isEmpty)
                    }
                }

                NNCard(tone: .sunken, padding: .md) {
                    HStack(alignment: .top, spacing: NNSpacing.s3) {
                        NNIconView(.importHistory, size: 18, weight: .regular, color: NNColor.textSecondary)
                            .padding(.top, 1)
                        Text("You can also import meals offline by opening a .nomnommeal file shared over AirDrop or Messages.")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.top, NNSpacing.s3)
            .padding(.bottom, NNSpacing.s8)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Mode 2: Review & Portion Picker

    private func reviewPayloadBody(_ payload: MealSharePayload) -> some View {
        let safeServings = payload.servingsCount.isFinite ? max(payload.servingsCount, 0.25) : 1.0
        let isMultiServing = safeServings > 1.001
        let scaledNutrition = payload.nutritionPerServing.scaled(by: portionMultiplier)
        let itemScale = portionMultiplier / safeServings
        let trimmedCreator = payload.creatorName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = payload.notes?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    // Header metadata & live totals card
                    NNCard(padding: .md) {
                        VStack(alignment: .leading, spacing: NNSpacing.s3) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s2) {
                                    Text(payload.title)
                                        .nnTextStyle(.title2)
                                        .foregroundStyle(NNColor.textPrimary)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    if let code = payload.shareCode, !code.isEmpty {
                                        NNBadge(code, tone: .neutral)
                                    }
                                }

                                let creatorLine: String? = {
                                    guard let trimmedCreator, !trimmedCreator.isEmpty else { return nil }
                                    return "Shared by \(trimmedCreator)"
                                }()
                                let batchLine: String? = isMultiServing
                                    ? "\(Self.formatServingsLabel(safeServings)) batch"
                                    : nil
                                let subtitle = NNFormatting.metadataLine(creatorLine, batchLine)
                                if !subtitle.isEmpty {
                                    Text(subtitle)
                                        .nnTextStyle(.footnote)
                                        .foregroundStyle(NNColor.textSecondary)
                                }
                            }

                            Rectangle()
                                .fill(NNColor.borderHairline)
                                .frame(height: 1)

                            HStack(alignment: .firstTextBaseline, spacing: NNSpacing.s3) {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Text(NNFormatting.kcal(scaledNutrition.caloriesKcal))
                                        .nnTextStyle(.numLg)
                                        .foregroundStyle(NNColor.textPrimary)
                                    Text("kcal")
                                        .nnTextStyle(.subhead)
                                        .foregroundStyle(NNColor.textSecondary)
                                }

                                Spacer(minLength: 8)

                                NNMacroLine(
                                    protein: scaledNutrition.proteinG,
                                    carbs: scaledNutrition.carbsG,
                                    fat: scaledNutrition.fatG,
                                    size: .md
                                )
                            }

                            HStack(spacing: 14) {
                                NNMacroBar(
                                    macro: .protein,
                                    value: scaledNutrition.proteinG,
                                    target: Double(store.targets.proteinG),
                                    compact: true
                                )
                                NNMacroBar(
                                    macro: .carbs,
                                    value: scaledNutrition.carbsG,
                                    target: Double(store.targets.carbsG),
                                    compact: true
                                )
                                NNMacroBar(
                                    macro: .fat,
                                    value: scaledNutrition.fatG,
                                    target: Double(store.targets.fatG),
                                    compact: true
                                )
                            }
                        }
                    }

                    // Portion selector card
                    NNCard(padding: .md) {
                        VStack(alignment: .leading, spacing: NNSpacing.s3) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(isMultiServing ? "Your serving" : "Your portion")
                                    .nnOverlineStyle()
                                Spacer(minLength: 8)
                                Text(NNFormatting.multiplier(portionMultiplier))
                                    .font(NNFont.mono(size: 12, weight: .semibold, relativeTo: .caption))
                                    .foregroundStyle(
                                        abs(portionMultiplier - 1.0) > 0.001
                                            ? NNColor.accentText
                                            : NNColor.textSecondary
                                    )
                            }

                            NNSegmentedControl(
                                options: NNFoodItemRow.defaultPortions.map { multiplier in
                                    NNSegmentOption(
                                        value: multiplier,
                                        label: NNFormatting.multiplier(multiplier)
                                    )
                                },
                                selection: $portionMultiplier,
                                size: .sm,
                                numeric: true
                            )

                            if isMultiServing {
                                Text("1\u{00D7} logs 1 serving out of \(Self.formatServingsLabel(safeServings)).")
                                    .nnTextStyle(.caption)
                                    .foregroundStyle(NNColor.textTertiary)
                            }
                        }
                    }

                    // Meal category & timing card
                    NNCard(padding: .md) {
                        VStack(alignment: .leading, spacing: NNSpacing.s3) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Meal")
                                    .nnOverlineStyle()
                                Spacer(minLength: 8)
                                Text(
                                    MealTimeSchedule.intervalLabel(
                                        for: selectedMealType,
                                        snackPeriod: snackPeriod
                                    )
                                )
                                .nnTextStyle(.caption)
                                .foregroundStyle(NNColor.textTertiary)
                            }

                            NNSegmentedControl(
                                options: MealType.allCases.map { type in
                                    NNSegmentOption(value: type, label: type.displayName)
                                },
                                selection: $selectedMealType,
                                size: .sm
                            )

                            if selectedMealType == .snack {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Time of day")
                                        .nnTextStyle(.footnote)
                                        .foregroundStyle(NNColor.textSecondary)

                                    NNSegmentedControl(
                                        options: SnackPeriod.allCases.map { period in
                                            NNSegmentOption(value: period, label: period.shortLabel)
                                        },
                                        selection: $snackPeriod,
                                        size: .sm
                                    )
                                }
                            }
                        }
                    }

                    // Itemized breakdown
                    VStack(alignment: .leading, spacing: NNSpacing.s2) {
                        HStack {
                            Text("Items")
                                .nnOverlineStyle()
                            Spacer()
                            Text("\(payload.items.count)")
                                .nnOverlineStyle()
                        }
                        .padding(.horizontal, NNSpacing.s1)

                        NNCard(padding: .none) {
                            if payload.items.isEmpty {
                                Text("No itemized foods included.")
                                    .nnTextStyle(.subhead)
                                    .foregroundStyle(NNColor.textSecondary)
                                    .padding(NNSpacing.s4)
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(Array(payload.items.enumerated()), id: \.element.id) { index, item in
                                        sharedItemRow(
                                            item,
                                            scale: itemScale,
                                            showSeparator: index > 0
                                        )
                                    }
                                }
                            }
                        }
                    }

                    if let trimmedNotes, !trimmedNotes.isEmpty {
                        VStack(alignment: .leading, spacing: NNSpacing.s2) {
                            Text("Notes")
                                .nnOverlineStyle()
                                .padding(.horizontal, NNSpacing.s1)

                            NNCard(padding: .md) {
                                Text(trimmedNotes)
                                    .nnTextStyle(.subhead)
                                    .foregroundStyle(NNColor.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    if let saveErrorMessage, !saveErrorMessage.isEmpty {
                        NNBanner(
                            tone: .check,
                            icon: .info,
                            title: "Could not add meal",
                            message: saveErrorMessage
                        )
                    }

                    if initialPayload == nil {
                        NNButton(
                            "Enter another code",
                            variant: .ghost,
                            size: .sm,
                            icon: .back,
                            fullWidth: true
                        ) {
                            loadedPayload = nil
                            lookupErrorMessage = nil
                            saveErrorMessage = nil
                            portionMultiplier = 1.0
                        }
                    }
                }
                .padding(.horizontal, NNSpacing.screenMargin)
                .padding(.top, NNSpacing.s2)
                .padding(.bottom, NNSpacing.s6)
            }

            VStack(spacing: 0) {
                NNButton(
                    "Add to diary \u{00B7} \(NNFormatting.kcalWithUnit(scaledNutrition.caloriesKcal))",
                    variant: .accent,
                    size: .lg,
                    fullWidth: true,
                    loading: isSaving
                ) {
                    Task {
                        await performImportMeal(payload)
                    }
                }
                .disabled(isSaving)
            }
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.top, NNSpacing.s3)
            .padding(.bottom, NNSpacing.s5)
            .background(NNColor.bgApp)
        }
    }

    private func sharedItemRow(
        _ item: MealEntryItem,
        scale: Double,
        showSeparator: Bool
    ) -> some View {
        let effective = item.effectiveNutrition.scaled(by: scale)
        let gramsText = item.gramWeight.map { grams in
            NNFormatting.grams(grams * item.portionMultiplier * scale)
        }
        let subtitle = NNFormatting.metadataLine(item.brand, item.servingLabel, gramsText)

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

                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 0) {
                    Text(NNFormatting.kcal(effective.caloriesKcal))
                        .nnTextStyle(.numSm)
                        .foregroundStyle(NNColor.textPrimary)
                    Text("kcal")
                        .font(NNFont.sans(size: 11, weight: .regular, relativeTo: .caption2))
                        .foregroundStyle(NNColor.textTertiary)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, NNSpacing.s4)
        }
    }

    // MARK: - Actions

    private func performCodeLookup() async {
        let code = normalizedCode
        guard !code.isEmpty, !isLookingUp else { return }

        isLookingUp = true
        lookupErrorMessage = nil
        defer { isLookingUp = false }

        do {
            let fetched = try await store.fetchMealShare(code: code)
            loadedPayload = fetched
            selectedMealType = fetched.mealType
            portionMultiplier = 1.0
        } catch {
            lookupErrorMessage = error.localizedDescription
        }
    }

    private func performImportMeal(_ payload: MealSharePayload) async {
        guard !isSaving else { return }
        isSaving = true
        saveErrorMessage = nil
        defer { isSaving = false }

        do {
            let eatenAt = MealTimeSchedule.assumedDate(
                on: store.selectedDate,
                mealType: selectedMealType,
                snackPeriod: snackPeriod
            )
            let localDate = NomNomAppStore.localDateString(for: eatenAt)
            var meal = payload.toMeal(
                servingsEaten: portionMultiplier,
                eatenAt: eatenAt,
                localDate: localDate
            )
            meal.mealType = selectedMealType

            try await store.logMeal(meal)

            if store.isSignedIn, !store.isOffline {
                Task {
                    _ = try? await store.syncNow()
                }
            }

            onImportedMeal(meal)
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Formatting Helpers

    private static func normalizeCode(_ raw: String) -> String {
        let allowed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return String(allowed.prefix(6))
    }

    private static func formatServingsLabel(_ servings: Double) -> String {
        let rounded = (servings * 10.0).rounded() / 10.0
        let formatted: String
        if rounded == rounded.rounded() {
            formatted = String(Int(rounded))
        } else {
            formatted = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
        }
        return abs(rounded - 1.0) < 0.001 ? "\(formatted) serving" : "\(formatted) servings"
    }
}
