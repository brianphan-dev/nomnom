import Foundation
import NomNomShared

// MARK: - Errors & ZIP Entry

public enum PortableArchiveError: Error, Sendable, Equatable, LocalizedError {
    case invalidEntryPath(String)
    case archiveTooLarge

    public var errorDescription: String? {
        switch self {
        case let .invalidEntryPath(path):
            "Invalid ZIP archive entry path: '\(path)'."
        case .archiveTooLarge:
            "Export archive exceeds standard 32-bit PKZIP limits."
        }
    }
}

public struct ZIPArchiveEntry: Sendable, Equatable {
    public var path: String
    public var data: Data
    public var modifiedAt: Date

    public init(path: String, data: Data, modifiedAt: Date = Date()) {
        self.path = path
        self.data = data
        self.modifiedAt = modifiedAt
    }
}

// MARK: - Portable Archive Builder

/// Zero-dependency pure-Swift PKZIP writer (Store method 0 + IEEE CRC-32 + UTF-8 filenames)
/// generating portable bundled archives compatible with macOS Archive Utility, iOS Files, and `unzip`.
public enum PortableArchiveBuilder: Sendable {
    private static let localFileHeaderSignature: UInt32 = 0x0403_4B50
    private static let centralDirectorySignature: UInt32 = 0x0201_4B50
    private static let endOfCentralDirectorySignature: UInt32 = 0x0605_4B50
    private static let versionMadeByUnix20: UInt16 = 0x0314
    private static let versionNeeded20: UInt16 = 20
    private static let utf8FilenameFlag: UInt16 = 0x0800
    private static let storeCompressionMethod: UInt16 = 0
    private static let regularFileUnixAttributes: UInt32 = 0o100644 << 16

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i in
            var c = UInt32(i)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB8_8320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()

    /// Computes the standard IEEE 802.3 CRC-32 checksum used by PKZIP.
    public static func ieeeCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crc32Table[index] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    /// Builds a complete portable `.zip` archive containing structured JSON, CSV, recipes, targets,
    /// per-day Obsidian Markdown notes (`daily/YYYY-MM-DD.md` embedding `![[../photos/<photoId>.jpg]]`),
    /// and all supplied meal photos (`photos/<photoId>.jpg`).
    public static func buildFullArchiveZIP(
        meals: [Meal],
        foodItems: [FoodItem],
        recipes: [Recipe],
        targets: MacroTargets,
        photosById: [UUID: Data],
        appVersion: String = "1.0.0",
        exportedAt: Date = Date()
    ) throws -> Data {
        let activeMeals = meals.filter { !$0.isDeleted }
        let activeRecipes = recipes.filter { !$0.isDeleted }
        let prettyEncoder = NomNomJSON.makeEncoder(prettyPrinted: true, sortedKeys: true)

        let diaryExport = PortableExporter.makeDiaryExport(
            meals: activeMeals,
            foodItems: foodItems,
            recipes: activeRecipes,
            targets: targets,
            appVersion: appVersion,
            exportedAt: exportedAt
        )
        let mealsJSONData = try PortableExporter.encodeJSON(diaryExport, prettyPrinted: true)
        let mealsCSVData = Data(PortableExporter.mealsCSV(meals: activeMeals).utf8)
        let recipesJSONData = try prettyEncoder.encode(activeRecipes)
        let targetsJSONData = try prettyEncoder.encode(targets)

        var entries: [ZIPArchiveEntry] = [
            ZIPArchiveEntry(path: "meals.json", data: mealsJSONData, modifiedAt: exportedAt),
            ZIPArchiveEntry(path: "meals.csv", data: mealsCSVData, modifiedAt: exportedAt),
            ZIPArchiveEntry(path: "recipes.json", data: recipesJSONData, modifiedAt: exportedAt),
            ZIPArchiveEntry(path: "targets.json", data: targetsJSONData, modifiedAt: exportedAt),
        ]

        let includedPhotoIds = Set(photosById.keys)
        let dailyNotes = PortableExporter.obsidianDailyMarkdownByDate(
            meals: activeMeals,
            targets: targets,
            includedPhotoIds: includedPhotoIds,
            photoRelativePrefix: "../photos"
        )
        for note in dailyNotes {
            entries.append(
                ZIPArchiveEntry(
                    path: "daily/\(note.localDate).md",
                    data: Data(note.markdown.utf8),
                    modifiedAt: exportedAt
                )
            )
        }

        let sortedPhotos = photosById.sorted { $0.key.uuidString < $1.key.uuidString }
        for (photoId, photoData) in sortedPhotos {
            entries.append(
                ZIPArchiveEntry(
                    path: "photos/\(photoId.uuidString).jpg",
                    data: photoData,
                    modifiedAt: exportedAt
                )
            )
        }

        return try buildZIP(entries: entries)
    }

