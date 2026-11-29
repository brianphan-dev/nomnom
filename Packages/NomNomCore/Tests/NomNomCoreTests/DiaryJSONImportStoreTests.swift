import Foundation
import NomNomCore
import NomNomShared
import Testing

@Suite("NomNomAppStore & LocalDiaryStore Lossless JSON Import")
struct DiaryJSONImportStoreTests {
    private let baseURL = URL(string: "https://api.nomnom.test")!
    private let utcTimeZone = TimeZone(secondsFromGMT: 0)!

    @MainActor
    private func makeStore(anchorISO: String = "2026-11-27T12:00:00Z") throws -> (NomNomAppStore, LocalDiaryStore) {
        let localStore = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore()
        let apiClient = NomNomAPIClient(baseURL: baseURL, credentialStore: credentials)
        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            apiBaseURL: baseURL,
            selectedDate: TestFixtures.fixedDate(anchorISO),
            timeZone: utcTimeZone
        )
        return (appStore, localStore)
    }

    private func makeSampleArchiveData() throws -> (data: Data, breakfast: Meal, lunch: Meal, customFood: FoodItem) {
        let tBreakfast = TestFixtures.fixedDate("2026-11-27T08:15:00Z")
        let tLunch = TestFixtures.fixedDate("2026-11-27T13:00:00Z")
        let breakfastId = UUID(uuidString: "33333333-3333-4333-8333-333333333301")!
        let lunchId = UUID(uuidString: "33333333-3333-4333-8333-333333333302")!

        let breakfast = Meal(
            id: breakfastId,
            localDate: "2026-11-27",
            eatenAt: tBreakfast,
            timezoneId: "UTC",
            mealType: .breakfast,
            title: "Greek Yogurt & Granola",
            notes: "Pre-run bowl.\nAdded cinnamon + extra blueberries; felt energized.",
            captureMethod: .photoAI,
            aiStatus: .analyzed,
            items: [
                MealEntryItem(
                    mealId: breakfastId,
                    displayName: "Greek Yogurt 2%",
                    brand: "Fage",
                    servingLabel: "1 cup",
                    quantity: 1.0,
                    gramWeight: 200,
                    portionMultiplier: 1.0,
                    confidence: 0.94,
                    nutrition: NutritionSnapshot(
                        caloriesKcal: 150,
                        proteinG: 20,
                        carbsG: 8,
                        fatG: 4,
                        fiberG: 0,
                        sugarG: 6,
                        sodiumMg: 70
                    )
                ),
                MealEntryItem(
                    mealId: breakfastId,
                    displayName: "Honey Almond Granola",
                    brand: "Purely Elizabeth",
                    servingLabel: "1/2 cup",
                    quantity: 1.0,
                    gramWeight: 50,
                    portionMultiplier: 1.5,
                    confidence: 0.87,
                    nutrition: NutritionSnapshot(
                        caloriesKcal: 200,
                        proteinG: 4,
                        carbsG: 30,
                        fatG: 7,
                        fiberG: 4,
                        sugarG: 10
                    )
                ),
            ],
            createdAt: tBreakfast,
            updatedAt: tBreakfast
        )

        let lunch = Meal(
            id: lunchId,
            localDate: "2026-11-26",
            eatenAt: tLunch.addingTimeInterval(-86_400),
            timezoneId: "UTC",
            mealType: .lunch,
            title: "Teriyaki Salmon Rice Bowl",
            notes: "Light glaze on the side.",
            captureMethod: .manualDB,
            aiStatus: .none,
            items: [
                MealEntryItem(
                    mealId: lunchId,
                    displayName: "Grilled Salmon",
                    servingLabel: "1 fillet",
                    quantity: 1.0,
                    gramWeight: 150,
                    nutrition: NutritionSnapshot(caloriesKcal: 300, proteinG: 34, carbsG: 0, fatG: 18),
                    ingredients: [
                        IngredientEstimate(
                            name: "Olive oil",
                            category: .oil,
                            estimatedGrams: 10,
                            nutrition: NutritionSnapshot(caloriesKcal: 88, proteinG: 0, carbsG: 0, fatG: 10),
                            isOptionalEstimate: true,
                            isIncluded: true
                        ),
                        IngredientEstimate(
                            name: "Spicy mayo",
                            category: .sauce,
                            estimatedGrams: 15,
                            nutrition: NutritionSnapshot(caloriesKcal: 90, proteinG: 0, carbsG: 1, fatG: 10),
                            isOptionalEstimate: true,
                            isIncluded: false
                        ),
                    ]
                ),
                MealEntryItem(
                    mealId: lunchId,
                    displayName: "Jasmine Rice",
                    servingLabel: "1 cup cooked",
                    quantity: 1.0,
                    gramWeight: 158,
                    nutrition: NutritionSnapshot(caloriesKcal: 205, proteinG: 4, carbsG: 45, fatG: 0.5)
                ),
            ],
            createdAt: tLunch.addingTimeInterval(-86_400),
            updatedAt: tLunch.addingTimeInterval(-86_400)
        )

        let customFood = FoodItem(
            id: UUID(uuidString: "44444444-4444-4444-8444-444444444401")!,
            name: "Matcha Whey Isolate",
            brand: "NomNom Pantry",
            barcode: "0098765432109",
            source: .custom,
            nutritionPer100g: NutritionSnapshot(caloriesKcal: 375, proteinG: 82, carbsG: 6, fatG: 2),
            servingOptions: [ServingOption(label: "1 scoop (32g)", gramWeight: 32, isDefault: true)],
            isFavorite: true,
            createdAt: tBreakfast,
            updatedAt: tBreakfast
        )

        let export = PortableExporter.makeDiaryExport(
            meals: [breakfast, lunch],
            foodItems: [customFood],
            appVersion: "1.0.0",
            exportedAt: tLunch
        )
        let data = try PortableExporter.encodeJSON(export)
        return (data, breakfast, lunch, customFood)
    }

    @Test("Lossless JSON import persists multi-item meals, verbatim notes, food items, import fingerprints, and sync outbox")
    @MainActor
    func losslessJSONImportAndSkipIdempotency() async throws {
        let (appStore, localStore) = try makeStore()
        let sample = try makeSampleArchiveData()

        // First import into clean database
        let first = try await appStore.importDiaryJSON(sample.data, policy: .skip)
        #expect(first.source == "Nom Nom JSON")
        #expect(first.importedCount == 2)
        #expect(first.skippedCount == 0)
        #expect(first.replacedCount == 0)
        #expect(first.warnings.isEmpty)

        // Verify todayMeals & totals on 2026-11-27 (150 + 200*1.5 = 450 kcal)
        #expect(appStore.todayMeals.count == 1)
        let restoredBreakfast = try #require(appStore.todayMeals.first)
        #expect(restoredBreakfast.id == sample.breakfast.id)
        #expect(restoredBreakfast.title == "Greek Yogurt & Granola")
        #expect(restoredBreakfast.notes == "Pre-run bowl.\nAdded cinnamon + extra blueberries; felt energized.")
        #expect(restoredBreakfast.items.count == 2)
        #expect(restoredBreakfast.items[0].brand == "Fage")
        #expect(restoredBreakfast.items[1].portionMultiplier == 1.5)
        #expect(appStore.todayTotals.caloriesKcal == 450)

        // Verify 2026-11-26 lunch preserved optional ingredients & notes
        let nov26Meals = try await localStore.meals(forLocalDate: "2026-11-26")
        #expect(nov26Meals.count == 1)
        let restoredLunch = try #require(nov26Meals.first)
        #expect(restoredLunch.notes == "Light glaze on the side.")
        #expect(restoredLunch.items.count == 2)
        #expect(restoredLunch.items[0].ingredients.count == 2)
        #expect(restoredLunch.items[0].ingredients[0].isIncluded == true)
        #expect(restoredLunch.items[0].ingredients[1].isIncluded == false)
        #expect(restoredLunch.totalNutrition.caloriesKcal == 593) // 300 + 88 + 205

        // Verify custom FoodItem persisted & indexed in FTS5 + barcode lookup
        let ftsMatches = try await appStore.searchFoods("Matcha Whey")
        #expect(ftsMatches.contains { $0.id == sample.customFood.id })
        let barcodeResult = try await appStore.lookupBarcode("0098765432109")
        #expect(barcodeResult.found == true)
        #expect(barcodeResult.cached == true)
        #expect(barcodeResult.foodItem?.id == sample.customFood.id)

        // Verify import_fingerprints recorded and sync_outbox enqueued 2 meal upserts
        let fingerprints = try await localStore.existingImportFingerprints(source: "nomnom_json")
        #expect(fingerprints.count == 2)
        let outboxAfterFirst = try await localStore.pendingOutboxMutations()
        #expect(outboxAfterFirst.count == 2)
        #expect(outboxAfterFirst.allSatisfy { $0.entityType == .meal && $0.op == .upsert })
        #expect(appStore.queuedCount == 2)

        // Re-importing the exact same JSON with .skip must be completely idempotent
        let second = try await appStore.importDiaryJSON(sample.data, policy: .skip)
        #expect(second.importedCount == 0)
        #expect(second.skippedCount == 2)
        #expect(second.replacedCount == 0)
        #expect(try await localStore.allMeals(includeDeleted: false).count == 2)
        // Zero new outbox entries added on duplicate skip
        #expect(try await localStore.pendingOutboxCount() == 2)
    }

    @Test("keepBoth and replaceDate policies persist accurately and enqueue corresponding outbox mutations")
    @MainActor
    func keepBothAndReplaceDatePolicies() async throws {
        let (appStore, localStore) = try makeStore()
        let sample = try makeSampleArchiveData()

        // Seed an unrelated meal on 2026-11-25 that must survive replaceDate for Nov 26-27
        let earlierMeal = TestFixtures.makeMeal(
            localDate: "2026-11-25",
            mealType: .dinner,
            title: "Unaffected Earlier Dinner",
            calories: 710
        )
        try await appStore.logMeal(earlierMeal)
        #expect(try await localStore.pendingOutboxCount() == 1)

        // First import (2 meals on Nov 26 & Nov 27)
        let first = try await appStore.importDiaryJSON(sample.data, policy: .skip)
        #expect(first.importedCount == 2)
        #expect(try await localStore.allMeals(includeDeleted: false).count == 3)
        #expect(try await localStore.pendingOutboxCount() == 3)

        // Policy: .keepBoth inserts fresh copies even with colliding UUIDs in JSON
        let keptBoth = try await appStore.importDiaryJSON(sample.data, policy: .keepBoth)
        #expect(keptBoth.importedCount == 2)
        #expect(keptBoth.skippedCount == 0)
        #expect(keptBoth.replacedCount == 0)

        let nov27AfterKeepBoth = try await localStore.meals(forLocalDate: "2026-11-27")
        #expect(nov27AfterKeepBoth.count == 2)
        #expect(Set(nov27AfterKeepBoth.map(\.id)).count == 2)
        #expect(nov27AfterKeepBoth.allSatisfy { $0.notes == sample.breakfast.notes && $0.items.count == 2 })
        #expect(try await localStore.allMeals(includeDeleted: false).count == 5)
        #expect(try await localStore.pendingOutboxCount() == 5)

        // Policy: .replaceDate soft-deletes all 4 active meals on Nov 26 & Nov 27, leaves Nov 25 intact, and inserts 2 fresh meals
        let replaced = try await appStore.importDiaryJSON(sample.data, policy: .replaceDate)
        #expect(replaced.importedCount == 2)
        #expect(replaced.skippedCount == 0)
        #expect(replaced.replacedCount == 4)

        let activeMeals = try await localStore.allMeals(includeDeleted: false)
        #expect(activeMeals.count == 3) // 1 on Nov 25 + 1 on Nov 26 + 1 on Nov 27
        #expect(try await localStore.meals(forLocalDate: "2026-11-25").map(\.id) == [earlierMeal.id])
        #expect(appStore.todayMeals.count == 1)
        #expect(appStore.todayTotals.caloriesKcal == 450)

        // Outbox now has: 5 previous upserts + 4 deletes + 2 replacement upserts = 11 mutations
        let outbox = try await localStore.pendingOutboxMutations()
        #expect(outbox.count == 11)
        #expect(outbox.filter { $0.op == .delete }.count == 4)
        #expect(outbox.filter { $0.op == .upsert }.count == 7)
    }

    @Test("Exported archive from one NomNomAppStore imports losslessly into another store and syncs cleanly")
    @MainActor
    func exportFromOneStoreAndImportIntoAnother() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            switch (request.httpMethod, url.path) {
            case ("POST", "/v1/sync/push"):
                let req = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerSyncPushRequest.self,
                    from: try #require(body)
                )
                let res = ServerWireAdapter.ServerSyncPushResponse(
                    idempotencyKey: req.idempotencyKey,
                    appliedCount: req.mutations.count,
                    latestSyncSeq: 50,
                    meals: req.mutations.compactMap(\.meal)
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(res)
                )
            case ("GET", "/v1/sync/changes"):
                let changes = ServerWireAdapter.ServerSyncChangesResponse(
                    changes: [],
                    nextSeq: 50,
                    hasMore: false
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(changes)
                )
            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        // Source store logs a multi-item meal with notes and exports JSON
        let (sourceApp, _) = try makeStore()
        let mealId = UUID()
        let originalMeal = Meal(
            id: mealId,
            localDate: "2026-11-27",
            eatenAt: TestFixtures.fixedDate("2026-11-27T18:30:00Z"),
            timezoneId: "UTC",
            mealType: .dinner,
            title: "Pho Tai & Spring Rolls",
            notes: "Extra basil, lime, and jalapenos.\nBroth was super rich!",
            captureMethod: .photoAI,
            aiStatus: .analyzed,
            items: [
                MealEntryItem(
                    mealId: mealId,
                    displayName: "Pho Tai",
                    servingLabel: "1 large bowl",
                    nutrition: NutritionSnapshot(caloriesKcal: 620, proteinG: 42, carbsG: 78, fatG: 14)
                ),
                MealEntryItem(
                    mealId: mealId,
                    displayName: "Shrimp Spring Rolls",
                    servingLabel: "2 rolls",
                    nutrition: NutritionSnapshot(caloriesKcal: 210, proteinG: 14, carbsG: 28, fatG: 4)
                ),
            ],
            createdAt: TestFixtures.fixedDate("2026-11-27T18:30:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-27T18:30:00Z")
        )
        try await sourceApp.logMeal(originalMeal)
        let exportedData = try await sourceApp.exportDiaryJSON(appVersion: "1.0.0")

        // Destination store imports exportedData and runs syncNow()
        let destLocal = try LocalDiaryStore.inMemory()
        let creds = InMemoryCredentialStore(initialValues: [
            .accessToken: "valid-token",
            .refreshToken: "valid-refresh",
            .deviceId: "dest-device-1",
            .userId: UUID().uuidString,
        ])
        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: creds)
        let destApp = NomNomAppStore(
            store: destLocal,
            apiClient: apiClient,
            credentialStore: creds,
            selectedDate: TestFixtures.fixedDate("2026-11-27T12:00:00Z"),
            timeZone: utcTimeZone
        )

        let summary = try await destApp.importDiaryJSON(exportedData, policy: .skip)
        #expect(summary.importedCount == 1)
        #expect(destApp.todayMeals.count == 1)
        #expect(destApp.todayMeals[0].items.count == 2)
        #expect(destApp.todayMeals[0].notes == originalMeal.notes)
        #expect(destApp.todayTotals.caloriesKcal == 830)
        #expect(destApp.queuedCount == 1)

        // Re-importing exportedData into the original source store skips the already-present meal!
        let reimportIntoSource = try await sourceApp.importDiaryJSON(exportedData, policy: .skip)
        #expect(reimportIntoSource.importedCount == 0)
        #expect(reimportIntoSource.skippedCount == 1)

        // Drain outbox via syncNow on destination store
        let syncReport = try await destApp.syncNow()
        #expect(syncReport.pushedCount == 1)
        #expect(destApp.queuedCount == 0)
        #expect(destApp.syncStatus == .synced)
    }

    @Test("Opt-in real MFP 14.7k-meal scale benchmark (parse -> SQLite import -> recentMeals -> ZIP -> SyncEngine)")
    @MainActor
    func realMFPScaleBenchmarkWhenEnabled() async throws {
        guard let mfpPath = ProcessInfo.processInfo.environment["NOMNOM_MFP_BENCHMARK_JSON"],
              !mfpPath.isEmpty,
              FileManager.default.fileExists(atPath: mfpPath)
        else {
            return
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-mfp-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("bench.sqlite")
        let localStore = try LocalDiaryStore(url: dbURL)

        let t0 = Date()
        let rawData = try Data(contentsOf: URL(fileURLWithPath: mfpPath))
        let parsed = try DiaryJSONImporter.parse(data: rawData)
        let parseSec = Date().timeIntervalSince(t0)

        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let pushBatches = LockedCounter()
        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            switch (request.httpMethod, url.path) {
            case ("POST", "/v1/sync/push"):
                let req = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerSyncPushRequest.self,
                    from: try #require(body)
                )
                let seq = Int64(pushBatches.increment(by: req.mutations.count))
                let res = ServerWireAdapter.ServerSyncPushResponse(
                    idempotencyKey: req.idempotencyKey,
                    appliedCount: req.mutations.count,
                    latestSyncSeq: seq,
                    meals: []
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(res)
                )
            case ("GET", "/v1/sync/changes"):
                let changes = ServerWireAdapter.ServerSyncChangesResponse(
                    changes: [],
                    nextSeq: Int64(pushBatches.current()),
                    hasMore: false
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(changes)
                )
            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        let creds = InMemoryCredentialStore(initialValues: [
            .accessToken: "bench-access",
            .refreshToken: "bench-refresh",
            .deviceId: "bench-device",
            .userId: UUID().uuidString,
        ])
        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: creds)
        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: creds,
            selectedDate: TestFixtures.fixedDate("2026-11-28T12:00:00Z"),
            timeZone: utcTimeZone
        )

        let tImport = Date()
        let summary = try await appStore.importParsedDiaryJSON(parsed, policy: .skip)
        let importSec = Date().timeIntervalSince(tImport)
        #expect(summary.importedCount == parsed.meals.count)
        #expect(summary.importedCount >= 14_000)

        // Verify indexed recentMeals(limit: 20) latency at 14.7k scale
        let tRecent = Date()
        let recent = try await localStore.recentMeals(limit: 20)
        let recentMs = Date().timeIntervalSince(tRecent) * 1000.0
        #expect(recent.count == 20)
        #expect(recentMs < 250.0)

        // Verify O(M) ZIP archive build across all 4,190 distinct dates
        let tZip = Date()
        let allMeals = try await localStore.allMeals(includeDeleted: false)
        let zipData = try PortableArchiveBuilder.buildFullArchiveZIP(
            meals: allMeals,
            foodItems: [],
            recipes: [],
            targets: .default,
            photosById: [:],
            appVersion: "0.1.0"
        )
        let zipSec = Date().timeIntervalSince(tZip)
        #expect(!zipData.isEmpty)

        // Verify SyncEngine drains all ~148 batches cleanly with zero remaining outbox
        let tSync = Date()
        let report = try await appStore.syncNow()
        let syncSec = Date().timeIntervalSince(tSync)
        #expect(report.pushedCount == parsed.meals.count)
        #expect(appStore.queuedCount == 0)

        // Verify re-import under .skip is 100% idempotent
        let tReimport = Date()
        let reimport = try await appStore.importParsedDiaryJSON(parsed, policy: .skip)
        let reimportSec = Date().timeIntervalSince(tReimport)
        #expect(reimport.importedCount == 0)
        #expect(reimport.skippedCount == parsed.meals.count)

        print(
            String(
                format: "MFP_BENCHMARK meals=%d parse=%.2fs import=%.2fs recent20=%.1fms zip=%.2fs(%.1fMB) sync=%.2fs reimportSkip=%.2fs",
                parsed.meals.count,
                parseSec,
                importSec,
                recentMs,
                zipSec,
                Double(zipData.count) / 1_048_576.0,
                syncSec,
                reimportSec
            )
        )
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment(by delta: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += delta
        return value
    }

    func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
