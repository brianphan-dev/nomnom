import Foundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Shared Handoff Contract

private enum ShareExtensionConfig {
    static let appGroupIdentifier = "group.dev.brianphan.nomnom"
    static let pendingSharesDirectoryName = "PendingShares"
    static let maxPhotoCount = 6
    static let maxPhotoDimensionPx = 1280
    static let previewThumbnailMaxPixelSize = 264
    static let jpegCompressionQuality: CGFloat = 0.82
}

struct ShareExtensionHandoffPayload: Codable, Sendable {
    let id: UUID
    let description: String?
    let mealType: String
    let photoFilenames: [String]
    let createdAt: String
}

private enum ShareMealCategory: String, CaseIterable, Identifiable, Sendable {
    case breakfast
    case lunch
    case dinner
    case snack

    var id: String { rawValue }

    var label: String {
        switch self {
        case .breakfast: "Breakfast"
        case .lunch: "Lunch"
        case .dinner: "Dinner"
        case .snack: "Snack"
        }
    }

    static func defaultForCurrentTime(_ date: Date = Date()) -> ShareMealCategory {
        let hour = Calendar.current.component(.hour, from: date)
        switch hour {
        case 0..<11: return .breakfast
        case 11..<15: return .lunch
        case 15..<21: return .dinner
        default: return .snack
        }
    }
}

private struct SharedPhotoItem: Identifiable, Sendable {
    let id: UUID
    let jpegData: Data
    let previewImage: UIImage

    nonisolated init?(id: UUID = UUID(), jpegData: Data) {
        guard let preview = ShareImageProcessor.previewThumbnail(fromJPEGData: jpegData) else {
            return nil
        }
        self.id = id
        self.jpegData = jpegData
        self.previewImage = preview
    }
}

// MARK: - Memory-Safe Image Downscaling

private enum ShareImageProcessor {
    nonisolated static func downscaledJPEG(fromFileURL url: URL) -> Data? {
        autoreleasepool {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                return nil
            }
            return downscaledJPEG(from: source)
        }
    }

    nonisolated static func downscaledJPEG(fromData data: Data) -> Data? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                return nil
            }
            return downscaledJPEG(from: source)
        }
    }

    nonisolated static func downscaledJPEG(fromImage image: UIImage) -> Data? {
        autoreleasepool {
            let pixelWidth = image.size.width * image.scale
            let pixelHeight = image.size.height * image.scale
            let maxDim = CGFloat(ShareExtensionConfig.maxPhotoDimensionPx)

            guard pixelWidth > 0, pixelHeight > 0 else { return nil }

            let targetSize: CGSize
            if max(pixelWidth, pixelHeight) > maxDim {
                let scale = maxDim / max(pixelWidth, pixelHeight)
                targetSize = CGSize(
                    width: max(1, (pixelWidth * scale).rounded()),
                    height: max(1, (pixelHeight * scale).rounded())
                )
            } else {
                targetSize = CGSize(width: pixelWidth.rounded(), height: pixelHeight.rounded())
            }

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            let rendered = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            return rendered.jpegData(compressionQuality: ShareExtensionConfig.jpegCompressionQuality)
        }
    }

    /// Decodes a compact 264px thumbnail (`88pt @3x`) for the composer strip so Share Extension
    /// memory stays well below the 120 MB Jetsam ceiling even with 6 photos attached.
    nonisolated static func previewThumbnail(fromJPEGData data: Data) -> UIImage? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                return nil
            }
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: ShareExtensionConfig.previewThumbnailMaxPixelSize,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                thumbnailOptions as CFDictionary
            ) else {
                return nil
            }
            return UIImage(cgImage: cgImage)
        }
    }

    nonisolated private static func downscaledJPEG(from source: CGImageSource) -> Data? {
        autoreleasepool {
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: ShareExtensionConfig.maxPhotoDimensionPx,
            ]

            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                thumbnailOptions as CFDictionary
            ) else {
                return nil
            }

            let destinationData = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(
                destinationData as CFMutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) {
                let properties: [CFString: Any] = [
                    kCGImageDestinationLossyCompressionQuality: ShareExtensionConfig.jpegCompressionQuality,
                ]
                CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
                if CGImageDestinationFinalize(destination), destinationData.length > 0 {
                    return destinationData as Data
                }
            }

            return UIImage(cgImage: cgImage).jpegData(
                compressionQuality: ShareExtensionConfig.jpegCompressionQuality
            )
        }
    }
}

