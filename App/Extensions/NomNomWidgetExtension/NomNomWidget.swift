import Foundation
import SwiftUI
import WidgetKit

// MARK: - Configuration & Shared Data Contract

private enum NomNomWidgetConfig {
    static let appGroupSuiteName = "group.dev.brianphan.nomnom"
    static let summaryStorageKey = "dev.brianphan.nomnom.quickSummarySnapshot"
    static let defaultTargetKcal = 2100
    static let defaultTargetProteinG = 150
    static let defaultTargetCarbsG = 215
    static let defaultTargetFatG = 70
    static let widgetKind = "dev.brianphan.nomnom.daily-summary-widget"

    static let logMealURL: URL = {
        var components = URLComponents()
        components.scheme = "nomnom"
        components.host = "log-meal"
        return components.url ?? URL(fileURLWithPath: "/")
    }()
}

struct WidgetSummarySnapshot: Codable, Sendable {
    let kcal: Int
    let targetKcal: Int
    let proteinG: Int
    let carbsG: Int
    let fatG: Int
    let targetProteinG: Int?
    let targetCarbsG: Int?
    let targetFatG: Int?
    let mealCount: Int
    let localDate: String
    let updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case kcal
        case targetKcal
        case proteinG
        case carbsG
        case fatG
        case targetProteinG
        case targetCarbsG
        case targetFatG
        case mealCount
        case localDate
        case updatedAt
    }

    init(
        kcal: Int,
        targetKcal: Int,
        proteinG: Int,
        carbsG: Int,
        fatG: Int,
        targetProteinG: Int? = nil,
        targetCarbsG: Int? = nil,
        targetFatG: Int? = nil,
        mealCount: Int,
        localDate: String,
        updatedAt: Date
    ) {
        self.kcal = kcal
        self.targetKcal = targetKcal
        self.proteinG = proteinG
        self.carbsG = carbsG
        self.fatG = fatG
        self.targetProteinG = targetProteinG
        self.targetCarbsG = targetCarbsG
        self.targetFatG = targetFatG
        self.mealCount = mealCount
        self.localDate = localDate
        self.updatedAt = updatedAt
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kcal = try container.decode(Int.self, forKey: .kcal)
        self.targetKcal = try container.decode(Int.self, forKey: .targetKcal)
        self.proteinG = try container.decode(Int.self, forKey: .proteinG)
        self.carbsG = try container.decode(Int.self, forKey: .carbsG)
        self.fatG = try container.decode(Int.self, forKey: .fatG)
        self.targetProteinG = try container.decodeIfPresent(Int.self, forKey: .targetProteinG)
        self.targetCarbsG = try container.decodeIfPresent(Int.self, forKey: .targetCarbsG)
        self.targetFatG = try container.decodeIfPresent(Int.self, forKey: .targetFatG)
        self.mealCount = try container.decode(Int.self, forKey: .mealCount)
        self.localDate = try container.decode(String.self, forKey: .localDate)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

private enum WidgetSummaryLoader {
    static func loadRawSnapshot() -> WidgetSummarySnapshot? {
        guard let sharedDefaults = UserDefaults(suiteName: NomNomWidgetConfig.appGroupSuiteName),
              let data = sharedDefaults.data(forKey: NomNomWidgetConfig.summaryStorageKey)
        else {
            return nil
        }
        return decodeSnapshot(from: data)
    }

    static func loadEntry(for now: Date, timeZone: TimeZone = .current) -> NomNomTimelineEntry {
        guard let snapshot = loadRawSnapshot() else {
            return NomNomTimelineEntry(
                date: now,
                kcal: 0,
                targetKcal: NomNomWidgetConfig.defaultTargetKcal,
                proteinG: 0,
                carbsG: 0,
                fatG: 0,
                targetProteinG: nil,
                targetCarbsG: nil,
                targetFatG: nil,
                mealCount: 0
            )
        }

        let resolvedTarget = snapshot.targetKcal > 0
            ? snapshot.targetKcal
            : NomNomWidgetConfig.defaultTargetKcal
        let resolvedTargetProtein = snapshot.targetProteinG.flatMap { $0 > 0 ? $0 : nil }
        let resolvedTargetCarbs = snapshot.targetCarbsG.flatMap { $0 > 0 ? $0 : nil }
        let resolvedTargetFat = snapshot.targetFatG.flatMap { $0 > 0 ? $0 : nil }
        let today = localDateString(for: now, timeZone: timeZone)

        if snapshot.localDate == today {
            return NomNomTimelineEntry(
                date: now,
                kcal: max(snapshot.kcal, 0),
                targetKcal: resolvedTarget,
                proteinG: max(snapshot.proteinG, 0),
                carbsG: max(snapshot.carbsG, 0),
                fatG: max(snapshot.fatG, 0),
                targetProteinG: resolvedTargetProtein,
                targetCarbsG: resolvedTargetCarbs,
                targetFatG: resolvedTargetFat,
                mealCount: max(snapshot.mealCount, 0)
            )
        }

        return NomNomTimelineEntry(
            date: now,
            kcal: 0,
            targetKcal: resolvedTarget,
            proteinG: 0,
            carbsG: 0,
            fatG: 0,
            targetProteinG: resolvedTargetProtein,
            targetCarbsG: resolvedTargetCarbs,
            targetFatG: resolvedTargetFat,
            mealCount: 0
        )
    }

    static func decodeSnapshot(from data: Data) -> WidgetSummarySnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()

            if let isoString = try? container.decode(String.self) {
                let fractionalFormatter = ISO8601DateFormatter()
                fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = fractionalFormatter.date(from: isoString) {
                    return date
                }

                let plainFormatter = ISO8601DateFormatter()
                plainFormatter.formatOptions = [.withInternetDateTime]
                if let date = plainFormatter.date(from: isoString) {
                    return date
                }

                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unrecognized ISO-8601 date string."
                )
            }

            if let numericTimestamp = try? container.decode(Double.self) {
                // Support Unix epoch timestamps as well as Swift ReferenceDate numeric timestamps.
                if numericTimestamp >= 1_000_000_000 {
                    return Date(timeIntervalSince1970: numericTimestamp)
                } else {
                    return Date(timeIntervalSinceReferenceDate: numericTimestamp)
                }
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported date value in summary snapshot."
            )
        }

        return try? decoder.decode(WidgetSummarySnapshot.self, from: data)
    }

    static func localDateString(for date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

// MARK: - Timeline Entry & Provider

struct NomNomTimelineEntry: TimelineEntry, Sendable {
    let date: Date
    let kcal: Int
    let targetKcal: Int
    let proteinG: Int
    let carbsG: Int
    let fatG: Int
    let targetProteinG: Int?
    let targetCarbsG: Int?
    let targetFatG: Int?
    let mealCount: Int

    static func sample(date: Date = Date()) -> NomNomTimelineEntry {
        NomNomTimelineEntry(
            date: date,
            kcal: 1420,
            targetKcal: NomNomWidgetConfig.defaultTargetKcal,
            proteinG: 98,
            carbsG: 142,
            fatG: 46,
            targetProteinG: NomNomWidgetConfig.defaultTargetProteinG,
            targetCarbsG: NomNomWidgetConfig.defaultTargetCarbsG,
            targetFatG: NomNomWidgetConfig.defaultTargetFatG,
            mealCount: 2
        )
    }

    var clampedProgress: Double {
        guard targetKcal > 0 else { return 0 }
        return min(max(Double(kcal) / Double(targetKcal), 0), 1)
    }

    var formattedKcal: String {
        kcal.formatted(.number.grouping(.automatic))
    }

    var formattedTargetKcal: String {
        targetKcal.formatted(.number.grouping(.automatic))
    }

    var compactKcalLabel: String {
        if kcal >= 10_000 {
            return "\(kcal / 1000)k"
        } else if kcal >= 1000 {
            let thousands = Double(kcal) / 1000.0
            return String(format: "%.1fk", thousands)
        } else {
            return "\(kcal)"
        }
    }

    var mealCountLabel: String {
        mealCount == 1 ? "1 meal" : "\(mealCount) meals"
    }

    private var proportionalTargetScale: Double {
        guard targetKcal > 0 else { return 1.0 }
        return Double(targetKcal) / Double(NomNomWidgetConfig.defaultTargetKcal)
    }

    // Use explicit macro targets when supplied by the app, otherwise scale default targets (150 / 215 / 70) by targetKcal.
    var proteinProgress: Double {
        let ref: Double = if let targetProteinG, targetProteinG > 0 {
            Double(targetProteinG)
        } else {
            max(Double(NomNomWidgetConfig.defaultTargetProteinG) * proportionalTargetScale, 1)
        }
        return min(max(Double(proteinG) / ref, 0), 1)
    }

    var carbsProgress: Double {
        let ref: Double = if let targetCarbsG, targetCarbsG > 0 {
            Double(targetCarbsG)
        } else {
            max(Double(NomNomWidgetConfig.defaultTargetCarbsG) * proportionalTargetScale, 1)
        }
        return min(max(Double(carbsG) / ref, 0), 1)
    }

    var fatProgress: Double {
        let ref: Double = if let targetFatG, targetFatG > 0 {
            Double(targetFatG)
        } else {
            max(Double(NomNomWidgetConfig.defaultTargetFatG) * proportionalTargetScale, 1)
        }
        return min(max(Double(fatG) / ref, 0), 1)
    }
}

struct NomNomTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> NomNomTimelineEntry {
        .sample()
    }

    func getSnapshot(in context: Context, completion: @escaping (NomNomTimelineEntry) -> Void) {
        let now = Date()
        if context.isPreview, WidgetSummaryLoader.loadRawSnapshot() == nil {
            completion(.sample(date: now))
        } else {
            completion(WidgetSummaryLoader.loadEntry(for: now))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NomNomTimelineEntry>) -> Void) {
        let now = Date()
        let currentEntry = WidgetSummaryLoader.loadEntry(for: now)

        var calendar = Calendar.current
        calendar.timeZone = .current
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday)
            ?? startOfToday.addingTimeInterval(86_400)
        let midnightPlusOneMinute = startOfTomorrow.addingTimeInterval(60)
        let thirtyMinutesLater = now.addingTimeInterval(30 * 60)

        let rolloverEntry = NomNomTimelineEntry(
            date: midnightPlusOneMinute,
            kcal: 0,
            targetKcal: currentEntry.targetKcal,
            proteinG: 0,
            carbsG: 0,
            fatG: 0,
            targetProteinG: currentEntry.targetProteinG,
            targetCarbsG: currentEntry.targetCarbsG,
            targetFatG: currentEntry.targetFatG,
            mealCount: 0
        )

        let nextRefreshDate = min(thirtyMinutesLater, midnightPlusOneMinute)
        let timeline = Timeline(
            entries: [currentEntry, rolloverEntry],
            policy: .after(nextRefreshDate)
        )
        completion(timeline)
    }
}