    /// Encodes arbitrary `ZIPArchiveEntry` files into a valid PKZIP (Store method 0) archive.
    public static func buildZIP(entries: [ZIPArchiveEntry]) throws -> Data {
        guard entries.count <= Int(UInt16.max) else {
            throw PortableArchiveError.archiveTooLarge
        }

        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let normalizedPath = entry.path
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !normalizedPath.isEmpty,
                  let nameData = normalizedPath.data(using: .utf8),
                  nameData.count <= Int(UInt16.max)
            else {
                throw PortableArchiveError.invalidEntryPath(entry.path)
            }

            guard archive.count <= Int(UInt32.max),
                  entry.data.count <= Int(UInt32.max)
            else {
                throw PortableArchiveError.archiveTooLarge
            }

            let localHeaderOffset = UInt32(archive.count)
            let crc = ieeeCRC32(entry.data)
            let byteCount = UInt32(entry.data.count)
            let nameLength = UInt16(nameData.count)
            let (dosTime, dosDate) = dosTimestamp(for: entry.modifiedAt)

            // Local File Header (30 bytes + filename + uncompressed payload)
            archive.appendLE(localFileHeaderSignature)
            archive.appendLE(versionNeeded20)
            archive.appendLE(utf8FilenameFlag)
            archive.appendLE(storeCompressionMethod)
            archive.appendLE(dosTime)
            archive.appendLE(dosDate)
            archive.appendLE(crc)
            archive.appendLE(byteCount)
            archive.appendLE(byteCount)
            archive.appendLE(nameLength)
            archive.appendLE(UInt16(0)) // extra field length
            archive.append(nameData)
            archive.append(entry.data)

            // Central Directory File Header (46 bytes + filename)
            centralDirectory.appendLE(centralDirectorySignature)
            centralDirectory.appendLE(versionMadeByUnix20)
            centralDirectory.appendLE(versionNeeded20)
            centralDirectory.appendLE(utf8FilenameFlag)
            centralDirectory.appendLE(storeCompressionMethod)
            centralDirectory.appendLE(dosTime)
            centralDirectory.appendLE(dosDate)
            centralDirectory.appendLE(crc)
            centralDirectory.appendLE(byteCount)
            centralDirectory.appendLE(byteCount)
            centralDirectory.appendLE(nameLength)
            centralDirectory.appendLE(UInt16(0)) // extra field length
            centralDirectory.appendLE(UInt16(0)) // file comment length
            centralDirectory.appendLE(UInt16(0)) // disk number start
            centralDirectory.appendLE(UInt16(0)) // internal file attributes
            centralDirectory.appendLE(regularFileUnixAttributes)
            centralDirectory.appendLE(localHeaderOffset)
            centralDirectory.append(nameData)
        }

        guard archive.count <= Int(UInt32.max),
              centralDirectory.count <= Int(UInt32.max)
        else {
            throw PortableArchiveError.archiveTooLarge
        }

        let centralDirectoryOffset = UInt32(archive.count)
        let centralDirectorySize = UInt32(centralDirectory.count)
        let entryCount = UInt16(entries.count)

        archive.append(centralDirectory)

        // End of Central Directory Record (22 bytes)
        archive.appendLE(endOfCentralDirectorySignature)
        archive.appendLE(UInt16(0)) // number of this disk
        archive.appendLE(UInt16(0)) // disk where central directory starts
        archive.appendLE(entryCount) // central directory entries on this disk
        archive.appendLE(entryCount) // total central directory entries
        archive.appendLE(centralDirectorySize)
        archive.appendLE(centralDirectoryOffset)
        archive.appendLE(UInt16(0)) // zip file comment length

        return archive
    }

    private static func dosTimestamp(for date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, comps.year ?? 1980))
        let month = max(1, min(12, comps.month ?? 1))
        let day = max(1, min(31, comps.day ?? 1))
        let hour = max(0, min(23, comps.hour ?? 0))
        let minute = max(0, min(59, comps.minute ?? 0))
        let second = max(0, min(59, comps.second ?? 0))

        let dosTime = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