// MARK: - Extension Attachment Loader

@MainActor
private enum ShareAttachmentLoader {
    struct LoadedContent: Sendable {
        let photos: [SharedPhotoItem]
        let initialNote: String
    }

    static func loadContent(from extensionContext: NSExtensionContext?) async -> LoadedContent {
        guard let inputItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            return LoadedContent(photos: [], initialNote: "")
        }

        var imageProviders: [NSItemProvider] = []
        var textProviders: [NSItemProvider] = []

        for item in inputItems {
            guard let attachments = item.attachments else { continue }
            for provider in attachments {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if imageProviders.count < ShareExtensionConfig.maxPhotoCount {
                        imageProviders.append(provider)
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    textProviders.append(provider)
                }
            }
        }

        var photos: [SharedPhotoItem] = []
        for provider in imageProviders {
            if let jpegData = await loadDownscaledJPEG(from: provider),
               let photo = await Task.detached(priority: .userInitiated, operation: {
                   SharedPhotoItem(jpegData: jpegData)
               }).value
            {
                photos.append(photo)
            }
        }

        var noteParts: [String] = []
        for provider in textProviders {
            if let text = await loadPlainText(from: provider) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    noteParts.append(trimmed)
                }
            }
        }

        if noteParts.isEmpty {
            let fallbackText = inputItems
                .compactMap { $0.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !fallbackText.isEmpty {
                noteParts.append(fallbackText)
            }
        }

        return LoadedContent(
            photos: photos,
            initialNote: noteParts.joined(separator: "\n")
        )
    }

    private static func loadDownscaledJPEG(from provider: NSItemProvider) async -> Data? {
        // Prefer streaming directly from a disk file URL via ImageIO so 48MP ProRAW/HEIC
        // assets never decode into full-resolution RGBA bitmaps inside the 120 MB extension cap.
        if let fromFile = await loadImageViaFileRepresentation(from: provider) {
            return fromFile
        }
        if let fromData = await loadImageViaDataRepresentation(from: provider) {
            return fromData
        }
        return await loadImageViaLoadItem(from: provider)
    }

    private static func loadImageViaFileRepresentation(from provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let result = ShareImageProcessor.downscaledJPEG(fromFileURL: url)
                continuation.resume(returning: result)
            }
        }
    }

    private static func loadImageViaDataRepresentation(from provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data, !data.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                let result = ShareImageProcessor.downscaledJPEG(fromData: data)
                continuation.resume(returning: result)
            }
        }
    }

    private static func loadImageViaLoadItem(from provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                let result: Data?
                if let url = item as? URL {
                    result = ShareImageProcessor.downscaledJPEG(fromFileURL: url)
                } else if let data = item as? Data {
                    result = ShareImageProcessor.downscaledJPEG(fromData: data)
                } else if let image = item as? UIImage {
                    result = ShareImageProcessor.downscaledJPEG(fromImage: image)
                } else {
                    result = nil
                }
                continuation.resume(returning: result)
            }
        }
    }

    private static func loadPlainText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                let result: String?
                if let string = item as? String {
                    result = string
                } else if let attributed = item as? NSAttributedString {
                    result = attributed.string
                } else if let data = item as? Data {
                    result = String(data: data, encoding: .utf8)
                } else if let url = item as? URL, url.isFileURL {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed {
                            url.stopAccessingSecurityScopedResource()
                        }
                    }
                    result = try? String(contentsOf: url, encoding: .utf8)
                } else {
                    result = nil
                }
                continuation.resume(returning: result)
            }
        }
    }
}

// MARK: - App Group Handoff Writer

private enum ShareHandoffError: Error {
    case unavailableContainer
    case writeFailed
}

private enum ShareHandoffWriter {
    static func writePendingShare(
        photos: [SharedPhotoItem],
        note: String,
        mealCategory: ShareMealCategory
    ) throws {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: ShareExtensionConfig.appGroupIdentifier
        ) else {
            throw ShareHandoffError.unavailableContainer
        }

        let pendingDirectory = containerURL.appendingPathComponent(
            ShareExtensionConfig.pendingSharesDirectoryName,
            isDirectory: true
        )

