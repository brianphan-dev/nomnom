import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - NNMealPhoto Thumbnail Cache

#if canImport(UIKit)
private typealias NNMealPhotoPlatformImage = UIImage
#elseif canImport(AppKit)
private typealias NNMealPhotoPlatformImage = NSImage
#endif

private final class NNMealPhotoThumbnailCache: @unchecked Sendable {
    static let shared = NNMealPhotoThumbnailCache()

    #if canImport(UIKit)
    private let cache = NSCache<NSString, UIImage>()
    #elseif canImport(AppKit)
    private let cache = NSCache<NSString, NSImage>()
    #endif

    private init() {
        #if canImport(UIKit) || canImport(AppKit)
        cache.countLimit = 120
        cache.totalCostLimit = 32 * 1024 * 1024
        #endif
    }

    #if canImport(UIKit) || canImport(AppKit)
    func image(forKey key: String) -> NNMealPhotoPlatformImage? {
        cache.object(forKey: key as NSString)
    }

    func setImage(_ image: NNMealPhotoPlatformImage, forKey key: String, cost: Int) {
        cache.setObject(image, forKey: key as NSString, cost: max(cost, 1))
    }
    #endif

    /// O(1) sampled FNV-1a 64-bit cache key combining byte count, sampled content hash, and target pixel size.
    static func cacheKey(for data: Data, maxPixelSize: Int) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211

        data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            if count <= 256 {
                for idx in 0..<count {
                    hash ^= UInt64(bytes[idx])
                    hash &*= prime
                }
            } else {
                let sampleLength = 64
                let middleStart = (count - sampleLength) / 2
                let tailStart = count - sampleLength
                for idx in 0..<sampleLength {
                    hash ^= UInt64(bytes[idx])
                    hash &*= prime
                }
                for idx in middleStart..<(middleStart + sampleLength) {
                    hash ^= UInt64(bytes[idx])
                    hash &*= prime
                }
                for idx in tailStart..<count {
                    hash ^= UInt64(bytes[idx])
                    hash &*= prime
                }
            }
        }

        return "\(data.count)-\(String(hash, radix: 16))-\(maxPixelSize)"
    }

    /// Downsamples image data off the main actor using ImageIO without ever decoding the full-resolution bitmap.
    static func decodeThumbnailCGImage(from data: Data, maxPixelSize: Int) -> CGImage? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                return nil
            }
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 64),
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
        }
    }
}

// MARK: - NNMealPhoto

/// Background tone for `NNMealPhoto` placeholder stripes (`.light` on cards, `.dark` over camera viewfinder).
public enum NNMealPhotoTone: Sendable, Hashable {
    case light
    case dark
}

/// Meal photo display or 135° striped mono placeholder matching `design-system/components/nutrition/MealPhoto.jsx`.
public struct NNMealPhoto: View {
    public let imageData: Data?
    public let cgImage: CGImage?
    public let size: CGFloat?
    public let cornerRadius: CGFloat
    public let label: String?
    public let tone: NNMealPhotoTone
    public let dashedBorder: Bool
    public let accessibilityLabel: String

    #if canImport(UIKit) || canImport(AppKit)
    @State private var loadedImage: NNMealPhotoPlatformImage?
    @State private var loadedKey: String?
    @State private var failedKey: String?
    #endif

    public init(
        imageData: Data? = nil,
        cgImage: CGImage? = nil,
        size: CGFloat? = 56,
        cornerRadius: CGFloat = NNRadius.thumb,
        label: String? = nil,
        tone: NNMealPhotoTone = .light,
        dashedBorder: Bool = false,
        accessibilityLabel: String? = nil
    ) {
        self.imageData = imageData
        self.cgImage = cgImage
        self.size = size
        self.cornerRadius = cornerRadius
        self.label = label
        self.tone = tone
        self.dashedBorder = dashedBorder
        self.accessibilityLabel = accessibilityLabel ?? label ?? "Meal photo"
    }

    private var targetMaxPixelSize: Int {
        Int(max(size ?? 320, 84) * 3)
    }

