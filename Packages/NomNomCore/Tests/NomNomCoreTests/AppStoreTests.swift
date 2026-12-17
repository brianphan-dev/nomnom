import Foundation
import NomNomCore
import NomNomShared
import os
import Testing

@Suite("NomNomAppStore End-to-End Application State")
struct AppStoreTests {
    private let baseURL = URL(string: "https://api.nomnom.test")!
    private let utcTimeZone = TimeZone(secondsFromGMT: 0)!

    @Test("Sign-in -> log meal -> MyFitnessPal CSV dedupe -> weekly totals -> Obsidian & JSON export")
    @MainActor
    func fullDiaryWorkflowAndExports() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let user = TestFixtures.makeUser()
        let serverAuth = ServerWireAdapter.ServerAuthSessionResponse(
            accessToken: "app-access-token",
            tokenType: "Bearer",
            expiresIn: 900,
            refreshToken: "app-refresh-token",
            refreshExpiresIn: 2_592_000,
            user: ServerWireAdapter.ServerAuthUserDTO(
                id: user.id,
                displayName: user.displayName,
                email: user.email,
                isPrivateEmail: user.isPrivateEmail,
                createdAt: user.createdAt
            )
        )

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            let url = request.url!
            switch (request.httpMethod, url.path) {
            case ("POST", "/v1/auth/apple"):
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(serverAuth)
                )
            case ("GET", "/healthz"):
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    Data(#"{"status":"ok","service":"nomnom-api","version":"0.1.0"}"#.utf8)
                )
            case ("POST", "/v1/ai/analyze-meal-photo"):
                let ai = ServerWireAdapter.ServerAIMealAnalysisResponse(
                    provider: "gemini",
                    model: "gemini-2.5-flash-lite",
                    mealTitle: "Avocado Chicken Salad",
                    items: [
                        ServerWireAdapter.ServerAIEstimatedItemDTO(
                            name: "Grilled Chicken Salad",
                            servingLabel: "1 bowl (320g)",
                            servingGrams: 320,
                            calories: 480,
                            proteinG: 44,
                            carbsG: 18,
                            fatG: 26,
                            confidence: 0.92
                        ),
                    ],
                    totalCalories: 480,
                    totalProteinG: 44,
                    totalCarbsG: 18,
                    totalFatG: 26,
                    quotaRemaining: 18,
                    quotaLimit: 20
                )
                return (
                    TestFixtures.makeHTTPResponse(
                        url: url,
                        statusCode: 200,
                        headers: ["X-AI-Quota-Remaining": "18"]
                    ),
                    try TestFixtures.encodeJSON(ai)
                )
            case ("DELETE", "/v1/account"):
                let deletion = ServerWireAdapter.ServerAccountDeletionResponse(
                    deleted: true,
                    appleTokenRevoked: true,
                    requiresManualAppleRevocation: false,
                    userID: user.id
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(deletion)
                )
            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        let localStore = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore()
        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let anchorDate = TestFixtures.fixedDate("2026-11-27T12:00:00Z")

        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            apiBaseURL: baseURL,
            selectedDate: anchorDate,
            timeZone: utcTimeZone
        )

        // 1. Bootstrap seeds USDA staples for instant offline search.
        try await appStore.bootstrap()
        #expect(appStore.isSignedIn == false)
        let offlineSearch = try await appStore.searchFoods("salmon")
        #expect(offlineSearch.contains { $0.name.localizedCaseInsensitiveContains("Atlantic Salmon") })

        // 2. Backend health & Sign in with Apple.
        #expect(await appStore.checkBackendHealth() == true)
        #expect(appStore.isBackendHealthy == true)

        let nonce = try AppleNonceGenerator.generate()
        let deviceId = try credentials.getOrCreateDeviceId()
        _ = try await appStore.signInWithApple(
            AppleAuthRequest(
                identityToken: "apple-jwt",
                authorizationCode: "apple-code",
                rawNonce: nonce.rawNonce,
                givenName: "Brian",
                familyName: "Phan",
                deviceId: deviceId
            )
        )
        #expect(appStore.isSignedIn == true)
        #expect(appStore.currentUser?.id == user.id)
        #expect(appStore.currentUser?.displayName == "Brian Phan")

        // 3. Log a meal with a toggleable optional cooking oil ingredient.
        let oliveOil = IngredientEstimate(
            name: "Extra Virgin Olive Oil",
            category: .oil,
            estimatedGrams: 10,
            nutrition: NutritionSnapshot(caloriesKcal: 88, proteinG: 0, carbsG: 0, fatG: 10),
            isOptionalEstimate: true,
            isIncluded: true
        )
        let loggedMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .lunch,
            title: "Salmon Rice Bowl",
            calories: 600,
            protein: 45,
            carbs: 60,
            fat: 20,
            ingredients: [oliveOil]
        )
        try await appStore.logMeal(loggedMeal)

        #expect(appStore.todayMeals.count == 1)
        #expect(appStore.todayTotals.caloriesKcal == 688) // 600 base + 88 optional olive oil
        #expect(appStore.queuedCount == 1)

        // 4. Import MyFitnessPal CSV across multiple dates in the same 7-day window.
        let mfpCSV = """
        Date,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g),Fiber (g),Sodium (mg),Note
        2026-11-25,Breakfast,410,12,50,25,6,320,"Oats & whey"
        2026-11-26,Dinner,750,24,78,52,8,690,"Steak & sweet potato"
        2026-11-27,Breakfast,380,10,45,28,5,210,"Greek yogurt bowl"
        """

        let firstImport = try await appStore.importMyFitnessPalCSV(mfpCSV, policy: .skip)
        #expect(firstImport.importedCount == 3)
        #expect(firstImport.skippedCount == 0)

        // Re-importing the exact same CSV must skip all 3 duplicates deterministically!
        let secondImport = try await appStore.importMyFitnessPalCSV(mfpCSV, policy: .skip)
        #expect(secondImport.importedCount == 0)
        #expect(secondImport.skippedCount == 3)

        // 5. Verify weekly trend aggregation across the 7-day window (Nov 21 -> Nov 27).
        #expect(appStore.weekCalories.count == 7)
        #expect(appStore.weekCalories.first?.localDate == "2026-11-21")
        #expect(appStore.weekCalories.last?.localDate == "2026-11-27")

        let nov25 = try #require(appStore.weekCalories.first { $0.localDate == "2026-11-25" })
        let nov26 = try #require(appStore.weekCalories.first { $0.localDate == "2026-11-26" })
        let nov27 = try #require(appStore.weekCalories.first { $0.localDate == "2026-11-27" })
        #expect(nov25.caloriesKcal == 410)
        #expect(nov26.caloriesKcal == 750)
        #expect(nov27.caloriesKcal == 1068) // 688 logged lunch + 380 imported breakfast
        #expect(nov27.mealCount == 2)
        #expect(appStore.weekTotalCalories == 2228)

        // 6. Verify Obsidian Markdown export contains YAML frontmatter, daily totals, and sauces/oils callout.
        let markdown = try await appStore.exportObsidianMarkdown(for: "2026-11-27")
        #expect(markdown.contains("date: 2026-11-27"))
        #expect(markdown.contains("calories_kcal: 1068"))
        #expect(markdown.contains("## Lunch — Salmon Rice Bowl"))
        #expect(markdown.contains("> [!note]- Sauces, Oils & Seasonings"))
        #expect(markdown.contains("Extra Virgin Olive Oil"))

        // 7. Verify portable JSON archive round-trips cleanly.
        let jsonData = try await appStore.exportDiaryJSON(appVersion: "1.0.0")
        let decodedArchive = try PortableExporter.decodeJSON(jsonData)
        #expect(decodedArchive.manifest.mealCount == 4)
        #expect(decodedArchive.meals.count == 4)
        #expect(decodedArchive.foodItems.count >= 15)

        // 8. Verify photo analysis resizes/strips EXIF and updates quotaRemaining.
        let samplePhoto = SyntheticImageFactory.makeJPEG(width: 1024, height: 768, includeGPSMetadata: true)
        let aiResult = try await appStore.analyzePhoto(jpegData: samplePhoto, hint: "light dressing")
        #expect(aiResult.suggestedTitle == "Avocado Chicken Salad")
        #expect(appStore.quotaRemaining == 18)

        // 9. Verify account deletion wipes diary meals and resets auth state cleanly.
        try await appStore.deleteAccount()
        #expect(appStore.isSignedIn == false)
        #expect(appStore.currentUser == nil)
        #expect(appStore.todayMeals.isEmpty)
        #expect(appStore.weekTotalCalories == 0)
        #expect(appStore.queuedCount == 0)
        // Default USDA staples are still available offline after reset.
        #expect(!(try await appStore.searchFoods("chicken")).isEmpty)
    }

    @Test("HealthKit import deduplicates repeated imports and syncs logged meals when enabled")
    @MainActor
    func healthKitImportAndLiveSyncHooks() async throws {
        let importedFingerprint = PureSHA256.hex("hk|2026-11-27|breakfast|500.0")
        let hkMeal = TestFixtures.makeMeal(
            localDate: "2026-11-27",
            mealType: .breakfast,
            title: "HealthKit Breakfast",
            calories: 500,
            captureMethod: .importedHealthKit,
            dedupeFingerprint: importedFingerprint
        )

        let mockHealthKit = MockHealthKitService(isAvailable: true, importableMeals: [hkMeal])
        let store = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore()
        let apiClient = NomNomAPIClient(baseURL: baseURL, credentialStore: credentials)

        let appStore = NomNomAppStore(
            store: store,
            apiClient: apiClient,
            credentialStore: credentials,
            healthKitService: mockHealthKit,
            selectedDate: TestFixtures.fixedDate("2026-11-27T12:00:00Z"),
            timeZone: utcTimeZone
        )

        let first = try await appStore.importFromHealthKit(days: 14)
        #expect(first.importedCount == 1)
        #expect(first.skippedCount == 0)
        #expect(mockHealthKit.authorizationRequestCount == 1)

        // Repeating HealthKit import must skip the already-imported meal.
        let second = try await appStore.importFromHealthKit(days: 14)
        #expect(second.importedCount == 0)
        #expect(second.skippedCount == 1)

        // Enabling HealthKit write sync triggers syncMeal on logMeal and deleteSyncedMeal on deleteMeal.
        appStore.healthKitEnabled = true
        let newMeal = TestFixtures.makeMeal(localDate: "2026-11-27", mealType: .dinner, title: "Steak", calories: 700)
        try await appStore.logMeal(newMeal)
        #expect(mockHealthKit.syncedMeals.map(\.id) == [newMeal.id])

        try await appStore.deleteMeal(id: newMeal.id)
        #expect(mockHealthKit.deletedMealIds == [newMeal.id])
    }

    @Test("Barcode caching, text estimation, meal editing, replaceDate import, and syncNow work end-to-end")
    @MainActor
    func barcodeCacheTextEstimateReplaceDateAndSync() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let barcodeCalls = OSAllocatedUnfairLock(initialState: 0)
        let scannedFood = ServerWireAdapter.ServerFoodItemDTO(
            barcodeGTIN: "0811620021951",
            name: "Fairlife Core Power Elite",
            brand: "Fairlife",
            source: "usda",
            caloriesPer100g: 56,
            proteinGPer100g: 10.2,
            carbsGPer100g: 1.7,
            fatGPer100g: 0.8,
            servingOptions: [
                ServerWireAdapter.ServerServingOptionDTO(
                    label: "1 bottle (414ml)",
                    grams: 414,
                    isDefault: true
                ),
            ],
            cacheHit: false
        )

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            switch (request.httpMethod, url.path) {
            case ("GET", "/v1/foods/barcode/0811620021951"):
                barcodeCalls.withLock { $0 += 1 }
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(scannedFood)
                )

            case ("POST", "/v1/ai/estimate-meal-text"):
                let res = ServerWireAdapter.ServerAIMealAnalysisResponse(
                    provider: "gemini",
                    model: "gemini-2.5-flash-lite",
                    mealTitle: "Pho Tai",
                    items: [
                        ServerWireAdapter.ServerAIEstimatedItemDTO(
                            name: "Pho Tai",
                            servingLabel: "1 medium bowl",
                            calories: 620,
                            proteinG: 38,
                            carbsG: 76,
                            fatG: 16,
                            confidence: 0.85
                        ),
                    ],
                    totalCalories: 620,
                    totalProteinG: 38,
                    totalCarbsG: 76,
                    totalFatG: 16,
                    quotaRemaining: 12,
                    quotaLimit: 30
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200, headers: ["X-AI-Quota-Remaining": "12"]),
                    try TestFixtures.encodeJSON(res)
                )

            case ("POST", "/v1/sync/push"):
                let req = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerSyncPushRequest.self,
                    from: try #require(body)
                )
                let pushRes = ServerWireAdapter.ServerSyncPushResponse(
                    idempotencyKey: req.idempotencyKey,
                    appliedCount: req.mutations.count,
                    latestSyncSeq: 20,
                    meals: req.mutations.compactMap(\.meal)
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(pushRes)
                )

            case ("GET", "/v1/sync/changes"):
                let changes = ServerWireAdapter.ServerSyncChangesResponse(
                    changes: [],
                    nextSeq: 20,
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

        let store = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "valid-token",
            .refreshToken: "valid-refresh",
            .deviceId: "iphone-duo-test",
            .userId: UUID().uuidString,
        ])
        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let appStore = NomNomAppStore(
            store: store,
            apiClient: apiClient,
            credentialStore: credentials,
            selectedDate: TestFixtures.fixedDate("2026-11-27T12:00:00Z"),
            timeZone: utcTimeZone
        )
        try await appStore.bootstrap()
        #expect(appStore.isSignedIn == true)

        // Barcode lookup hits backend once, then serves instantaneously from SQLite cache.
        let firstBarcode = try await appStore.lookupBarcode("0811620021951")
        #expect(firstBarcode.found == true)
        #expect(firstBarcode.cached == false)
        let secondBarcode = try await appStore.lookupBarcode("0811620021951")
        #expect(secondBarcode.found == true)
        #expect(secondBarcode.cached == true)
        #expect(barcodeCalls.withLock { $0 } == 1)

        // Natural-language meal text estimate updates quotaRemaining.
        let estimate = try await appStore.estimateTextMeal("1 medium bowl pho tai", mealTypeHint: .dinner)
        #expect(estimate.suggestedTitle == "Pho Tai")
        #expect(appStore.quotaRemaining == 12)

        // Log and edit a meal, then replace the date via MFP import.
        var meal = TestFixtures.makeMeal(localDate: "2026-11-27", title: "Draft Lunch", calories: 500)
        try await appStore.logMeal(meal)
        meal.title = "Updated Lunch"
        try await appStore.updateMeal(meal)
        #expect(appStore.todayMeals.first?.title == "Updated Lunch")

        let replacementCSV = """
        Date,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g)
        2026-11-27,Lunch,640,20,70,45
        """
        let replaced = try await appStore.importMyFitnessPalCSV(replacementCSV, policy: .replaceDate)
        #expect(replaced.importedCount == 1)
        #expect(replaced.replacedCount == 1)
        #expect(appStore.todayMeals.count == 1)
        #expect(appStore.todayTotals.caloriesKcal == 640)

        // Run syncNow() to drain all queued mutations cleanly.
        let report = try await appStore.syncNow()
        #expect(report.pushedCount >= 3)
        #expect(appStore.syncStatus == .synced)
        #expect(appStore.queuedCount == 0)
        #expect(appStore.lastSyncedAt != nil)
    }

    @Test("Recipes, Log Again, weekMeals, accurateMode, label OCR, sharing, ZIP archive, adaptive energy & custom storageDirectory")
    @MainActor
    func recipesLogAgainLabelOCRSharingZIPAndAdaptiveEnergy() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let suiteName = "nomnom.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let capturedAccurateFlags = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])
        let ocrFoodId = UUID()

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            switch (request.httpMethod, url.path) {
            case ("POST", "/v1/ai/analyze-meal-photo"), ("POST", "/v1/ai/estimate-meal-text"):
                if let body,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let flag = json["accurate_mode"] as? Bool
                {
                    capturedAccurateFlags.withLock { $0[url.path] = flag }
                }
                let ai = ServerWireAdapter.ServerAIMealAnalysisResponse(
                    provider: "gemini",
                    model: "gemini-2.5-pro",
                    mealTitle: "Accurate Bowl",
                    items: [],
                    totalCalories: 500,
                    totalProteinG: 40,
                    totalCarbsG: 50,
                    totalFatG: 15,
                    quotaRemaining: 16,
                    quotaLimit: 20
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200, headers: ["X-AI-Quota-Remaining": "16"]),
                    try TestFixtures.encodeJSON(ai)
                )

            case ("POST", "/v1/ai/parse-nutrition-label"):
                let serverFood = ServerWireAdapter.ServerFoodItemDTO(
                    id: ocrFoodId,
                    barcodeGTIN: "0071234567890",
                    name: "Matcha Protein Granola",
                    brand: "NomNom Kitchen",
                    source: "label_ocr",
                    servingSizeG: 45,
                    servingDescription: "1/2 cup (45g)",
                    caloriesPer100g: 440,
                    proteinGPer100g: 22.0,
                    carbsGPer100g: 52.0,
                    fatGPer100g: 16.0
                )
                let wire: [String: Any] = [
                    "food": try JSONSerialization.jsonObject(with: try TestFixtures.encodeJSON(serverFood)),
                    "confidence": 0.95,
                    "provider": "gemini",
                    "model": "gemini-3.8-flash",
                    "quota_remaining": 15,
                    "quota_limit": 20,
                ]
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200, headers: ["X-AI-Quota-Remaining": "15"]),
                    try JSONSerialization.data(withJSONObject: wire)
                )

            case ("POST", "/v1/shares"):
                let incoming = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerCreateMealShareRequest.self,
                    from: try #require(body)
                )
                let responseDict: [String: Any] = [
                    "share_code": "SHARE99",
                    "creator_name": "Brian Phan",
                    "title": incoming.title,
                    "meal_type": incoming.mealType.rawValue,
                    "notes": incoming.notes as Any,
                    "servings_count": incoming.servingsCount,
                    "items": try JSONSerialization.jsonObject(with: try TestFixtures.encodeJSON(incoming.items)),
                    "created_at": NomNomJSON.formatISO8601(TestFixtures.fixedDate("2026-11-27T12:00:00Z")),
                ]
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 201),
                    try JSONSerialization.data(withJSONObject: responseDict)
                )

            case ("GET", "/v1/shares/SHARE99"):
                let payload = MealSharePayload(
                    shareCode: "SHARE99",
                    creatorName: "Brian Phan",
                    title: "Shared Curry",
                    mealType: .dinner,
                    servingsCount: 4.0,
                    items: [
                        MealEntryItem(
                            displayName: "Japanese Curry",
                            servingLabel: "4 servings pot",
                            nutrition: NutritionSnapshot(caloriesKcal: 2000, proteinG: 120, carbsG: 240, fatG: 60)
                        ),
                    ],
                    createdAt: TestFixtures.fixedDate("2026-11-27T12:00:00Z")
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(payload)
                )

            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        let localStore = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "valid-token",
            .refreshToken: "valid-refresh",
            .deviceId: "test-device",
            .userId: UUID().uuidString,
            .displayName: "Brian Phan",
        ])
        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let mockHK = MockHealthKitService(
            isAvailable: true,
            bodyMassTrend: BodyMassTrend(sampleCount: 12, latestKg: 72.0, weeklyChangeKg: -0.25, windowDays: 28)
        )
        let anchorDate = TestFixtures.fixedDate("2026-11-27T12:00:00Z")

        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            healthKitService: mockHK,
            apiBaseURL: baseURL,
            selectedDate: anchorDate,
            timeZone: utcTimeZone,
            userDefaults: defaults
        )
        try await appStore.bootstrap()

        // 1. Persisted preferences defaults & mutation
        #expect(appStore.accurateModeEnabled == true)
        #expect(appStore.autoSavePhotosToLibrary == false)
        appStore.autoSavePhotosToLibrary = true
        #expect(defaults.bool(forKey: "nomnom.autoSavePhotosToLibrary") == true)

        // 2. accurateMode forwarded to photo & text endpoints
        let sampleJPEG = SyntheticImageFactory.makeJPEG(width: 600, height: 400)
        _ = try await appStore.analyzePhoto(jpegData: sampleJPEG, hint: "lunch")
        appStore.accurateModeEnabled = false
        _ = try await appStore.estimateTextMeal("chicken bowl", mealTypeHint: .lunch)
        let flags = capturedAccurateFlags.withLock { $0 }
        #expect(flags["/v1/ai/analyze-meal-photo"] == true)
        #expect(flags["/v1/ai/estimate-meal-text"] == false)

        // Confirm persisted false survives re-init
        let reloadedStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            userDefaults: defaults
        )
        #expect(reloadedStore.accurateModeEnabled == false)
        #expect(reloadedStore.autoSavePhotosToLibrary == true)

        // 3. Parse nutrition label caches parsed food item & updates quotaRemaining
        let ocrResult = try await appStore.parseNutritionLabel(jpegData: sampleJPEG, barcode: "0071234567890")
        #expect(ocrResult.foodItem.id == ocrFoodId)
        #expect(appStore.quotaRemaining == 15)
        let cachedBarcode = try await appStore.lookupBarcode("0071234567890")
        #expect(cachedBarcode.found == true)
        #expect(cachedBarcode.cached == true)
        #expect(cachedBarcode.foodItem?.name == "Matcha Protein Granola")

        // 4. Recipes CRUD
        let recipe = Recipe(
            name: "Japanese Curry",
            defaultMealType: .dinner,
            totalServings: 4.0,
            items: [
                MealEntryItem(
                    displayName: "Chicken Curry",
                    servingLabel: "1 pot",
                    nutrition: NutritionSnapshot(caloriesKcal: 2000, proteinG: 120, carbsG: 240, fatG: 60)
                ),
            ]
        )
        try await appStore.saveRecipe(recipe)
        #expect(appStore.recipes.count == 1)
        #expect(appStore.recipes.first?.name == "Japanese Curry")

        // 5. Log meals across 8 days -> weekMeals, recentMealsList, logMealAgain, and adaptiveEnergyEstimate
        let photoId = UUID()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utcTimeZone
        for dayOffset in (-7...0) {
            let dayDate = calendar.date(byAdding: .day, value: dayOffset, to: anchorDate)!
            let localDate = NomNomAppStore.localDateString(for: dayDate, timeZone: utcTimeZone)
            var meal = TestFixtures.makeMeal(
                localDate: localDate,
                eatenAt: dayDate,
                mealType: .lunch,
                title: "Day \(localDate) Bowl",
                calories: 2000,
                protein: 140,
                carbs: 220,
                fat: 60
            )
            if dayOffset == 0 {
                meal.photoIds = [photoId]
            }
            try await appStore.logMeal(meal)
        }

        // Past 7 days (Nov 21..Nov 27) should be in weekMeals with full photoIds & micronutrients
        #expect(appStore.weekMeals.count == 7)
        #expect(appStore.weekMeals.contains { $0.photoIds == [photoId] })
        #expect(appStore.recentMealsList.count == 8)

        // Log again with 0.5x portion multiplier -> fresh meal with 1000 kcal
        let latestMeal = try #require(appStore.recentMealsList.first)
        let loggedAgain = try await appStore.logMealAgain(
            latestMeal,
            mealType: .dinner,
            eatenAt: anchorDate.addingTimeInterval(3600),
            portionMultiplier: 0.5
        )
        #expect(loggedAgain.id != latestMeal.id)
        #expect(loggedAgain.mealType == .dinner)
        #expect(loggedAgain.photoIds.isEmpty)
        #expect(abs(loggedAgain.totalNutrition.caloriesKcal - 1000.0) < 1e-6)

        // 6. Adaptive energy estimate
        await appStore.refreshAdaptiveEnergyEstimate()
        #expect(appStore.adaptiveEnergyEstimate != nil)
        #expect(appStore.adaptiveEnergyEstimate?.loggedDaysCount == 8)
        #expect(appStore.adaptiveEnergyEstimate?.bodyMassTrend.weeklyChangeKg == -0.25)

        // 7. Meal & Recipe shares (online VPS + fetch)
        let sharedMeal = try await appStore.createMealShare(from: latestMeal, servingsCount: 1.0)
        #expect(sharedMeal.shareCode == "SHARE99")
        let sharedRecipe = try await appStore.createRecipeShare(from: recipe)
        #expect(sharedRecipe.shareCode == "SHARE99")
        #expect(sharedRecipe.servingsCount == 4.0)
        let fetchedShare = try await appStore.fetchMealShare(code: "SHARE99")
        #expect(fetchedShare.title == "Shared Curry")

        // 8. Bundled ZIP export
        let zipData = try await appStore.exportFullArchiveZIP(photosById: [photoId: sampleJPEG])
        #expect(zipData.count > 100)
        #expect(zipData[0] == 0x50 && zipData[1] == 0x4B && zipData[2] == 0x03 && zipData[3] == 0x04)

        // Delete recipe cleans store.recipes
        try await appStore.deleteRecipe(id: recipe.id)
        #expect(appStore.recipes.isEmpty)

        // 9. makeLive(baseURL:storageDirectory:) points SQLite at custom directory
        let customDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomnom-appgroup-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: customDir) }

        let customStore = try NomNomAppStore.makeLive(
            baseURL: baseURL,
            storageDirectory: customDir,
            userDefaults: defaults
        )
        try await customStore.bootstrap()
        let expectedDBPath = customDir.appendingPathComponent("diary.sqlite").path
        #expect(FileManager.default.fileExists(atPath: expectedDBPath))
    }

    @Test("Cloud targets sync, R2 photo upload/download, and remote recipe sync integrate end-to-end on NomNomAppStore")
    @MainActor
    func cloudTargetsR2PhotosAndRecipeSync() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let suiteName = "nomnom.cloudsync.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let userId = UUID()
        let photoId = UUID()
        let photoBytes = SyntheticImageFactory.makeJPEG(width: 240, height: 180)
        let remoteRecipe = Recipe(
            name: "Cloud Synced Ramen",
            defaultMealType: .dinner,
            totalServings: 2.0,
            createdAt: TestFixtures.fixedDate("2026-11-28T09:00:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-28T09:00:00Z"),
            syncSeq: 40
        )

        struct CloudState: Sendable {
            var targets = ServerWireAdapter.ServerDailyTargetsDTO(
                caloriesKcal: 2450,
                proteinG: 185,
                carbsG: 250,
                fatG: 78
            )
            var putTargetsCount = 0
            var presignPhotoID: UUID?
            var uploadedPhotoBytes: Data?
            var completedPhotoIDs: [UUID] = []
        }
        let cloud = OSAllocatedUnfairLock(initialState: CloudState())

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            switch (request.httpMethod, url.path) {
            case ("POST", "/v1/auth/apple"):
                let authRes = ServerWireAdapter.ServerAuthSessionResponse(
                    accessToken: "cloud-access",
                    expiresIn: 900,
                    refreshToken: "cloud-refresh",
                    user: ServerWireAdapter.ServerAuthUserDTO(
                        id: userId,
                        displayName: "Brian",
                        email: "brian@example.com",
                        isPrivateEmail: false,
                        dailyCalorieGoal: 2450,
                        dailyProteinGoal: 185,
                        dailyCarbsGoal: 250,
                        dailyFatGoal: 78,
                        createdAt: TestFixtures.fixedDate("2026-11-01T00:00:00Z")
                    )
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(authRes))

            case ("GET", "/v1/account/targets"):
                let current = cloud.withLock(\.targets)
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(current))

            case ("PUT", "/v1/account/targets"):
                let incoming = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerDailyTargetsDTO.self,
                    from: try #require(body)
                )
                cloud.withLock {
                    $0.targets = incoming
                    $0.putTargetsCount += 1
                }
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(incoming))

            case ("POST", "/v1/photos/presign-upload"):
                let req = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerPhotoPresignUploadRequest.self,
                    from: try #require(body)
                )
                let resolvedID = req.photoID ?? photoId
                cloud.withLock { $0.presignPhotoID = resolvedID }
                let res = ServerWireAdapter.ServerPhotoPresignUploadResponse(
                    photoID: resolvedID,
                    objectKey: "photos/\(resolvedID.uuidString.lowercased()).jpg",
                    uploadURL: "https://r2.example.invalid/put/\(resolvedID.uuidString.lowercased()).jpg",
                    method: "PUT",
                    headers: ["Content-Type": "image/jpeg"],
                    expiresIn: 900
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))

            case ("PUT", "/put/\(photoId.uuidString.lowercased()).jpg"):
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                cloud.withLock { $0.uploadedPhotoBytes = body }
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), Data())

            case ("POST", "/v1/photos/\(photoId.uuidString.lowercased())/complete"):
                cloud.withLock { $0.completedPhotoIDs.append(photoId) }
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 204), Data())

            case ("GET", "/v1/photos/\(photoId.uuidString.lowercased())/url"):
                let res = ServerWireAdapter.ServerPhotoDownloadURLResponse(
                    photoID: photoId,
                    objectKey: "photos/\(photoId.uuidString.lowercased()).jpg",
                    downloadURL: "https://r2.example.invalid/get/\(photoId.uuidString.lowercased()).jpg",
                    expiresIn: 900
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))

            case ("GET", "/get/\(photoId.uuidString.lowercased()).jpg"):
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                let bytes = cloud.withLock(\.uploadedPhotoBytes) ?? Data()
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200, headers: ["Content-Type": "image/jpeg"]), bytes)

            case ("POST", "/v1/sync/push"):
                let req = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerSyncPushRequest.self,
                    from: try #require(body)
                )
                let res = ServerWireAdapter.ServerSyncPushResponse(
                    idempotencyKey: req.idempotencyKey,
                    appliedCount: req.mutations.count + (req.recipeMutations?.count ?? 0),
                    latestSyncSeq: 39,
                    meals: req.mutations.compactMap(\.meal),
                    recipes: (req.recipeMutations ?? []).compactMap(\.recipe)
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))

            case ("GET", "/v1/sync/changes"):
                let res = ServerWireAdapter.ServerSyncChangesResponse(
                    changes: [],
                    recipeChanges: [ServerWireAdapter.toServerRecipeRecord(remoteRecipe)],
                    nextSeq: 40,
                    hasMore: false
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))

            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        let localStore = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore()
        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            selectedDate: TestFixtures.fixedDate("2026-11-28T12:00:00Z"),
            timeZone: utcTimeZone,
            userDefaults: defaults
        )

        // 1. Sign in hydrates daily targets from server.
        _ = try await appStore.signInWithApple(
            AppleAuthRequest(identityToken: "jwt", authorizationCode: "code", rawNonce: "nonce", deviceId: "dev-1")
        )
        #expect(appStore.targets == DailyNutritionTargets(caloriesKcal: 2450, proteinG: 185, carbsG: 250, fatG: 78))

        // 2. Updating targets persists locally AND pushes PUT /v1/account/targets.
        let newTargets = DailyNutritionTargets(caloriesKcal: 2600, proteinG: 195, carbsG: 270, fatG: 82)
        await appStore.updateTargets(newTargets)
        #expect(appStore.targets == newTargets)
        #expect(cloud.withLock(\.putTargetsCount) == 1)
        #expect(cloud.withLock(\.targets.caloriesKcal) == 2600)

        // 3. R2 Photo Upload (presign with photo_id -> PUT -> complete) & Download (url -> GET).
        try await appStore.uploadMealPhotoToCloud(photoId: photoId, jpegData: photoBytes)
        #expect(cloud.withLock(\.presignPhotoID) == photoId)
        #expect(cloud.withLock(\.uploadedPhotoBytes) == photoBytes)
        #expect(cloud.withLock(\.completedPhotoIDs) == [photoId])

        let downloadedBytes = try await appStore.downloadMealPhotoFromCloud(photoId: photoId)
        #expect(downloadedBytes == photoBytes)

        // 4. Remote recipe pulled via syncNow() appears immediately in appStore.recipes.
        let report = try await appStore.syncNow()
        #expect(report.pulledRecipeCount == 1)
        #expect(appStore.recipes.contains { $0.id == remoteRecipe.id && $0.name == "Cloud Synced Ramen" })
        #expect(appStore.syncProgressText == nil)
    }

    @Test("Offline signOut clears local SQLite/session/preferences, deleteAccount returns receipt, and fresh-install sentinel wipes stale Keychain")
    @MainActor
    func offlineSignOutDeleteReceiptAndFreshInstallSentinel() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let suiteName = "nomnom.authhardening.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let userId = UUID()
        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            let url = request.url!
            if url.path == "/v1/auth/logout" {
                throw URLError(.notConnectedToInternet)
            }
            if request.httpMethod == "DELETE", url.path == "/v1/account" {
                let res = ServerWireAdapter.ServerAccountDeletionResponse(
                    deleted: true,
                    appleTokenRevoked: false,
                    requiresManualAppleRevocation: true,
                    userID: userId
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))
            }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        // 1. Fresh-install Keychain sentinel clears leftover Keychain session on first launch, then preserves new session.
        let sentinelStore = try LocalDiaryStore.inMemory()
        let staleCredentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "stale-from-previous-install",
            .refreshToken: "stale-refresh",
            .userId: userId.uuidString,
            .deviceId: "device-1",
        ])
        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: staleCredentials)
        let appStore = NomNomAppStore(
            store: sentinelStore,
            apiClient: apiClient,
            credentialStore: staleCredentials,
            selectedDate: TestFixtures.fixedDate("2026-11-28T12:00:00Z"),
            timeZone: utcTimeZone,
            userDefaults: defaults
        )

        #expect(defaults.bool(forKey: "nomnom.hasLaunchedBefore") == false)
        appStore.clearStaleKeychainOnFreshInstallIfNeeded()
        #expect(defaults.bool(forKey: "nomnom.hasLaunchedBefore") == true)
        #expect(staleCredentials.accessToken == nil)
        #expect(staleCredentials.refreshToken == nil)
        #expect(staleCredentials.deviceId == "device-1")

        // Second launch preserves newly saved credentials.
        try staleCredentials.setAccessToken("fresh-access")
        try staleCredentials.setRefreshToken("fresh-refresh")
        try staleCredentials.setUserId(userId.uuidString)
        appStore.clearStaleKeychainOnFreshInstallIfNeeded()
        #expect(staleCredentials.accessToken == "fresh-access")

        // 2. Offline signOut wipes session, SQLite meals/recipes/outbox, UserDefaults user state, and re-seeds USDA staples.
        try await appStore.bootstrap()
        #expect(appStore.isSignedIn == true)
        appStore.openToCamera = true
        appStore.targets = DailyNutritionTargets(caloriesKcal: 2600, proteinG: 190, carbsG: 260, fatG: 80)
        try await appStore.logMeal(TestFixtures.makeMeal(localDate: "2026-11-28", title: "Private Meal", calories: 500))
        try await appStore.saveRecipe(Recipe(name: "Private Recipe"))
        #expect(appStore.todayMeals.count == 1)
        #expect(appStore.recipes.count == 1)

        try await appStore.signOut()
        #expect(appStore.isSignedIn == false)
        #expect(appStore.currentUser == nil)
        #expect(appStore.todayMeals.isEmpty)
        #expect(appStore.recipes.isEmpty)
        #expect(appStore.queuedCount == 0)
        #expect(appStore.targets == .default)
        #expect(appStore.openToCamera == false)
        #expect(staleCredentials.accessToken == nil)
        #expect(!(try await appStore.searchFoods("chicken")).isEmpty)

        // 3. deleteAccount returns AccountDeletionReceipt with requiresManualAppleRevocation == true and clears apiBaseURL override.
        try staleCredentials.setAccessToken("del-access")
        try staleCredentials.setRefreshToken("del-refresh")
        try staleCredentials.setUserId(userId.uuidString)
        defaults.set("https://staging.nomnom.test", forKey: "nomnom.apiBaseURL")
        try await appStore.bootstrap()

        let receipt = try await appStore.deleteAccount()
        #expect(receipt.deleted == true)
        #expect(receipt.appleTokenRevoked == false)
        #expect(receipt.requiresManualAppleRevocation == true)
        #expect(receipt.userID == userId)
        #expect(appStore.isSignedIn == false)
        #expect(defaults.string(forKey: "nomnom.apiBaseURL") == nil)
    }

    @Test("Pre-parsed importParsedDiaryJSON restores meals, recipes, targets & deleted-meal backup restore, and importParsedMyFitnessPal works")
    @MainActor
    func preParsedImportOverloadsAndDeletedBackupRestore() async throws {
        let localStore = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore()
        let apiClient = NomNomAPIClient(baseURL: baseURL, credentialStore: credentials)
        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            selectedDate: TestFixtures.fixedDate("2026-11-28T12:00:00Z"),
            timeZone: utcTimeZone
        )

        let meal = TestFixtures.makeMeal(localDate: "2026-11-28", mealType: .lunch, title: "Backup Bowl", calories: 580)
        let recipe = Recipe(name: "Backup Chili", defaultMealType: .dinner, totalServings: 4.0)
        let exportedTargets = DailyNutritionTargets(caloriesKcal: 2300, proteinG: 175, carbsG: 235, fatG: 72)

        let export = PortableExporter.makeDiaryExport(
            meals: [meal],
            recipes: [recipe],
            targets: exportedTargets,
            appVersion: "1.3.0"
        )
        let data = try PortableExporter.encodeJSON(export)
        let parsedJSON = try DiaryJSONImporter.parse(data: data)

        let summary1 = try await appStore.importParsedDiaryJSON(parsedJSON, policy: .skip)
        #expect(summary1.importedCount == 1)
        #expect(appStore.todayMeals.map(\.id) == [meal.id])
        #expect(appStore.recipes.map(\.id) == [recipe.id])
        #expect(appStore.targets == exportedTargets)

        // Delete the imported meal, then re-import the exact same backup under .skip:
        // because softDeleteMeal pruned import_fingerprints, the deleted meal restores cleanly
        // without duplicating the already-present recipe!
        try await appStore.deleteMeal(id: meal.id)
        #expect(appStore.todayMeals.isEmpty)

        let summary2 = try await appStore.importParsedDiaryJSON(parsedJSON, policy: .skip)
        #expect(summary2.importedCount == 1)
        #expect(summary2.skippedCount == 0)
        #expect(appStore.todayMeals.count == 1)
        #expect(appStore.recipes.count == 1)

        // Pre-parsed MyFitnessPal overload imports cleanly without re-parsing CSV.
        let mfpCSV = """
        Date,Meal,Calories,Fat (g),Carbohydrates (g),Protein (g)
        2026-11-28,Breakfast,410,12,48,28
        """
        let parsedMFP = try MyFitnessPalParser.parse(csv: mfpCSV)
        let mfpSummary = try await appStore.importParsedMyFitnessPal(parsedMFP, policy: .skip)
        #expect(mfpSummary.importedCount == 1)
        #expect(appStore.todayMeals.count == 2)
    }

    @Test("Independent 7-day week window navigation preserves bar chart on in-window selection and scrubs across history")
    @MainActor
    func independentWeekWindowNavigationAndInWindowSelection() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let userId = UUID()
        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            let url = request.url!
            if request.httpMethod == "DELETE", url.path == "/v1/account" {
                let res = ServerWireAdapter.ServerAccountDeletionResponse(
                    deleted: true,
                    appleTokenRevoked: true,
                    requiresManualAppleRevocation: false,
                    userID: userId
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))
            }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let localStore = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore()
        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)

        let nov10 = TestFixtures.fixedDate("2026-11-10T12:00:00Z")
        let nov12 = TestFixtures.fixedDate("2026-11-12T12:00:00Z")
        let nov13 = TestFixtures.fixedDate("2026-11-13T12:00:00Z")
        let nov17 = TestFixtures.fixedDate("2026-11-17T12:00:00Z")
        let nov20 = TestFixtures.fixedDate("2026-11-20T12:00:00Z")
        let nov21 = TestFixtures.fixedDate("2026-11-21T12:00:00Z")
        let nov24 = TestFixtures.fixedDate("2026-11-24T12:00:00Z")
        let nov27 = TestFixtures.fixedDate("2026-11-27T12:00:00Z")
        let nov28 = TestFixtures.fixedDate("2026-11-28T12:00:00Z")

        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            selectedDate: nov27,
            timeZone: utcTimeZone
        )
        #expect(appStore.weekAnchorDate == nov27)

        let seededMeals: [(Date, String, String, Double)] = [
            (nov10, "2026-11-10", "Nov 10 Breakfast", 520),
            (nov12, "2026-11-12", "Nov 12 Dinner", 640),
            (nov17, "2026-11-17", "Nov 17 Lunch", 710),
            (nov20, "2026-11-20", "Nov 20 Dinner", 830),
            (nov21, "2026-11-21", "Nov 21 Breakfast", 400),
            (nov24, "2026-11-24", "Nov 24 Lunch", 550),
            (nov27, "2026-11-27", "Nov 27 Dinner", 900),
            (nov28, "2026-11-28", "Nov 28 Snack", 320),
        ]
        for (date, localDate, title, calories) in seededMeals {
            try await appStore.logMeal(
                TestFixtures.makeMeal(
                    localDate: localDate,
                    eatenAt: date,
                    mealType: .lunch,
                    title: title,
                    calories: calories
                )
            )
        }

        let initialWeekCalories = appStore.weekCalories
        #expect(initialWeekCalories.count == 7)
        #expect(initialWeekCalories.first?.localDate == "2026-11-21")
        #expect(initialWeekCalories.last?.localDate == "2026-11-27")
        #expect(appStore.weekTotalCalories == 1850)
        #expect(appStore.weekMeals.count == 3)
        #expect(appStore.todayMeals.map(\.title) == ["Nov 27 Dinner"])

        // 1. selectDate(_:keepWeekWindow: true) inside current 7-day window keeps weekAnchorDate & weekCalories stationary while updating todayMeals.
        try await appStore.selectDate(nov24, keepWeekWindow: true)
        #expect(appStore.selectedDate == nov24)
        #expect(appStore.selectedLocalDate == "2026-11-24")
        #expect(appStore.todayMeals.map(\.title) == ["Nov 24 Lunch"])
        #expect(appStore.todayTotals.caloriesKcal == 550)
        #expect(appStore.weekAnchorDate == nov27)
        #expect(appStore.weekCalories == initialWeekCalories)
        #expect(appStore.weekMeals.count == 3)

        // Exact lower boundary (anchor - 6 days) and upper boundary (anchor) both remain stationary.
        try await appStore.selectDate(nov21, keepWeekWindow: true)
        #expect(appStore.todayMeals.map(\.title) == ["Nov 21 Breakfast"])
        #expect(appStore.weekAnchorDate == nov27)
        #expect(appStore.weekCalories == initialWeekCalories)

        try await appStore.selectDate(nov27, keepWeekWindow: true)
        #expect(appStore.todayMeals.map(\.title) == ["Nov 27 Dinner"])
        #expect(appStore.weekAnchorDate == nov27)
        #expect(appStore.weekCalories == initialWeekCalories)

        // 2. selectDate(_:keepWeekWindow: true) OUTSIDE the current 7-day window shifts weekAnchorDate.
        try await appStore.selectDate(nov20, keepWeekWindow: true)
        #expect(appStore.selectedLocalDate == "2026-11-20")
        #expect(appStore.weekAnchorDate == nov20)
        #expect(appStore.weekCalories.first?.localDate == "2026-11-14")
        #expect(appStore.weekCalories.last?.localDate == "2026-11-20")
        #expect(appStore.weekTotalCalories == 1540)

        try await appStore.selectDate(nov28, keepWeekWindow: true)
        #expect(appStore.selectedLocalDate == "2026-11-28")
        #expect(appStore.weekAnchorDate == nov28)
        #expect(appStore.weekCalories.first?.localDate == "2026-11-22")
        #expect(appStore.weekCalories.last?.localDate == "2026-11-28")

        // 3. selectDate(_:keepWeekWindow: false) (and default overload) shifts weekAnchorDate as before.
        try await appStore.selectDate(nov27)
        #expect(appStore.weekAnchorDate == nov27)
        #expect(appStore.weekCalories == initialWeekCalories)

        try await appStore.selectDate(nov24, keepWeekWindow: false)
        #expect(appStore.selectedDate == nov24)
        #expect(appStore.weekAnchorDate == nov24)
        #expect(appStore.weekCalories.first?.localDate == "2026-11-18")
        #expect(appStore.weekCalories.last?.localDate == "2026-11-24")
        #expect(appStore.weekTotalCalories == 830 + 400 + 550)

        // 4. setWeekAnchorDate(_:) updates weekCalories & weekMeals without changing selectedDate or todayMeals.
        try await appStore.selectDate(nov27)
        try await appStore.setWeekAnchorDate(nov13)
        #expect(appStore.selectedDate == nov27)
        #expect(appStore.todayMeals.map(\.title) == ["Nov 27 Dinner"])
        #expect(appStore.weekAnchorDate == nov13)
        #expect(appStore.weekCalories.first?.localDate == "2026-11-07")
        #expect(appStore.weekCalories.last?.localDate == "2026-11-13")
        #expect(appStore.weekTotalCalories == 520 + 640)
        #expect(appStore.weekMeals.count == 2)

        // 5. stepWeek(by: -1) and stepWeek(by: 1) scrub ±7 days without mutating selectedDate or todayMeals.
        try await appStore.selectDate(nov27)
        try await appStore.stepWeek(by: -1)
        #expect(appStore.selectedDate == nov27)
        #expect(appStore.todayMeals.map(\.title) == ["Nov 27 Dinner"])
        #expect(NomNomAppStore.localDateString(for: appStore.weekAnchorDate, timeZone: utcTimeZone) == "2026-11-20")
        #expect(appStore.weekCalories.first?.localDate == "2026-11-14")
        #expect(appStore.weekCalories.last?.localDate == "2026-11-20")
        #expect(appStore.weekTotalCalories == 1540)
        #expect(appStore.weekMeals.count == 2)

        // Selecting a day inside the scrubbed week with keepWeekWindow: true keeps that scrubbed week stationary.
        try await appStore.selectDate(nov17, keepWeekWindow: true)
        #expect(appStore.selectedDate == nov17)
        #expect(appStore.todayMeals.map(\.title) == ["Nov 17 Lunch"])
        #expect(NomNomAppStore.localDateString(for: appStore.weekAnchorDate, timeZone: utcTimeZone) == "2026-11-20")
        #expect(appStore.weekCalories.first?.localDate == "2026-11-14")
        #expect(appStore.weekCalories.last?.localDate == "2026-11-20")

        // Stepping forward moves week window to Nov 21..Nov 27 while leaving selectedDate (Nov 17) untouched.
        try await appStore.stepWeek(by: 1)
        #expect(appStore.selectedDate == nov17)
        #expect(appStore.todayMeals.map(\.title) == ["Nov 17 Lunch"])
        #expect(NomNomAppStore.localDateString(for: appStore.weekAnchorDate, timeZone: utcTimeZone) == "2026-11-27")
        #expect(appStore.weekCalories == initialWeekCalories)
        #expect(appStore.weekMeals.count == 3)

        // 6. signOut() and deleteAccount() reset weekAnchorDate back to selectedDate.
        try await appStore.signOut()
        #expect(appStore.weekAnchorDate == appStore.selectedDate)
        #expect(appStore.weekCalories.last?.localDate == "2026-11-17")

        try await appStore.setWeekAnchorDate(nov10)
        #expect(appStore.weekAnchorDate == nov10)
        try credentials.setAccessToken("del-access")
        try credentials.setRefreshToken("del-refresh")
        try credentials.setUserId(userId.uuidString)
        try await appStore.bootstrap()
        _ = try await appStore.deleteAccount()
        #expect(appStore.weekAnchorDate == appStore.selectedDate)
        #expect(appStore.weekCalories.last?.localDate == "2026-11-17")
    }

    @Test("stepWeek forward stepping clamps cleanly at max(today, selectedDate) without changing selectedDate or todayMeals")
    @MainActor
    func stepWeekForwardClamping() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utcTimeZone

        let todayStart = calendar.startOfDay(for: Date())
        let pastSelected = try #require(calendar.date(byAdding: .day, value: -10, to: todayStart))
        let threeDaysAgo = try #require(calendar.date(byAdding: .day, value: -3, to: todayStart))
        let futureSelected = try #require(calendar.date(byAdding: .day, value: 5, to: todayStart))
        let twoDaysAhead = try #require(calendar.date(byAdding: .day, value: 2, to: todayStart))

        let localStore = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore()
        let apiClient = NomNomAPIClient(baseURL: baseURL, credentialStore: credentials)
        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            selectedDate: pastSelected,
            timeZone: utcTimeZone
        )

        let pastLocalDate = NomNomAppStore.localDateString(for: pastSelected, timeZone: utcTimeZone)
        let todayLocalDate = NomNomAppStore.localDateString(for: todayStart, timeZone: utcTimeZone)
        try await appStore.logMeal(
            TestFixtures.makeMeal(
                localDate: pastLocalDate,
                eatenAt: pastSelected,
                mealType: .lunch,
                title: "Past Selected Meal",
                calories: 600
            )
        )
        try await appStore.logMeal(
            TestFixtures.makeMeal(
                localDate: todayLocalDate,
                eatenAt: todayStart,
                mealType: .dinner,
                title: "Today Meal",
                calories: 750
            )
        )

        // Stepping forward +7 days from 3 days ago clamps cleanly to today (never overshoots into future),
        // while keeping selectedDate and todayMeals untouched.
        try await appStore.setWeekAnchorDate(threeDaysAgo)
        let beforeDay = calendar.startOfDay(for: Date())
        try await appStore.stepWeek(by: 1)
        let afterDay = calendar.startOfDay(for: Date())

        let clampedAnchorDay = calendar.startOfDay(for: appStore.weekAnchorDate)
        #expect(clampedAnchorDay >= beforeDay && clampedAnchorDay <= afterDay)
        #expect(appStore.selectedDate == pastSelected)
        #expect(appStore.todayMeals.map(\.title) == ["Past Selected Meal"])
        #expect(appStore.weekMeals.contains { $0.title == "Today Meal" })

        // Stepping forward again while already on today remains clamped on today.
        let beforeRepeat = calendar.startOfDay(for: Date())
        try await appStore.stepWeek(by: 1)
        let afterRepeat = calendar.startOfDay(for: Date())
        let repeatedAnchorDay = calendar.startOfDay(for: appStore.weekAnchorDate)
        #expect(repeatedAnchorDay >= beforeRepeat && repeatedAnchorDay <= afterRepeat)
        #expect(appStore.selectedDate == pastSelected)

        // When selectedDate is ahead of Date(), stepping forward clamps to selectedDate's calendar day.
        try await appStore.selectDate(futureSelected)
        try await appStore.setWeekAnchorDate(twoDaysAhead)
        try await appStore.stepWeek(by: 1)
        #expect(calendar.startOfDay(for: appStore.weekAnchorDate) == calendar.startOfDay(for: futureSelected))
        #expect(appStore.selectedDate == futureSelected)
    }

    @Test("NomNomAppStore exposes off-main-actor loggedDateBounds, loadMonthTrend, and loadYearTrend using store timeZone")
    @MainActor
    func historicalMonthYearTrendsAndDateBoundsViaAppStore() async throws {
        let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let localStore = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore()
        let apiClient = NomNomAPIClient(baseURL: baseURL, credentialStore: credentials)
        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            selectedDate: TestFixtures.fixedDate("2026-11-28T20:00:00Z"),
            timeZone: pacific
        )

        let emptyBounds = try await appStore.loggedDateBounds()
        #expect(emptyBounds.earliest == nil)
        #expect(emptyBounds.latest == nil)

        let photoId = UUID()
        let meal2014 = TestFixtures.makeMeal(
            localDate: "2014-05-01",
            eatenAt: TestFixtures.fixedDate("2014-05-01T19:00:00Z"),
            title: "2014 MFP Oats",
            calories: 450,
            protein: 30,
            carbs: 55,
            fat: 12,
            captureMethod: .importedMFP
        )
        var mealFeb2024 = TestFixtures.makeMeal(
            localDate: "2024-02-29",
            eatenAt: TestFixtures.fixedDate("2024-02-29T20:00:00Z"),
            title: "Leap Day Salmon",
            calories: 1800,
            protein: 140,
            carbs: 180,
            fat: 55
        )
        mealFeb2024.photoIds = [photoId]

        let mealJun2024 = TestFixtures.makeMeal(
            localDate: "2024-06-15",
            eatenAt: TestFixtures.fixedDate("2024-06-15T19:00:00Z"),
            title: "Summer Poke Bowl",
            calories: 2400,
            protein: 160,
            carbs: 260,
            fat: 75
        )
        let meal2026 = TestFixtures.makeMeal(
            localDate: "2026-11-28",
            eatenAt: TestFixtures.fixedDate("2026-11-28T20:00:00Z"),
            title: "Current Dinner",
            calories: 900,
            protein: 65,
            carbs: 95,
            fat: 28
        )

        for meal in [meal2014, mealFeb2024, mealJun2024, meal2026] {
            try await appStore.logMeal(meal)
        }

        let bounds = try await appStore.loggedDateBounds()
        #expect(bounds.earliest == "2014-05-01")
        #expect(bounds.latest == "2026-11-28")

        let monthTrend = try await appStore.loadMonthTrend(year: 2024, month: 2)
        #expect(monthTrend.year == 2024)
        #expect(monthTrend.month == 2)
        #expect(monthTrend.days.count == 29)
        #expect(monthTrend.loggedDayCount == 1)
        #expect(monthTrend.totalMealCount == 1)
        #expect(abs(monthTrend.averageDailyNutrition.caloriesKcal - 1800) < 1e-9)
        #expect(monthTrend.photoMeals.map(\.id) == [mealFeb2024.id])

        // Verify store's Pacific timeZone was propagated to start-of-day dates.
        var pacificCal = Calendar(identifier: .gregorian)
        pacificCal.timeZone = pacific
        let expectedFeb1Pacific = try #require(
            pacificCal.date(from: DateComponents(year: 2024, month: 2, day: 1))
        )
        #expect(monthTrend.days.first?.date == pacificCal.startOfDay(for: expectedFeb1Pacific))

        let yearTrend = try await appStore.loadYearTrend(year: 2024)
        #expect(yearTrend.year == 2024)
        #expect(yearTrend.months.count == 12)
        #expect(yearTrend.loggedDayCount == 2)
        #expect(yearTrend.totalMealCount == 2)
        #expect(yearTrend.months[1].daysInMonth == 29)
        #expect(abs(yearTrend.months[1].averageCaloriesKcal - 1800) < 1e-9)
        #expect(abs(yearTrend.months[5].averageCaloriesKcal - 2400) < 1e-9)
        #expect(abs(yearTrend.averageDailyNutrition.caloriesKcal - 2100) < 1e-9)
        #expect(abs(yearTrend.averageDailyNutrition.proteinG - 150) < 1e-9)

        let expectedJan1Pacific = try #require(
            pacificCal.date(from: DateComponents(year: 2024, month: 1, day: 1))
        )
        #expect(yearTrend.months.first?.date == pacificCal.startOfDay(for: expectedJan1Pacific))
    }

    @Test("searchFoods timeout and estimateTextMeal networkConnectionLost never latch isOffline, and reconcileConnectivity clears latched offline state")
    @MainActor
    func transientErrorsDoNotLatchOfflineAndReconcileConnectivityRecovers() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        struct MockMode: Sendable {
            var healthHealthy = false
            var photoOffline = false
        }
        let mode = OSAllocatedUnfairLock(initialState: MockMode())

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            let url = request.url!
            switch url.path {
            case "/v1/foods/search":
                throw URLError(.timedOut)
            case "/v1/ai/estimate-meal-text":
                throw URLError(.networkConnectionLost)
            case "/v1/ai/analyze-meal-photo":
                if mode.withLock(\.photoOffline) {
                    throw URLError(.notConnectedToInternet)
                }
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 500), Data())
            case "/healthz":
                if mode.withLock(\.healthHealthy) {
                    return (
                        TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                        Data(#"{"status":"ok"}"#.utf8)
                    )
                }
                throw URLError(.notConnectedToInternet)
            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        let localStore = try LocalDiaryStore.inMemory()
        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "valid-token",
            .refreshToken: "valid-refresh",
            .deviceId: "dev-conn",
            .userId: UUID().uuidString,
        ])
        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            reachabilityMonitor: NetworkReachabilityMonitor(initialOnline: true),
            selectedDate: TestFixtures.fixedDate("2026-11-28T12:00:00Z"),
            timeZone: utcTimeZone
        )
        try await appStore.bootstrap()
        #expect(appStore.isSignedIn == true)
        #expect(appStore.isOffline == false)

        // 1. searchFoods timeout returns local FTS5 matches and does NOT latch isOffline.
        let searchResults = try await appStore.searchFoods("salmon")
        #expect(!searchResults.isEmpty)
        #expect(appStore.isOffline == false)
        #expect(appStore.syncStatus != .offline)

        // 2. estimateTextMeal networkConnectionLost throws transport error but does NOT latch isOffline.
        await #expect(throws: NomNomAPIError.self) {
            _ = try await appStore.estimateTextMeal("chicken teriyaki bowl")
        }
        #expect(appStore.isOffline == false)
        #expect(appStore.syncStatus != .offline)

        // 3. Definite offline failure (.notConnectedToInternet) latches isOffline = true & syncStatus = .offline.
        mode.withLock { $0.photoOffline = true }
        let sampleJPEG = SyntheticImageFactory.makeJPEG(width: 400, height: 300)
        await #expect(throws: NomNomAPIError.self) {
            _ = try await appStore.analyzePhotos(jpegs: [sampleJPEG])
        }
        #expect(appStore.isOffline == true)
        #expect(appStore.syncStatus == .offline)
        #expect(await appStore.syncEngine.currentSnapshot().status == .offline)

        // 4. reconcileConnectivity() breaks the latched offline state once /healthz succeeds.
        mode.withLock { $0.healthHealthy = true }
        let reconciled = await appStore.reconcileConnectivity()
        #expect(reconciled == true)
        #expect(appStore.isOffline == false)
        #expect(appStore.isBackendHealthy == true)
        #expect(appStore.syncStatus == .synced)
        #expect(await appStore.syncEngine.currentSnapshot().status == .synced)

        // 5. allPendingMeals(limit:) delegates across all dates.
        let pendingYesterday = Meal(
            localDate: "2026-11-27",
            eatenAt: TestFixtures.fixedDate("2026-11-27T18:00:00Z"),
            mealType: .dinner,
            title: "Pending Yesterday",
            captureMethod: .photoAI,
            aiStatus: .pending,
            createdAt: TestFixtures.fixedDate("2026-11-27T18:00:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-27T18:00:00Z")
        )
        let pendingToday = Meal(
            localDate: "2026-11-28",
            eatenAt: TestFixtures.fixedDate("2026-11-28T12:00:00Z"),
            mealType: .lunch,
            title: "Pending Today",
            captureMethod: .photoAI,
            aiStatus: .pending,
            createdAt: TestFixtures.fixedDate("2026-11-28T12:00:00Z"),
            updatedAt: TestFixtures.fixedDate("2026-11-28T12:00:00Z")
        )
        try await appStore.logMeal(pendingYesterday)
        try await appStore.logMeal(pendingToday)
        let allPending = try await appStore.allPendingMeals(limit: 50)
        #expect(allPending.map(\.id) == [pendingToday.id, pendingYesterday.id])
    }

    @Test("Terminal auth expiry on AI or sync clears session and prompts sign-in without touching local SQLite diary data")
    @MainActor
    func terminalAuthExpiryClearsSessionPreservesLocalDiary() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            let url = request.url!
            let unauthorizedBody = Data(
                #"{"error":{"code":"invalid_token","message":"Refresh token revoked"}}"#.utf8
            )
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 401), unauthorizedBody)
        }

        let localStore = try LocalDiaryStore.inMemory()
        let userId = UUID()
        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "expired-access",
            .refreshToken: "revoked-refresh",
            .deviceId: "stable-device",
            .userId: userId.uuidString,
            .displayName: "Brian",
        ])
        let apiClient = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)
        let appStore = NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: credentials,
            selectedDate: TestFixtures.fixedDate("2026-11-28T12:00:00Z"),
            timeZone: utcTimeZone
        )
        try await appStore.bootstrap()
        #expect(appStore.isSignedIn == true)

        let savedMeal = TestFixtures.makeMeal(
            localDate: "2026-11-28",
            mealType: .lunch,
            title: "Precious Local Meal",
            calories: 650
        )
        try await appStore.logMeal(savedMeal)
        #expect(appStore.todayMeals.map(\.id) == [savedMeal.id])

        // 1. Terminal 401 on estimateTextMeal clears credentials & signs out, preserves SQLite meal.
        await #expect(throws: NomNomAPIError.self) {
            _ = try await appStore.estimateTextMeal("salmon rice")
        }
        #expect(appStore.isSignedIn == false)
        #expect(appStore.currentUser == nil)
        #expect(credentials.accessToken == nil)
        #expect(credentials.refreshToken == nil)
        #expect(credentials.deviceId == "stable-device")
        #expect(appStore.lastErrorMessage == "Your session expired. Sign in with Apple to resume AI and cloud sync.")
        #expect(try await localStore.meal(id: savedMeal.id)?.title == "Precious Local Meal")

        // 2. Re-seed expired credentials and confirm syncNow() also handles terminal auth expiry cleanly.
        try credentials.setAccessToken("expired-access-2")
        try credentials.setRefreshToken("revoked-refresh-2")
        try credentials.setUserId(userId.uuidString)
        try await appStore.bootstrap()
        #expect(appStore.isSignedIn == true)

        await #expect(throws: NomNomAPIError.self) {
            _ = try await appStore.syncNow()
        }
        #expect(appStore.isSignedIn == false)
        #expect(appStore.currentUser == nil)
        #expect(credentials.accessToken == nil)
        #expect(credentials.refreshToken == nil)
        #expect(appStore.lastErrorMessage == "Your session expired. Sign in with Apple to resume AI and cloud sync.")
        #expect(try await localStore.meal(id: savedMeal.id)?.title == "Precious Local Meal")
    }
}