// MARK: - Palette

private struct WidgetPalette {
    let colorScheme: ColorScheme

    var background: Color {
        colorScheme == .dark
            ? Color(red: 0.067, green: 0.075, blue: 0.090) // #111317
            : Color(red: 0.980, green: 0.976, blue: 0.969) // #FAF9F7
    }

    var primaryText: Color {
        colorScheme == .dark
            ? Color(red: 0.961, green: 0.957, blue: 0.949)
            : Color(red: 0.047, green: 0.051, blue: 0.063) // #0C0D10
    }

    var secondaryText: Color {
        colorScheme == .dark
            ? Color(red: 0.620, green: 0.639, blue: 0.678)
            : Color(red: 0.396, green: 0.412, blue: 0.443)
    }

    var hairline: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.10)
            : Color.black.opacity(0.08)
    }

    var track: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.12)
            : Color.black.opacity(0.08)
    }

    // Brand persimmon (#F16127) with dark ink (#0C0D10) for foreground text on filled buttons.
    var accent: Color {
        Color(red: 0.945, green: 0.380, blue: 0.153) // #F16127
    }

    var onAccent: Color {
        Color(red: 0.047, green: 0.051, blue: 0.063) // #0C0D10
    }

    // Muted botanical macro hues
    var protein: Color {
        Color(red: 0.494, green: 0.631, blue: 0.447) // #7EA172
    }

    var carbs: Color {
        Color(red: 0.788, green: 0.635, blue: 0.357) // #C9A25B
    }

    var fat: Color {
        Color(red: 0.784, green: 0.427, blue: 0.318) // #C86D51
    }
}

