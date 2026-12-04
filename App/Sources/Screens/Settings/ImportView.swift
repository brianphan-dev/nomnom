import SwiftUI
import UIKit
import UniformTypeIdentifiers
import NomNomShared
import NomNomCore
import NomNomDesignSystem

/// Historical nutrition importer supporting lossless Nom Nom JSON archives,
/// MyFitnessPal CSV rollups, and Apple Health dietary logs.
public struct ImportView: View {
    private enum FilePickerMode: Sendable {
        case json
        case csv
    }

    private enum PendingReplaceImport: Equatable {
        case json(overlapCount: Int)
        case mfp(overlapCount: Int)

        var overlapCount: Int {
            switch self {
            case let .json(count), let .mfp(count):
                count
            }
        }
    }

    private enum ParsedFilePayload: Sendable {
        case json(DiaryJSONParseResult, ParsedImportStats)
        case csv(MyFitnessPalParseResult, ParsedImportStats)
    }

    private enum LocalImportFileError: Error, Sendable {
        case unreadableTextEncoding
    }

    private let store: NomNomAppStore
    private let onClose: () -> Void
    private let onCompleted: (ImportSummary) -> Void

    // Shared file importer & background parsing state
    @State private var showFileImporter: Bool = false
    @State private var filePickerMode: FilePickerMode = .json
    @State private var duplicatePolicy: DuplicatePolicy = .skip
    @State private var isParsingFile: Bool = false
    @State private var parsingFileName: String?
    @State private var parseTask: Task<Void, Never>?

    // Nom Nom JSON state
    @State private var loadedJSONFileName: String?
    @State private var parsedJSONResult: DiaryJSONParseResult?
    @State private var parsedJSONStats: ParsedImportStats?
    @State private var isImportingJSON: Bool = false

    // MyFitnessPal CSV state
    @State private var loadedFileName: String?
    @State private var parsedResult: MyFitnessPalParseResult?
    @State private var parsedCSVStats: ParsedImportStats?
    @State private var isImportingMFP: Bool = false

    // Apple Health state
    @State private var healthLookbackDays: Int = 30
    @State private var isImportingHealth: Bool = false

    // Confirmation, feedback & completion receipt
    @State private var pendingReplaceImport: PendingReplaceImport?
    @State private var errorTitle: String?
    @State private var errorMessage: String?
    @State private var completedSummary: ImportSummary?

    public init(
        store: NomNomAppStore,
        onClose: @escaping () -> Void,
        onCompleted: @escaping (ImportSummary) -> Void
    ) {
        self.store = store
        self.onClose = onClose
        self.onCompleted = onCompleted
    }

    private var policyOptions: [NNSegmentOption<DuplicatePolicy>] {
        [
            NNSegmentOption(value: .skip, label: "Skip duplicates"),
            NNSegmentOption(value: .replaceDate, label: "Replace date"),
            NNSegmentOption(value: .keepBoth, label: "Keep both"),
        ]
    }

    private func policyExplanation(forJSON: Bool) -> String {
        switch duplicatePolicy {
        case .skip:
            forJSON
                ? "Keep meals already in nomnom when entries match."
                : "Keep meals already in nomnom when dates and totals match."
        case .replaceDate:
            "Imported dates replace existing entries on those days."
        case .keepBoth:
            forJSON
                ? "Import every meal from the archive, even if it repeats."
                : "Import every row from the CSV, even if it repeats."
        }
    }

    private var lookbackOptions: [NNSegmentOption<Int>] {
        [
            NNSegmentOption(value: 7, label: "7 days"),
            NNSegmentOption(value: 30, label: "30 days"),
            NNSegmentOption(value: 90, label: "90 days"),
        ]
    }

    private var replaceConfirmationMessage: String {
        let count = pendingReplaceImport?.overlapCount ?? 0
        let formatted = NNFormatting.kcal(count)
        let noun = count == 1 ? "existing meal" : "existing meals"
        return "This will replace \(formatted) \(noun) on overlapping dates before importing."
    }

