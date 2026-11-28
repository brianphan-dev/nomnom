import SwiftUI
import NomNomShared
import NomNomDesignSystem

/// Manual item, serving, portion, and macro editor sheet used for both editing existing meal items
/// and adding custom manual items directly into a meal.
public struct ItemEditorSheet: View {
    private let existingItem: ReviewItemDraft?
    private let onSave: (ReviewItemDraft) -> Void
    private let onDelete: (() -> Void)?
    private let onClose: () -> Void

    @State private var displayName: String
    @State private var brand: String
    @State private var servingLabel: String
    @State private var gramsText: String
    @State private var portionMultiplier: Double
    @State private var caloriesText: String
    @State private var proteinText: String
    @State private var carbsText: String
    @State private var fatText: String

    @FocusState private var focusedField: EditorField?

    private enum EditorField: Hashable {
        case name
        case brand
        case serving
        case grams
        case calories
        case protein
        case carbs
        case fat
    }

    public init(
        item: ReviewItemDraft? = nil,
        onSave: @escaping (ReviewItemDraft) -> Void,
        onDelete: (() -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.existingItem = item
        self.onSave = onSave
        self.onDelete = onDelete
        self.onClose = onClose

        self._displayName = State(initialValue: item?.displayName ?? "")
        self._brand = State(initialValue: item?.brand ?? "")
        self._servingLabel = State(initialValue: item?.servingLabel ?? "1 serving")
        self._gramsText = State(initialValue: item?.gramWeight.map(Self.formatEditableNumber) ?? "")
        self._portionMultiplier = State(initialValue: item?.portionMultiplier ?? 1.0)

        if let nutrition = item?.baseNutrition {
            self._caloriesText = State(initialValue: Self.formatEditableNumber(nutrition.caloriesKcal))
            self._proteinText = State(initialValue: Self.formatEditableNumber(nutrition.proteinG))
            self._carbsText = State(initialValue: Self.formatEditableNumber(nutrition.carbsG))
            self._fatText = State(initialValue: Self.formatEditableNumber(nutrition.fatG))
        } else {
            self._caloriesText = State(initialValue: "")
            self._proteinText = State(initialValue: "")
            self._carbsText = State(initialValue: "")
            self._fatText = State(initialValue: "")
        }
    }

    private var isEditing: Bool {
        existingItem != nil
    }

    private var parsedGrams: Double? {
        guard let value = Self.parseDouble(gramsText), value > 0 else { return nil }
        return value
    }

    private var parsedCalories: Double? {
        guard let value = Self.parseDouble(caloriesText), value >= 0 else { return nil }
        return value
    }

    private var parsedProtein: Double {
        max(0, Self.parseDouble(proteinText) ?? 0)
    }

    private var parsedCarbs: Double {
        max(0, Self.parseDouble(carbsText) ?? 0)
    }

    private var parsedFat: Double {
        max(0, Self.parseDouble(fatText) ?? 0)
    }

    private var hasAnyMacroInput: Bool {
        !proteinText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !carbsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !fatText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var expectedAtwaterCalories: Double {
        (4.0 * parsedProtein) + (4.0 * parsedCarbs) + (9.0 * parsedFat)
    }

    private var resolvedBaseCalories: Double {
        if let parsedCalories {
            return parsedCalories
        }
        return hasAnyMacroInput ? expectedAtwaterCalories : 0
    }

    private var baseNutrition: NutritionSnapshot {
        var snapshot = existingItem?.baseNutrition ?? .zero
        snapshot.caloriesKcal = resolvedBaseCalories
        snapshot.proteinG = parsedProtein
        snapshot.carbsG = parsedCarbs
        snapshot.fatG = parsedFat
        return snapshot
    }

    private var scaledNutrition: NutritionSnapshot {
        baseNutrition.scaled(by: portionMultiplier)
    }

    private var scaledGrams: Double? {
        parsedGrams.map { $0 * portionMultiplier }
    }

    private var atwaterValidation: AtwaterValidationResult? {
        guard resolvedBaseCalories > 0 || parsedProtein > 0 || parsedCarbs > 0 || parsedFat > 0 else {
            return nil
        }
        return AtwaterValidator.validate(baseNutrition, gramWeight: parsedGrams)
    }

    private var canSave: Bool {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        let hasCalorieEntry = parsedCalories != nil
        return hasCalorieEntry || hasAnyMacroInput
    }

    private var ctaTitle: String {
        let baseVerb = isEditing ? "Save item" : "Add item"
        guard canSave else { return baseVerb }
        return "\(baseVerb) \u{00B7} \(NNFormatting.kcalWithUnit(scaledNutrition.caloriesKcal))"
    }

    public var body: some View {
        VStack(spacing: 0) {
            NNSheetHeader(title: isEditing ? "Edit item" : "Custom item", showGrabber: true) {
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

            ScrollView {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    scaledPreviewCard
                    itemDetailsCard
                    portionCard
                    baseNutritionCard

                    if let validation = atwaterValidation, !validation.warnings.isEmpty {
                        NNBanner(
                            tone: .info,
                            icon: .info,
                            title: "Macro check",
                            message: validation.warnings.joined(separator: " ")
                        )
                    }

                    if let onDelete {
                        NNButton(
                            "Remove item",
                            variant: .destructive,
                            size: .md,
                            icon: .trash,
                            fullWidth: true,
                            action: onDelete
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
                    ctaTitle,
                    variant: .accent,
                    size: .lg,
                    fullWidth: true,
                    action: saveItem
                )
                .disabled(!canSave)
            }
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.top, NNSpacing.s3)
            .padding(.bottom, NNSpacing.s5)
            .background(NNColor.bgApp)
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focusedField = nil
                }
                .font(NNFont.sans(size: 15, weight: .semibold, relativeTo: .subheadline))
                .foregroundStyle(NNColor.textPrimary)
            }
        }
    }

    // MARK: - Cards

    private var scaledPreviewCard: some View {
        let totals = scaledNutrition
        let isScaled = abs(portionMultiplier - 1.0) > 0.001
        let trimmedServing = servingLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let gramsMeta = scaledGrams.map { NNFormatting.grams($0) }
        let subtitle = NNFormatting.metadataLine(
            brand,
            trimmedServing.isEmpty ? "1 serving" : trimmedServing,
            gramsMeta
        )

        return NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                HStack(alignment: .center, spacing: NNSpacing.s2) {
                    Text(isScaled ? "Scaled total" : "Item total")
                        .nnOverlineStyle()

                    if isScaled {
                        Text(NNFormatting.multiplier(portionMultiplier))
                            .font(NNFont.mono(size: 12, weight: .medium, relativeTo: .caption))
                            .foregroundStyle(NNColor.accentText)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(NNColor.accentSoft, in: Capsule())
                    }

                    Spacer(minLength: 8)

                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .nnTextStyle(.caption)
                            .foregroundStyle(NNColor.textSecondary)
                            .lineLimit(1)
                    }
                }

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
        }
    }

    private var itemDetailsCard: some View {
        NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                Text("Item details")
                    .nnOverlineStyle()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Food name")
                        .nnTextStyle(.footnote)
                        .foregroundStyle(NNColor.textSecondary)
                    NNTextField("e.g. Grilled salmon", text: $displayName, clearable: true, surface: .fill)
                        .focused($focusedField, equals: .name)
                        .submitLabel(.next)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Brand (optional)")
                        .nnTextStyle(.footnote)
                        .foregroundStyle(NNColor.textSecondary)
                    NNTextField("Optional", text: $brand, clearable: true, surface: .fill)
                        .focused($focusedField, equals: .brand)
                        .submitLabel(.next)
                }

                HStack(spacing: NNSpacing.s2) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Serving size")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                        NNTextField("1 bowl", text: $servingLabel, clearable: false, surface: .fill)
                            .focused($focusedField, equals: .serving)
                            .submitLabel(.next)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Grams (g)")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                        NNTextField("Optional", text: $gramsText, clearable: false, surface: .fill)
                            .keyboardType(.decimalPad)
                            .focused($focusedField, equals: .grams)
                    }
                    .frame(width: 112)
                }
            }
        }
    }

    private var portionCard: some View {
        NNCard(padding: .md) {
            HStack(spacing: NNSpacing.s3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Portion multiplier")
                        .font(NNFont.sans(size: 16, weight: .medium, relativeTo: .callout))
                        .foregroundStyle(NNColor.textPrimary)

                    let detail = NNFormatting.metadataLine(
                        NNFormatting.multiplier(portionMultiplier),
                        scaledGrams.map { NNFormatting.grams($0) }
                    )
                    Text(detail)
                        .nnTextStyle(.numSm)
                        .foregroundStyle(NNColor.textSecondary)
                }

                Spacer(minLength: 8)

                NNStepper(
                    value: $portionMultiplier,
                    step: 0.25,
                    in: 0.25...10.0,
                    label: "Portion multiplier",
                    formatter: { NNFormatting.multiplier($0) }
                )
            }
        }
    }

    private var baseNutritionCard: some View {
        NNCard(padding: .md) {
            VStack(alignment: .leading, spacing: NNSpacing.s3) {
                HStack(alignment: .center, spacing: NNSpacing.s2) {
                    Text("Base nutrition (1\u{00D7})")
                        .nnOverlineStyle()
                    Spacer(minLength: 8)
                    if expectedAtwaterCalories > 0,
                       parsedCalories == nil || (atwaterValidation?.isValid == false)
                    {
                        Button {
                            caloriesText = Self.formatEditableNumber(expectedAtwaterCalories)
                        } label: {
                            Text("Use \(NNFormatting.kcal(expectedAtwaterCalories)) kcal")
                                .font(NNFont.sans(size: 12, weight: .medium, relativeTo: .caption))
                                .foregroundStyle(NNColor.accentText)
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: NNSpacing.s2) {
                    numericField(
                        title: "Calories (kcal)",
                        placeholder: hasAnyMacroInput ? Self.formatEditableNumber(expectedAtwaterCalories) : "0",
                        text: $caloriesText,
                        field: .calories
                    )
                    numericField(
                        title: "Protein (g)",
                        placeholder: "0",
                        text: $proteinText,
                        field: .protein
                    )
                }

                HStack(spacing: NNSpacing.s2) {
                    numericField(
                        title: "Carbs (g)",
                        placeholder: "0",
                        text: $carbsText,
                        field: .carbs
                    )
                    numericField(
                        title: "Fat (g)",
                        placeholder: "0",
                        text: $fatText,
                        field: .fat
                    )
                }
            }
        }
    }

    private func numericField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        field: EditorField
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .nnTextStyle(.footnote)
                .foregroundStyle(NNColor.textSecondary)
            NNTextField(placeholder, text: text, clearable: false, surface: .fill)
                .keyboardType(.decimalPad)
                .focused($focusedField, equals: field)
        }
    }

    // MARK: - Actions & Formatting

    private func saveItem() {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, canSave else { return }

        let trimmedBrand = brand.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedServing = servingLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedServing: String
        if !trimmedServing.isEmpty {
            resolvedServing = trimmedServing
        } else if let grams = parsedGrams {
            resolvedServing = NNFormatting.grams(grams)
        } else {
            resolvedServing = "1 serving"
        }

        let updated = ReviewItemDraft(
            id: existingItem?.id ?? UUID(),
            foodItemId: existingItem?.foodItemId,
            displayName: trimmedName,
            brand: trimmedBrand.isEmpty ? nil : trimmedBrand,
            servingLabel: resolvedServing,
            quantity: existingItem?.quantity ?? 1.0,
            gramWeight: parsedGrams,
            portionMultiplier: portionMultiplier,
            confidence: 1.0,
            baseNutrition: baseNutrition
        )
        onSave(updated)
    }

    private static func parseDouble(_ raw: String) -> Double? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else {
            return nil
        }
        return value
    }

    private static func formatEditableNumber(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let rounded = (value * 10.0).rounded() / 10.0
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
    }
}