        do {
            try FileManager.default.createDirectory(
                at: pendingDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            throw ShareHandoffError.writeFailed
        }

        var writtenPhotoURLs: [URL] = []
        var photoFilenames: [String] = []

        do {
            for photo in photos {
                let filename = "\(photo.id.uuidString).jpg"
                let destinationURL = pendingDirectory.appendingPathComponent(filename)
                try photo.jpegData.write(to: destinationURL, options: .atomic)
                writtenPhotoURLs.append(destinationURL)
                photoFilenames.append(filename)
            }

            let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
            let payload = ShareExtensionHandoffPayload(
                id: UUID(),
                description: trimmedNote.isEmpty ? nil : trimmedNote,
                mealType: mealCategory.rawValue,
                photoFilenames: photoFilenames,
                createdAt: Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(Date())
            )

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
            let jsonData = try encoder.encode(payload)

            let jsonURL = pendingDirectory.appendingPathComponent("\(payload.id.uuidString).json")
            try jsonData.write(to: jsonURL, options: .atomic)
        } catch {
            for url in writtenPhotoURLs {
                try? FileManager.default.removeItem(at: url)
            }
            throw ShareHandoffError.writeFailed
        }
    }
}

// MARK: - Share Composer Palette

private struct SharePalette {
    let colorScheme: ColorScheme

    var background: Color {
        colorScheme == .dark
            ? Color(red: 0.067, green: 0.075, blue: 0.090) // #111317
            : Color(red: 0.980, green: 0.976, blue: 0.969) // #FAF9F7
    }

    var surface: Color {
        colorScheme == .dark
            ? Color(red: 0.114, green: 0.125, blue: 0.149)
            : Color.white
    }

    var subtleFill: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.05)
    }

    var hairline: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.11)
            : Color.black.opacity(0.09)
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

    var selectedChipFill: Color {
        colorScheme == .dark
            ? Color(red: 0.961, green: 0.957, blue: 0.949)
            : Color(red: 0.047, green: 0.051, blue: 0.063)
    }

    var selectedChipText: Color {
        colorScheme == .dark
            ? Color(red: 0.047, green: 0.051, blue: 0.063)
            : Color.white
    }

    var accent: Color {
        Color(red: 0.945, green: 0.380, blue: 0.153) // #F16127
    }

    var onAccent: Color {
        Color(red: 0.047, green: 0.051, blue: 0.063) // #0C0D10
    }

    var noticeFill: Color {
        colorScheme == .dark
            ? Color(red: 0.24, green: 0.20, blue: 0.13)
            : Color(red: 0.97, green: 0.94, blue: 0.87)
    }

    var noticeText: Color {
        colorScheme == .dark
            ? Color(red: 0.94, green: 0.84, blue: 0.62)
            : Color(red: 0.44, green: 0.32, blue: 0.12)
    }
}

// MARK: - Share Composer View Model

@MainActor
private final class ShareComposerModel: ObservableObject {
    @Published var photos: [SharedPhotoItem] = []
    @Published var noteText: String = ""
    @Published var selectedCategory: ShareMealCategory = .defaultForCurrentTime()
    @Published var isLoading = true
    @Published var isSaving = false
    @Published var errorMessage: String?

    private var hasLoaded = false

    var canSubmit: Bool {
        guard !isLoading, !isSaving else { return false }
        let hasNote = !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !photos.isEmpty || hasNote
    }

    func loadIfNeeded(
        using loader: @MainActor () async -> ShareAttachmentLoader.LoadedContent
    ) async {
        guard !hasLoaded else { return }
        hasLoaded = true
        let loaded = await loader()
        photos = loaded.photos
        if !loaded.initialNote.isEmpty {
            noteText = loaded.initialNote
        }
        isLoading = false
    }

    func removePhoto(id: UUID) {
        photos.removeAll { $0.id == id }
    }

    func submit(onComplete: @MainActor () -> Void) {
        guard canSubmit else { return }
        errorMessage = nil
        isSaving = true

        do {
            try ShareHandoffWriter.writePendingShare(
                photos: photos,
                note: noteText,
                mealCategory: selectedCategory
            )
            onComplete()
        } catch ShareHandoffError.unavailableContainer {
            isSaving = false
            errorMessage = "Shared nomnom storage is unavailable in this build. Open nomnom to log this meal directly."
        } catch {
            isSaving = false
            errorMessage = "Could not save this meal to nomnom. Please try again."
        }
    }
}

