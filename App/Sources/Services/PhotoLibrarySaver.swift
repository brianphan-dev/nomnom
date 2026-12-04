import Foundation
import os
import Photos

// MARK: - Photo Library Saver

/// Privacy-respecting Photos library helper for optionally saving meal photos captured in nomnom.
/// Requests `.addOnly` authorization cleanly, writes each JPEG to the library, and places assets
/// into the named album when full `.readWrite` access is already granted. Never throws or
/// interrupts meal logging if permission is denied or saving fails.
public enum PhotoLibrarySaver: Sendable {
    /// Saves one or more JPEG photos to the user's Photos library.
    ///
    /// - Parameters:
    ///   - jpegDatas: Raw JPEG payloads to persist. Empty entries are skipped silently.
    ///   - albumName: Optional Photos album name (defaults to `"nomnom"`). Album placement is
    ///     performed only when full `.readWrite` access is granted; under `.addOnly` authorization,
    ///     photos save directly to the library without failing.
    public static func saveMealPhotos(_ jpegDatas: [Data], albumName: String = "nomnom") async {
        let validPhotos = jpegDatas.filter { !$0.isEmpty }
        guard !validPhotos.isEmpty else { return }

        let existingReadWrite = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let canManageAlbum: Bool

        if existingReadWrite == .authorized {
            canManageAlbum = true
        } else {
            let addStatus = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard addStatus == .authorized || addStatus == .limited else {
                return
            }
            canManageAlbum = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
        }

        let trimmedAlbumName = albumName.trimmingCharacters(in: .whitespacesAndNewlines)
        let albumLocalIdentifier: String?
        if canManageAlbum, !trimmedAlbumName.isEmpty {
            albumLocalIdentifier = await findOrCreateAlbumIdentifier(named: trimmedAlbumName)
        } else {
            albumLocalIdentifier = nil
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                var createdPlaceholders: [PHObjectPlaceholder] = []
                createdPlaceholders.reserveCapacity(validPhotos.count)

                for jpeg in validPhotos {
                    let creationRequest = PHAssetCreationRequest.forAsset()
                    creationRequest.addResource(with: .photo, data: jpeg, options: nil)
                    if let placeholder = creationRequest.placeholderForCreatedAsset {
                        createdPlaceholders.append(placeholder)
                    }
                }

                if let albumLocalIdentifier,
                   !createdPlaceholders.isEmpty,
                   let collection = PHAssetCollection.fetchAssetCollections(
                       withLocalIdentifiers: [albumLocalIdentifier],
                       options: nil
                   ).firstObject,
                   let albumChangeRequest = PHAssetCollectionChangeRequest(for: collection)
                {
                    albumChangeRequest.addAssets(createdPlaceholders as NSArray)
                }
            }
        } catch {
            // Never interrupt meal logging if Photos saving fails.
        }
    }

    // MARK: - Album Lookup & Creation

    private static func findOrCreateAlbumIdentifier(named albumName: String) async -> String? {
        if let existingId = existingAlbumIdentifier(named: albumName) {
            return existingId
        }

        let createdIdentifierLock = OSAllocatedUnfairLock<String?>(initialState: nil)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(
                    withTitle: albumName
                )
                let identifier = request.placeholderForCreatedAssetCollection.localIdentifier
                createdIdentifierLock.withLock { $0 = identifier }
            }
        } catch {
            return nil
        }

        return createdIdentifierLock.withLock { $0 } ?? existingAlbumIdentifier(named: albumName)
    }

    private static func existingAlbumIdentifier(named albumName: String) -> String? {
        let fetchOptions = PHFetchOptions()
        fetchOptions.predicate = NSPredicate(format: "localizedTitle = %@", albumName)
        let collections = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .albumRegular,
            options: fetchOptions
        )
        return collections.firstObject?.localIdentifier
    }
}
