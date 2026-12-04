import Foundation
import NomNomCore
import NomNomShared
import Testing

@Suite("PortableArchiveBuilder (Pure-Swift PKZIP Writer)")
struct PortableArchiveBuilderTests {
    /// Minimal pure-Swift PKZIP Store reader verifying EOCD, Central Directory, Local File Headers, and IEEE CRC-32.
    private struct ParsedZIPArchive {
        var files: [String: Data]
        var entryCRCs: [String: UInt32]
    }

    private func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private func parseAndValidateZIP(_ data: Data) throws -> ParsedZIPArchive {
        #expect(data.count >= 22)
        // Verify PKZIP Local File Header magic at offset 0 (PK\x03\x04)
        #expect(data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04)

        // Verify EOCD at tail (no archive comment)
        let eocdOffset = data.count - 22
        #expect(readUInt32LE(data, at: eocdOffset) == 0x0605_4B50)
        let cdCountOnDisk = Int(readUInt16LE(data, at: eocdOffset + 8))
        let cdCountTotal = Int(readUInt16LE(data, at: eocdOffset + 10))
        let cdSize = Int(readUInt32LE(data, at: eocdOffset + 12))
        let cdOffset = Int(readUInt32LE(data, at: eocdOffset + 16))
        #expect(cdCountOnDisk == cdCountTotal)
        #expect(cdOffset + cdSize == eocdOffset)

        var files: [String: Data] = [:]
        var crcs: [String: UInt32] = [:]
        var cursor = cdOffset

        for _ in 0..<cdCountTotal {
            #expect(readUInt32LE(data, at: cursor) == 0x0201_4B50)
            let method = readUInt16LE(data, at: cursor + 10)
            let cdCRC = readUInt32LE(data, at: cursor + 16)
            let compSize = Int(readUInt32LE(data, at: cursor + 20))
            let uncompSize = Int(readUInt32LE(data, at: cursor + 24))
            let nameLen = Int(readUInt16LE(data, at: cursor + 28))
            let extraLen = Int(readUInt16LE(data, at: cursor + 30))
            let commentLen = Int(readUInt16LE(data, at: cursor + 32))
            let localOffset = Int(readUInt32LE(data, at: cursor + 42))

            #expect(method == 0) // Store
            #expect(compSize == uncompSize)

            let nameStart = cursor + 46
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let name = try #require(String(data: nameData, encoding: .utf8))

            // Cross-check Local File Header at localOffset
            #expect(readUInt32LE(data, at: localOffset) == 0x0403_4B50)
            let localCRC = readUInt32LE(data, at: localOffset + 14)
            let localCompSize = Int(readUInt32LE(data, at: localOffset + 18))
            let localUncompSize = Int(readUInt32LE(data, at: localOffset + 22))
            let localNameLen = Int(readUInt16LE(data, at: localOffset + 26))
            let localExtraLen = Int(readUInt16LE(data, at: localOffset + 28))

            #expect(localCRC == cdCRC)
            #expect(localCompSize == compSize)
            #expect(localUncompSize == uncompSize)
            #expect(localNameLen == nameLen)

            let payloadStart = localOffset + 30 + localNameLen + localExtraLen
            let payload = data.subdata(in: payloadStart..<(payloadStart + compSize))
            let computedCRC = PortableArchiveBuilder.ieeeCRC32(payload)
            #expect(computedCRC == cdCRC)

            files[name] = payload
            crcs[name] = cdCRC
            cursor = nameStart + nameLen + extraLen + commentLen
        }

        #expect(cursor == eocdOffset)
        return ParsedZIPArchive(files: files, entryCRCs: crcs)
    }

    @Test("IEEE CRC-32 matches standard PKZIP check vector")
    func ieeeCRC32Vector() {
        #expect(PortableArchiveBuilder.ieeeCRC32(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(PortableArchiveBuilder.ieeeCRC32(Data()) == 0x0000_0000)
    }

    @Test("buildFullArchiveZIP creates a valid ZIP containing meals.json, meals.csv, recipes.json, targets.json, daily Markdown with photo embeds, and JPEG files")
    func fullArchiveZIPStructureAndContents() throws {
        let photoId = UUID()
        let photoBytes = SyntheticImageFactory.makeJPEG(width: 200, height: 150)

        var mealDay1 = TestFixtures.makeMeal(
            localDate: "2026-11-26",
            mealType: .breakfast,
            title: "Matcha Oats",
            calories: 410,
            protein: 24,
            carbs: 54,
            fat: 10
        )
        mealDay1.photoIds = []

        var mealDay2 = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .dinner,
            title: "Teriyaki Salmon Bowl",
            calories: 640,
            protein: 45,
            carbs: 62,
            fat: 22
        )
        mealDay2.photoIds = [photoId]

