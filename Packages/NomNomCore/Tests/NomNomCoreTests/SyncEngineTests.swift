import Foundation
import NomNomCore
import NomNomShared
import os
import Testing

@Suite("SyncEngine End-to-End Push & Pull (VPS Wire Contract)")
struct SyncEngineTests {
    private let baseURL = URL(string: "https://api.nomnom.test")!

    @Test("Offline save queues outbox, reconnect pushes VPS SyncPushRequest and pulls paginated ServerSyncChangesResponse")
    func offlineToOnlinePushThenPaginatedPull() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let store = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "sync-access-token",
            .refreshToken: "sync-refresh-token",
            .deviceId: "iphone-16-pro",
            .userId: UUID().uuidString,
        ])

        // Pre-seed a local meal that Device 2 will remotely tombstone later.
        let mealToBeTombstoned = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .snack,
            title: "Stale Snack",
            calories: 200,
            syncSeq: 5
        )
        try await store.upsertRemoteMeal(mealToBeTombstoned)
        try await store.setLastSyncSeq(5)

        // Device 1 logs a meal while offline.
        let offlineMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .breakfast,
            title: "Sourdough & Avocado Eggs",
            calories: 520,
            protein: 26,
            carbs: 44,
            fat: 26
        )
        try await store.saveMeal(offlineMeal, enqueueSync: true)
        #expect(try await store.pendingOutboxCount() == 1)

        // Device 2 logged a meal on iPhone Duo and deleted Stale Snack.
        let secondDeviceMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .dinner,
            title: "iPhone Duo Pho Tai",
            calories: 680,
            protein: 42,
            carbs: 78,
            fat: 18,
            syncSeq: 12
        )
        let tombstonedFromDevice2: Meal = {
            var copy = mealToBeTombstoned
            copy.deletedAt = TestFixtures.fixedDate("2026-11-27T19:00:00Z")
            copy.updatedAt = TestFixtures.fixedDate("2026-11-27T19:00:00Z")
            copy.syncSeq = 13
            return copy
        }()

        let wireSecondDeviceMeal = ServerWireAdapter.toServerMealRecord(secondDeviceMeal)
        let wireTombstonedMeal = ServerWireAdapter.toServerMealRecord(tombstonedFromDevice2)

        struct BackendState: Sendable {
            var isOffline = true
            var pushedIdempotencyKeys: [String] = []
            var pushedMealIds: [UUID] = []
            var pushedCaptureMethods: [String] = []
            var changeCursorsRequested: [Int64] = []
        }
        let backend = OSAllocatedUnfairLock(initialState: BackendState())

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let isOffline = backend.withLock(\.isOffline)
            if isOffline {
                throw URLError(.notConnectedToInternet)
            }

            let url = request.url!
            if url.path == "/v1/sync/push" {
                let rawBody = try #require(body)
                let pushReq = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerSyncPushRequest.self,
                    from: rawBody
                )
                backend.withLock {
                    $0.pushedIdempotencyKeys.append(pushReq.idempotencyKey)
                    $0.pushedMealIds.append(contentsOf: pushReq.mutations.map(\.mealID))
                    $0.pushedCaptureMethods.append(
                        contentsOf: pushReq.mutations.compactMap { $0.meal?.captureMethod.rawValue }
                    )
                }

                let appliedMeals = pushReq.mutations.compactMap(\.meal)
                let pushRes = ServerWireAdapter.ServerSyncPushResponse(
                    idempotencyKey: pushReq.idempotencyKey,
                    appliedCount: pushReq.mutations.count,
                    latestSyncSeq: 10,
                    meals: appliedMeals
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(pushRes)
                )
            }

            if url.path == "/v1/sync/changes" {
                let afterSeq = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "after_seq" })?.value
                    .flatMap(Int64.init) ?? 0
                backend.withLock { $0.changeCursorsRequested.append(afterSeq) }

                let response: ServerWireAdapter.ServerSyncChangesResponse
                if afterSeq < 12 {
                    response = ServerWireAdapter.ServerSyncChangesResponse(
                        changes: [wireSecondDeviceMeal],
                        nextSeq: 12,
                        hasMore: true
                    )
                } else {
                    response = ServerWireAdapter.ServerSyncChangesResponse(
                        changes: [wireTombstonedMeal],
                        nextSeq: 13,
                        hasMore: false
                    )
                }
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(response)
                )
            }

            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let engine = SyncEngine(store: store, apiClient: apiClient, credentialStore: credentials)

        // Step 1: Sync while offline fails gracefully and retains queued mutation.
        await #expect(throws: NomNomAPIError.self) {
            try await engine.syncNow()
        }
        let offlineSnapshot = await engine.currentSnapshot()
        #expect(offlineSnapshot.status == .offline)
        #expect(offlineSnapshot.queuedCount == 1)
        #expect(try await store.pendingOutboxCount() == 1)

        // Step 2: Reconnect and run syncNow().
        backend.withLock { $0.isOffline = false }
        let report = try await engine.syncNow()

        #expect(report.pushedCount == 1)
        #expect(report.pulledMealCount == 2)
        #expect(report.latestSyncSeq == 13)

        let syncedSnapshot = await engine.currentSnapshot()
        #expect(syncedSnapshot.status == .synced)
        #expect(syncedSnapshot.queuedCount == 0)
        #expect(syncedSnapshot.lastSyncSeq == 13)
        #expect(syncedSnapshot.lastSyncedAt != nil)

        let serverSnapshot = backend.withLock { $0 }
        #expect(serverSnapshot.pushedIdempotencyKeys.count == 1)
        #expect(serverSnapshot.pushedIdempotencyKeys[0].count == 64)
        #expect(serverSnapshot.pushedMealIds == [offlineMeal.id])
        #expect(serverSnapshot.pushedCaptureMethods == ["photo_ai"])
        #expect(serverSnapshot.changeCursorsRequested == [5, 12])

        // Step 3: Verify BOTH Device 1 and Device 2 meals exist in SQLite and tombstone is hidden.
        let mealsToday = try await store.meals(forLocalDate: "2026-11-27")
        #expect(Set(mealsToday.map(\.id)) == Set([offlineMeal.id, secondDeviceMeal.id]))
        #expect(!mealsToday.contains { $0.id == mealToBeTombstoned.id })
        #expect(try await store.meal(id: mealToBeTombstoned.id)?.isDeleted == true)
    }

    @Test("Concurrent syncNow calls coalesce onto one VPS push and drain non-meal local outbox cleanly")
    func singleFlightSyncCoalescingAndNonMealOutboxAck() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let store = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "token",
            .deviceId: "ipad-pro",
        ])

        let meal = TestFixtures.makeMeal(localDate: "2026-11-27", title: "Protein Shake", calories: 210)
        try await store.saveMeal(meal, enqueueSync: true)

        let pushCallCount = OSAllocatedUnfairLock(initialState: 0)
        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            if url.path == "/v1/sync/push" {
                Thread.sleep(forTimeInterval: 0.04)
                pushCallCount.withLock { $0 += 1 }
                let req = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerSyncPushRequest.self,
                    from: try #require(body)
                )
                let pushRes = ServerWireAdapter.ServerSyncPushResponse(
                    idempotencyKey: req.idempotencyKey,
                    appliedCount: req.mutations.count,
                    latestSyncSeq: 7,
                    meals: req.mutations.compactMap(\.meal)
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(pushRes)
                )
            }
            if url.path == "/v1/sync/changes" {
                let changes = ServerWireAdapter.ServerSyncChangesResponse(
                    changes: [],
                    nextSeq: 7,
                    hasMore: false
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(changes)
                )
            }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let engine = SyncEngine(store: store, apiClient: client, credentialStore: credentials)

        async let firstReport = engine.syncNow()
        async let secondReport = engine.syncNow()
        let (r1, r2) = try await (firstReport, secondReport)

        #expect(r1 == r2)
        #expect(pushCallCount.withLock { $0 } == 1)
        #expect(try await store.pendingOutboxCount() == 0)
        #expect(try await store.lastSyncSeq() == 7)
    }

    @Test("syncNow push followed by pull returning photo_asset_id null preserves local photoIds")
    func syncNowPreservesLocalPhotoIdsWhenServerReturnsNullPhotoAssetID() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let store = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "sync-token",
            .deviceId: "iphone-16-pro",
        ])

        let photo1 = UUID()
        let photo2 = UUID()
        var localMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .lunch,
            title: "Ramen & Gyoza",
            calories: 790
        )
        localMeal.photoIds = [photo1, photo2]
        localMeal.healthKitCorrelationId = "hk-ramen"
        try await store.saveMeal(localMeal, enqueueSync: true)

        // Simulate backend clearing photo_asset_id = NULL when local photos are not uploaded to photo_assets.
        var serverMealWithoutPhoto = localMeal
        serverMealWithoutPhoto.photoIds = []
        serverMealWithoutPhoto.syncSeq = 19
        let wireReturnedMeal = ServerWireAdapter.toServerMealRecord(serverMealWithoutPhoto)
        #expect(wireReturnedMeal.photoAssetID == nil)

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            if url.path == "/v1/sync/push" {
                let req = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerSyncPushRequest.self,
                    from: try #require(body)
                )
                let pushRes = ServerWireAdapter.ServerSyncPushResponse(
                    idempotencyKey: req.idempotencyKey,
                    appliedCount: req.mutations.count,
                    latestSyncSeq: 19,
                    meals: [wireReturnedMeal]
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(pushRes)
                )
            }
            if url.path == "/v1/sync/changes" {
                let changes = ServerWireAdapter.ServerSyncChangesResponse(
                    changes: [wireReturnedMeal],
                    nextSeq: 19,
                    hasMore: false
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(changes)
                )
            }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let engine = SyncEngine(store: store, apiClient: client, credentialStore: credentials)

        let report = try await engine.syncNow()
        #expect(report.pushedCount == 1)
        #expect(report.pulledMealCount == 1)
        #expect(report.latestSyncSeq == 19)

        let persisted = try await store.meal(id: localMeal.id)
        #expect(persisted?.photoIds == [photo1, photo2])
        #expect(persisted?.healthKitCorrelationId == "hk-ramen")
        #expect(persisted?.syncSeq == 19)
    }

    @Test("Full-fidelity meal and recipe sync pushes recipe_mutations and pulls recipe_changes with all micros")
    func fullFidelityMealAndRecipeSync() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let store = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "sync-token",
            .deviceId: "iphone-16-pro",
        ])

        let photo1 = UUID()
        let photo2 = UUID()
        let mealId = UUID()
        let now = TestFixtures.fixedDate("2026-11-28T12:00:00Z")
        let fullMeal = Meal(
            id: mealId,
            localDate: "2026-11-28",
            eatenAt: now,
            timezoneId: "UTC",
            mealType: .lunch,
            title: "Imported Salmon Bowl",
            captureMethod: .importedMFP,
            aiStatus: .none,
            dedupeFingerprint: "mfp-full-fp-999",
            items: [
                MealEntryItem(
                    mealId: mealId,
                    displayName: "Salmon & Kale",
                    servingLabel: "1 bowl",
                    nutrition: NutritionSnapshot(
                        caloriesKcal: 610,
                        proteinG: 44,
                        carbsG: 48,
                        fatG: 24,
                        saturatedFatG: 4.5,
                        potassiumMg: 820,
                        calciumMg: 165,
                        ironMg: 3.1,
                        vitaminCMg: 42,
                        vitaminDMcg: 12.5,
                        extraNutrients: [
                            "cholesterol_mg": 78,
                            "polyunsaturated_fat_g": 6.2,
                            "vitamin_a_dv_pct": 35,
                        ]
                    )
                ),
            ],
            photoIds: [photo1, photo2],
            createdAt: now,
            updatedAt: now
        )
        try await store.saveMeal(fullMeal, enqueueSync: true)

        let localRecipe = Recipe(
            name: "High-Protein Chili",
            defaultMealType: .dinner,
            totalServings: 4.0,
            notes: "Great for meal prep",
            items: [
                MealEntryItem(
                    displayName: "Turkey & Beans",
                    servingLabel: "1 pot",
                    nutrition: NutritionSnapshot(
                        caloriesKcal: 1600,
                        proteinG: 160,
                        carbsG: 140,
                        fatG: 36,
                        ironMg: 9.5
                    )
                ),
            ],
            createdAt: now,
            updatedAt: now
        )
        try await store.saveRecipe(localRecipe, enqueueSync: true)

        let deletedRecipe = Recipe(
            name: "Old Smoothie",
            defaultMealType: .breakfast,
            totalServings: 1.0,
            createdAt: now,
            updatedAt: now
        )
        try await store.saveRecipe(deletedRecipe, enqueueSync: false)
        try await store.deleteRecipe(id: deletedRecipe.id, at: now.addingTimeInterval(10), enqueueSync: true)

        let remoteRecipe = Recipe(
            name: "Device 2 Matcha Oats",
            defaultMealType: .breakfast,
            totalServings: 2.0,
            items: [
                MealEntryItem(
                    displayName: "Oats & Matcha",
                    servingLabel: "2 jars",
                    nutrition: NutritionSnapshot(caloriesKcal: 760, proteinG: 50, carbsG: 110, fatG: 14, calciumMg: 300)
                ),
            ],
            createdAt: now,
            updatedAt: now,
            syncSeq: 32
        )

        struct CapturedPush: Sendable {
            var mealMutations: [ServerWireAdapter.ServerSyncMutationDTO] = []
            var recipeMutations: [ServerWireAdapter.ServerRecipeMutationDTO] = []
        }
        let captured = OSAllocatedUnfairLock(initialState: CapturedPush())

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            if url.path == "/v1/sync/push" {
                let req = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerSyncPushRequest.self,
                    from: try #require(body)
                )
                captured.withLock {
                    $0.mealMutations.append(contentsOf: req.mutations)
                    $0.recipeMutations.append(contentsOf: req.recipeMutations ?? [])
                }
                let res = ServerWireAdapter.ServerSyncPushResponse(
                    idempotencyKey: req.idempotencyKey,
                    appliedCount: req.mutations.count + (req.recipeMutations?.count ?? 0),
                    latestSyncSeq: 30,
                    meals: req.mutations.compactMap(\.meal),
                    recipes: (req.recipeMutations ?? []).compactMap(\.recipe)
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))
            }
            if url.path == "/v1/sync/changes" {
                var syncedMeal = fullMeal
                syncedMeal.syncSeq = 31
                let changes = ServerWireAdapter.ServerSyncChangesResponse(
                    changes: [ServerWireAdapter.toServerMealRecord(syncedMeal)],
                    recipeChanges: [ServerWireAdapter.toServerRecipeRecord(remoteRecipe)],
                    nextSeq: 32,
                    hasMore: false
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(changes))
            }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let engine = SyncEngine(store: store, apiClient: client, credentialStore: credentials)

        let report = try await engine.syncNow()
        #expect(report.pushedCount == 3)
        #expect(report.pulledMealCount == 1)
        #expect(report.pulledRecipeCount == 1)
        #expect(report.latestSyncSeq == 32)
        #expect(try await store.pendingOutboxCount() == 0)

        let pushState = captured.withLock { $0 }
        #expect(pushState.mealMutations.count == 1)
        #expect(pushState.mealMutations[0].meal?.captureMethod == .importedMFP)
        #expect(pushState.mealMutations[0].meal?.photoAssetIDs == [photo1, photo2])
        #expect(pushState.mealMutations[0].meal?.dedupeFingerprint == "mfp-full-fp-999")
        #expect(pushState.mealMutations[0].meal?.totalCalciumMg == 165)
        #expect(pushState.mealMutations[0].meal?.items.first?.ironMg == 3.1)
        #expect(pushState.mealMutations[0].meal?.items.first?.extraNutrients?["polyunsaturated_fat_g"] == 6.2)

        #expect(pushState.recipeMutations.count == 2)
        #expect(pushState.recipeMutations[0].op == .upsert)
        #expect(pushState.recipeMutations[0].recipeID == localRecipe.id)
        #expect(pushState.recipeMutations[0].recipe?.name == "High-Protein Chili")
        #expect(pushState.recipeMutations[1].op == .delete)
        #expect(pushState.recipeMutations[1].recipeID == deletedRecipe.id)

        // Verify pulled meal retained full fidelity and pulled remote recipe is stored locally.
        let persistedMeal = try #require(try await store.meal(id: fullMeal.id))
        #expect(persistedMeal.captureMethod == .importedMFP)
        #expect(persistedMeal.dedupeFingerprint == "mfp-full-fp-999")
        #expect(persistedMeal.photoIds == [photo1, photo2])
        #expect(persistedMeal.items[0].nutrition.calciumMg == 165)
        #expect(persistedMeal.items[0].nutrition.ironMg == 3.1)
        #expect(persistedMeal.items[0].nutrition.extraNutrients?["vitamin_a_dv_pct"] == 35)

        let storedRecipes = try await store.allRecipes()
        #expect(Set(storedRecipes.map(\.id)) == Set([localRecipe.id, remoteRecipe.id]))
        #expect(storedRecipes.first(where: { $0.id == remoteRecipe.id })?.items.first?.nutrition.calciumMg == 300)
    }

    @Test("SyncEngine retries transient 503/429 failures and emits multi-batch progress snapshots")
    func transientRetryAndProgressSnapshots() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let store = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "sync-token",
            .deviceId: "iphone-scale",
        ])

        for idx in 0..<5 {
            let meal = TestFixtures.makeMeal(
                localDate: "2026-11-28",
                eatenAt: TestFixtures.fixedDate("2026-11-28T08:00:00Z").addingTimeInterval(Double(idx * 60)),
                title: "Batch Meal \(idx)",
                calories: 300
            )
            try await store.saveMeal(meal, enqueueSync: true)
        }

        struct RetryCounters: Sendable {
            var pushAttempts = 0
            var pullAttempts = 0
        }
        let counters = OSAllocatedUnfairLock(initialState: RetryCounters())

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            if url.path == "/v1/sync/push" {
                let attempt = counters.withLock { c -> Int in
                    c.pushAttempts += 1
                    return c.pushAttempts
                }
                if attempt == 1 {
                    return (TestFixtures.makeHTTPResponse(url: url, statusCode: 503), Data())
                }
                let req = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerSyncPushRequest.self,
                    from: try #require(body)
                )
                let res = ServerWireAdapter.ServerSyncPushResponse(
                    idempotencyKey: req.idempotencyKey,
                    appliedCount: req.mutations.count,
                    latestSyncSeq: Int64(attempt * 10),
                    meals: req.mutations.compactMap(\.meal)
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))
            }
            if url.path == "/v1/sync/changes" {
                let attempt = counters.withLock { c -> Int in
                    c.pullAttempts += 1
                    return c.pullAttempts
                }
                if attempt == 1 {
                    return (
                        TestFixtures.makeHTTPResponse(url: url, statusCode: 429, headers: ["Retry-After": "0"]),
                        Data()
                    )
                }
                let res = ServerWireAdapter.ServerSyncChangesResponse(
                    changes: [],
                    nextSeq: 50,
                    hasMore: false
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))
            }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let engine = SyncEngine(
            store: store,
            apiClient: client,
            credentialStore: credentials,
            pushBatchSize: 2,
            pullPageLimit: 10,
            maxRetryAttempts: 3,
            retryBaseDelayNanoseconds: 1_000_000,
            maxRetryAfterNanoseconds: 10_000_000
        )

        let stream = await engine.snapshots()
        let collectedSnapshots = OSAllocatedUnfairLock<[SyncSnapshot]>(initialState: [])
        let observer = Task {
            for await snap in stream {
                collectedSnapshots.withLock { $0.append(snap) }
                if snap.status == .synced && snap.lastSyncSeq == 50 {
                    break
                }
            }
        }

        let report = try await engine.syncNow()
        await observer.value

        #expect(report.pushedCount == 5)
        #expect(report.latestSyncSeq == 50)
        let finalCounters = counters.withLock { $0 }
        // 3 batches (2 + 2 + 1) + 1 failed 503 retry = 4 push attempts; 1 failed 429 + 1 success = 2 pull attempts.
        #expect(finalCounters.pushAttempts == 4)
        #expect(finalCounters.pullAttempts == 2)

        let snaps = collectedSnapshots.withLock { $0 }
        let syncingSnaps = snaps.filter { $0.status == .syncing }
        #expect(syncingSnaps.contains { $0.totalToPush == 5 && $0.pushedSoFar == 2 })
        #expect(syncingSnaps.contains { $0.totalToPush == 5 && $0.pushedSoFar == 4 })
        #expect(syncingSnaps.contains { $0.totalToPush == 5 && $0.pushedSoFar == 5 })
    }
}
