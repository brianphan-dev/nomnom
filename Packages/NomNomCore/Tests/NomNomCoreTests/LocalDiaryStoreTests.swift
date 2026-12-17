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

    @Test("loggedDateBounds returns (nil, nil) on empty DB and exact active bounds across multi-year history")
    func loggedDateBoundsEmptyAndMultiYearHistory() async throws {
        let store = try LocalDiaryStore.inMemory()

        let emptyBounds = try await store.loggedDateBounds()
        #expect(emptyBounds.earliest == nil)
        #expect(emptyBounds.latest == nil)

        let deletedTooEarly = TestFixtures.makeMeal(
            localDate: "2011-01-01",
            title: "Deleted Too Early",
            calories: 400,
            deletedAt: TestFixtures.fixedDate("2026-11-28T00:00:00Z")
        )
        let softDeletedEarly = TestFixtures.makeMeal(
            localDate: "2013-03-03",
            title: "Soft Deleted Early",
            calories: 450
        )
        let earliestActive = TestFixtures.makeMeal(
            localDate: "2014-05-01",
            title: "MFP 2014 Breakfast",
            calories: 500,
            captureMethod: .importedMFP
        )
        let midHistory = TestFixtures.makeMeal(
            localDate: "2019-08-14",
            title: "2019 Lunch",
            calories: 650,
            captureMethod: .importedMFP
        )
        let leapDayHistory = TestFixtures.makeMeal(
            localDate: "2024-02-29",
            title: "Leap Day Dinner",
            calories: 720
        )
        let latestActive = TestFixtures.makeMeal(
            localDate: "2026-11-28",
            title: "Today Dinner",
            calories: 800
        )
        let deletedTooLate = TestFixtures.makeMeal(
            localDate: "2028-12-31",
            title: "Deleted Future Meal",
            calories: 600,
            deletedAt: TestFixtures.fixedDate("2026-11-28T00:00:00Z")
        )

        for meal in [deletedTooEarly, softDeletedEarly, earliestActive, midHistory, leapDayHistory, latestActive, deletedTooLate] {
            try await store.saveMeal(meal, enqueueSync: false)
        }
        try await store.softDeleteMeal(
            id: softDeletedEarly.id,
            at: TestFixtures.fixedDate("2026-11-28T01:00:00Z"),
            enqueueSync: false
        )

        let bounds = try await store.loggedDateBounds()
        #expect(bounds.earliest == "2014-05-01")
        #expect(bounds.latest == "2026-11-28")

        // Deleting both boundary meals narrows bounds cleanly to remaining active entries.
        try await store.softDeleteMeal(id: earliestActive.id, enqueueSync: false)
        try await store.softDeleteMeal(id: latestActive.id, enqueueSync: false)
        let narrowed = try await store.loggedDateBounds()
        #expect(narrowed.earliest == "2019-08-14")
        #expect(narrowed.latest == "2024-02-29")

        // Deleting all remaining meals returns (nil, nil) again.
        try await store.softDeleteMeal(id: midHistory.id, enqueueSync: false)
        try await store.softDeleteMeal(id: leapDayHistory.id, enqueueSync: false)
        let afterAllDeleted = try await store.loggedDateBounds()
        #expect(afterAllDeleted.earliest == nil)
        #expect(afterAllDeleted.latest == nil)
    }

    @Test("aggregatedMonthTrend handles leap/non-leap February, full macro/micro averages, excludes deleted & pending, and sorts photoMeals")
    func aggregatedMonthTrendLeapYearMicrosFilteringAndPhotoSorting() async throws {
        let store = try LocalDiaryStore.inMemory()
        let utc = TimeZone(secondsFromGMT: 0)!

        func makeDetailedMeal(
            localDate: String,
            eatenAt: Date,
            createdAt: Date? = nil,
            mealType: MealType = .lunch,
            title: String,
            nutrition: NutritionSnapshot,
            aiStatus: AIStatus = .analyzed,
            photoIds: [UUID] = [],
            deletedAt: Date? = nil
        ) -> Meal {
            let mealId = UUID()
            let created = createdAt ?? eatenAt
            return Meal(
                id: mealId,
                localDate: localDate,
                eatenAt: eatenAt,
                timezoneId: "UTC",
                mealType: mealType,
                title: title,
                captureMethod: .photoAI,
                aiStatus: aiStatus,
                items: [
                    MealEntryItem(
                        mealId: mealId,
                        displayName: title,
                        servingLabel: "1 serving",
                        nutrition: nutrition
                    ),
                ],
                photoIds: photoIds,
                createdAt: created,
                updatedAt: created,
                deletedAt: deletedAt
            )
        }

        let photo1 = UUID()
        let photo2 = UUID()
        let photo3 = UUID()
        let photoPending = UUID()
        let photoDeleted = UUID()

        // Feb 1, 2024: 2 meals totaling 1800 kcal, P 120, C 200, F 60 + full micros.
        let feb01Breakfast = makeDetailedMeal(
            localDate: "2024-02-01",
            eatenAt: TestFixtures.fixedDate("2024-02-01T08:00:00Z"),
            mealType: .breakfast,
            title: "Feb 1 Breakfast",
            nutrition: NutritionSnapshot(
                caloriesKcal: 600,
                proteinG: 40,
                carbsG: 60,
                fatG: 20,
                fiberG: 8,
                sugarG: 12,
                saturatedFatG: 5,
                sodiumMg: 500,
                potassiumMg: 900,
                calciumMg: 300,
                ironMg: 4,
                vitaminCMg: 30,
                vitaminDMcg: 5,
                extraNutrients: ["cholesterol_mg": 120]
            ),
            photoIds: [photo1]
        )
        let feb01Dinner = makeDetailedMeal(
            localDate: "2024-02-01",
            eatenAt: TestFixtures.fixedDate("2024-02-01T19:00:00Z"),
            mealType: .dinner,
            title: "Feb 1 Dinner",
            nutrition: NutritionSnapshot(
                caloriesKcal: 1200,
                proteinG: 80,
                carbsG: 140,
                fatG: 40,
                fiberG: 16,
                sugarG: 18,
                saturatedFatG: 11,
                sodiumMg: 1300,
                potassiumMg: 1900,
                calciumMg: 500,
                ironMg: 8,
                vitaminCMg: 50,
                vitaminDMcg: 7,
                extraNutrients: ["cholesterol_mg": 180]
            )
        )

        // Feb 29, 2024 (leap day): 2 meals with identical eatenAt but distinct createdAt to verify tie-breaker sort.
        let leapTime = TestFixtures.fixedDate("2024-02-29T12:30:00Z")
        let feb29Lunch = makeDetailedMeal(
            localDate: "2024-02-29",
            eatenAt: leapTime,
            createdAt: TestFixtures.fixedDate("2024-02-29T12:31:00Z"),
            mealType: .lunch,
            title: "Feb 29 Lunch",
            nutrition: NutritionSnapshot(
                caloriesKcal: 2200,
                proteinG: 160,
                carbsG: 240,
                fatG: 70,
                fiberG: 36,
                sugarG: 40,
                saturatedFatG: 24,
                sodiumMg: 2400,
                potassiumMg: 3600,
                calciumMg: 1000,
                ironMg: 18,
                vitaminCMg: 120,
                vitaminDMcg: 8,
                extraNutrients: ["cholesterol_mg": 200]
            ),
            photoIds: [photo2]
        )
        let feb29Snack = makeDetailedMeal(
            localDate: "2024-02-29",
            eatenAt: leapTime,
            createdAt: TestFixtures.fixedDate("2024-02-29T12:35:00Z"),
            mealType: .snack,
            title: "Feb 29 Snack",
            nutrition: NutritionSnapshot(
                caloriesKcal: 200,
                proteinG: 20,
                carbsG: 20,
                fatG: 10,
                fiberG: 0
            ),
            photoIds: [photo3]
        )

        // Ignored from completed nutrition: soft-deleted meal, pending meal without photo, pending meal with photo, and adjacent months.
        let feb14Deleted = makeDetailedMeal(
            localDate: "2024-02-14",
            eatenAt: TestFixtures.fixedDate("2024-02-14T18:00:00Z"),
            title: "Deleted Valentine Dinner",
            nutrition: NutritionSnapshot(caloriesKcal: 900, proteinG: 50, carbsG: 80, fatG: 35, fiberG: 10, sodiumMg: 1100),
            photoIds: [photoDeleted],
            deletedAt: TestFixtures.fixedDate("2024-02-14T18:30:00Z")
        )
        let feb15PendingNoPhoto = makeDetailedMeal(
            localDate: "2024-02-15",
            eatenAt: TestFixtures.fixedDate("2024-02-15T12:00:00Z"),
            title: "Pending Without Photo",
            nutrition: NutritionSnapshot(caloriesKcal: 750, proteinG: 45, carbsG: 75, fatG: 25),
            aiStatus: .pending
        )
        let feb20PendingWithPhoto = makeDetailedMeal(
            localDate: "2024-02-20",
            eatenAt: TestFixtures.fixedDate("2024-02-20T12:00:00Z"),
            title: "Pending Photo Stub",
            nutrition: NutritionSnapshot(caloriesKcal: 500, proteinG: 30, carbsG: 50, fatG: 15),
            aiStatus: .pending,
            photoIds: [photoPending]
        )
        let jan31Adjacent = TestFixtures.makeMeal(localDate: "2024-01-31", title: "Jan 31 Meal", calories: 1500)
        let mar01Adjacent = TestFixtures.makeMeal(localDate: "2024-03-01", title: "Mar 1 Meal", calories: 1600)

        for meal in [
            feb01Breakfast,
            feb01Dinner,
            feb29Lunch,
            feb29Snack,
            feb14Deleted,
            feb15PendingNoPhoto,
            feb20PendingWithPhoto,
            jan31Adjacent,
            mar01Adjacent,
        ] {
            try await store.saveMeal(meal, enqueueSync: false)
        }

        // 1. Leap-year February 2024 -> 29 calendar days.
        let feb2024 = try await store.aggregatedMonthTrend(year: 2024, month: 2, timeZone: utc)
        #expect(feb2024.year == 2024)
        #expect(feb2024.month == 2)
        #expect(feb2024.days.count == 29)
        #expect(feb2024.days.first?.localDate == "2024-02-01")
        #expect(feb2024.days.last?.localDate == "2024-02-29")
        #expect(feb2024.days.first?.date == TestFixtures.fixedDate("2024-02-01T00:00:00Z"))
        #expect(feb2024.days.last?.date == TestFixtures.fixedDate("2024-02-29T00:00:00Z"))

        #expect(feb2024.loggedDayCount == 2)
        #expect(feb2024.totalMealCount == 4)

        #expect(feb2024.days[0].caloriesKcal == 1800)
        #expect(feb2024.days[0].proteinG == 120)
        #expect(feb2024.days[0].carbsG == 200)
        #expect(feb2024.days[0].fatG == 60)
        #expect(feb2024.days[0].mealCount == 2)

        // Deleted and pending days have 0 kcal & 0 meals.
        #expect(feb2024.days[13].caloriesKcal == 0 && feb2024.days[13].mealCount == 0) // Feb 14 deleted
        #expect(feb2024.days[14].caloriesKcal == 0 && feb2024.days[14].mealCount == 0) // Feb 15 pending
        #expect(feb2024.days[19].caloriesKcal == 0 && feb2024.days[19].mealCount == 0) // Feb 20 pending

        #expect(feb2024.days[28].caloriesKcal == 2400)
        #expect(feb2024.days[28].proteinG == 180)
        #expect(feb2024.days[28].carbsG == 260)
        #expect(feb2024.days[28].fatG == 80)
        #expect(feb2024.days[28].mealCount == 2)

        // Daily average across the 2 logged days covers every macro, micro, and extra nutrient.
        let avg = feb2024.averageDailyNutrition
        #expect(abs(avg.caloriesKcal - 2100) < 1e-9)
        #expect(abs(avg.proteinG - 150) < 1e-9)
        #expect(abs(avg.carbsG - 230) < 1e-9)
        #expect(abs(avg.fatG - 70) < 1e-9)
        #expect(abs((avg.fiberG ?? -1) - 30) < 1e-9)
        #expect(abs((avg.sugarG ?? -1) - 35) < 1e-9)
        #expect(abs((avg.saturatedFatG ?? -1) - 20) < 1e-9)
        #expect(abs((avg.sodiumMg ?? -1) - 2100) < 1e-9)
        #expect(abs((avg.potassiumMg ?? -1) - 3200) < 1e-9)
        #expect(abs((avg.calciumMg ?? -1) - 900) < 1e-9)
        #expect(abs((avg.ironMg ?? -1) - 15) < 1e-9)
        #expect(abs((avg.vitaminCMg ?? -1) - 100) < 1e-9)
        #expect(abs((avg.vitaminDMcg ?? -1) - 10) < 1e-9)
        #expect(abs((avg.extraNutrients?["cholesterol_mg"] ?? -1) - 250) < 1e-9)

        // photoMeals includes non-deleted photo meals sorted newest eatenAt first, then createdAt desc.
        #expect(feb2024.photoMeals.map(\.id) == [
            feb29Snack.id,
            feb29Lunch.id,
            feb20PendingWithPhoto.id,
            feb01Breakfast.id,
        ])

        // 2. Non-leap empty February 2025 -> 28 calendar days and .zero averages.
        let feb2025 = try await store.aggregatedMonthTrend(year: 2025, month: 2, timeZone: utc)
        #expect(feb2025.year == 2025)
        #expect(feb2025.month == 2)
        #expect(feb2025.days.count == 28)
        #expect(feb2025.days.first?.localDate == "2025-02-01")
        #expect(feb2025.days.last?.localDate == "2025-02-28")
        #expect(feb2025.loggedDayCount == 0)
        #expect(feb2025.totalMealCount == 0)
        #expect(feb2025.averageDailyNutrition == .zero)
        #expect(feb2025.photoMeals.isEmpty)

        // 3. DST spring-forward month (March 2026 in America/Los_Angeles) keeps exact start-of-day dates.
        let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let mar2026 = try await store.aggregatedMonthTrend(year: 2026, month: 3, timeZone: pacific)
        #expect(mar2026.days.count == 31)
        for point in mar2026.days {
            #expect(NomNomAppStore.localDateString(for: point.date, timeZone: pacific) == point.localDate)
        }

        // 4. Invalid month throws LocalDiaryStoreError.invalidData.
        await #expect(throws: LocalDiaryStoreError.self) {
            _ = try await store.aggregatedMonthTrend(year: 2024, month: 13, timeZone: utc)
        }
    }

    @Test("aggregatedYearTrend computes true day-weighted yearly averages across uneven months and zeros empty months")
    func aggregatedYearTrendDayWeightedAveragesAndEmptyMonths() async throws {
        let store = try LocalDiaryStore.inMemory()
        let utc = TimeZone(secondsFromGMT: 0)!

        func makeYearMeal(
            localDate: String,
            mealType: MealType,
            calories: Double,
            protein: Double,
            carbs: Double,
            fat: Double,
            fiber: Double,
            sodium: Double,
            aiStatus: AIStatus = .analyzed,
            deletedAt: Date? = nil
        ) -> Meal {
            let mealId = UUID()
            let eatenAt = TestFixtures.fixedDate("\(localDate)T12:00:00Z")
            return Meal(
                id: mealId,
                localDate: localDate,
                eatenAt: eatenAt,
                timezoneId: "UTC",
                mealType: mealType,
                title: "Meal \(localDate)",
                captureMethod: .importedMFP,
                aiStatus: aiStatus,
                items: [
                    MealEntryItem(
                        mealId: mealId,
                        displayName: "Meal \(localDate)",
                        servingLabel: "1 serving",
                        nutrition: NutritionSnapshot(
                            caloriesKcal: calories,
                            proteinG: protein,
                            carbsG: carbs,
                            fatG: fat,
                            fiberG: fiber,
                            sodiumMg: sodium
                        )
                    ),
                ],
                createdAt: eatenAt,
                updatedAt: eatenAt,
                deletedAt: deletedAt
            )
        }

        // Empty non-leap year 2025 -> 12 zeroed months with Feb = 28 days.
        let empty2025 = try await store.aggregatedYearTrend(year: 2025, timeZone: utc)
        #expect(empty2025.year == 2025)
        #expect(empty2025.months.count == 12)
        #expect(empty2025.months.map(\.id) == (1...12).map { String(format: "2025-%02d", $0) })
        #expect(empty2025.months[1].daysInMonth == 28)
        #expect(empty2025.loggedDayCount == 0)
        #expect(empty2025.totalMealCount == 0)
        #expect(empty2025.averageDailyNutrition == .zero)
        for point in empty2025.months {
            #expect(point.averageCaloriesKcal == 0)
            #expect(point.averageProteinG == 0)
            #expect(point.averageCarbsG == 0)
            #expect(point.averageFatG == 0)
            #expect(point.loggedDayCount == 0)
            #expect(point.mealCount == 0)
        }

        // Seed leap-year 2024 with uneven logged day counts:
        // - Jan: 10 logged days, 2 meals/day = 2000 kcal, 140 P, 220 C, 60 F, 25 fiber, 2000 sodium per day
        for day in 1...10 {
            let localDate = String(format: "2024-01-%02d", day)
            try await store.saveMeal(
                makeYearMeal(localDate: localDate, mealType: .breakfast, calories: 800, protein: 55, carbs: 90, fat: 25, fiber: 10, sodium: 800),
                enqueueSync: false
            )
            try await store.saveMeal(
                makeYearMeal(localDate: localDate, mealType: .dinner, calories: 1200, protein: 85, carbs: 130, fat: 35, fiber: 15, sodium: 1200),
                enqueueSync: false
            )
        }

        // - Feb: 2 logged days, 1 meal/day = 3200 kcal, 200 P, 340 C, 120 F, 40 fiber, 3200 sodium per day
        for localDate in ["2024-02-10", "2024-02-29"] {
            try await store.saveMeal(
                makeYearMeal(localDate: localDate, mealType: .dinner, calories: 3200, protein: 200, carbs: 340, fat: 120, fiber: 40, sodium: 3200),
                enqueueSync: false
            )
        }

        // - Nov: 3 logged days, 1 meal/day = 1800 kcal, 120 P, 200 C, 50 F, 20 fiber, 1700 sodium per day
        for localDate in ["2024-11-01", "2024-11-15", "2024-11-30"] {
            try await store.saveMeal(
                makeYearMeal(localDate: localDate, mealType: .lunch, calories: 1800, protein: 120, carbs: 200, fat: 50, fiber: 20, sodium: 1700),
                enqueueSync: false
            )
        }

        // Ignored entries: soft-deleted in March, pending in April, and adjacent-year meals.
        try await store.saveMeal(
            makeYearMeal(
                localDate: "2024-03-10",
                mealType: .dinner,
                calories: 5000,
                protein: 250,
                carbs: 500,
                fat: 200,
                fiber: 50,
                sodium: 5000,
                deletedAt: TestFixtures.fixedDate("2024-03-11T00:00:00Z")
            ),
            enqueueSync: false
        )
        try await store.saveMeal(
            makeYearMeal(
                localDate: "2024-04-10",
                mealType: .lunch,
                calories: 4000,
                protein: 200,
                carbs: 400,
                fat: 150,
                fiber: 40,
                sodium: 4000,
                aiStatus: .pending
            ),
            enqueueSync: false
        )
        try await store.saveMeal(
            makeYearMeal(localDate: "2023-12-31", mealType: .dinner, calories: 9999, protein: 100, carbs: 100, fat: 100, fiber: 10, sodium: 1000),
            enqueueSync: false
        )
        try await store.saveMeal(
            makeYearMeal(localDate: "2025-01-01", mealType: .breakfast, calories: 9999, protein: 100, carbs: 100, fat: 100, fiber: 10, sodium: 1000),
            enqueueSync: false
        )

        let year2024 = try await store.aggregatedYearTrend(year: 2024, timeZone: utc)
        #expect(year2024.year == 2024)
        #expect(year2024.months.count == 12)
        #expect(year2024.loggedDayCount == 15)
        #expect(year2024.totalMealCount == 25)

        // Verify per-month points.
        let jan = year2024.months[0]
        #expect(jan.id == "2024-01")
        #expect(jan.date == TestFixtures.fixedDate("2024-01-01T00:00:00Z"))
        #expect(jan.daysInMonth == 31)
        #expect(jan.loggedDayCount == 10)
        #expect(jan.mealCount == 20)
        #expect(abs(jan.averageCaloriesKcal - 2000) < 1e-9)
        #expect(abs(jan.averageProteinG - 140) < 1e-9)
        #expect(abs(jan.averageCarbsG - 220) < 1e-9)
        #expect(abs(jan.averageFatG - 60) < 1e-9)

        let feb = year2024.months[1]
        #expect(feb.id == "2024-02")
        #expect(feb.date == TestFixtures.fixedDate("2024-02-01T00:00:00Z"))
        #expect(feb.daysInMonth == 29)
        #expect(feb.loggedDayCount == 2)
        #expect(feb.mealCount == 2)
        #expect(abs(feb.averageCaloriesKcal - 3200) < 1e-9)
        #expect(abs(feb.averageProteinG - 200) < 1e-9)
        #expect(abs(feb.averageCarbsG - 340) < 1e-9)
        #expect(abs(feb.averageFatG - 120) < 1e-9)

        let nov = year2024.months[10]
        #expect(nov.id == "2024-11")
        #expect(nov.daysInMonth == 30)
        #expect(nov.loggedDayCount == 3)
        #expect(nov.mealCount == 3)
        #expect(abs(nov.averageCaloriesKcal - 1800) < 1e-9)
        #expect(abs(nov.averageProteinG - 120) < 1e-9)
        #expect(abs(nov.averageCarbsG - 200) < 1e-9)
        #expect(abs(nov.averageFatG - 50) < 1e-9)

        // All other months (including March deleted-only and April pending-only) must be zeroed.
        for emptyIdx in [2, 3, 4, 5, 6, 7, 8, 9, 11] {
            let emptyMonth = year2024.months[emptyIdx]
            #expect(emptyMonth.loggedDayCount == 0)
            #expect(emptyMonth.mealCount == 0)
            #expect(emptyMonth.averageCaloriesKcal == 0)
            #expect(emptyMonth.averageProteinG == 0)
            #expect(emptyMonth.averageCarbsG == 0)
            #expect(emptyMonth.averageFatG == 0)
        }

        // True day-weighted yearly daily average across all 15 logged days:
        // calories = (10*2000 + 2*3200 + 3*1800) / 15 = 31800 / 15 = 2120 (NOT unweighted (2000+3200+1800)/3 = 2333.33).
        let yearAvg = year2024.averageDailyNutrition
        #expect(abs(yearAvg.caloriesKcal - 2120) < 1e-9)
        #expect(abs(yearAvg.proteinG - 144) < 1e-9)
        #expect(abs(yearAvg.carbsG - 232) < 1e-9)
        #expect(abs(yearAvg.fatG - 66) < 1e-9)
        #expect(abs((yearAvg.fiberG ?? -1) - 26) < 1e-9)
        #expect(abs((yearAvg.sodiumMg ?? -1) - 2100) < 1e-9)
    }

    @Test("pendingMeals finds active .pending meals across multiple dates ordered by updated_at DESC, ignoring completed & deleted")
    func pendingMealsAcrossDatesFilteringAndLimit() async throws {
        let store = try LocalDiaryStore.inMemory()

        // Seed many completed historical meals so the instr pre-filter skips non-pending rows.
        for day in 1...40 {
            let localDate = String(format: "2026-10-%02d", min(day, 28))
            var completed = TestFixtures.makeMeal(
                localDate: localDate,
                eatenAt: TestFixtures.fixedDate("\(localDate)T12:00:00Z").addingTimeInterval(Double(day * 60)),
                title: "Completed Meal \(day)",
                calories: 500,
                captureMethod: .importedMFP
            )
            completed.aiStatus = .analyzed
            if day == 1 {
                // Ensure a non-pending meal mentioning "pending" in notes is still filtered out.
                completed.notes = "status was pending earlier"
            }
            try await store.saveMeal(completed, enqueueSync: false)
        }

        // Pending meals across three different dates with distinct updatedAt timestamps.
        var pendingOldest = Meal(
            localDate: "2026-11-20",
            eatenAt: TestFixtures.fixedDate("2026-11-20T08:00:00Z"),
            mealType: .breakfast,
            title: "Analyzing Breakfast...",
            captureMethod: .photoAI,
            aiStatus: .pending,
            items: [],
            createdAt: TestFixtures.fixedDate("2026-11-20T08:00:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-20T08:01:00Z")
        )
        var pendingMiddle = Meal(
            localDate: "2026-11-24",
            eatenAt: TestFixtures.fixedDate("2026-11-24T12:30:00Z"),
            mealType: .lunch,
            title: "Analyzing Lunch...",
            captureMethod: .photoAI,
            aiStatus: .pending,
            items: [],
            createdAt: TestFixtures.fixedDate("2026-11-24T12:30:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-24T12:31:00Z")
        )
        var pendingNewest = Meal(
            localDate: "2026-11-28",
            eatenAt: TestFixtures.fixedDate("2026-11-28T19:00:00Z"),
            mealType: .dinner,
            title: "Analyzing Dinner...",
            captureMethod: .manualAI,
            aiStatus: .pending,
            items: [],
            createdAt: TestFixtures.fixedDate("2026-11-28T19:00:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-28T19:05:00Z")
        )
        let pendingDeleted = Meal(
            localDate: "2026-11-29",
            eatenAt: TestFixtures.fixedDate("2026-11-29T10:00:00Z"),
            mealType: .snack,
            title: "Deleted Pending",
            captureMethod: .photoAI,
            aiStatus: .pending,
            items: [],
            createdAt: TestFixtures.fixedDate("2026-11-29T10:00:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-29T10:05:00Z"),
            deletedAt: TestFixtures.fixedDate("2026-11-29T10:06:00Z")
        )
        let failedMeal = Meal(
            localDate: "2026-11-28",
            eatenAt: TestFixtures.fixedDate("2026-11-28T15:00:00Z"),
            mealType: .snack,
            title: "Failed Analysis",
            captureMethod: .photoAI,
            aiStatus: .failed,
            items: [],
            createdAt: TestFixtures.fixedDate("2026-11-28T15:00:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-28T15:01:00Z")
        )

        // Make pendingOldest's updatedAt bump to verify ordering is by updated_at DESC.
        pendingOldest.updatedAt = TestFixtures.fixedDate("2026-11-28T18:00:00Z")
        pendingMiddle.updatedAt = TestFixtures.fixedDate("2026-11-24T12:31:00Z")
        pendingNewest.updatedAt = TestFixtures.fixedDate("2026-11-28T19:05:00Z")

        for meal in [pendingOldest, pendingMiddle, pendingNewest, pendingDeleted, failedMeal] {
            try await store.saveMeal(meal, enqueueSync: false)
        }

        let allPending = try await store.pendingMeals(limit: 50)
        #expect(allPending.map(\.id) == [pendingNewest.id, pendingOldest.id, pendingMiddle.id])

        let limited = try await store.pendingMeals(limit: 2)
        #expect(limited.map(\.id) == [pendingNewest.id, pendingOldest.id])
    }

    @Test("upsertRemoteMeal and applyRemoteChanges refuse analyzed->pending regression and stale updatedAt overwrites")
    func remoteMealAntiRegressionAndLWWProtection() async throws {
        let store = try LocalDiaryStore.inMemory()
        let localPhoto = UUID()
        let remotePhoto = UUID()

        // 1. Analyzed local meal with items must NEVER regress to a remote .pending 0-item meal,
        // even if the remote payload has a newer updatedAt timestamp.
        var analyzedLocal = TestFixtures.makeMeal(
            localDate: "2026-11-28",
            mealType: .lunch,
            title: "Grilled Salmon Poke",
            calories: 640,
            protein: 46,
            carbs: 62,
            fat: 20,
            syncSeq: 10
        )
        analyzedLocal.aiStatus = .analyzed
        analyzedLocal.photoIds = [localPhoto]
        analyzedLocal.updatedAt = TestFixtures.fixedDate("2026-11-28T12:35:00Z")
        try await store.saveMeal(analyzedLocal, enqueueSync: false)

        let stalePendingRemote = Meal(
            id: analyzedLocal.id,
            localDate: "2026-11-28",
            eatenAt: analyzedLocal.eatenAt,
            timezoneId: "UTC",
            mealType: .lunch,
            title: "Analyzing Photo...",
            captureMethod: .photoAI,
            aiStatus: .pending,
            syncSeq: 22,
            items: [],
            photoIds: [remotePhoto],
            createdAt: analyzedLocal.createdAt,
            updatedAt: TestFixtures.fixedDate("2026-11-28T12:40:00Z") // newer clock on stale pending row
        )
        try await store.upsertRemoteMeal(stalePendingRemote)

        let afterRegressionAttempt = try #require(try await store.meal(id: analyzedLocal.id))
        #expect(afterRegressionAttempt.aiStatus == .analyzed)
        #expect(afterRegressionAttempt.title == "Grilled Salmon Poke")
        #expect(afterRegressionAttempt.items.count == 1)
        #expect(afterRegressionAttempt.totalNutrition.caloriesKcal == 640)
        #expect(afterRegressionAttempt.syncSeq == 22)
        #expect(afterRegressionAttempt.photoIds == [localPhoto, remotePhoto])

        // 2. Newer local edit (updatedAt T2) must NOT be overwritten by an older remote snapshot (updatedAt T1 < T2),
        // while still advancing syncSeq and merging any new remote photoIds.
        let editPhotoLocal = UUID()
        let editPhotoRemote = UUID()
        var newerLocal = TestFixtures.makeMeal(
            localDate: "2026-11-28",
            mealType: .dinner,
            title: "Steak & Sweet Potato (Edited)",
            calories: 780,
            protein: 56,
            carbs: 68,
            fat: 28,
            syncSeq: 15
        )
        newerLocal.photoIds = [editPhotoLocal]
        newerLocal.updatedAt = TestFixtures.fixedDate("2026-11-28T19:30:00Z")
        try await store.saveMeal(newerLocal, enqueueSync: false)

        var olderRemote = TestFixtures.makeMeal(
            id: newerLocal.id,
            localDate: "2026-11-28",
            mealType: .dinner,
            title: "Steak (Old Snapshot)",
            calories: 500,
            protein: 40,
            carbs: 30,
            fat: 20,
            syncSeq: 30
        )
        olderRemote.photoIds = [editPhotoRemote]
        olderRemote.updatedAt = TestFixtures.fixedDate("2026-11-28T19:10:00Z") // strictly older than local
        try await store.upsertRemoteMeal(olderRemote)

        let afterOlderUpsert = try #require(try await store.meal(id: newerLocal.id))
        #expect(afterOlderUpsert.title == "Steak & Sweet Potato (Edited)")
        #expect(afterOlderUpsert.totalNutrition.caloriesKcal == 780)
        #expect(afterOlderUpsert.updatedAt == newerLocal.updatedAt)
        #expect(afterOlderUpsert.syncSeq == 30)
        #expect(afterOlderUpsert.photoIds == [editPhotoLocal, editPhotoRemote])

        // 3. Same LWW guard protects meals applied via applyRemoteChanges when outbox is empty.
        try await store.applyRemoteChanges(
            SyncChangesResponse(
                sinceSeq: 30,
                nextSeq: 35,
                hasMore: false,
                meals: [olderRemote],
                serverTime: TestFixtures.fixedDate("2026-11-28T19:35:00Z")
            )
        )
        let afterPull = try #require(try await store.meal(id: newerLocal.id))
        #expect(afterPull.title == "Steak & Sweet Potato (Edited)")
        #expect(afterPull.totalNutrition.caloriesKcal == 780)
    }
}