// MARK: - SwiftUI Share Composer View

private struct ShareComposerView: View {
    let loadAttachments: @MainActor () async -> ShareAttachmentLoader.LoadedContent
    let onCancel: @MainActor () -> Void
    let onComplete: @MainActor () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model = ShareComposerModel()

    var body: some View {
        let palette = SharePalette(colorScheme: colorScheme)

        VStack(spacing: 0) {
            headerBar(palette: palette)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let errorMessage = model.errorMessage {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(palette.noticeText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(
                                palette.noticeFill,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                    }

                    photoStripSection(palette: palette)
                    categorySection(palette: palette)
                    noteSection(palette: palette)

                    Text("Saves to nomnom and estimates nutrition in the background.")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 18)
            }
        }
        .background(palette.background.ignoresSafeArea())
        .task {
            await model.loadIfNeeded(using: loadAttachments)
        }
    }

    private func headerBar(palette: SharePalette) -> some View {
        HStack {
            Button("Cancel") {
                onCancel()
            }
            .font(.system(size: 16, weight: .regular))
            .foregroundStyle(palette.secondaryText)
            .disabled(model.isSaving)

            Spacer()

            Text("nomnom")
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.3)
                .foregroundStyle(palette.primaryText)

            Spacer()

            Button {
                model.submit(onComplete: onComplete)
            } label: {
                Group {
                    if model.isSaving {
                        ProgressView()
                            .tint(palette.onAccent)
                            .controlSize(.small)
                    } else {
                        Text("Log meal")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    palette.accent.opacity(model.canSubmit ? 1.0 : 0.45),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(!model.canSubmit)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private func photoStripSection(palette: SharePalette) -> some View {
        if model.isLoading {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.subtleFill)
                    .frame(width: 88, height: 88)
                    .overlay {
                        ProgressView()
                            .tint(palette.secondaryText)
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Preparing shared items")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                    Text("Optimizing photo size for quick logging.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if !model.photos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.photos.count == 1 ? "Photo" : "\(model.photos.count) photos")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.secondaryText)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(model.photos) { photo in
                            ZStack(alignment: .topTrailing) {
                                Image(uiImage: photo.previewImage)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 88, height: 88)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(palette.hairline, lineWidth: 1)
                                    )

                                if model.photos.count > 1 {
                                    Button {
                                        model.removePhoto(id: photo.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Color.white)
                                            .frame(width: 22, height: 22)
                                            .background(Color.black.opacity(0.65), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove photo")
                                    .padding(5)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func categorySection(palette: SharePalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Meal")
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)

            HStack(spacing: 8) {
                ForEach(ShareMealCategory.allCases) { category in
                    let isSelected = model.selectedCategory == category
                    Button {
                        model.selectedCategory = category
                    } label: {
                        Text(category.label)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isSelected ? palette.selectedChipText : palette.primaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                isSelected ? palette.selectedChipFill : palette.surface,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(isSelected ? Color.clear : palette.hairline, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func noteSection(palette: SharePalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Note")
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)

            TextField("Add a note (optional)", text: $model.noteText, axis: .vertical)
                .font(.body)
                .foregroundStyle(palette.primaryText)
                .lineLimit(2...4)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    palette.surface,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
        }
    }
}

// MARK: - Principal Share View Controller

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.067, green: 0.075, blue: 0.090, alpha: 1.0)
                : UIColor(red: 0.980, green: 0.976, blue: 0.969, alpha: 1.0)
        }

        let composerView = ShareComposerView(
            loadAttachments: { [weak self] in
                await ShareAttachmentLoader.loadContent(from: self?.extensionContext)
            },
            onCancel: { [weak self] in
                let cancelError = NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSUserCancelledError
                )
                self?.extensionContext?.cancelRequest(withError: cancelError)
            },
            onComplete: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            }
        )

        let hostingController = UIHostingController(rootView: composerView)
        hostingController.view.backgroundColor = .clear
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false

        addChild(hostingController)
        view.addSubview(hostingController.view)
        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hostingController.didMove(toParent: self)
    }
}
