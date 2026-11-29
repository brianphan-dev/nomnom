import Foundation
import NomNomCore
import NomNomShared
import SQLite3
import Testing

@Suite("LocalDiaryStore (Native SQLite3 + FTS5 + Atomic Outbox)")
struct LocalDiaryStoreTests {
    @Test("File-backed SQLite persists meals across database reopen")
    func fileBackedPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-store-test-\(UUID().uuidString)", isDirectory: true)
        let dbURL = tempDir.appendingPathComponent("diary.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let meal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .breakfast,
            title: "Greek Yogurt & Berries",
            calories: 340,
            protein: 28,
            carbs: 36,
            fat: 8
        )

        do {
            let store = try LocalDiaryStore(url: dbURL)
            try await store.saveMeal(meal)
        }

        // Reopen from disk to confirm durability.
        let reopened = try LocalDiaryStore(url: dbURL)
        let loaded = try await reopened.meals(forLocalDate: "2026-11-27")
        #expect(loaded.count == 1)
        #expect(loaded.first?.id == meal.id)
        #expect(loaded.first?.title == "Greek Yogurt & Berries")
        #expect(loaded.first?.totalNutrition.caloriesKcal == 340)
    }

    @Test("Saving, editing, and soft-deleting a meal atomically enqueues outbox mutations")
    func atomicOutboxEnqueueOnSaveAndDelete() async throws {
        let store = try LocalDiaryStore.inMemory()
        var meal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .lunch,
            title: "Chicken Teriyaki Bowl",
            calories: 650,
            protein: 45,
            carbs: 72,
            fat: 18
        )

        try await store.saveMeal(meal)

        let afterSave = try await store.pendingOutboxMutations()
        #expect(afterSave.count == 1)
        #expect(afterSave[0].entityType == .meal)
        #expect(afterSave[0].entityId == meal.id)
        #expect(afterSave[0].op == .upsert)
        #expect(!afterSave[0].idempotencyKey.isEmpty)

        let decodedMutation = try afterSave[0].toSyncMutation()
        #expect(decodedMutation.mutationId == afterSave[0].id)
        #expect(decodedMutation.op == .upsert)
        if case let .meal(payloadMeal) = decodedMutation.payload {
            #expect(payloadMeal.id == meal.id)
            #expect(payloadMeal.title == "Chicken Teriyaki Bowl")
        } else {
            Issue.record("Expected .meal payload in SyncMutation")
        }

        // Edit meal -> second outbox upsert enqueued.
        meal.title = "Chicken Teriyaki Bowl (Half Rice)"
        meal.updatedAt = TestFixtures.fixedDate("2026-11-27T13:00:00Z")
        try await store.saveMeal(meal)
        #expect(try await store.pendingOutboxCount() == 2)

        // Soft-delete meal -> hides from active queries and enqueues delete mutation.
        let deleteTime = TestFixtures.fixedDate("2026-11-27T13:15:00Z")
        try await store.softDeleteMeal(id: meal.id, at: deleteTime)

        #expect(try await store.meals(forLocalDate: "2026-11-27").isEmpty)
        let persisted = try await store.meal(id: meal.id)
        #expect(persisted?.isDeleted == true)

        let allOutbox = try await store.pendingOutboxMutations()
        #expect(allOutbox.count == 3)
        #expect(allOutbox.last?.op == .delete)
        #expect(allOutbox.last?.entityId == meal.id)
        #expect(allOutbox.last?.payloadJSON == nil)

        // Marking mutations completed drains outbox.
        try await store.markOutboxCompleted(ids: allOutbox.map(\.id))
        #expect(try await store.pendingOutboxCount() == 0)
    }

    @Test("FTS5 food search supports prefix matching, brands, barcodes, and punctuation safely")
    func fts5FoodSearchAndRecents() async throws {
        let store = try LocalDiaryStore.inMemory()
        let now = TestFixtures.fixedDate("2026-11-27T12:00:00Z")

        let seeded = try await store.seedFoodItemsIfEmpty(DefaultUSDAStaples.catalog(now: now))
        #expect(seeded >= 15)
        // Second seed call must be a no-op.
        #expect(try await store.seedFoodItemsIfEmpty(DefaultUSDAStaples.catalog(now: now)) == 0)

        let customBar = FoodItem(
            name: "Protein Bar — Peanut Butter Crunch!",
            brand: "NomNom Kitchen",
            barcode: "0012345678905",
            source: .custom,
            nutritionPer100g: NutritionSnapshot(caloriesKcal: 390, proteinG: 32, carbsG: 36, fatG: 14),
            servingOptions: [ServingOption(label: "1 bar (60g)", gramWeight: 60, isDefault: true)],
            isFavorite: true,
            lastUsedAt: now.addingTimeInterval(600),
            createdAt: now,
            updatedAt: now
        )
        try await store.saveFoodItem(customBar)

        // Prefix search
        let chickenResults = try await store.searchLocalFoods(query: "chick", limit: 10)
        #expect(chickenResults.contains { $0.name.localizedCaseInsensitiveContains("Chicken Breast") })

        // Brand + multi-word prefix search with punctuation / FTS reserved operators
        let brandResults = try await store.searchLocalFoods(query: "NomNom (peanut)!", limit: 10)
        #expect(brandResults.first?.id == customBar.id)

        // Barcode lookup
        let barcodeMatch = try await store.foodItem(byBarcode: "0012345678905")
        #expect(barcodeMatch?.id == customBar.id)

        // Recents prioritize favorites and most recently used
        let recents = try await store.recentFoods(limit: 5)
        #expect(recents.first?.id == customBar.id)
    }

    @Test("mealsInDateRange aggregates weekly entries accurately and excludes tombstones")
    func mealsInDateRangeWeeklyAggregation() async throws {
        let store = try LocalDiaryStore.inMemory()

        let d1 = TestFixtures.makeMeal(localDate: "2026-11-21", title: "Day 1 Breakfast", calories: 450)
        let d2 = TestFixtures.makeMeal(localDate: "2026-11-23", title: "Day 3 Lunch", calories: 700)
        let d3 = TestFixtures.makeMeal(localDate: "2026-11-27", title: "Day 7 Dinner", calories: 820)
        let deleted = TestFixtures.makeMeal(localDate: "2026-11-25", title: "Deleted Snack", calories: 300)
        let outside = TestFixtures.makeMeal(localDate: "2026-11-19", title: "Old Meal", calories: 999)

        for meal in [d1, d2, d3, deleted, outside] {
            try await store.saveMeal(meal, enqueueSync: false)
        }
        try await store.softDeleteMeal(id: deleted.id, enqueueSync: false)

        let weekMeals = try await store.mealsInDateRange(from: "2026-11-21", to: "2026-11-27")
        #expect(weekMeals.map(\.id) == [d1.id, d2.id, d3.id])
        let totalKcal = NutritionSnapshot.sum(weekMeals.map(\.totalNutrition)).caloriesKcal
        #expect(totalKcal == 1970)
    }

    @Test("Remote upserts and tombstones advance sync cursor without re-enqueuing outbox")
    func remoteUpsertTombstoneAndCursor() async throws {
        let store = try LocalDiaryStore.inMemory()
        #expect(try await store.lastSyncSeq() == 0)
        #expect(try await store.lastSyncedAt() == nil)

        let remoteMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            title: "Remote Ramen",
            calories: 780,
            syncSeq: 41
        )
        try await store.upsertRemoteMeal(remoteMeal)
        #expect(try await store.pendingOutboxCount() == 0)
        #expect(try await store.meals(forLocalDate: "2026-11-27").count == 1)

        var tombstoned = remoteMeal
        tombstoned.deletedAt = TestFixtures.fixedDate("2026-11-27T18:00:00Z")
        tombstoned.updatedAt = TestFixtures.fixedDate("2026-11-27T18:00:00Z")
        tombstoned.syncSeq = 42

        let secondMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            title: "Remote Poke Bowl",
            calories: 590,
            syncSeq: 43
        )

        let serverTime = TestFixtures.fixedDate("2026-11-27T18:05:00Z")
        let changes = SyncChangesResponse(
            sinceSeq: 0,
            nextSeq: 43,
            hasMore: false,
            meals: [tombstoned, secondMeal],
            foodItems: [],
            photoAssets: [],
            serverTime: serverTime
        )

        try await store.applyRemoteChanges(changes)
        #expect(try await store.pendingOutboxCount() == 0)
        #expect(try await store.lastSyncSeq() == 43)
        #expect(try await store.lastSyncedAt() == serverTime)

        let activeMeals = try await store.meals(forLocalDate: "2026-11-27")
        #expect(activeMeals.count == 1)
        #expect(activeMeals.first?.id == secondMeal.id)
    }

    @Test("Import fingerprints persist and deduplicate deterministically")
    func importFingerprintDedupe() async throws {
        let store = try LocalDiaryStore.inMemory()
        let mealId = UUID()
        let fingerprint = MyFitnessPalParser.fingerprint(
            localDate: "2026-11-26",
            mealType: .lunch,
            caloriesKcal: 610,
            proteinG: 40,
            carbsG: 65,
            fatG: 18
        )

        #expect(try await store.hasImportFingerprint(fingerprint) == false)

        let importedMeal = TestFixtures.makeMeal(
            id: mealId,
            localDate: "2026-11-26",
            mealType: .lunch,
            title: "Lunch",
            calories: 610,
            protein: 40,
            carbs: 65,
            fat: 18,
            captureMethod: .importedMFP,
            dedupeFingerprint: fingerprint
        )

        try await store.applyImport(
            mealsToInsert: [importedMeal],
            source: CaptureMethod.importedMFP.rawValue,
            enqueueSync: true
        )

        #expect(try await store.hasImportFingerprint(fingerprint) == true)
        let mfpSet = try await store.existingImportFingerprints(source: CaptureMethod.importedMFP.rawValue)
        #expect(mfpSet.contains(fingerprint))
        #expect(try await store.pendingOutboxCount() == 1)
    }

    @Test("PhotoAssets persist by mealId and enqueue atomic outbox records")
    func photoAssetPersistenceAndOutbox() async throws {
        let store = try LocalDiaryStore.inMemory()
        let mealId = UUID()
        let now = TestFixtures.fixedDate("2026-11-27T12:00:00Z")
        let asset = PhotoAsset(
            mealId: mealId,
            localFilename: "meal-photo-1.heic",
            sha256Hash: PureSHA256.hex("synthetic-bytes"),
            r2ObjectKey: nil,
            mimeType: "image/heic",
            byteSize: 120_400,
            widthPx: 1200,
            heightPx: 900,
            uploadState: .localOnly,
            createdAt: now,
            updatedAt: now
        )

        try await store.savePhotoAsset(asset, enqueueSync: true)
        let fetched = try await store.photoAssets(forMealId: mealId)
        #expect(fetched.count == 1)
        #expect(fetched.first == asset)

        let outbox = try await store.pendingOutboxMutations()
        #expect(outbox.count == 1)
        #expect(outbox[0].entityType == .photoAsset)
        #expect(outbox[0].entityId == asset.id)

        var syncedAsset = asset
        syncedAsset.uploadState = .synced
        syncedAsset.r2ObjectKey = "users/u1/photos/\(asset.id.uuidString.lowercased()).heic"
        try await store.upsertRemotePhotoAsset(syncedAsset)

        let updated = try await store.photoAssets(forMealId: mealId)
        #expect(updated.first?.uploadState == .synced)
        #expect(updated.first?.r2ObjectKey == syncedAsset.r2ObjectKey)
        // Remote upsert must not add a second outbox row.
        #expect(try await store.pendingOutboxCount() == 1)
    }

    @Test("Recipes persist across reopen, update via upsert, and delete cleanly")
    func recipePersistenceAndCRUD() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-recipe-test-\(UUID().uuidString)", isDirectory: true)
        let dbURL = tempDir.appendingPathComponent("diary.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let t1 = TestFixtures.fixedDate("2026-11-26T10:00:00Z")
        let t2 = TestFixtures.fixedDate("2026-11-27T11:00:00Z")
        var oats = Recipe(
            name: "Overnight Protein Oats",
            defaultMealType: .breakfast,
            totalServings: 2.0,
            notes: "Use oat milk",
            items: [
                MealEntryItem(
                    displayName: "Rolled Oats",
                    servingLabel: "1 cup",
                    nutrition: NutritionSnapshot(caloriesKcal: 300, proteinG: 10, carbsG: 54, fatG: 6)
                ),
                MealEntryItem(
                    displayName: "Whey Isolate",
                    servingLabel: "2 scoops",
                    nutrition: NutritionSnapshot(caloriesKcal: 240, proteinG: 50, carbsG: 4, fatG: 2)
                ),
            ],
            createdAt: t1,
            updatedAt: t1
        )
        let chili = Recipe(
            name: "Turkey Chili",
            defaultMealType: .dinner,
            totalServings: 6.0,
            items: [
                MealEntryItem(
                    displayName: "Ground Turkey",
                    servingLabel: "1 lb",
                    nutrition: NutritionSnapshot(caloriesKcal: 720, proteinG: 90, carbsG: 0, fatG: 36)
                ),
            ],
            createdAt: t2,
            updatedAt: t2
        )

        do {
            let store = try LocalDiaryStore(url: dbURL)
            try await store.saveRecipe(oats)
            try await store.saveRecipe(chili)

            let all = try await store.allRecipes()
            #expect(all.map(\.id) == [chili.id, oats.id]) // newest updated_at first
        }

        let reopened = try LocalDiaryStore(url: dbURL)
        oats.name = "Overnight Berry Protein Oats"
        oats.updatedAt = TestFixtures.fixedDate("2026-11-28T09:00:00Z")
        try await reopened.saveRecipe(oats)

        let afterUpdate = try await reopened.allRecipes()
        #expect(afterUpdate.map(\.id) == [oats.id, chili.id])
        #expect(afterUpdate.first?.name == "Overnight Berry Protein Oats")
        #expect(try await reopened.recipe(id: oats.id)?.totalServings == 2.0)

        try await reopened.deleteRecipe(id: chili.id)
        #expect(try await reopened.allRecipes().map(\.id) == [oats.id])
        #expect(try await reopened.recipe(id: chili.id) == nil)
    }

    @Test("recentMeals excludes deleted, pending, and empty-item meals and orders by eaten_at DESC")
    func recentMealsFilteringAndOrdering() async throws {
        let store = try LocalDiaryStore.inMemory()

        let oldest = TestFixtures.makeMeal(
            localDate: "2026-11-25",
            eatenAt: TestFixtures.fixedDate("2026-11-25T08:00:00Z"),
            title: "Oldest Breakfast",
            calories: 400
        )
        let middle = TestFixtures.makeMeal(
            localDate: "2026-11-26",
            eatenAt: TestFixtures.fixedDate("2026-11-26T12:30:00Z"),
            title: "Middle Lunch",
            calories: 600
        )
        let newest = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            eatenAt: TestFixtures.fixedDate("2026-11-27T19:00:00Z"),
            title: "Newest Dinner",
            calories: 750
        )
        var pending = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            eatenAt: TestFixtures.fixedDate("2026-11-27T20:00:00Z"),
            title: "Analyzing Photo...",
            calories: 500
        )
        pending.aiStatus = .pending

        let emptyItems = Meal(
            localDate: "2026-11-27",
            eatenAt: TestFixtures.fixedDate("2026-11-27T21:00:00Z"),
            mealType: .snack,
            title: "Empty Draft",
            captureMethod: .manualDB,
            items: []
        )

        let deleted = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            eatenAt: TestFixtures.fixedDate("2026-11-27T22:00:00Z"),
            title: "Deleted Snack",
            calories: 200,
            deletedAt: TestFixtures.fixedDate("2026-11-27T22:05:00Z")
        )

        for meal in [oldest, middle, newest, pending, emptyItems, deleted] {
            try await store.saveMeal(meal, enqueueSync: false)
        }

        let recentAll = try await store.recentMeals(limit: 20)
        #expect(recentAll.map(\.id) == [newest.id, middle.id, oldest.id])

        let recentTop2 = try await store.recentMeals(limit: 2)
        #expect(recentTop2.map(\.id) == [newest.id, middle.id])
    }

    @Test("applyRemoteChanges and upsertRemoteMeal with empty photoIds preserve local single and multi-photo IDs and local metadata")
    func remoteSyncEmptyPhotoIdsPreservesLocalPhotosAndMetadata() async throws {
        let store = try LocalDiaryStore.inMemory()
        let singlePhoto = UUID()
        let multiPhoto1 = UUID()
        let multiPhoto2 = UUID()

        var singlePhotoMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .breakfast,
            title: "Avocado Toast",
            calories: 420,
            dedupeFingerprint: "local-fp-single"
        )
        singlePhotoMeal.photoIds = [singlePhoto]
        singlePhotoMeal.healthKitCorrelationId = "hk-corr-single"
        try await store.saveMeal(singlePhotoMeal, enqueueSync: false)

        var multiPhotoMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .lunch,
            title: "Bento Box",
            calories: 690,
            dedupeFingerprint: "local-fp-multi"
        )
        multiPhotoMeal.photoIds = [multiPhoto1, multiPhoto2]
        multiPhotoMeal.healthKitCorrelationId = "hk-corr-multi"
        try await store.saveMeal(multiPhotoMeal, enqueueSync: false)

        // Remote upsert with photoIds: [] and nil local-only metadata.
        var remoteSingle = singlePhotoMeal
        remoteSingle.title = "Avocado Toast (Synced)"
        remoteSingle.photoIds = []
        remoteSingle.healthKitCorrelationId = nil
        remoteSingle.dedupeFingerprint = nil
        remoteSingle.syncSeq = 11
        try await store.upsertRemoteMeal(remoteSingle)

        let storedSingle = try await store.meal(id: singlePhotoMeal.id)
        #expect(storedSingle?.title == "Avocado Toast (Synced)")
        #expect(storedSingle?.syncSeq == 11)
        #expect(storedSingle?.photoIds == [singlePhoto])
        #expect(storedSingle?.healthKitCorrelationId == "hk-corr-single")
        #expect(storedSingle?.dedupeFingerprint == "local-fp-single")

        // Remote sync pull batch with photoIds: [] for both single and multi-photo meals.
        var remoteSinglePull = remoteSingle
        remoteSinglePull.title = "Avocado Toast (Pulled)"
        remoteSinglePull.syncSeq = 12

        var remoteMultiPull = multiPhotoMeal
        remoteMultiPull.title = "Bento Box (Pulled)"
        remoteMultiPull.photoIds = []
        remoteMultiPull.healthKitCorrelationId = nil
        remoteMultiPull.dedupeFingerprint = nil
        remoteMultiPull.syncSeq = 13

        let serverTime = TestFixtures.fixedDate("2026-11-27T14:00:00Z")
        try await store.applyRemoteChanges(
            SyncChangesResponse(
                sinceSeq: 0,
                nextSeq: 13,
                hasMore: false,
                meals: [remoteSinglePull, remoteMultiPull],
                foodItems: [],
                photoAssets: [],
                serverTime: serverTime
            )
        )

        let afterPullSingle = try await store.meal(id: singlePhotoMeal.id)
        #expect(afterPullSingle?.title == "Avocado Toast (Pulled)")
        #expect(afterPullSingle?.photoIds == [singlePhoto])
        #expect(afterPullSingle?.healthKitCorrelationId == "hk-corr-single")
        #expect(afterPullSingle?.dedupeFingerprint == "local-fp-single")

        let afterPullMulti = try await store.meal(id: multiPhotoMeal.id)
        #expect(afterPullMulti?.title == "Bento Box (Pulled)")
        #expect(afterPullMulti?.syncSeq == 13)
        #expect(afterPullMulti?.photoIds == [multiPhoto1, multiPhoto2])
        #expect(afterPullMulti?.healthKitCorrelationId == "hk-corr-multi")
        #expect(afterPullMulti?.dedupeFingerprint == "local-fp-multi")
    }

    @Test("applyRemoteChanges with a single remote photoId preserves additional local multi-photo IDs without duplicates")
    func remoteSinglePhotoPreservesLocalMultiPhotosWithoutDuplicates() async throws {
        let store = try LocalDiaryStore.inMemory()
        let photo1 = UUID()
        let photo2 = UUID()
        let photo3 = UUID()

        var localMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .dinner,
            title: "Hot Pot Feast",
            calories: 850
        )
        localMeal.photoIds = [photo1, photo2, photo3]
        try await store.saveMeal(localMeal, enqueueSync: false)

        // Server wire contract carries only one photo_asset_id (photo1).
        var remoteMeal = localMeal
        remoteMeal.photoIds = [photo1]
        remoteMeal.syncSeq = 25

        try await store.applyRemoteChanges(
            SyncChangesResponse(
                sinceSeq: 0,
                nextSeq: 25,
                hasMore: false,
                meals: [remoteMeal],
                foodItems: [],
                photoAssets: [],
                serverTime: TestFixtures.fixedDate("2026-11-27T20:00:00Z")
            )
        )

        let merged = try await store.meal(id: localMeal.id)
        #expect(merged?.photoIds == [photo1, photo2, photo3])
        #expect(merged?.syncSeq == 25)
    }

    @Test("Explicit local photo removal via saveMeal stays empty after subsequent applyRemoteChanges pull")
    func explicitLocalPhotoRemovalStaysEmptyAfterRemotePull() async throws {
        let store = try LocalDiaryStore.inMemory()
        let photo1 = UUID()
        let photo2 = UUID()

        var meal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .lunch,
            title: "Poke Bowl",
            calories: 610
        )
        meal.photoIds = [photo1, photo2]
        try await store.saveMeal(meal, enqueueSync: false)
        #expect(try await store.meal(id: meal.id)?.photoIds == [photo1, photo2])

        // User explicitly removes all photos locally and pushes the edit.
        meal.photoIds = []
        meal.updatedAt = TestFixtures.fixedDate("2026-11-27T13:10:00Z")
        try await store.saveMeal(meal, enqueueSync: true)

        let outboxIds = try await store.pendingOutboxMutations().map(\.id)
        #expect(outboxIds.count == 1)
        try await store.markOutboxCompleted(ids: outboxIds)

        // Server echoes the updated meal back with photoIds: [].
        var remoteEcho = meal
        remoteEcho.syncSeq = 31
        try await store.applyRemoteChanges(
            SyncChangesResponse(
                sinceSeq: 0,
                nextSeq: 31,
                hasMore: false,
                meals: [remoteEcho],
                foodItems: [],
                photoAssets: [],
                serverTime: TestFixtures.fixedDate("2026-11-27T13:11:00Z")
            )
        )

        let persisted = try await store.meal(id: meal.id)
        #expect(persisted?.photoIds.isEmpty == true)
        #expect(persisted?.syncSeq == 31)
    }

    @Test("applyRemoteChanges skips meals with pending outbox mutations while advancing lastSyncSeq")
    func applyRemoteChangesDoesNotClobberPendingOutboxMeal() async throws {
        let store = try LocalDiaryStore.inMemory()
        let photoId = UUID()

        // Background AI analysis completed locally and enqueued an outbox upsert.
        var locallyAnalyzed = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .lunch,
            title: "Spicy Tuna Roll & Miso Soup",
            calories: 540,
            protein: 32,
            carbs: 62,
            fat: 16
        )
        locallyAnalyzed.aiStatus = .analyzed
        locallyAnalyzed.photoIds = [photoId]
        locallyAnalyzed.updatedAt = TestFixtures.fixedDate("2026-11-27T12:35:00Z")
        try await store.saveMeal(locallyAnalyzed, enqueueSync: true)
        #expect(try await store.pendingOutboxCount() == 1)

        // An earlier in-flight pull returns a stale .pending copy from the server alongside another meal.
        var staleRemoteCopy = TestFixtures.makeMeal(
            id: locallyAnalyzed.id,
            localDate: "2026-11-27",
            mealType: .lunch,
            title: "Analyzing Photo...",
            calories: 0,
            protein: 0,
            carbs: 0,
            fat: 0,
            syncSeq: 50
        )
        staleRemoteCopy.aiStatus = .pending
        staleRemoteCopy.photoIds = []

        let otherRemoteMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .snack,
            title: "Almonds",
            calories: 170,
            syncSeq: 51
        )

        let serverTime = TestFixtures.fixedDate("2026-11-27T12:36:00Z")
        try await store.applyRemoteChanges(
            SyncChangesResponse(
                sinceSeq: 0,
                nextSeq: 51,
                hasMore: false,
                meals: [staleRemoteCopy, otherRemoteMeal],
                foodItems: [],
                photoAssets: [],
                serverTime: serverTime
            )
        )

        // Pending local meal must NOT be regressed by the stale pull.
        let persistedLocal = try await store.meal(id: locallyAnalyzed.id)
        #expect(persistedLocal?.aiStatus == .analyzed)
        #expect(persistedLocal?.title == "Spicy Tuna Roll & Miso Soup")
        #expect(persistedLocal?.totalNutrition.caloriesKcal == 540)
        #expect(persistedLocal?.photoIds == [photoId])

        // Non-pending meal in the same batch is applied, cursor advances, and outbox remains intact.
        #expect(try await store.meal(id: otherRemoteMeal.id)?.title == "Almonds")
        #expect(try await store.lastSyncSeq() == 51)
        #expect(try await store.lastSyncedAt() == serverTime)
        #expect(try await store.pendingOutboxCount() == 1)
    }

    @Test("Remote tombstone still soft-deletes a non-pending local meal with photos cleanly")
    func remoteTombstoneSoftDeletesNonPendingMealWithPhotos() async throws {
        let store = try LocalDiaryStore.inMemory()
        let photo1 = UUID()
        let photo2 = UUID()

        var mealForBatch = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .dinner,
            title: "Taco Plate",
            calories: 720,
            dedupeFingerprint: "fp-tacos"
        )
        mealForBatch.photoIds = [photo1, photo2]
        mealForBatch.healthKitCorrelationId = "hk-tacos"
        try await store.saveMeal(mealForBatch, enqueueSync: false)

        var mealForDirectUpsert = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .snack,
            title: "Matcha Latte",
            calories: 180
        )
        mealForDirectUpsert.photoIds = [photo1]
        try await store.saveMeal(mealForDirectUpsert, enqueueSync: false)

        let deletedAt = TestFixtures.fixedDate("2026-11-27T21:00:00Z")

        var batchTombstone = mealForBatch
        batchTombstone.photoIds = []
        batchTombstone.deletedAt = deletedAt
        batchTombstone.updatedAt = deletedAt
        batchTombstone.syncSeq = 60

        try await store.applyRemoteChanges(
            SyncChangesResponse(
                sinceSeq: 0,
                nextSeq: 60,
                hasMore: false,
                meals: [batchTombstone],
                foodItems: [],
                photoAssets: [],
                serverTime: deletedAt
            )
        )

        var directTombstone = mealForDirectUpsert
        directTombstone.photoIds = []
        directTombstone.deletedAt = deletedAt
        directTombstone.updatedAt = deletedAt
        directTombstone.syncSeq = 61
        try await store.upsertRemoteMeal(directTombstone)

        #expect(try await store.meals(forLocalDate: "2026-11-27").isEmpty)
        let persistedBatch = try await store.meal(id: mealForBatch.id)
        #expect(persistedBatch?.isDeleted == true)
        #expect(persistedBatch?.deletedAt == deletedAt)
        #expect(persistedBatch?.photoIds.isEmpty == true)

        let persistedDirect = try await store.meal(id: mealForDirectUpsert.id)
        #expect(persistedDirect?.isDeleted == true)
        #expect(persistedDirect?.deletedAt == deletedAt)
        #expect(persistedDirect?.photoIds.isEmpty == true)
    }

    @Test("PRAGMA user_version migrates legacy v1 schema (adding recipes.deleted_at & indexes) and supports checkpointWAL")
    func sqliteUserVersionMigrationAndCheckpointWAL() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-migration-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let dbURL = tempDir.appendingPathComponent("legacy-v1.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let legacyRecipe = Recipe(
            name: "Legacy Oatmeal",
            defaultMealType: .breakfast,
            totalServings: 1.0,
            items: [],
            createdAt: TestFixtures.fixedDate("2026-11-20T08:00:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-20T08:00:00Z")
        )
        let legacyJSON = String(decoding: try NomNomJSON.makeEncoder().encode(legacyRecipe), as: UTF8.self)

        // Create a real legacy v1 database WITHOUT recipes.deleted_at and with user_version = 0.
        var rawDB: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &rawDB) == SQLITE_OK)
        let legacySQL = """
        CREATE TABLE recipes (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        INSERT INTO recipes (id, name, payload_json, updated_at)
        VALUES ('\(legacyRecipe.id.uuidString)', 'Legacy Oatmeal', '\(legacyJSON.replacingOccurrences(of: "'", with: "''"))', 1795075200);
        PRAGMA user_version = 0;
        """
        #expect(sqlite3_exec(rawDB, legacySQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close_v2(rawDB)

        // Opening through LocalDiaryStore should cleanly migrate to schema v2 without losing existing recipes.
        let store = try LocalDiaryStore(url: dbURL)
        #expect(try await store.schemaVersion() == LocalDiaryStore.currentSchemaVersion)
        let loaded = try await store.allRecipes()
        #expect(loaded.map(\.id) == [legacyRecipe.id])

        // Soft-deleting the migrated recipe uses the newly migrated deleted_at column.
        try await store.deleteRecipe(id: legacyRecipe.id, at: TestFixtures.fixedDate("2026-11-28T10:00:00Z"))
        #expect(try await store.allRecipes().isEmpty)
        #expect(try await store.allRecipes(includeDeleted: true).count == 1)

        // Passive WAL checkpoint succeeds cleanly.
        try await store.checkpointWAL()
    }

    @Test("Recipes enqueue sync outbox on save/delete, soft-delete hides by default, and remote pulls skip pending local recipes")
    func recipeOutboxAndRemoteConflictProtection() async throws {
        let store = try LocalDiaryStore.inMemory()
        let t1 = TestFixtures.fixedDate("2026-11-27T10:00:00Z")
        let t2 = TestFixtures.fixedDate("2026-11-27T11:00:00Z")

        let localRecipe = Recipe(
            name: "Local Matcha Chia",
            defaultMealType: .breakfast,
            totalServings: 2.0,
            items: [
                MealEntryItem(
                    displayName: "Chia Seeds",
                    servingLabel: "4 tbsp",
                    nutrition: NutritionSnapshot(caloriesKcal: 240, proteinG: 8, carbsG: 20, fatG: 16)
                ),
            ],
            createdAt: t1,
            updatedAt: t1
        )
        try await store.saveRecipe(localRecipe, enqueueSync: true)

        let outboxAfterSave = try await store.pendingOutboxMutations()
        #expect(outboxAfterSave.count == 1)
        #expect(outboxAfterSave[0].entityType == .recipe)
        #expect(outboxAfterSave[0].entityId == localRecipe.id)
        #expect(outboxAfterSave[0].op == .upsert)
        let decodedMutation = try outboxAfterSave[0].toSyncMutation()
        if case let .recipe(payloadRecipe) = decodedMutation.payload {
            #expect(payloadRecipe.id == localRecipe.id)
            #expect(payloadRecipe.name == "Local Matcha Chia")
        } else {
            Issue.record("Expected .recipe payload in SyncMutation")
        }

        // A stale remote copy of localRecipe must be skipped while its outbox entry is pending,
        // while a brand-new remote recipe in the same batch is applied cleanly.
        var staleRemoteLocal = localRecipe
        staleRemoteLocal.name = "Stale Remote Name"
        staleRemoteLocal.syncSeq = 10

        let brandNewRemote = Recipe(
            name: "Remote Beef Pho",
            defaultMealType: .dinner,
            totalServings: 4.0,
            createdAt: t2,
            updatedAt: t2,
            syncSeq: 11
        )

        try await store.applyRemoteChanges(
            SyncChangesResponse(
                sinceSeq: 0,
                nextSeq: 11,
                hasMore: false,
                meals: [],
                recipes: [staleRemoteLocal, brandNewRemote],
                serverTime: t2
            )
        )

        #expect(try await store.recipe(id: localRecipe.id)?.name == "Local Matcha Chia")
        #expect(try await store.recipe(id: brandNewRemote.id)?.name == "Remote Beef Pho")

        // Soft-deleting enqueues .delete and hides from default queries.
        try await store.deleteRecipe(id: localRecipe.id, at: t2, enqueueSync: true)
        #expect(try await store.recipe(id: localRecipe.id) == nil)
        #expect(try await store.recipe(id: localRecipe.id, includeDeleted: true)?.isDeleted == true)
        let outboxAfterDelete = try await store.pendingOutboxMutations()
        #expect(outboxAfterDelete.count == 2)
        #expect(outboxAfterDelete.last?.entityType == .recipe)
        #expect(outboxAfterDelete.last?.op == .delete)
    }

    @Test("Soft-deleting a meal prunes import_fingerprints and applyImport preserves FIFO delete-before-insert outbox order")
    func importFingerprintPruningAndOutboxFIFOOrdering() async throws {
        let store = try LocalDiaryStore.inMemory()
        let fp = PureSHA256.hex("mfp|2024-06-15|lunch|600.0")
        let existingMeal = TestFixtures.makeMeal(
            localDate: "2024-06-15",
            eatenAt: TestFixtures.fixedDate("2024-06-15T12:00:00Z"),
            mealType: .lunch,
            title: "Original Imported Lunch",
            calories: 600,
            captureMethod: .importedMFP,
            dedupeFingerprint: fp
        )

        try await store.applyImport(
            mealsToInsert: [existingMeal],
            source: CaptureMethod.importedMFP.rawValue,
            enqueueSync: false
        )
        #expect(try await store.hasImportFingerprint(fp) == true)

        // Soft-deleting prunes import_fingerprints so a backup restore can re-import under .skip.
        try await store.softDeleteMeal(id: existingMeal.id, at: TestFixtures.fixedDate("2026-11-28T10:00:00Z"), enqueueSync: false)
        #expect(try await store.hasImportFingerprint(fp) == false)

        // Now test applyImport with replaceDate where historical replacement meal has updatedAt in 2024
        // while deletedAt is in 2026: delete outbox row MUST still precede insert outbox row!
        let toReplace = TestFixtures.makeMeal(
            localDate: "2024-06-15",
            eatenAt: TestFixtures.fixedDate("2024-06-15T12:00:00Z"),
            title: "Current Meal",
            calories: 500,
            dedupeFingerprint: "fp-current"
        )
        try await store.saveMeal(toReplace, enqueueSync: false)

        let historicalReplacement = TestFixtures.makeMeal(
            localDate: "2024-06-15",
            eatenAt: TestFixtures.fixedDate("2024-06-15T12:30:00Z"),
            title: "Historical Backup Meal",
            calories: 620,
            captureMethod: .importedMFP,
            dedupeFingerprint: "fp-historical"
        )
        let deleteNow = TestFixtures.fixedDate("2026-11-28T12:00:00Z")
        try await store.applyImport(
            mealsToInsert: [historicalReplacement],
            mealIdsToDelete: [toReplace.id],
            source: "nomnom_json",
            deletedAt: deleteNow,
            enqueueSync: true
        )

        #expect(try await store.hasImportFingerprint("fp-current") == false)
        #expect(try await store.hasImportFingerprint("fp-historical") == true)

        let outbox = try await store.pendingOutboxMutations()
        #expect(outbox.count == 2)
        #expect(outbox[0].op == .delete)
        #expect(outbox[0].entityId == toReplace.id)
        #expect(outbox[1].op == .upsert)
        #expect(outbox[1].entityId == historicalReplacement.id)
    }

    @Test("mergeRemoteMeal preserves local imported captureMethod when legacy remote echoes manualDB")
    func mergeRemoteMealPreservesImportedCaptureMethod() async throws {
        let store = try LocalDiaryStore.inMemory()
        let mfpMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .lunch,
            title: "Imported MFP Bowl",
            calories: 550,
            captureMethod: .importedMFP,
            dedupeFingerprint: "mfp-legacy-fp"
        )
        try await store.saveMeal(mfpMeal, enqueueSync: false)

        var legacyRemoteEcho = mfpMeal
        legacyRemoteEcho.captureMethod = .manualDB
        legacyRemoteEcho.dedupeFingerprint = nil
        legacyRemoteEcho.syncSeq = 77
        try await store.upsertRemoteMeal(legacyRemoteEcho)

        let merged = try await store.meal(id: mfpMeal.id)
        #expect(merged?.captureMethod == .importedMFP)
        #expect(merged?.dedupeFingerprint == "mfp-legacy-fp")
        #expect(merged?.syncSeq == 77)
    }
}