    private var currentCacheKey: String? {
        guard cgImage == nil, let imageData, !imageData.isEmpty else { return nil }
        return NNMealPhotoThumbnailCache.cacheKey(for: imageData, maxPixelSize: targetMaxPixelSize)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let iconDimension: CGFloat = {
            let reference = size ?? 96
            return min(32, max(18, (reference * 0.36).rounded()))
        }()
        let cacheKey = currentCacheKey

        ZStack {
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .scaledToFill()
            } else if let cacheKey {
                if let resolved = resolvedImage(for: cacheKey) {
                    resolved
                        .resizable()
                        .scaledToFill()
                } else if isFailedDecode(for: cacheKey) {
                    stripedPlaceholderContent(iconDimension: iconDimension)
                } else {
                    loadingSurface
                }
            } else {
                stripedPlaceholderContent(iconDimension: iconDimension)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay {
            if dashedBorder {
                shape
                    .inset(by: 0.75)
                    .stroke(
                        NNColor.borderStrong,
                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                    )
            }
        }
        .task(id: cacheKey) {
            await decodeThumbnailIfNeeded(for: cacheKey)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isImage)
    }

    private var loadingSurface: Color {
        tone == .dark ? NNColor.viewfinder : NNColor.fill1
    }

    private var placeholderForeground: Color {
        tone == .dark ? Color.white.opacity(0.6) : NNColor.textTertiary
    }

    @ViewBuilder
    private func stripedPlaceholderContent(iconDimension: CGFloat) -> some View {
        placeholderStripes
        VStack(spacing: 6) {
            NNIconView(.image, size: iconDimension, weight: .regular, color: placeholderForeground)
            if let label, !label.isEmpty {
                Text(label)
                    .nnTextStyle(.overline)
                    .foregroundStyle(placeholderForeground)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var placeholderStripes: some View {
        ZStack {
            if tone == .dark {
                NNColor.viewfinder
            } else {
                NNColor.fill1
            }

            Canvas { context, canvasSize in
                let stripePeriod: CGFloat = 9.0
                let strokeColor: Color = tone == .dark ? Color.white.opacity(0.09) : NNColor.fill2
                let maxExtent = canvasSize.width + canvasSize.height
                var offset: CGFloat = -canvasSize.height
                while offset <= maxExtent {
                    var path = Path()
                    path.move(to: CGPoint(x: offset, y: 0))
                    path.addLine(to: CGPoint(x: offset + canvasSize.height, y: canvasSize.height))
                    context.stroke(path, with: .color(strokeColor), lineWidth: 1.0)
                    offset += stripePeriod
                }
            }
        }
    }

    private func resolvedImage(for key: String) -> Image? {
        #if canImport(UIKit)
        if loadedKey == key, let loadedImage {
            return Image(uiImage: loadedImage)
        }
        if let cached = NNMealPhotoThumbnailCache.shared.image(forKey: key) {
            return Image(uiImage: cached)
        }
        return nil
        #elseif canImport(AppKit)
        if loadedKey == key, let loadedImage {
            return Image(nsImage: loadedImage)
        }
        if let cached = NNMealPhotoThumbnailCache.shared.image(forKey: key) {
            return Image(nsImage: cached)
        }
        return nil
        #else
        return nil
        #endif
    }

    private func isFailedDecode(for key: String) -> Bool {
        #if canImport(UIKit) || canImport(AppKit)
        failedKey == key
        #else
        true
        #endif
    }

    @MainActor
    private func decodeThumbnailIfNeeded(for key: String?) async {
        #if canImport(UIKit) || canImport(AppKit)
        guard cgImage == nil, let key, let data = imageData, !data.isEmpty else { return }

        if let cached = NNMealPhotoThumbnailCache.shared.image(forKey: key) {
            loadedImage = cached
            loadedKey = key
            failedKey = nil
            return
        }

        let maxPixelSize = targetMaxPixelSize
        let decodedCG = await Task.detached(priority: .userInitiated) {
            NNMealPhotoThumbnailCache.decodeThumbnailCGImage(from: data, maxPixelSize: maxPixelSize)
        }.value

        guard !Task.isCancelled else { return }

        if let decodedCG {
            #if canImport(UIKit)
            let platformImage = UIImage(cgImage: decodedCG)
            #elseif canImport(AppKit)
            let platformImage = NSImage(
                cgImage: decodedCG,
                size: NSSize(width: decodedCG.width, height: decodedCG.height)
            )
            #endif
            let cost = decodedCG.bytesPerRow * decodedCG.height
            NNMealPhotoThumbnailCache.shared.setImage(platformImage, forKey: key, cost: cost)
            loadedImage = platformImage
            loadedKey = key
            failedKey = nil
        } else {
            loadedImage = nil
            loadedKey = nil
            failedKey = key
        }
        #endif
    }
}

// MARK: - NNMacroLine

/// Text size presets for compact inline macro lines.
public enum NNMacroLineSize: Sendable, Hashable {
    case sm
    case md

    public var fontSize: CGFloat {
        self == .md ? 15 : 13
    }

    public var gap: CGFloat {
        self == .md ? 14 : 10
    }
}

/// Inline colored-letter macro summary (`P38 C58 F24`) matching `design-system/components/nutrition/MacroLine.jsx`.
public struct NNMacroLine: View {
    public let protein: Double?
    public let carbs: Double?
    public let fat: Double?
    public let size: NNMacroLineSize

    public init(
        protein: Double?,
        carbs: Double?,
        fat: Double?,
        size: NNMacroLineSize = .sm
    ) {
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
        self.size = size
    }

    public var body: some View {
        HStack(spacing: size.gap) {
            macroItem(letter: "P", value: protein, color: NNColor.macroProteinText)
            macroItem(letter: "C", value: carbs, color: NNColor.macroCarbsText)
            macroItem(letter: "F", value: fat, color: NNColor.macroFatText)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Protein \(formattedValue(protein)), Carbs \(formattedValue(carbs)), Fat \(formattedValue(fat))"
        )
    }

    private func macroItem(letter: String, value: Double?, color: Color) -> some View {
        HStack(spacing: 3) {
            Text(letter)
                .font(NNFont.mono(size: size.fontSize, weight: .semibold, relativeTo: .footnote))
                .foregroundStyle(color)
            Text(formattedValue(value))
                .font(NNFont.mono(size: size.fontSize, weight: .medium, relativeTo: .footnote))
                .tracking(-0.02 * size.fontSize)
                .foregroundStyle(NNColor.textPrimary)
        }
        .lineLimit(1)
    }

    private func formattedValue(_ value: Double?) -> String {
        guard let value else { return "–" }
        return String(Int(value.rounded()))
    }
}

// MARK: - NNMacroBar

/// Macronutrient category mapping label and color token (Protein=blueberry, Carbs=matcha, Fat=plum).
public enum NNMacroKind: String, Sendable, Hashable, CaseIterable {
    case protein
    case carbs
    case fat

    public var defaultLabel: String {
        switch self {
        case .protein: "Protein"
        case .carbs: "Carbs"
        case .fat: "Fat"
        }
    }

    public var progressTone: NNProgressTone {
        switch self {
        case .protein: .protein
        case .carbs: .carbs
        case .fat: .fat
        }
    }
}

/// Macro label + tabular gram count + progress bar matching `design-system/components/nutrition/MacroBar.jsx`.
public struct NNMacroBar: View {
    public let macro: NNMacroKind
    public let value: Double
    public let target: Double?
    public let label: String?
    public let compact: Bool

    public init(
        macro: NNMacroKind,
        value: Double,
        target: Double? = nil,
        label: String? = nil,
        compact: Bool = false
    ) {
        self.macro = macro
        self.value = value
        self.target = target
        self.label = label
        self.compact = compact
    }

    private var resolvedLabel: String {
        label ?? macro.defaultLabel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if compact {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(resolvedLabel)
                        .nnTextStyle(.footnote)
                        .foregroundStyle(NNColor.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    valueText(compact: true)
                        .lineLimit(1)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(resolvedLabel)
                        .nnTextStyle(.footnote)
                        .foregroundStyle(NNColor.textSecondary)
                        .lineLimit(1)
                    valueText(compact: false)
                        .lineLimit(1)
                }
            }

            NNProgressBar(
                value: value,
                max: target ?? (value > 0 ? value : 1),
                tone: macro.progressTone,
                height: 6,
                label: resolvedLabel
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func valueText(compact: Bool) -> Text {
        let primary = Text(String(Int(value.rounded())))
            .font(compact ? NNFont.numSm : NNFont.numMd)
            .foregroundStyle(NNColor.textPrimary)

        let suffixString: String = if let target, target > 0 {
            "/\(Int(target.rounded()))g"
        } else {
            "g"
        }

        let suffix = Text(suffixString)
            .font(NNFont.mono(size: 12, weight: .regular, relativeTo: .caption))
            .foregroundStyle(NNColor.textTertiary)

        return primary + suffix
    }
}

// MARK: - NNDailySummary

/// Micronutrient row rendered inside the expandable daily summary drawer.
public struct NNMicroValue: Identifiable, Sendable, Hashable {
    public let id: String
    public let label: String
    public let value: String

    public init(id: String? = nil, label: String, value: String) {
        self.id = id ?? label
        self.label = label
        self.value = value
    }
}

/// Macro progress pair passed into `NNDailySummary`.
public struct NNMacroProgress: Sendable, Hashable {
    public let value: Double
    public let target: Double?

    public init(value: Double, target: Double? = nil) {
        self.value = value
        self.target = target
    }
}

/// Today's calorie and macro card matching `design-system/components/nutrition/DailySummary.jsx`.
///
/// Going over target is calm and neutral (`"140 over"`). Nothing ever turns red.
/// Pass `compact: true` on iPhone Duo Folded (5.4").
public struct NNDailySummary: View {
    public let kcal: Double
    public let target: Double
    public let protein: NNMacroProgress
    public let carbs: NNMacroProgress
    public let fat: NNMacroProgress
    public let micros: [NNMicroValue]
    public let compact: Bool

    @State private var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        kcal: Double,
        target: Double = 2000,
        protein: NNMacroProgress,
        carbs: NNMacroProgress,
        fat: NNMacroProgress,
        micros: [NNMicroValue] = [],
        defaultExpanded: Bool = false,
        compact: Bool = false
    ) {
        self.kcal = kcal
        self.target = target
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
        self.micros = micros
        self.compact = compact
        self._isExpanded = State(initialValue: defaultExpanded)
    }

    public var body: some View {
        let remaining = NNFormatting.remainingParts(consumed: kcal, target: target)
        let heroSize: CGFloat = compact ? 40 : 56

        NNCard(padding: compact ? .md : .lg) {
            VStack(alignment: .leading, spacing: compact ? 10 : 14) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(NNFormatting.kcal(kcal))
                            .font(NNFont.mono(size: heroSize, weight: .medium, relativeTo: .largeTitle))
                            .tracking(-0.05 * heroSize)
                            .foregroundStyle(NNColor.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)

                        if !compact {
                            Text("of \(NNFormatting.kcalWithUnit(target))")
                                .nnTextStyle(.subhead)
                                .foregroundStyle(NNColor.textSecondary)
                        }
                    }

                    Spacer(minLength: 8)

                    (
                        Text(remaining.amount)
                            .font(NNFont.mono(size: 15, weight: .medium, relativeTo: .subheadline))
                            .tracking(-0.02 * 15)
                            .foregroundStyle(NNColor.textPrimary)
                        +
                        Text(remaining.suffix)
                            .font(NNFont.subhead)
                            .foregroundStyle(NNColor.textSecondary)
                    )
                    .lineLimit(1)
                    .padding(.bottom, 1)
                }

                NNProgressBar(
                    value: kcal,
                    max: target,
                    tone: .accent,
                    height: compact ? 8 : 10,
                    label: "Calories"
                )

                HStack(spacing: compact ? 10 : 14) {
                    NNMacroBar(macro: .protein, value: protein.value, target: protein.target, compact: compact)
                    NNMacroBar(macro: .carbs, value: carbs.value, target: carbs.target, compact: compact)
                    NNMacroBar(macro: .fat, value: fat.value, target: fat.target, compact: compact)
                }
                .padding(.top, compact ? 0 : 4)

                if !micros.isEmpty && !compact {
                    if isExpanded {
                        VStack(spacing: 0) {
                            Rectangle()
                                .fill(NNColor.borderHairline)
                                .frame(height: 1)
                                .padding(.bottom, 14)

                            LazyVGrid(
                                columns: [
                                    GridItem(.flexible(), spacing: 14),
                                    GridItem(.flexible(), spacing: 14),
                                    GridItem(.flexible(), spacing: 14),
                                ],
                                alignment: .leading,
                                spacing: 12
                            ) {
                                ForEach(micros) { micro in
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
                        .transition(.opacity)
                    }

                    HStack {
                        Spacer()
                        Button {
                            withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
                                isExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(isExpanded ? "Fewer nutrients" : "More nutrients")
                                    .font(NNFont.sans(size: 13, weight: .medium, relativeTo: .footnote))
                                    .foregroundStyle(NNColor.textSecondary)
                                NNIconView(
                                    isExpanded ? .caretUp : .caretDown,
                                    size: 11,
                                    weight: .bold,
                                    color: NNColor.textSecondary
                                )
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(.top, -4)
                    .padding(.bottom, -8)
                }
            }
        }
    }
}

// MARK: - NNMealRow

/// Logged meal row matching `design-system/components/nutrition/MealRow.jsx`.
///
/// Supports offline pending AI analysis (dashed thumbnail + outlined badge), live background AI analysis
/// (`pending: true, analyzing: true`), and Duo unfolded selection (`fill1`).
public struct NNMealRow: View {
    public let title: String
    public let mealType: String?
    public let time: String?
    public let kcal: Double
    public let protein: Double?
    public let carbs: Double?
    public let fat: Double?
    public let method: NNLoggingMethod
    public let photoData: Data?
    public let pending: Bool
    public let analyzing: Bool
    public let selected: Bool
    public let onTap: () -> Void

    public init(
        title: String,
        mealType: String? = nil,
        time: String? = nil,
        kcal: Double = 0,
        protein: Double? = nil,
        carbs: Double? = nil,
        fat: Double? = nil,
        method: NNLoggingMethod = .photoAI,
        photoData: Data? = nil,
        pending: Bool = false,
        analyzing: Bool = false,
        selected: Bool = false,
        onTap: @escaping () -> Void
    ) {
        self.title = title
        self.mealType = mealType
        self.time = time
        self.kcal = kcal
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
        self.method = method
        self.photoData = photoData
        self.pending = pending
        self.analyzing = analyzing
        self.selected = selected
        self.onTap = onTap
    }

    public var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 12) {
                NNMealPhoto(
                    imageData: photoData,
                    size: 56,
                    cornerRadius: NNRadius.thumb,
                    dashedBorder: pending
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .nnTextStyle(.headline)
                        .foregroundStyle(NNColor.textPrimary)
                        .lineLimit(1)

                    let meta = NNFormatting.metadataLine([mealType, time])
                    if !meta.isEmpty {
                        Text(meta)
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 8) {
                        if pending {
                            if analyzing {
                                NNBadge("Analyzing\u{2026}", tone: .accent, icon: .sparkle)
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(NNColor.accentText)
                                    .accessibilityHidden(true)
                            } else {
                                NNBadge("Pending AI analysis", tone: .pending, icon: .pending)
                            }
                        } else {
                            NNBadge(method: method)
                            NNMacroLine(protein: protein, carbs: carbs, fat: fat, size: .sm)
                        }
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 0) {
                    Text(pending ? "–" : NNFormatting.kcal(kcal))
                        .nnTextStyle(.numMd)
                        .foregroundStyle(NNColor.textPrimary)
                    Text("kcal")
                        .font(NNFont.sans(size: 12, weight: .regular, relativeTo: .caption))
                        .foregroundStyle(NNColor.textTertiary)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(12)
            .background(
                selected ? NNColor.fill1 : .clear,
                in: RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: NNRadius.r20, style: .continuous))
        }
        .buttonStyle(NNPressScaleButtonStyle(scale: 0.985))
    }
}

// MARK: - NNFoodItemRow

/// Expandable detected food row matching `design-system/components/nutrition/FoodItemRow.jsx`.
///
/// - Shows a honey `"Check"` badge (NO percentages) when `confidence < threshold` (`0.76`).
/// - Collapsed displays the `1×` pill (`accentSoft` / `accentText` when modified from `1`).
/// - Expanded reveals 4 quick-pick portion multiplier pills `[0.5, 1, 1.5, 2]`, an inline editable
///   custom portion stepper (`0.05×...20×`), and optional Swap / Remove actions.
public struct NNFoodItemRow: View {
    public static let defaultPortions: [Double] = [0.5, 1.0, 1.5, 2.0]
    internal static let customPortionRange: ClosedRange<Double> = 0.05...20.0

    public let name: String
    public let serving: String
    public let kcal: Double
    public let confidence: Double?
    public let multiplier: Double
    public let onMultiplier: (Double) -> Void
    public let expanded: Bool
    public let onToggle: () -> Void
    public let onSwap: (() -> Void)?
    public let onRemove: (() -> Void)?
    public let threshold: Double
    public let showSeparator: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        name: String,
        serving: String,
        kcal: Double,
        confidence: Double? = nil,
        multiplier: Double = 1.0,
        onMultiplier: @escaping (Double) -> Void,
        expanded: Bool,
        onToggle: @escaping () -> Void,
        onSwap: (() -> Void)? = nil,
        onRemove: (() -> Void)? = nil,
        threshold: Double = 0.76,
        showSeparator: Bool = false
    ) {
        self.name = name
        self.serving = serving
        self.kcal = kcal
        self.confidence = confidence
        self.multiplier = multiplier
        self.onMultiplier = onMultiplier
        self.expanded = expanded
        self.onToggle = onToggle
        self.onSwap = onSwap
        self.onRemove = onRemove
        self.threshold = threshold
        self.showSeparator = showSeparator
    }

    private var needsCheck: Bool {
        if let confidence {
            return confidence < threshold
        }
        return false
    }

    private var isChanged: Bool {
        abs(multiplier - 1.0) > 0.001
    }

    internal var matchedPresetPortion: Double? {
        Self.defaultPortions.first(where: { abs($0 - multiplier) < 0.001 })
    }

    public var body: some View {
        VStack(spacing: 0) {
            if showSeparator {
                Rectangle()
                    .fill(NNColor.borderHairline)
                    .frame(height: 1)
                    .padding(.horizontal, NNSpacing.s4)
            }

            Button {
                withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
                    onToggle()
                }
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(name)
                                .nnTextStyle(.headline)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)

                            if needsCheck {
                                NNBadge("Check", tone: .check, icon: .question)
                            }
                        }

                        Text(serving)
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(NNFormatting.multiplier(multiplier))
                        .font(NNFont.mono(size: 12, weight: .medium, relativeTo: .caption))
                        .foregroundStyle(isChanged ? NNColor.accentText : NNColor.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(isChanged ? NNColor.accentSoft : NNColor.fill1, in: Capsule())

                    VStack(alignment: .trailing, spacing: 0) {
                        Text(NNFormatting.kcal(kcal * multiplier))
                            .nnTextStyle(.numMd)
                            .foregroundStyle(NNColor.textPrimary)
                        Text("kcal")
                            .font(NNFont.sans(size: 12, weight: .regular, relativeTo: .caption))
                            .foregroundStyle(NNColor.textTertiary)
                    }
                    .frame(minWidth: 52, alignment: .trailing)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, NNSpacing.s4)
                .frame(minHeight: 64)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                let multiplierBinding = Binding<Double>(
                    get: { multiplier },
                    set: { onMultiplier($0) }
                )
                let presetSelection = Binding<Double>(
                    get: { matchedPresetPortion ?? multiplier },
                    set: { onMultiplier($0) }
                )

                VStack(alignment: .leading, spacing: 10) {
                    NNSegmentedControl(
                        options: Self.defaultPortions.map { value in
                            NNSegmentOption(value: value, label: NNFormatting.multiplier(value))
                        },
                        selection: presetSelection,
                        size: .sm,
                        numeric: true
                    )

                    HStack(spacing: NNSpacing.s2) {
                        Text("Custom portion")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)

                        Spacer(minLength: NNSpacing.s2)

                        NNStepper(
                            value: multiplierBinding,
                            step: 0.25,
                            in: Self.customPortionRange,
                            label: "Portion multiplier",
                            suffix: "\u{00D7}"
                        )
                    }

                    if onSwap != nil || onRemove != nil {
                        HStack(spacing: 4) {
                            if let onSwap {
                                NNButton("Swap", variant: .ghost, size: .sm, icon: .swap, action: onSwap)
                            }
                            if let onRemove {
                                NNButton("Remove", variant: .ghost, size: .sm, icon: .trash, action: onRemove)
                            }
                        }
                        .padding(.leading, -8)
                    }
                }
                .padding(.horizontal, NNSpacing.s4)
                .padding(.bottom, 14)
                .transition(.opacity)
            }
        }
    }
}

// MARK: - NNWeekTrend

/// Single day column for `NNWeekTrend`.
public struct NNWeekDayPoint: Identifiable, Sendable, Hashable {
    public let id: String
    public let label: String
    public let kcal: Double
    public let isToday: Bool
    public let fullDateLabel: String?
    public let proteinG: Double?
    public let carbsG: Double?
    public let fatG: Double?
    public let mealCount: Int?