        let deletedMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .snack,
            title: "Tombstoned Cookie",
            calories: 250,
            deletedAt: TestFixtures.fixedDate("2026-11-27T18:00:00Z")
        )

        let recipe = Recipe(
            name: "Batch Chicken Chili",
            defaultMealType: .dinner,
            totalServings: 4.0,
            notes: "Freezes nicely",
            items: mealDay2.items,
            createdAt: TestFixtures.fixedDate("2026-11-25T10:00:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-25T10:00:00Z")
        )

        let targets = MacroTargets(caloriesKcal: 2250, proteinG: 165, carbsG: 230, fatG: 75)
        let exportedAt = TestFixtures.fixedDate("2026-11-27T20:15:30Z")

        let zipData = try PortableArchiveBuilder.buildFullArchiveZIP(
            meals: [mealDay1, mealDay2, deletedMeal],
            foodItems: DefaultUSDAStaples.catalog(now: exportedAt),
            recipes: [recipe],
            targets: targets,
            photosById: [photoId: photoBytes],
            appVersion: "1.2.0",
            exportedAt: exportedAt
        )

        let parsed = try parseAndValidateZIP(zipData)
        let expectedNames: Set<String> = [
            "meals.json",
            "meals.csv",
            "recipes.json",
            "targets.json",
            "daily/2026-11-26.md",
            "daily/2026-11-27.md",
            "photos/\(photoId.uuidString).jpg",
        ]
        #expect(Set(parsed.files.keys) == expectedNames)

        // Verify meals.json is losslessly re-importable via DiaryJSONImporter including recipes & targets
        let mealsJSON = try #require(parsed.files["meals.json"])
        let reimported = try DiaryJSONImporter.parse(data: mealsJSON)
        #expect(reimported.meals.count == 2)
        #expect(!reimported.meals.contains { $0.title == "Tombstoned Cookie" })
        #expect(reimported.recipes == [recipe])
        #expect(reimported.targets == targets)

        // Verify meals.csv contains both active meals
        let mealsCSVData = try #require(parsed.files["meals.csv"])
        let mealsCSV = try #require(String(data: mealsCSVData, encoding: .utf8))
        #expect(mealsCSV.contains("Matcha Oats"))
        #expect(mealsCSV.contains("Teriyaki Salmon Bowl"))
        #expect(!mealsCSV.contains("Tombstoned Cookie"))

        // Verify recipes.json round-trips
        let recipesData = try #require(parsed.files["recipes.json"])
        let decodedRecipes = try NomNomJSON.makeDecoder().decode([Recipe].self, from: recipesData)
        #expect(decodedRecipes == [recipe])

        // Verify targets.json round-trips
        let targetsData = try #require(parsed.files["targets.json"])
        let decodedTargets = try NomNomJSON.makeDecoder().decode(MacroTargets.self, from: targetsData)
        #expect(decodedTargets == targets)

        // Verify daily Markdown includes Obsidian photo embed for Nov 27 and omits it for Nov 26
        let md26Data = try #require(parsed.files["daily/2026-11-26.md"])
        let md26 = try #require(String(data: md26Data, encoding: .utf8))
        #expect(md26.contains("Matcha Oats"))
        #expect(!md26.contains("![[../photos/"))

        let md27Data = try #require(parsed.files["daily/2026-11-27.md"])
        let md27 = try #require(String(data: md27Data, encoding: .utf8))
        #expect(md27.contains("Teriyaki Salmon Bowl"))
        #expect(md27.contains("![[../photos/\(photoId.uuidString).jpg]]"))

        // Verify photo bytes match verbatim
        let extractedPhoto = try #require(parsed.files["photos/\(photoId.uuidString).jpg"])
        #expect(extractedPhoto == photoBytes)

        #if os(macOS)
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip") {
            let tempZIP = FileManager.default.temporaryDirectory
                .appendingPathComponent("nomnom-archive-\(UUID().uuidString).zip")
            try zipData.write(to: tempZIP, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tempZIP) }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-t", tempZIP.path]
            let outputPipe = Pipe()
            process.standardOutput = outputPipe
            process.standardError = outputPipe
            try process.run()
            process.waitUntilExit()

            let outputText = String(data: outputPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            #expect(process.terminationStatus == 0, "unzip -t failed: \(outputText)")
            #expect(outputText.contains("No errors detected"))
        }
        #endif
    }

    @Test("O(M) buildFullArchiveZIP scales across hundreds of distinct dates with valid target frontmatter and CRCs")
    func linearScaleArchiveAcrossManyDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = TestFixtures.fixedDate("2025-01-01T12:00:00Z")

        var meals: [Meal] = []
        meals.reserveCapacity(400)
        for day in 0..<200 {
            let dayDate = calendar.date(byAdding: .day, value: day, to: start)!
            let localDate = NomNomAppStore.localDateString(for: dayDate, timeZone: calendar.timeZone)
            meals.append(
                TestFixtures.makeMeal(
                    localDate: localDate,
                    eatenAt: dayDate,
                    mealType: .breakfast,
                    title: "Breakfast \(day)",
                    calories: 450
                )
            )
            meals.append(
                TestFixtures.makeMeal(
                    localDate: localDate,
                    eatenAt: dayDate.addingTimeInterval(18_000),
                    mealType: .dinner,
                    title: "Dinner \(day)",
                    calories: 700
                )
            )
        }

        let targets = DailyNutritionTargets(caloriesKcal: 2300, proteinG: 170, carbsG: 240, fatG: 70)
        let zipData = try PortableArchiveBuilder.buildFullArchiveZIP(
            meals: meals,
            foodItems: [],
            recipes: [],
            targets: targets,
            photosById: [:],
            appVersion: "1.3.0",
            exportedAt: start
        )

        let parsed = try parseAndValidateZIP(zipData)
        // 4 core files (meals.json, meals.csv, recipes.json, targets.json) + 200 daily notes
        #expect(parsed.files.count == 204)
        let firstNoteData = try #require(parsed.files["daily/2025-01-01.md"])
        let firstNote = try #require(String(data: firstNoteData, encoding: .utf8))
        #expect(firstNote.contains("target_calories_kcal: 2300"))
        #expect(firstNote.contains("calories_kcal: 1150"))
    }
}