    public var body: some View {
        VStack(spacing: 0) {
            NNNavBar(
                title: "Import history",
                leading: {
                    NNIconButton(
                        icon: .close,
                        label: "Close",
                        variant: .filled,
                        size: 36,
                        action: onClose
                    )
                }
            )
            .padding(.top, NNSpacing.s2)

            if let summary = completedSummary {
                completionReceiptView(summary: summary)
            } else {
                mainImportScrollView
            }
        }
        .background(NNColor.bgApp.ignoresSafeArea())
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.json, .commaSeparatedText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleFileImportResult(result)
        }
        .onDisappear {
            parseTask?.cancel()
        }
        .nnDialog(
            isPresented: Binding(
                get: { pendingReplaceImport != nil },
                set: { presented in
                    if !presented {
                        pendingReplaceImport = nil
                    }
                }
            ),
            title: "Replace existing meals?",
            message: replaceConfirmationMessage,
            actions: [
                NNDialogAction(label: "Replace & import", variant: .destructive) {
                    let pending = pendingReplaceImport
                    pendingReplaceImport = nil
                    Task {
                        switch pending {
                        case .json:
                            if let parsed = parsedJSONResult {
                                await runDiaryJSONImport(parsed: parsed)
                            }
                        case .mfp:
                            if let parsed = parsedResult {
                                await runMyFitnessPalImport(parsed: parsed)
                            }
                        case nil:
                            break
                        }
                    }
                },
                NNDialogAction(label: "Cancel", variant: .secondary) {
                    pendingReplaceImport = nil
                },
            ]
        )
    }

    // MARK: - Main Import Content

    private var mainImportScrollView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NNSpacing.s5) {
                if let errorTitle, let errorMessage {
                    NNBanner(
                        tone: .info,
                        icon: .info,
                        title: errorTitle,
                        message: errorMessage
                    )
                }

                if isParsingFile {
                    parsingStatusCard
                }

                nomNomJSONSection
                myFitnessPalSection
                appleHealthSection
            }
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.top, NNSpacing.s4)
            .padding(.bottom, NNSpacing.s8)
        }
    }

    private var parsingStatusCard: some View {
        NNCard(padding: .md) {
            HStack(spacing: NNSpacing.s3) {
                ProgressView()
                    .controlSize(.small)
                    .tint(NNColor.accentText)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Reading \(parsingFileName ?? "import file")\u{2026}")
                        .nnTextStyle(.headline)
                        .foregroundStyle(NNColor.textPrimary)
                        .lineLimit(1)
                    Text("Parsing rows and preparing a preview in the background.")
                        .nnTextStyle(.footnote)
                        .foregroundStyle(NNColor.textSecondary)
                }

                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Source 1: Nom Nom JSON Archive

    private var nomNomJSONSection: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s3) {
            Text("Nom Nom JSON")
                .nnOverlineStyle()
                .padding(.horizontal, 4)

            NNCard(padding: .md) {
                VStack(alignment: .leading, spacing: NNSpacing.s3) {
                    HStack(spacing: NNSpacing.s3) {
                        NNIconView(.archiveBox, size: 18, weight: .regular, color: NNColor.textPrimary)
                            .frame(width: 36, height: 36)
                            .background(NNColor.fill1, in: Circle())

                        VStack(alignment: .leading, spacing: 2) {
                            Text(loadedJSONFileName ?? "nomnom-diary.json")
                                .nnTextStyle(.headline)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)
                            Text("Lossless archive with items, notes, and saved foods.")
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)
                        }
                    }

                    NNButton(
                        "Choose Nom Nom JSON",
                        variant: .primary,
                        size: .md,
                        icon: .archiveBox,
                        fullWidth: true
                    ) {
                        filePickerMode = .json
                        showFileImporter = true
                    }
                    .disabled(isParsingFile || isImportingJSON || isImportingMFP)
                }
            }

            if let parsedJSONResult, let parsedJSONStats {
                parsedJSONPreviewSection(parsedJSONResult, stats: parsedJSONStats)
            }
        }
    }

    private func parsedJSONPreviewSection(
        _ result: DiaryJSONParseResult,
        stats: ParsedImportStats
    ) -> some View {
        let previewMeals = Array(result.meals.prefix(4))
        let mealCountText = "\(NNFormatting.kcal(stats.mealCount)) \(stats.mealCount == 1 ? "meal" : "meals")"
        let itemCountText = "\(NNFormatting.kcal(stats.totalItemCount)) \(stats.totalItemCount == 1 ? "food item" : "food items")"
        let dayCountText = "\(NNFormatting.kcal(stats.uniqueDateCount)) \(stats.uniqueDateCount == 1 ? "day" : "days")"
        let rangeText: String = if stats.uniqueDateCount > 1 && !stats.dateRangeLabel.isEmpty {
            "\(mealCountText) \u{00B7} \(itemCountText) across \(dayCountText) (\(stats.dateRangeLabel))."
        } else if !stats.dateRangeLabel.isEmpty {
            "\(mealCountText) \u{00B7} \(itemCountText) on \(stats.dateRangeLabel)."
        } else {
            "No active meals found."
        }

        return VStack(alignment: .leading, spacing: NNSpacing.s3) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    NNBadge("Schema v\(result.manifest.schemaVersion)", tone: .positive, icon: .check)
                    NNBadge(mealCountText, tone: .positive, icon: .check)
                    NNBadge(
                        "\(NNFormatting.kcal(stats.totalItemCount)) \(stats.totalItemCount == 1 ? "item" : "items")",
                        tone: .info,
                        icon: .check
                    )
                    if !result.foodItems.isEmpty {
                        NNBadge(
                            "\(NNFormatting.kcal(result.foodItems.count)) \(result.foodItems.count == 1 ? "food" : "foods")",
                            tone: .neutral
                        )
                    }
                }
            }

            NNCard(padding: .md) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Preview")
                        .nnOverlineStyle()
                        .padding(.bottom, 8)

                    ForEach(Array(previewMeals.enumerated()), id: \.offset) { index, meal in
                        let totals = meal.totalNutrition
                        if index > 0 {
                            Rectangle()
                                .fill(NNColor.borderHairline)
                                .frame(height: 1)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(
                                    NNFormatting.metadataLine(
                                        Self.formatDateWithYear(meal.localDate),
                                        meal.mealType.displayName
                                    )
                                )
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)
                                .lineLimit(1)

                                Spacer(minLength: 4)

                                Text(NNFormatting.kcalWithUnit(totals.caloriesKcal))
                                    .nnTextStyle(.numSm)
                                    .foregroundStyle(NNColor.textPrimary)
                                    .lineLimit(1)
                            }

                            Text(meal.title)
                                .font(NNFont.sans(size: 14, weight: .medium, relativeTo: .subheadline))
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)

                            Text(
                                NNFormatting.metadataLine(
                                    "\(meal.items.count) \(meal.items.count == 1 ? "item" : "items")",
                                    NNFormatting.macroCompact(
                                        p: totals.proteinG,
                                        c: totals.carbsG,
                                        f: totals.fatG
                                    )
                                )
                            )
                            .nnTextStyle(.numSm)
                            .foregroundStyle(NNColor.textSecondary)
                            .lineLimit(1)

                            if let note = meal.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !note.isEmpty
                            {
                                HStack(alignment: .top, spacing: 6) {
                                    NNIconView(.chatText, size: 12, weight: .regular, color: NNColor.textTertiary)
                                        .padding(.top, 2)
                                    Text(note)
                                        .nnTextStyle(.footnote)
                                        .foregroundStyle(NNColor.textSecondary)
                                        .lineLimit(2)
                                }
                                .padding(.top, 2)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }

            Text(rangeText)
                .nnTextStyle(.subhead)
                .foregroundStyle(NNColor.textSecondary)
                .padding(.horizontal, 4)

            if !result.warnings.isEmpty {
                NNBanner(
                    tone: .info,
                    icon: .info,
                    title: "\(NNFormatting.kcal(result.warnings.count)) archive \(result.warnings.count == 1 ? "note" : "notes")",
                    message: result.warnings.prefix(2).joined(separator: " ")
                )
            }

            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                Text("If a meal is already here")
                    .nnOverlineStyle()
                    .padding(.horizontal, 4)

                NNSegmentedControl(
                    options: policyOptions,
                    selection: $duplicatePolicy,
                    size: .sm
                )

                Text(policyExplanation(forJSON: true))
                    .nnTextStyle(.footnote)
                    .foregroundStyle(NNColor.textSecondary)
                    .padding(.horizontal, 4)
            }

            NNButton(
                "Import \(NNFormatting.kcal(stats.mealCount)) \(stats.mealCount == 1 ? "meal" : "meals")",
                variant: .accent,
                size: .lg,
                fullWidth: true,
                loading: isImportingJSON
            ) {
                Task {
                    await requestDiaryJSONImport()
                }
            }
            .disabled(stats.mealCount == 0 || isParsingFile)
        }
    }

    // MARK: - Source 2: MyFitnessPal CSV

    private var myFitnessPalSection: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s3) {
            Text("MyFitnessPal CSV")
                .nnOverlineStyle()
                .padding(.horizontal, 4)

            NNBanner(
                tone: .info,
                icon: .info,
                title: "MyFitnessPal exports meal totals",
                message: "MyFitnessPal exports meal totals per day rather than individual ingredients."
            )

            NNCard(padding: .md) {
                VStack(alignment: .leading, spacing: NNSpacing.s3) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loadedFileName ?? "Nutrition-Summary.csv")
                            .nnTextStyle(.headline)
                            .foregroundStyle(NNColor.textPrimary)
                        #if DEBUG
                        Text("Choose an exported CSV file, or load a sample export to preview.")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                        #else
                        Text("Choose an exported MyFitnessPal CSV file to preview and import.")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                        #endif
                    }

                    HStack(spacing: NNSpacing.s2) {
                        NNButton(
                            "Choose MyFitnessPal CSV",
                            variant: .primary,
                            size: .md,
                            icon: .importHistory,
                            fullWidth: true
                        ) {
                            filePickerMode = .csv
                            showFileImporter = true
                        }
                        .disabled(isParsingFile || isImportingJSON || isImportingMFP)
                    }

                    #if DEBUG
                    NNButton(
                        "Try sample CSV",
                        variant: .secondary,
                        size: .sm,
                        fullWidth: true
                    ) {
                        loadSampleCSV()
                    }
                    .disabled(isParsingFile || isImportingJSON || isImportingMFP)
                    #endif
                }
            }

            if let parsedResult, let parsedCSVStats {
                parsedCSVPreviewSection(parsedResult, stats: parsedCSVStats)
            }
        }
    }

    private func parsedCSVPreviewSection(
        _ result: MyFitnessPalParseResult,
        stats: ParsedImportStats
    ) -> some View {
        let previewRows = Array(result.rows.prefix(4))
        let columnsToShow = result.detectedColumns.isEmpty
            ? ["Date", "Meal", "Calories", "Protein", "Carbs", "Fat"]
            : result.detectedColumns
        let mealCountText = "\(NNFormatting.kcal(stats.mealCount)) \(stats.mealCount == 1 ? "meal" : "meals")"
        let dayCountText = "\(NNFormatting.kcal(stats.uniqueDateCount)) \(stats.uniqueDateCount == 1 ? "day" : "days")"
        let rangeText: String = if stats.uniqueDateCount > 1 && !stats.dateRangeLabel.isEmpty {
            "\(mealCountText) across \(dayCountText) (\(stats.dateRangeLabel))."
        } else if !stats.dateRangeLabel.isEmpty {
            "\(mealCountText) on \(stats.dateRangeLabel)."
        } else {
            "No valid meal rows found."
        }

        return VStack(alignment: .leading, spacing: NNSpacing.s3) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(columnsToShow, id: \.self) { column in
                        NNBadge(column, tone: .positive, icon: .check)
                    }
                }
            }

            NNCard(padding: .md) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text("Date")
                            .frame(width: 78, alignment: .leading)
                        Text("Meal")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("kcal")
                            .frame(width: 44, alignment: .trailing)
                        Text("P")
                            .frame(width: 28, alignment: .trailing)
                        Text("C")
                            .frame(width: 28, alignment: .trailing)
                        Text("F")
                            .frame(width: 28, alignment: .trailing)
                    }
                    .nnOverlineStyle()
                    .padding(.bottom, 8)

                    ForEach(Array(previewRows.enumerated()), id: \.offset) { _, row in
                        Rectangle()
                            .fill(NNColor.borderHairline)
                            .frame(height: 1)

                        HStack(spacing: 6) {
                            Text(Self.formatDateWithYear(row.localDate))
                                .nnTextStyle(.numSm)
                                .foregroundStyle(NNColor.textSecondary)
                                .frame(width: 78, alignment: .leading)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)

                            Text(row.rawMealName)
                                .font(NNFont.sans(size: 13, weight: .medium, relativeTo: .footnote))
                                .foregroundStyle(NNColor.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(1)

                            Text(NNFormatting.kcal(row.nutrition.caloriesKcal))
                                .nnTextStyle(.numSm)
                                .foregroundStyle(NNColor.textPrimary)
                                .frame(width: 44, alignment: .trailing)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)

                            Text("\(Int(row.nutrition.proteinG.rounded()))")
                                .nnTextStyle(.numSm)
                                .foregroundStyle(NNColor.textSecondary)
                                .frame(width: 28, alignment: .trailing)
                                .lineLimit(1)

                            Text("\(Int(row.nutrition.carbsG.rounded()))")
                                .nnTextStyle(.numSm)
                                .foregroundStyle(NNColor.textSecondary)
                                .frame(width: 28, alignment: .trailing)
                                .lineLimit(1)

                            Text("\(Int(row.nutrition.fatG.rounded()))")
                                .nnTextStyle(.numSm)
                                .foregroundStyle(NNColor.textSecondary)
                                .frame(width: 28, alignment: .trailing)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 8)
                    }
                }
            }

            Text(rangeText)
                .nnTextStyle(.subhead)
                .foregroundStyle(NNColor.textSecondary)
                .padding(.horizontal, 4)

            if !result.warnings.isEmpty {
                NNBanner(
                    tone: .info,
                    icon: .info,
                    title: "\(NNFormatting.kcal(result.warnings.count)) row \(result.warnings.count == 1 ? "note" : "notes")",
                    message: result.warnings.prefix(2).joined(separator: " ")
                )
            }

            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                Text("If a meal is already here")
                    .nnOverlineStyle()
                    .padding(.horizontal, 4)

                NNSegmentedControl(
                    options: policyOptions,
                    selection: $duplicatePolicy,
                    size: .sm
                )

                Text(policyExplanation(forJSON: false))
                    .nnTextStyle(.footnote)
                    .foregroundStyle(NNColor.textSecondary)
                    .padding(.horizontal, 4)
            }

            NNButton(
                "Import \(NNFormatting.kcal(stats.mealCount)) \(stats.mealCount == 1 ? "meal" : "meals")",
                variant: .accent,
                size: .lg,
                fullWidth: true,
                loading: isImportingMFP
            ) {
                Task {
                    await requestMyFitnessPalImport()
                }
            }
            .disabled(stats.mealCount == 0 || isParsingFile)
        }
    }

    // MARK: - Source 3: Apple Health

    private var appleHealthSection: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s3) {
            Text("Apple Health")
                .nnOverlineStyle()
                .padding(.horizontal, 4)

            NNCard(padding: .md) {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    HStack(spacing: NNSpacing.s3) {
                        NNIconView(.appleHealth, size: 18, weight: .regular, color: NNColor.textPrimary)
                            .frame(width: 36, height: 36)
                            .background(NNColor.fill1, in: Circle())

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Read calories and macros from Health")
                                .nnTextStyle(.headline)
                                .foregroundStyle(NNColor.textPrimary)
                            Text("Entries already imported into nomnom are skipped automatically.")
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)
                        }
                    }

                    NNSegmentedControl(
                        options: lookbackOptions,
                        selection: $healthLookbackDays,
                        size: .sm
                    )

                    NNButton(
                        isImportingHealth ? "Importing\u{2026}" : "Import from Apple Health",
                        variant: .secondary,
                        size: .md,
                        icon: .appleHealth,
                        fullWidth: true,
                        loading: isImportingHealth
                    ) {
                        Task {
                            await runHealthKitImport()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Completion Receipt

    private func completionReceiptView(summary: ImportSummary) -> some View {
        var detailParts: [String?] = [
            "\(NNFormatting.kcal(summary.importedCount)) \(summary.importedCount == 1 ? "meal" : "meals") imported",
        ]
        if summary.skippedCount > 0 {
            detailParts.append("\(NNFormatting.kcal(summary.skippedCount)) skipped")
        }
        if summary.replacedCount > 0 {
            detailParts.append("\(NNFormatting.kcal(summary.replacedCount)) replaced")
        }

        return VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: NNSpacing.s3) {
                NNIconView(.checkCircle, size: 44, weight: .fill, color: NNColor.positive)

                Text("Import finished")
                    .nnTextStyle(.largeTitle)
                    .foregroundStyle(NNColor.textPrimary)

                Text(NNFormatting.metadataLine(detailParts))
                    .nnTextStyle(.callout)
                    .foregroundStyle(NNColor.textSecondary)
                    .multilineTextAlignment(.center)

                Text("Source: \(summary.source)")
                    .nnTextStyle(.footnote)
                    .foregroundStyle(NNColor.textTertiary)

                if let progress = store.syncProgressText, !progress.isEmpty {
                    NNBanner(
                        tone: .neutral,
                        icon: .sparkle,
                        title: "Syncing diary",
                        message: progress
                    )
                    .padding(.top, NNSpacing.s2)
                }
            }
            .padding(.horizontal, NNSpacing.screenMargin)

            Spacer(minLength: 0)

            NNButton("Back to Today", variant: .primary, size: .lg, fullWidth: true) {
                onCompleted(summary)
            }
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.bottom, NNSpacing.s6)
        }
    }

    // MARK: - File Loading & Off-MainActor Parsing

    private func handleFileImportResult(_ result: Result<[URL], any Error>) {
        errorTitle = nil
        errorMessage = nil

        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            let mode = filePickerMode
            let filename = url.lastPathComponent
            let diaryStore = store.store

            parseTask?.cancel()
            isParsingFile = true
            parsingFileName = filename

            parseTask = Task { @MainActor in
                defer {
                    if !Task.isCancelled {
                        isParsingFile = false
                        parsingFileName = nil
                    }
                }

                do {
                    let existingMeals = (try? await diaryStore.allMeals(includeDeleted: false)) ?? []
                    let payload: ParsedFilePayload = try await Task.detached(priority: .userInitiated) {
                        let didAccess = url.startAccessingSecurityScopedResource()
                        defer {
                            if didAccess {
                                url.stopAccessingSecurityScopedResource()
                            }
                        }

                        let rawData = try Data(contentsOf: url)
                        let existingDates = existingMeals.map(\.localDate)

                        if Self.isLikelyJSONArchive(url: url, data: rawData, fallbackMode: mode) {
                            let parsed = try DiaryJSONImporter.parse(data: rawData)
                            let totalItems = parsed.meals.reduce(0) { $0 + $1.items.count }
                            let stats = Self.computeStats(
                                dates: parsed.meals.map(\.localDate),
                                mealCount: parsed.meals.count,
                                totalItemCount: totalItems,
                                existingMealDates: existingDates
                            )
                            return .json(parsed, stats)
                        } else {
                            guard let text = String(data: rawData, encoding: .utf8)
                                ?? String(data: rawData, encoding: .isoLatin1)
                            else {
                                throw LocalImportFileError.unreadableTextEncoding
                            }
                            let parsed = try MyFitnessPalParser.parse(csv: text)
                            let stats = Self.computeStats(
                                dates: parsed.rows.map(\.localDate),
                                mealCount: parsed.rows.count,
                                totalItemCount: parsed.rows.count,
                                existingMealDates: existingDates
                            )
                            return .csv(parsed, stats)
                        }
                    }.value

                    guard !Task.isCancelled else { return }

                    switch payload {
                    case let .json(parsed, stats):
                        loadedJSONFileName = filename
                        parsedJSONResult = parsed
                        parsedJSONStats = stats
                        loadedFileName = nil
                        parsedResult = nil
                        parsedCSVStats = nil
                    case let .csv(parsed, stats):
                        loadedFileName = filename
                        parsedResult = parsed
                        parsedCSVStats = stats
                        loadedJSONFileName = nil
                        parsedJSONResult = nil
                        parsedJSONStats = nil
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    applyParseError(error)
                }
            }

        case let .failure(error):
            errorTitle = "Couldn't open file"
            errorMessage = error.localizedDescription
        }
    }

    private func applyParseError(_ error: any Error) {
        if let importError = error as? DiaryJSONImportError {
            parsedJSONResult = nil
            parsedJSONStats = nil
            switch importError {
            case .invalidJSON:
                errorTitle = "Invalid Nom Nom JSON"
                errorMessage = "This file is not a valid nomnom JSON archive."
            case let .unsupportedSchemaVersion(version):
                errorTitle = "Unsupported archive version"
                errorMessage = "Schema version \(version) is not supported. Expected \(ExportManifest.currentSchemaVersion)."
            case .emptyArchive:
                errorTitle = "Archive is empty"
                errorMessage = "This nomnom JSON archive has no active meals to import."
            }
        } else if let importError = error as? MyFitnessPalImportError {
            parsedResult = nil
            parsedCSVStats = nil
            errorTitle = "Invalid MyFitnessPal CSV"
            switch importError {
            case .emptyCSV:
                errorMessage = "This CSV file is empty."
            case let .missingRequiredColumns(missing):
                errorMessage = "Missing required columns: \(missing.joined(separator: ", "))."
            case .csvSyntaxError:
                errorMessage = "The CSV file has malformed quotes or commas."
            }
        } else if error is LocalImportFileError {
            errorTitle = "Couldn't read file"
            errorMessage = "The selected file could not be decoded as UTF-8 text."
        } else {
            errorTitle = "Couldn't open file"
            errorMessage = error.localizedDescription
        }
    }

    private nonisolated static func isLikelyJSONArchive(
        url: URL,
        data: Data,
        fallbackMode: FilePickerMode
    ) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "json" {
            return true
        }
        if ext == "csv" {
            return false
        }
        if let prefix = String(data: data.prefix(64), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           prefix.hasPrefix("{")
        {
            return true
        }
        return fallbackMode == .json
    }

    private nonisolated static func computeStats(
        dates: [String],
        mealCount: Int,
        totalItemCount: Int,
        existingMealDates: [String]
    ) -> ParsedImportStats {
        var minDate: String?
        var maxDate: String?
        var uniqueDates = Set<String>()
        uniqueDates.reserveCapacity(min(dates.count, 4096))

        for date in dates {
            uniqueDates.insert(date)
            if let currentMin = minDate {
                if date < currentMin { minDate = date }
            } else {
                minDate = date
            }
            if let currentMax = maxDate {
                if date > currentMax { maxDate = date }
            } else {
                maxDate = date
            }
        }

        let dateRangeLabel: String
        if let first = minDate, let last = maxDate {
            if first != last {
                dateRangeLabel = "\(formatDateWithYear(first)) \u{2013} \(formatDateWithYear(last))"
            } else {
                dateRangeLabel = formatDateWithYear(first)
            }
        } else {
            dateRangeLabel = ""
        }

        var overlapCount = 0
        for existingDate in existingMealDates where uniqueDates.contains(existingDate) {
            overlapCount += 1
        }

        return ParsedImportStats(
            mealCount: mealCount,
            totalItemCount: totalItemCount,
            uniqueDateCount: uniqueDates.count,
            dateRangeLabel: dateRangeLabel,
            importDates: uniqueDates,
            overlappingExistingCount: overlapCount
        )
    }

    #if DEBUG
    private func loadSampleCSV() {
        errorTitle = nil
        errorMessage = nil
        let sample = Self.makeSampleMyFitnessPalCSV(anchorDate: store.selectedDate)
        let diaryStore = store.store

        parseTask?.cancel()
        isParsingFile = true
        parsingFileName = "Sample-Nutrition-Summary.csv"

        parseTask = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    isParsingFile = false
                    parsingFileName = nil
                }
            }

            do {
                let existingMeals = (try? await diaryStore.allMeals(includeDeleted: false)) ?? []
                let (parsed, stats): (MyFitnessPalParseResult, ParsedImportStats) = try await Task.detached(priority: .userInitiated) {
                    let parsed = try MyFitnessPalParser.parse(csv: sample)
                    let stats = Self.computeStats(
                        dates: parsed.rows.map(\.localDate),
                        mealCount: parsed.rows.count,
                        totalItemCount: parsed.rows.count,
                        existingMealDates: existingMeals.map(\.localDate)
                    )
                    return (parsed, stats)
                }.value

                guard !Task.isCancelled else { return }

                loadedFileName = "Sample-Nutrition-Summary.csv"
                parsedResult = parsed
                parsedCSVStats = stats
                loadedJSONFileName = nil
                parsedJSONResult = nil
                parsedJSONStats = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorTitle = "Sample CSV error"
                errorMessage = error.localizedDescription
            }
        }
    }
    #endif

    // MARK: - Single-Pass Import Execution & Destructive Confirmation

    private func countOverlappingExistingMeals(for importDates: Set<String>) async -> Int {
        guard !importDates.isEmpty else { return 0 }
        guard let existingMeals = try? await store.store.allMeals(includeDeleted: false) else {
            return 0
        }
        return await Task.detached(priority: .userInitiated) {
            var count = 0
            for meal in existingMeals where importDates.contains(meal.localDate) {
                count += 1
            }
            return count
        }.value
    }

    private func requestDiaryJSONImport() async {
        guard let parsed = parsedJSONResult, let stats = parsedJSONStats, !isImportingJSON else { return }
        if duplicatePolicy == .replaceDate {
            let overlapCount = await countOverlappingExistingMeals(for: stats.importDates)
            if overlapCount > 0 {
                pendingReplaceImport = .json(overlapCount: overlapCount)
                return
            }
        }
        await runDiaryJSONImport(parsed: parsed)
    }

    private func runDiaryJSONImport(parsed: DiaryJSONParseResult) async {
        guard !isImportingJSON else { return }
        isImportingJSON = true
        errorTitle = nil
        errorMessage = nil
        defer { isImportingJSON = false }

        do {
            let summary = try await store.importParsedDiaryJSON(parsed, policy: duplicatePolicy)
            triggerBackgroundProtectedSyncIfNeeded()
            completedSummary = summary
        } catch {
            errorTitle = "Import failed"
            errorMessage = error.localizedDescription
        }
    }

    private func requestMyFitnessPalImport() async {
        guard let parsed = parsedResult, let stats = parsedCSVStats, !isImportingMFP else { return }
        if duplicatePolicy == .replaceDate {
            let overlapCount = await countOverlappingExistingMeals(for: stats.importDates)
            if overlapCount > 0 {
                pendingReplaceImport = .mfp(overlapCount: overlapCount)
                return
            }
        }
        await runMyFitnessPalImport(parsed: parsed)
    }

    private func runMyFitnessPalImport(parsed: MyFitnessPalParseResult) async {
        guard !isImportingMFP else { return }
        isImportingMFP = true
        errorTitle = nil
        errorMessage = nil
        defer { isImportingMFP = false }

        do {
            let summary = try await store.importParsedMyFitnessPal(parsed, policy: duplicatePolicy)
            triggerBackgroundProtectedSyncIfNeeded()
            completedSummary = summary
        } catch {
            errorTitle = "Import failed"
            errorMessage = error.localizedDescription
        }
    }

    private func runHealthKitImport() async {
        guard !isImportingHealth else { return }
        isImportingHealth = true
        errorTitle = nil
        errorMessage = nil
        defer { isImportingHealth = false }

        do {
            let summary = try await store.importFromHealthKit(days: healthLookbackDays)
            triggerBackgroundProtectedSyncIfNeeded()
            completedSummary = summary
        } catch {
            errorTitle = "Apple Health import unavailable"
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func triggerBackgroundProtectedSyncIfNeeded() {
        guard store.isSignedIn, !store.isOffline else { return }
        let appStore = store
        Task { @MainActor in
            let token = ImportBackgroundTaskToken()
            token.begin(name: "nomnom.importSync")
            defer {
                token.end()
            }
            _ = try? await appStore.syncNow()
        }
    }

    // MARK: - Formatting & Debug Sample CSV

    private nonisolated static func formatDateWithYear(_ localDate: String) -> String {
        let parts = localDate.split(separator: "-")
        guard parts.count == 3,
              let yearNum = Int(parts[0]),
              let monthNum = Int(parts[1]),
              let dayNum = Int(parts[2]),
              (1...12).contains(monthNum)
        else {
            return localDate
        }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(months[monthNum - 1]) \(dayNum), \(yearNum)"
    }

    #if DEBUG
    private static func makeSampleMyFitnessPalCSV(anchorDate: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: anchorDate) ?? anchorDate
        let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: anchorDate) ?? anchorDate

        let d1 = NomNomAppStore.localDateString(for: yesterday)
        let d2 = NomNomAppStore.localDateString(for: twoDaysAgo)

        return """
        Date,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g),Fiber (g),Sodium (mg),Note
        \(d1),Breakfast,412,14,48,22,7,320,Overnight oats and berries
        \(d1),Lunch,688,28,62,41,9,780,Salmon rice bowl
        \(d1),Dinner,734,27,70,46,8,690,Grilled chicken thigh plate
        \(d1),Snacks,190,8,24,6,3,110,Almonds and flat white
        \(d2),Breakfast,385,12,44,24,6,290,Greek yogurt and toast
        \(d2),Lunch,640,22,68,39,8,640,Turkey avocado wrap
        """
    }
    #endif
}

// MARK: - Supporting Types

private struct ParsedImportStats: Sendable, Equatable {
    let mealCount: Int
    let totalItemCount: Int
    let uniqueDateCount: Int
    let dateRangeLabel: String
    let importDates: Set<String>
    let overlappingExistingCount: Int
}

@MainActor
private final class ImportBackgroundTaskToken {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    func begin(name: String) {
        let application = UIApplication.shared
        identifier = application.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        let taskId = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(taskId)
    }
}