    public init(
        id: String? = nil,
        label: String,
        kcal: Double,
        isToday: Bool = false,
        fullDateLabel: String? = nil,
        proteinG: Double? = nil,
        carbsG: Double? = nil,
        fatG: Double? = nil,
        mealCount: Int? = nil
    ) {
        self.id = id ?? label
        self.label = label
        self.kcal = kcal
        self.isToday = isToday
        self.fullDateLabel = fullDateLabel
        self.proteinG = proteinG
        self.carbsG = carbsG
        self.fatG = fatG
        self.mealCount = mealCount
    }
}

/// 7-day calorie bar chart + dashed target line + weekly average macro bars for iPhone Duo unfolded / iPad right pane.
/// Matches `design-system/ui_kits/duo/DuoFrame.jsx` (`WeekTrend`) and `duo.css` (`.week*`).
///
/// When `onSelectDay` is provided, each column becomes a full-height tappable control; when `selectedDayId`
/// matches a day in `days`, a compact inspection strip renders directly beneath the chart inside the top card.
public struct NNWeekTrend: View {
    public let dateRange: String?
    public let days: [NNWeekDayPoint]
    public let targetKcal: Double
    public let averageProtein: NNMacroProgress
    public let averageCarbs: NNMacroProgress
    public let averageFat: NNMacroProgress
    public let showHeader: Bool
    public let helperNote: String?
    public let selectedDayId: String?
    public let openDayLabel: String?
    public let onSelectDay: ((NNWeekDayPoint) -> Void)?
    public let onOpenDay: ((NNWeekDayPoint) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        dateRange: String? = nil,
        days: [NNWeekDayPoint],
        targetKcal: Double = 2100,
        averageProtein: NNMacroProgress,
        averageCarbs: NNMacroProgress,
        averageFat: NNMacroProgress,
        showHeader: Bool = true,
        helperNote: String? = "Tap a meal on the left to see its breakdown here.",
        selectedDayId: String? = nil,
        openDayLabel: String? = nil,
        onSelectDay: ((NNWeekDayPoint) -> Void)? = nil,
        onOpenDay: ((NNWeekDayPoint) -> Void)? = nil
    ) {
        self.dateRange = dateRange
        self.days = days
        self.targetKcal = targetKcal
        self.averageProtein = averageProtein
        self.averageCarbs = averageCarbs
        self.averageFat = averageFat
        self.showHeader = showHeader
        self.helperNote = helperNote
        self.selectedDayId = selectedDayId
        self.openDayLabel = openDayLabel
        self.onSelectDay = onSelectDay
        self.onOpenDay = onOpenDay
    }