// MARK: - Reusable Progress Bar

private struct SlimProgressBar: View {
    let progress: Double
    let fillColor: Color
    let trackColor: Color
    let height: CGFloat

    var body: some View {
        GeometryReader { geometry in
            let clamped = min(max(progress, 0), 1)
            let fillWidth = clamped > 0 ? max(geometry.size.width * clamped, height) : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackColor)
                if fillWidth > 0 {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: min(fillWidth, geometry.size.width))
                }
            }
        }
        .frame(height: height)
    }
}

// MARK: - Widget Family Views

private struct SmallWidgetView: View {
    let entry: NomNomTimelineEntry
    let palette: WidgetPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("nomnom")
                .font(.system(size: 12, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(palette.secondaryText)

            Spacer(minLength: 4)

            Text(entry.formattedKcal)
                .font(.system(size: 32, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.72)

            Text("of \(entry.formattedTargetKcal) kcal")
                .font(.system(size: 12, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)

            Spacer(minLength: 8)

            SlimProgressBar(
                progress: entry.clampedProgress,
                fillColor: palette.accent,
                trackColor: palette.track,
                height: 5
            )

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                macroChip(label: "P", grams: entry.proteinG, dotColor: palette.protein)
                Text("\u{00B7}")
                    .foregroundStyle(palette.secondaryText.opacity(0.6))
                macroChip(label: "C", grams: entry.carbsG, dotColor: palette.carbs)
                Text("\u{00B7}")
                    .foregroundStyle(palette.secondaryText.opacity(0.6))
                macroChip(label: "F", grams: entry.fatG, dotColor: palette.fat)
            }
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(NomNomWidgetConfig.logMealURL)
    }

    private func macroChip(label: String, grams: Int, dotColor: Color) -> some View {
        HStack(spacing: 2.5) {
            Circle()
                .fill(dotColor)
                .frame(width: 5, height: 5)
            Text("\(label)\(grams)")
                .foregroundStyle(palette.secondaryText)
        }
    }
}

private struct MediumWidgetView: View {
    let entry: NomNomTimelineEntry
    let palette: WidgetPalette

    var body: some View {
        HStack(spacing: 14) {
            // Left column: brand, calories, progress, meal count
            VStack(alignment: .leading, spacing: 0) {
                Text("nomnom")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(palette.secondaryText)

                Spacer(minLength: 4)

                Text(entry.formattedKcal)
                    .font(.system(size: 34, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)

                Text("of \(entry.formattedTargetKcal) kcal")
                    .font(.system(size: 12, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)

                Spacer(minLength: 8)

                SlimProgressBar(
                    progress: entry.clampedProgress,
                    fillColor: palette.accent,
                    trackColor: palette.track,
                    height: 5
                )

                Spacer(minLength: 7)

                Text(entry.mealCountLabel)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            Rectangle()
                .fill(palette.hairline)
                .frame(width: 1)
                .padding(.vertical, 2)

            // Right column: P / C / F rows + persimmon quick-log CTA
            VStack(alignment: .leading, spacing: 7) {
                macroRow(
                    label: "Protein",
                    grams: entry.proteinG,
                    progress: entry.proteinProgress,
                    color: palette.protein
                )
                macroRow(
                    label: "Carbs",
                    grams: entry.carbsG,
                    progress: entry.carbsProgress,
                    color: palette.carbs
                )
                macroRow(
                    label: "Fat",
                    grams: entry.fatG,
                    progress: entry.fatProgress,
                    color: palette.fat
                )

                Spacer(minLength: 2)

                Link(destination: NomNomWidgetConfig.logMealURL) {
                    Text("+ Log meal")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(palette.accent, in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .widgetURL(NomNomWidgetConfig.logMealURL)
    }

    private func macroRow(label: String, grams: Int, progress: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 4)
                Text("\(grams)g")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.primaryText)
            }
            SlimProgressBar(
                progress: progress,
                fillColor: color,
                trackColor: palette.track,
                height: 4
            )
        }
    }
}

private struct CircularAccessoryView: View {
    let entry: NomNomTimelineEntry

    var body: some View {
        Gauge(value: entry.clampedProgress, in: 0...1) {
            Text("kcal")
        } currentValueLabel: {
            Text(entry.compactKcalLabel)
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .minimumScaleFactor(0.65)
                .lineLimit(1)
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .widgetURL(NomNomWidgetConfig.logMealURL)
    }
}

private struct RectangularAccessoryView: View {
    let entry: NomNomTimelineEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("nomnom")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Text("\(entry.formattedKcal) / \(entry.formattedTargetKcal) kcal")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text("P\(entry.proteinG) \u{00B7} C\(entry.carbsG) \u{00B7} F\(entry.fatG)")
                .font(.system(size: 11, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Gauge(value: entry.clampedProgress, in: 0...1) {
                EmptyView()
            }
            .gaugeStyle(.accessoryLinearCapacity)
            .padding(.top, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(NomNomWidgetConfig.logMealURL)
    }
}

// MARK: - Root Entry View

struct NomNomWidgetEntryView: View {
    let entry: NomNomTimelineEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = WidgetPalette(colorScheme: colorScheme)

        Group {
            switch family {
            case .systemSmall:
                SmallWidgetView(entry: entry, palette: palette)
            case .systemMedium:
                MediumWidgetView(entry: entry, palette: palette)
            case .accessoryCircular:
                CircularAccessoryView(entry: entry)
            case .accessoryRectangular:
                RectangularAccessoryView(entry: entry)
            default:
                SmallWidgetView(entry: entry, palette: palette)
            }
        }
        .containerBackground(for: .widget) {
            switch family {
            case .accessoryCircular, .accessoryRectangular:
                Color.clear
            default:
                palette.background
            }
        }
    }
}

// MARK: - Widget & Bundle Declaration

struct NomNomDailyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: NomNomWidgetConfig.widgetKind,
            provider: NomNomTimelineProvider()
        ) { entry in
            NomNomWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("nomnom")
        .description("Today's calories and macros at a glance.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryCircular,
            .accessoryRectangular,
        ])
    }
}

@main
struct NomNomWidgetBundle: WidgetBundle {
    var body: some Widget {
        NomNomDailyWidget()
    }
}