    /// Average daily calories across logged non-today days, falling back to any logged days (`kcal > 0`),
    /// or `0` when no days have logged calories.
    public var completedDaysAverage: Double {
        let loggedNonToday = days.filter { !$0.isToday && $0.kcal.isFinite && $0.kcal > 0 }
        let sample = loggedNonToday.isEmpty
            ? days.filter { $0.kcal.isFinite && $0.kcal > 0 }
            : loggedNonToday
        guard !sample.isEmpty else { return 0 }
        return sample.reduce(0) { $0 + $1.kcal } / Double(sample.count)
    }

    internal var selectedDay: NNWeekDayPoint? {
        guard let selectedDayId else { return nil }
        return days.first { $0.id == selectedDayId }
    }

    private var hasActiveSelection: Bool {
        selectedDay != nil
    }

    internal var resolvedOpenDayLabel: String {
        if let openDayLabel {
            let trimmed = openDayLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "Open day"
    }

    private var chartMaxKcal: Double {
        let highest = days.compactMap { $0.kcal.isFinite ? $0.kcal : nil }.max() ?? 0
        let safeTarget = targetKcal.isFinite ? targetKcal : 0
        return max(highest, safeTarget, 1) * 1.08
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s4) {
            if showHeader {
                NNNavBar(largeTitle: "This week", subtitle: dateRange)
            }

            VStack(alignment: .leading, spacing: NNSpacing.s4) {
                NNCard {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(NNFormatting.kcal(completedDaysAverage))
                                .nnTextStyle(.numLg)
                                .foregroundStyle(NNColor.textPrimary)
                            Text("avg kcal a day")
                                .nnTextStyle(.subhead)
                                .foregroundStyle(NNColor.textSecondary)
                        }

                        weekBarChart
                            .padding(.top, 24)

                        if let selectedDay {
                            selectedDayStrip(for: selectedDay)
                        }
                    }
                    .animation(
                        reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durFast),
                        value: selectedDayId
                    )
                }

                VStack(alignment: .leading, spacing: NNSpacing.s2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Weekly macros")
                            .nnOverlineStyle()
                        Spacer()
                        Text("7-day daily avg")
                            .nnOverlineStyle()
                    }
                    .padding(.horizontal, NNSpacing.s1)

                    NNCard {
                        HStack(spacing: 14) {
                            NNMacroBar(macro: .protein, value: averageProtein.value, target: averageProtein.target)
                            NNMacroBar(macro: .carbs, value: averageCarbs.value, target: averageCarbs.target)
                            NNMacroBar(macro: .fat, value: averageFat.value, target: averageFat.target)
                        }
                    }
                }

                if let helperNote, !helperNote.isEmpty {
                    Text(helperNote)
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textSecondary)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, showHeader ? NNSpacing.screenMargin : 0)
        }
    }

    private var weekBarChart: some View {
        let chartHeight: CGFloat = 130
        let safeTarget = targetKcal.isFinite ? targetKcal : 0
        let targetRatio = CGFloat(min(1.0, max(0.0, safeTarget / chartMaxKcal)))
        let targetOffsetFromBottom = chartHeight * targetRatio

        return HStack(alignment: .top, spacing: 10) {
            ForEach(days) { day in
                dayColumn(for: day, chartHeight: chartHeight)
            }
        }
        .overlay(alignment: .top) {
            ZStack(alignment: .bottom) {
                // Dashed target line + right-aligned target numeral
                VStack(alignment: .trailing, spacing: 3) {
                    Text(NNFormatting.kcal(safeTarget))
                        .nnTextStyle(.numXs)
                        .foregroundStyle(NNColor.textTertiary)
                    DashedHorizontalRule()
                        .stroke(
                            NNColor.borderStrong,
                            style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                        )
                        .frame(height: 1)
                }
                .offset(y: -targetOffsetFromBottom)
            }
            .frame(height: chartHeight, alignment: .bottom)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func dayColumn(for day: NNWeekDayPoint, chartHeight: CGFloat) -> some View {
        let selected = isSelected(day)
        if let onSelectDay {
            Button {
                withAnimation(reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durBase)) {
                    onSelectDay(day)
                }
            } label: {
                dayColumnContent(for: day, chartHeight: chartHeight)
            }
            .buttonStyle(NNWeekBarButtonStyle())
            .accessibilityLabel(dayAccessibilityLabel(for: day))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
        } else {
            dayColumnContent(for: day, chartHeight: chartHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(dayAccessibilityLabel(for: day))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
        }
    }

    private func dayColumnContent(for day: NNWeekDayPoint, chartHeight: CGFloat) -> some View {
        let safeKcal = day.kcal.isFinite ? day.kcal : 0
        let barRatio = CGFloat(min(1.0, max(0.0, safeKcal / chartMaxKcal)))
        let barHeight = max(4, chartHeight * barRatio)

        return VStack(spacing: 8) {
            ZStack(alignment: .bottom) {
                Color.clear
                UnevenRoundedRectangle(
                    topLeadingRadius: 10,
                    bottomLeadingRadius: 4,
                    bottomTrailingRadius: 4,
                    topTrailingRadius: 10,
                    style: .continuous
                )
                .fill(barFillColor(for: day))
                .opacity(barOpacity(for: day))
                .frame(maxWidth: .infinity)
                .frame(height: barHeight)
            }
            .frame(height: chartHeight, alignment: .bottom)

            dayLabelView(for: day)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private func dayLabelView(for day: NNWeekDayPoint) -> some View {
        let selected = isSelected(day)
        let showTodayDot = hasActiveSelection && !selected && day.isToday
        let reserveIndicatorSlot = onSelectDay != nil || hasActiveSelection

        return VStack(spacing: 4) {
            Text(day.label)
                .font(
                    selected
                        ? NNFont.sans(size: 12, weight: .semibold, relativeTo: .caption)
                        : NNFont.caption
                )
                .foregroundStyle(selected ? NNColor.textPrimary : NNColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            if reserveIndicatorSlot {
                ZStack {
                    if selected {
                        Capsule()
                            .fill(NNColor.accent)
                            .frame(width: 14, height: 3)
                    } else if showTodayDot {
                        Circle()
                            .fill(NNColor.accent)
                            .frame(width: 4, height: 4)
                    }
                }
                .frame(height: 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func selectedDayStrip(for day: NNWeekDayPoint) -> some View {
        let dateText = displayDateLabel(for: day)
        let mealsText = mealCountLabel(for: day.mealCount)
        let kcalText = NNFormatting.kcalWithUnit(day.kcal.isFinite ? day.kcal : 0)
        let showMacros = day.proteinG != nil || day.carbsG != nil || day.fatG != nil

        return VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(NNColor.borderHairline)
                .frame(height: 1)
                .padding(.top, NNSpacing.s4)
                .padding(.bottom, NNSpacing.s3)

            VStack(alignment: .leading, spacing: NNSpacing.s2) {
                if let onOpenDay {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 0) {
                            selectedDayHeaderLabels(dateText: dateText, mealsText: mealsText, fixedHorizontal: true)
                            Spacer(minLength: NNSpacing.s2)
                            openDayButton(for: day, action: onOpenDay)
                        }

                        VStack(alignment: .leading, spacing: NNSpacing.s2) {
                            selectedDayHeaderLabels(dateText: dateText, mealsText: mealsText, fixedHorizontal: false)
                            openDayButton(for: day, action: onOpenDay)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(dateText)
                                .font(NNFont.sans(size: 15, weight: .semibold, relativeTo: .subheadline))
                                .tracking(-0.15)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            if let mealsText {
                                Spacer(minLength: NNSpacing.s2)
                                Text(mealsText)
                                    .nnTextStyle(.footnote)
                                    .foregroundStyle(NNColor.textSecondary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }

                        selectedDayHeaderLabels(dateText: dateText, mealsText: mealsText, fixedHorizontal: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if showMacros {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(kcalText)
                                .font(NNFont.mono(size: 14, weight: .medium, relativeTo: .subheadline))
                                .tracking(-0.28)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            Spacer(minLength: NNSpacing.s2)

                            compactMacroReadout(
                                protein: day.proteinG,
                                carbs: day.carbsG,
                                fat: day.fatG
                            )
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        VStack(alignment: .leading, spacing: NNSpacing.s1) {
                            Text(kcalText)
                                .font(NNFont.mono(size: 14, weight: .medium, relativeTo: .subheadline))
                                .tracking(-0.28)
                                .foregroundStyle(NNColor.textPrimary)
                                .lineLimit(1)

                            compactMacroReadout(
                                protein: day.proteinG,
                                carbs: day.carbsG,
                                fat: day.fatG
                            )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Text(kcalText)
                        .font(NNFont.mono(size: 14, weight: .medium, relativeTo: .subheadline))
                        .tracking(-0.28)
                        .foregroundStyle(NNColor.textPrimary)
                        .lineLimit(1)
                }
            }
        }
        .transition(.opacity)
    }

    private func selectedDayHeaderLabels(
        dateText: String,
        mealsText: String?,
        fixedHorizontal: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(dateText)
                .font(NNFont.sans(size: 15, weight: .semibold, relativeTo: .subheadline))
                .tracking(-0.15)
                .foregroundStyle(NNColor.textPrimary)
                .lineLimit(1)
                .fixedSize(horizontal: fixedHorizontal, vertical: false)

            if let mealsText {
                Text(mealsText)
                    .nnTextStyle(.footnote)
                    .foregroundStyle(NNColor.textSecondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: fixedHorizontal, vertical: false)
            }
        }
    }

    private func openDayButton(
        for day: NNWeekDayPoint,
        action: @escaping (NNWeekDayPoint) -> Void
    ) -> some View {
        NNButton(
            resolvedOpenDayLabel,
            variant: .secondary,
            size: .sm,
            iconRight: .chevronRight,
            iconWeight: .regular
        ) {
            action(day)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func compactMacroReadout(protein: Double?, carbs: Double?, fat: Double?) -> some View {
        HStack(spacing: 6) {
            macroSegment(letter: "P", value: protein, color: NNColor.macroProteinText)
            Text("\u{00B7}")
                .font(NNFont.mono(size: 12, weight: .regular, relativeTo: .caption))
                .foregroundStyle(NNColor.textTertiary)
            macroSegment(letter: "C", value: carbs, color: NNColor.macroCarbsText)
            Text("\u{00B7}")
                .font(NNFont.mono(size: 12, weight: .regular, relativeTo: .caption))
                .foregroundStyle(NNColor.textTertiary)
            macroSegment(letter: "F", value: fat, color: NNColor.macroFatText)
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(macroAccessibilityLabel(protein: protein, carbs: carbs, fat: fat))
    }

    private func macroSegment(letter: String, value: Double?, color: Color) -> some View {
        HStack(spacing: 2) {
            Text(letter)
                .font(NNFont.mono(size: 12, weight: .semibold, relativeTo: .caption))
                .foregroundStyle(color)
            Text(formattedMacroValue(value))
                .font(NNFont.mono(size: 12, weight: .medium, relativeTo: .caption))
                .tracking(-0.24)
                .foregroundStyle(NNColor.textSecondary)
        }
        .lineLimit(1)
    }

    private func isSelected(_ day: NNWeekDayPoint) -> Bool {
        selectedDay?.id == day.id
    }

    private func barFillColor(for day: NNWeekDayPoint) -> Color {
        if hasActiveSelection {
            return isSelected(day) ? NNColor.accent : NNColor.fill2
        }
        return day.isToday ? NNColor.accent : NNColor.fill2
    }

    internal func barOpacity(for day: NNWeekDayPoint) -> Double {
        if hasActiveSelection && !isSelected(day) {
            return 0.72
        }
        return 1.0
    }

    internal func displayDateLabel(for day: NNWeekDayPoint) -> String {
        if let fullDateLabel = day.fullDateLabel {
            let trimmed = fullDateLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return day.label
    }

    internal func mealCountLabel(for mealCount: Int?) -> String? {
        guard let mealCount else { return nil }
        if mealCount <= 0 {
            return "No meals logged"
        }
        return mealCount == 1 ? "1 meal" : "\(mealCount) meals"
    }

    internal func dayAccessibilityLabel(for day: NNWeekDayPoint) -> String {
        let dateLabel = displayDateLabel(for: day)
        let safeKcal = day.kcal.isFinite ? day.kcal : 0
        let kcalLabel = NNFormatting.kcalWithUnit(safeKcal)
        if day.isToday && !dateLabel.localizedCaseInsensitiveContains("today") {
            return "\(dateLabel), \(kcalLabel), today"
        }
        return "\(dateLabel), \(kcalLabel)"
    }

    private func formattedMacroValue(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "–" }
        return String(Int(value.rounded()))
    }

    private func macroAccessibilityLabel(protein: Double?, carbs: Double?, fat: Double?) -> String {
        func part(_ name: String, _ value: Double?) -> String {
            guard let value, value.isFinite else { return "\(name) none" }
            return "\(name) \(NNFormatting.grams(value))"
        }
        return "\(part("Protein", protein)), \(part("Carbs", carbs)), \(part("Fat", fat))"
    }
}

private struct NNWeekBarButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(
                configuration.isPressed && !reduceMotion ? 0.96 : 1.0,
                anchor: .bottom
            )
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(
                reduceMotion ? nil : NNMotion.easeStandard(duration: NNMotion.durFast),
                value: configuration.isPressed
            )
    }
}

private struct DashedHorizontalRule: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}
