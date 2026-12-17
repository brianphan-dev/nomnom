import Foundation
import ImageIO
import NomNomCore
import NomNomShared
import os
import Testing

#if canImport(AuthenticationServices)
import AuthenticationServices
#endif

#if canImport(HealthKit)
import HealthKit
#endif

@Suite("API Client, VPS Wire Contract, Auth, Media & HealthKit")
struct APIClientAndAuthTests {
    private let baseURL = URL(string: "https://api.nomnom.test")!

    private func makeServerAuthResponse(
        accessToken: String,
        refreshToken: String,
        user: UserProfileDTO = TestFixtures.makeUser()
    ) -> ServerWireAdapter.ServerAuthSessionResponse {
        ServerWireAdapter.ServerAuthSessionResponse(
            accessToken: accessToken,
            tokenType: "Bearer",
            expiresIn: 900,
            refreshToken: refreshToken,
            refreshExpiresIn: 2_592_000,
            user: ServerWireAdapter.ServerAuthUserDTO(
                id: user.id,
                displayName: user.displayName,
                email: user.email,
                isPrivateEmail: user.isPrivateEmail,
                createdAt: user.createdAt
            )
        )
    }

    @Test("Error envelope decoder parses both nested VPS { error: {...} } and flat { code, message }")
    func errorEnvelopeDecoding() {
        let nestedJSON = Data(
            #"{"error":{"code":"not_implemented","message":"Google Sign-In is scheduled for Phase 2.","phase":"phase_2"}}"#.utf8
        )
        let nested = ServerWireAdapter.decodeErrorEnvelope(from: nestedJSON)
        #expect(nested?.code == "not_implemented")
        #expect(nested?.message == "Google Sign-In is scheduled for Phase 2.")
        #expect(nested?.details?["phase"] == "phase_2")

        let flatJSON = Data(
            #"{"code":"invalid_request","message":"Bad input","request_id":"req-42"}"#.utf8
        )
        let flat = ServerWireAdapter.decodeErrorEnvelope(from: flatJSON)
        #expect(flat?.code == "invalid_request")
        #expect(flat?.message == "Bad input")
        #expect(flat?.requestId == "req-42")
    }

    @Test("POST /v1/auth/apple sends VPS wire shape with combined display_name and maps AuthSessionResponse")
    func signInWithAppleStoresSession() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let capturedBody = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let user = TestFixtures.makeUser()
        let serverResponse = makeServerAuthResponse(
            accessToken: "access-token-initial",
            refreshToken: "refresh-token-initial",
            user: user
        )

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/v1/auth/apple")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            capturedBody.withLock { $0 = body }
            let data = try TestFixtures.encodeJSON(serverResponse)
            return (TestFixtures.makeHTTPResponse(url: request.url!, statusCode: 200), data)
        }

        let credentials = InMemoryCredentialStore()
        let deviceId = try credentials.getOrCreateDeviceId()
        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)

        let nonce = try AppleNonceGenerator.generate()
        let request = AppleAuthRequest(
            identityToken: "eyJhbGciOiJSUzI1NiJ9.payload.sig",
            authorizationCode: "c-apple-auth-code",
            rawNonce: nonce.rawNonce,
            givenName: "Brian",
            familyName: "Phan",
            deviceId: deviceId,
            deviceName: "iPhone Duo"
        )

        let result = try await client.signInWithApple(request)
        #expect(result.accessToken == "access-token-initial")
        #expect(result.refreshToken == "refresh-token-initial")
        #expect(result.expiresInSeconds == 900)
        #expect(result.user.id == user.id)
        #expect(result.user.displayName == "Brian Phan")
        #expect(result.user.email == "brian@privaterelay.appleid.com")
        #expect(result.user.isPrivateEmail == true)

        #expect(credentials.accessToken == "access-token-initial")
        #expect(credentials.refreshToken == "refresh-token-initial")
        #expect(credentials.userId == user.id.uuidString)
        #expect(credentials.displayName == "Brian Phan")
        #expect(credentials.email == "brian@privaterelay.appleid.com")
        #expect(credentials.isPrivateEmail == true)

        // Verify exact deployed VPS request JSON keys.
        let rawBody = try #require(capturedBody.withLock { $0 })
        let jsonObject = try #require(JSONSerialization.jsonObject(with: rawBody) as? [String: Any])
        #expect(jsonObject["identity_token"] as? String == request.identityToken)
        #expect(jsonObject["authorization_code"] as? String == request.authorizationCode)
        #expect(jsonObject["raw_nonce"] as? String == nonce.rawNonce)
        #expect(jsonObject["display_name"] as? String == "Brian Phan")
        #expect(jsonObject["device_id"] as? String == deviceId)
        #expect(jsonObject["given_name"] == nil)
        #expect(jsonObject["family_name"] == nil)
    }

    @Test("Concurrent 401 responses trigger exactly one single-flight VPS refresh rotation")
    func singleFlightRefreshOnConcurrent401() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        struct ServerState: Sendable {
            var refreshCalls = 0
            var searchCalls = 0
        }
        let serverState = OSAllocatedUnfairLock(initialState: ServerState())
        let user = TestFixtures.makeUser()

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            if url.path == "/v1/auth/refresh" {
                let rawBody = try #require(body)
                let req = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerRefreshTokenRequest.self,
                    from: rawBody
                )
                #expect(req.refreshToken == "valid-refresh")
                #expect(req.deviceID == "device-duo-1")

                Thread.sleep(forTimeInterval: 0.05)
                let callNumber = serverState.withLock { s -> Int in
                    s.refreshCalls += 1
                    return s.refreshCalls
                }
                let rotated = ServerWireAdapter.ServerAuthSessionResponse(
                    accessToken: "fresh-access-\(callNumber)",
                    tokenType: "Bearer",
                    expiresIn: 900,
                    refreshToken: "fresh-refresh-\(callNumber)",
                    refreshExpiresIn: 2_592_000,
                    user: ServerWireAdapter.ServerAuthUserDTO(
                        id: user.id,
                        displayName: user.displayName,
                        email: user.email,
                        isPrivateEmail: user.isPrivateEmail,
                        createdAt: user.createdAt
                    )
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(rotated)
                )
            }

            if url.path == "/v1/foods/search" {
                serverState.withLock { $0.searchCalls += 1 }
                let auth = request.value(forHTTPHeaderField: "Authorization")
                if auth == "Bearer expired-access" {
                    let errorBody = ServerWireAdapter.ServerErrorBody(
                        code: "token_expired",
                        message: "Access token expired"
                    )
                    return (
                        TestFixtures.makeHTTPResponse(url: url, statusCode: 401),
                        try TestFixtures.encodeJSON(errorBody)
                    )
                }

                #expect(auth == "Bearer fresh-access-1")
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "q" })?.value ?? ""
                let payload = ServerWireAdapter.ServerFoodSearchResponse(query: query, results: [])
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try TestFixtures.encodeJSON(payload)
                )
            }

            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "expired-access",
            .refreshToken: "valid-refresh",
            .deviceId: "device-duo-1",
            .userId: user.id.uuidString,
        ])
        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)

        let queries = ["salmon", "oats", "avocado", "rice"]
        let responses = try await withThrowingTaskGroup(of: FoodSearchResponse.self) { group in
            for q in queries {
                group.addTask {
                    try await client.searchFoods(query: q)
                }
            }
            var collected: [FoodSearchResponse] = []
            for try await res in group {
                collected.append(res)
            }
            return collected
        }

        #expect(responses.count == 4)
        #expect(Set(responses.map(\.query)) == Set(queries))
        let finalState = serverState.withLock { $0 }
        #expect(finalState.refreshCalls == 1)
        #expect(finalState.searchCalls == 8)
        #expect(credentials.accessToken == "fresh-access-1")
        #expect(credentials.refreshToken == "fresh-refresh-1")
    }

    @Test("DELETE /v1/account decodes VPS AccountDeletionResponse and clears credentials preserving deviceId")
    func deleteAccountClearsCredentials() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let userId = UUID()
        let deleteObserved = OSAllocatedUnfairLock(initialState: false)
        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            #expect(request.httpMethod == "DELETE")
            #expect(request.url?.path == "/v1/account")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer live-token")
            deleteObserved.withLock { $0 = true }
            let response = ServerWireAdapter.ServerAccountDeletionResponse(
                deleted: true,
                appleTokenRevoked: true,
                requiresManualAppleRevocation: false,
                userID: userId
            )
            return (
                TestFixtures.makeHTTPResponse(url: request.url!, statusCode: 200),
                try TestFixtures.encodeJSON(response)
            )
        }

        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "live-token",
            .refreshToken: "live-refresh",
            .userId: userId.uuidString,
            .deviceId: "stable-device-id",
            .displayName: "Brian",
            .email: "brian@example.com",
            .isPrivateEmail: "true",
        ])
        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)

        let receipt = try await client.deleteAccountWithReceipt()

        #expect(deleteObserved.withLock { $0 } == true)
        #expect(receipt.deleted == true)
        #expect(receipt.appleTokenRevoked == true)
        #expect(receipt.requiresManualAppleRevocation == false)
        #expect(receipt.userID == userId)
        #expect(credentials.accessToken == nil)
        #expect(credentials.refreshToken == nil)
        #expect(credentials.userId == nil)
        #expect(credentials.displayName == nil)
        #expect(credentials.email == nil)
        #expect(credentials.deviceId == "stable-device-id")
    }

    @Test("AI endpoints speak exact VPS JSON request/response contract, map ingredients, and map HTTP 429")
    func aiWireContractQuotaParsingAnd429ErrorMapping() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let capturedPhotoJSON = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let capturedTextJSON = OSAllocatedUnfairLock<Data?>(initialState: nil)

        let serverAIResponse = ServerWireAdapter.ServerAIMealAnalysisResponse(
            provider: "gemini",
            model: "gemini-2.5-flash-lite",
            mealTitle: "Salmon Poke Bowl",
            items: [
                ServerWireAdapter.ServerAIEstimatedItemDTO(
                    name: "Salmon Poke",
                    servingLabel: "1 bowl (~350g)",
                    servingGrams: 350,
                    calories: 540,
                    proteinG: 36,
                    carbsG: 52,
                    fatG: 19,
                    fiberG: 4.5,
                    sugarG: 6.0,
                    sodiumMg: 620,
                    confidence: 0.88,
                    ingredients: [
                        ServerWireAdapter.ServerIngredientBreakdownDTO(
                            name: "Sesame Oil",
                            grams: 5,
                            calories: 44,
                            proteinG: 0,
                            carbsG: 0,
                            fatG: 5
                        ),
                        ServerWireAdapter.ServerIngredientBreakdownDTO(
                            name: "Spicy Mayo Sauce",
                            grams: 15,
                            calories: 95,
                            proteinG: 0.2,
                            carbsG: 1.0,
                            fatG: 10.0
                        ),
                    ],
                    atwaterWarnings: [
                        ServerWireAdapter.ServerAtwaterWarningDTO(
                            itemName: "Salmon Poke",
                            code: "minor_variance",
                            message: "Minor label rounding delta",
                            reportedCalories: 540,
                            expectedCalories: 523
                        ),
                    ]
                ),
            ],
            totalCalories: 540,
            totalProteinG: 36,
            totalCarbsG: 52,
            totalFatG: 19,
            warnings: [
                ServerWireAdapter.ServerAtwaterWarningDTO(
                    code: "portion_estimate",
                    message: "Verify rice portion size"
                ),
            ],
            quotaRemaining: 14,
            quotaLimit: 20
        )

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            if url.path == "/v1/ai/analyze-meal-photo" {
                capturedPhotoJSON.withLock { $0 = body }
                return (
                    TestFixtures.makeHTTPResponse(
                        url: url,
                        statusCode: 200,
                        headers: ["X-AI-Quota-Remaining": "14"]
                    ),
                    try TestFixtures.encodeJSON(serverAIResponse)
                )
            }
            if url.path == "/v1/ai/estimate-meal-text" {
                capturedTextJSON.withLock { $0 = body }
                let errorBody = ServerWireAdapter.ServerErrorBody(
                    code: "ai_quota_exceeded",
                    message: "Daily AI scan limit reached (20/20)."
                )
                return (
                    TestFixtures.makeHTTPResponse(
                        url: url,
                        statusCode: 429,
                        headers: [
                            "X-AI-Quota-Remaining": "0",
                            "Retry-After": "3600",
                        ]
                    ),
                    try TestFixtures.encodeJSON(errorBody)
                )
            }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let credentials = InMemoryCredentialStore(initialValues: [.accessToken: "token-ok"])
        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)

        let photoId = UUID()
        let (analysis, remaining) = try await client.analyzeMealPhoto(
            AnalyzeMealPhotoRequest(
                photoId: photoId,
                imageBase64: "AAAA",
                mimeType: "image/jpeg",
                contextHint: "light sauce"
            )
        )
        #expect(analysis.suggestedTitle == "Salmon Poke Bowl")
        #expect(analysis.modelUsed == "gemini/gemini-2.5-flash-lite")
        #expect(analysis.items.count == 1)
        #expect(analysis.items[0].displayName == "Salmon Poke")
        #expect(analysis.items[0].ingredients.count == 2)
        #expect(analysis.items[0].ingredients[0].category == .oil)
        #expect(analysis.items[0].ingredients[1].category == .sauce)
        #expect(analysis.items[0].validationWarnings == ["Minor label rounding delta"])
        #expect(analysis.warnings == ["Verify rice portion size"])
        #expect(analysis.quota?.dailyLimit == 20)
        #expect(analysis.quota?.remainingToday == 14)
        #expect(remaining == 14)

        // Confirm exact VPS request keys for photo analysis.
        let photoBody = try #require(capturedPhotoJSON.withLock { $0 })
        let photoJSON = try #require(JSONSerialization.jsonObject(with: photoBody) as? [String: Any])
        #expect(photoJSON["photo_id"] as? String == photoId.uuidString)
        #expect(photoJSON["image_base64"] as? String == "AAAA")
        #expect(photoJSON["content_type"] as? String == "image/jpeg")
        #expect(photoJSON["user_hint"] as? String == "light sauce")
        #expect(photoJSON["local_date"] as? String != nil)

        do {
            _ = try await client.estimateMealText(
                EstimateMealTextRequest(text: "2 eggs and sourdough", mealTypeHint: .breakfast)
            )
            Issue.record("Expected NomNomAPIError.quotaExceeded to be thrown")
        } catch let error as NomNomAPIError {
            #expect(
                error == .quotaExceeded(
                    quotaRemaining: 0,
                    retryAfterSeconds: 3600,
                    message: "Daily AI scan limit reached (20/20)."
                )
            )
        }

        // Confirm exact VPS request keys for text estimation.
        let textBody = try #require(capturedTextJSON.withLock { $0 })
        let textJSON = try #require(JSONSerialization.jsonObject(with: textBody) as? [String: Any])
        #expect(textJSON["description"] as? String == "2 eggs and sourdough")
        #expect(textJSON["meal_type"] as? String == "breakfast")
        #expect(textJSON["local_date"] as? String != nil)
    }

    @Test("Photos presign/url, barcode 200+404, food search, and logout match exact VPS wire contracts")
    func photosBarcodeSearchAndLogoutWireContracts() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let photoId = UUID()
        let mealId = UUID()
        let foodId = UUID()
        let sha = PureSHA256.hex("photo-data")
        let capturedLogoutBody = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let capturedPresignBody = OSAllocatedUnfairLock<Data?>(initialState: nil)

        let serverFood = ServerWireAdapter.ServerFoodItemDTO(
            id: foodId,
            barcodeGTIN: "0894700010045",
            name: "Chobani Zero Sugar Vanilla",
            brand: "Chobani",
            source: "open_food_facts",
            externalID: "off:0894700010045",
            servingSizeG: 150,
            servingDescription: "1 cup (150g)",
            caloriesPer100g: 40,
            proteinGPer100g: 7.3,
            carbsGPer100g: 2.7,
            fatGPer100g: 0.0,
            sodiumMgPer100g: 43,
            cholesterolMgPer100g: 3.3,
            servingOptions: [
                ServerWireAdapter.ServerServingOptionDTO(
                    label: "1 cup (150g)",
                    grams: 150,
                    isDefault: true
                ),
            ],
            cacheHit: true
        )

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer live-access")
            switch (request.httpMethod, url.path) {
            case ("POST", "/v1/photos/presign-upload"):
                capturedPresignBody.withLock { $0 = body }
                let res = ServerWireAdapter.ServerPhotoPresignUploadResponse(
                    photoID: photoId,
                    objectKey: "photos/\(photoId.uuidString.lowercased()).heic",
                    uploadURL: "https://r2.example.invalid/upload/\(photoId.uuidString.lowercased())",
                    method: "PUT",
                    headers: ["Content-Type": "image/heic"],
                    expiresIn: 900
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))

            case ("GET", "/v1/photos/\(photoId.uuidString.lowercased())/url"):
                let res = ServerWireAdapter.ServerPhotoDownloadURLResponse(
                    photoID: photoId,
                    objectKey: "photos/\(photoId.uuidString.lowercased()).heic",
                    downloadURL: "https://r2.example.invalid/download/\(photoId.uuidString.lowercased())",
                    expiresIn: 900
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))

            case ("GET", "/v1/foods/barcode/0894700010045"):
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(serverFood))

            case ("GET", "/v1/foods/barcode/9999999999999"):
                let notFound = ServerWireAdapter.ServerErrorBody(
                    code: "food_not_found",
                    message: "No nutrition record found for barcode 9999999999999."
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), try TestFixtures.encodeJSON(notFound))

            case ("GET", "/v1/foods/search"):
                let res = ServerWireAdapter.ServerFoodSearchResponse(query: "chobani", results: [serverFood])
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))

            case ("POST", "/v1/auth/logout"):
                capturedLogoutBody.withLock { $0 = body }
                let res = ServerWireAdapter.ServerLogoutResponse(loggedOut: true)
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(res))

            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "live-access",
            .refreshToken: "live-refresh",
            .deviceId: "device-mac",
            .userId: UUID().uuidString,
        ])
        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)

        let presign = try await client.presignPhotoUpload(
            PresignUploadRequest(
                photoId: photoId,
                mealId: mealId,
                mimeType: "image/heic",
                byteSize: 85_000,
                sha256Hash: sha
            )
        )
        #expect(presign.photoId == photoId)
        #expect(presign.r2ObjectKey == "photos/\(photoId.uuidString.lowercased()).heic")
        #expect(presign.requiredHeaders["Content-Type"] == "image/heic")

        let presignBody = try #require(capturedPresignBody.withLock { $0 })
        let presignJSON = try #require(JSONSerialization.jsonObject(with: presignBody) as? [String: Any])
        #expect(presignJSON["photo_id"] as? String == photoId.uuidString)
        #expect(presignJSON["sha256_hash"] as? String == sha)
        #expect(presignJSON["content_type"] as? String == "image/heic")
        #expect(presignJSON["byte_size"] as? Int == 85_000)

        let download = try await client.photoDownloadURL(photoId: photoId)
        #expect(download.r2ObjectKey == presign.r2ObjectKey)
        #expect(download.downloadUrl.contains("/download/"))

        let barcodeHit = try await client.lookupBarcode("0894700010045")
        #expect(barcodeHit.found == true)
        #expect(barcodeHit.cached == true)
        #expect(barcodeHit.source == .openFoodFacts)
        #expect(barcodeHit.foodItem?.id == foodId)
        #expect(barcodeHit.foodItem?.name == "Chobani Zero Sugar Vanilla")
        #expect(barcodeHit.foodItem?.nutritionPer100g.extraNutrients?["cholesterol_mg"] == 3.3)
        #expect(barcodeHit.foodItem?.servingOptions.first?.gramWeight == 150)

        // Barcode 404 must map cleanly to found == false without throwing.
        let barcodeMiss = try await client.lookupBarcode("9999999999999")
        #expect(barcodeMiss.found == false)
        #expect(barcodeMiss.barcode == "9999999999999")
        #expect(barcodeMiss.foodItem == nil)

        let search = try await client.searchFoods(query: "chobani")
        #expect(search.query == "chobani")
        #expect(search.totalCount == 1)
        #expect(search.items.first?.id == foodId)

        try await client.signOut()
        #expect(credentials.accessToken == nil)
        #expect(credentials.refreshToken == nil)
        #expect(credentials.deviceId == "device-mac")

        let logoutBody = try #require(capturedLogoutBody.withLock { $0 })
        let logoutJSON = try #require(JSONSerialization.jsonObject(with: logoutBody) as? [String: Any])
        #expect(logoutJSON["refresh_token"] as? String == "live-refresh")
    }

    @Test("Sync wire adapter maps capture methods, AI statuses, micros, extraNutrients, and meal records losslessly")
    func syncWireAdapterMappings() {
        #expect(ServerWireAdapter.toServerCaptureMethod(.photoAI) == .photoAI)
        #expect(ServerWireAdapter.toServerCaptureMethod(.barcode) == .barcode)
        #expect(ServerWireAdapter.toServerCaptureMethod(.manualAI) == .manualAI)
        #expect(ServerWireAdapter.toServerCaptureMethod(.manualDB) == .manualDB)
        #expect(ServerWireAdapter.toServerCaptureMethod(.labelOCR) == .labelOCR)
        #expect(ServerWireAdapter.toServerCaptureMethod(.importedMFP) == .importedMFP)
        #expect(ServerWireAdapter.toServerCaptureMethod(.importedHealthKit) == .importedHealthKit)

        // Legacy server capture methods still decode cleanly.
        #expect(ServerWireAdapter.toDomainCaptureMethod(.photo) == .photoAI)
        #expect(ServerWireAdapter.toDomainCaptureMethod(.photoAI) == .photoAI)
        #expect(ServerWireAdapter.toDomainCaptureMethod(.barcode) == .barcode)
        #expect(ServerWireAdapter.toDomainCaptureMethod(.labelOCR) == .labelOCR)
        #expect(ServerWireAdapter.toDomainCaptureMethod(.text) == .manualAI)
        #expect(ServerWireAdapter.toDomainCaptureMethod(.manualAI) == .manualAI)
        #expect(ServerWireAdapter.toDomainCaptureMethod(.manual) == .manualDB)
        #expect(ServerWireAdapter.toDomainCaptureMethod(.manualDB) == .manualDB)
        #expect(ServerWireAdapter.toDomainCaptureMethod(.quickAdd) == .manualDB)
        #expect(ServerWireAdapter.toDomainCaptureMethod(.importedMFP) == .importedMFP)
        #expect(ServerWireAdapter.toDomainCaptureMethod(.importedHealthKit) == .importedHealthKit)

        #expect(ServerWireAdapter.toServerAIStatus(.analyzed) == .completed)
        #expect(ServerWireAdapter.toDomainAIStatus(.completed) == .analyzed)
        #expect(ServerWireAdapter.toDomainAIStatus(.edited) == .analyzed)

        let photoId1 = UUID()
        let photoId2 = UUID()
        let mealId = UUID()
        let timestamp = TestFixtures.fixedDate("2026-11-27T18:30:00Z")
        let fullItem = MealEntryItem(
            mealId: mealId,
            displayName: "Teriyaki Salmon",
            servingLabel: "1 bowl",
            quantity: 1.0,
            gramWeight: 380,
            portionMultiplier: 1.0,
            confidence: 0.92,
            nutrition: NutritionSnapshot(
                caloriesKcal: 640,
                proteinG: 45,
                carbsG: 58,
                fatG: 22,
                fiberG: 6.5,
                sugarG: 8.0,
                saturatedFatG: 4.2,
                sodiumMg: 540,
                potassiumMg: 780,
                calciumMg: 140,
                ironMg: 2.8,
                vitaminCMg: 18.5,
                vitaminDMcg: 11.2,
                extraNutrients: [
                    "cholesterol_mg": 85.0,
                    "trans_fat_g": 0.2,
                    "polyunsaturated_fat_g": 5.5,
                    "vitamin_a_dv_pct": 22.0,
                ]
            )
        )
        let meal = Meal(
            id: mealId,
            localDate: "2026-11-27",
            eatenAt: timestamp,
            timezoneId: "UTC",
            mealType: .dinner,
            title: "Teriyaki Salmon",
            captureMethod: .importedMFP,
            aiStatus: .analyzed,
            dedupeFingerprint: "mfp-fp-123456",
            items: [fullItem],
            photoIds: [photoId1, photoId2],
            createdAt: timestamp,
            updatedAt: timestamp
        )

        let wire = ServerWireAdapter.toServerMealRecord(meal)
        #expect(wire.captureMethod == .importedMFP)
        #expect(wire.aiStatus == .completed)
        #expect(wire.photoAssetID == photoId1)
        #expect(wire.photoAssetIDs == [photoId1, photoId2])
        #expect(wire.dedupeFingerprint == "mfp-fp-123456")
        #expect(wire.totalCalories == 640)
        #expect(wire.totalSaturatedFatG == 4.2)
        #expect(wire.totalPotassiumMg == 780)
        #expect(wire.totalCalciumMg == 140)
        #expect(wire.totalIronMg == 2.8)
        #expect(wire.totalVitaminCMg == 18.5)
        #expect(wire.totalVitaminDMcg == 11.2)
        #expect(wire.items.count == 1)
        #expect(wire.items[0].name == "Teriyaki Salmon")
        #expect(wire.items[0].calciumMg == 140)
        #expect(wire.items[0].ironMg == 2.8)
        #expect(wire.items[0].vitaminCMg == 18.5)
        #expect(wire.items[0].vitaminDMcg == 11.2)
        #expect(wire.items[0].extraNutrients?["trans_fat_g"] == 0.2)

        let roundTripped = ServerWireAdapter.toDomainMeal(wire)
        #expect(roundTripped.id == meal.id)
        #expect(roundTripped.captureMethod == .importedMFP)
        #expect(roundTripped.aiStatus == .analyzed)
        #expect(roundTripped.photoIds == [photoId1, photoId2])
        #expect(roundTripped.dedupeFingerprint == "mfp-fp-123456")
        #expect(roundTripped.totalNutrition.caloriesKcal == 640)
        #expect(roundTripped.totalNutrition.calciumMg == 140)
        #expect(roundTripped.totalNutrition.ironMg == 2.8)
        #expect(roundTripped.totalNutrition.vitaminCMg == 18.5)
        #expect(roundTripped.totalNutrition.vitaminDMcg == 11.2)
        #expect(roundTripped.items[0].nutrition.extraNutrients?["cholesterol_mg"] == 85.0)
        #expect(roundTripped.items[0].nutrition.extraNutrients?["trans_fat_g"] == 0.2)
        #expect(roundTripped.items[0].nutrition.extraNutrients?["polyunsaturated_fat_g"] == 5.5)
        #expect(roundTripped.items[0].nutrition.extraNutrients?["vitamin_a_dv_pct"] == 22.0)
    }

    @Test("Presigned R2 PUT uploads binary image without Authorization header and healthCheck parses /healthz")
    func presignedUploadAndHealthCheck() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let uploadedBytes = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            if url.path == "/healthz" {
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    Data(#"{"status":"ok","service":"nomnom-api","version":"0.1.0"}"#.utf8)
                )
            }
            if url.host == "r2.example.invalid" {
                #expect(request.httpMethod == "PUT")
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
                uploadedBytes.withLock { $0 = body }
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), Data())
            }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let client = NomNomAPIClient(
            baseURL: baseURL,
            session: session,
            credentialStore: InMemoryCredentialStore(initialValues: [.accessToken: "secret-bearer"])
        )

        #expect(try await client.healthCheck() == true)

        let payload = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        let presigned = URL(string: "https://r2.example.invalid/photos/meal.jpg?sig=abc")!
        try await client.uploadPhotoToPresignedURL(presigned, data: payload, contentType: "image/jpeg")
        #expect(uploadedBytes.withLock { $0 } == payload)
    }

    @Test("AppleNonceGenerator, AppleSignInCoordinator builder, and revocation stream work deterministically")
    func appleAuthHelpersAndRevocationMonitor() async throws {
        let pair1 = try AppleNonceGenerator.generate()
        let pair2 = try AppleNonceGenerator.generate()
        #expect(pair1.rawNonce != pair2.rawNonce)
        #expect(pair1.rawNonce.count >= 40)
        #expect(pair1.sha256Hex.count == 64)
        #expect(pair1.sha256Hex == PureSHA256.hex(pair1.rawNonce))
        #expect(pair1.sha256Hex == pair1.sha256Hex.lowercased())

        #if canImport(AuthenticationServices)
        var name = PersonNameComponents()
        name.givenName = "  Brian "
        name.familyName = "Phan "

        let authReq = try AppleSignInCoordinator.buildAuthRequest(
            identityTokenData: Data("jwt.identity.token".utf8),
            authorizationCodeData: Data("apple-auth-code".utf8),
            rawNonce: pair1.rawNonce,
            fullName: name,
            deviceId: "device-1",
            deviceName: "iPhone 16 Pro"
        )
        #expect(authReq.identityToken == "jwt.identity.token")
        #expect(authReq.authorizationCode == "apple-auth-code")
        #expect(authReq.givenName == "Brian")
        #expect(authReq.familyName == "Phan")
        #expect(authReq.rawNonce == pair1.rawNonce)

        #expect(throws: AppleSignInError.missingIdentityToken) {
            try AppleSignInCoordinator.buildAuthRequest(
                identityTokenData: nil,
                authorizationCodeData: Data("code".utf8),
                rawNonce: pair1.rawNonce,
                fullName: nil,
                deviceId: "device-1"
            )
        }

        let center = NotificationCenter()
        let monitor = AppleCredentialStateMonitor(notificationCenter: center)
        let stream = monitor.revocationStream()
        let received = Task<Bool, Never> {
            for await _ in stream {
                return true
            }
            return false
        }
        try await Task.sleep(for: .milliseconds(20))
        center.post(name: ASAuthorizationAppleIDProvider.credentialRevokedNotification, object: nil)
        #expect(await received.value == true)
        #endif
    }

    @Test("PhotoProcessor resizes to 1200px archival & 768px Vision JPEG and strips EXIF GPS")
    func photoProcessorResizingAndGPSStripping() throws {
        let rawWithGPS = SyntheticImageFactory.makeJPEG(
            width: 1800,
            height: 1200,
            includeGPSMetadata: true
        )

        let source = try #require(CGImageSourceCreateWithData(rawWithGPS as CFData, nil))
        let sourceProps = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(sourceProps[kCGImagePropertyGPSDictionary] != nil)

        let bundle = try PhotoProcessor.processMealPhoto(rawWithGPS, preferHEICForArchival: false)

        #expect(max(bundle.archival.widthPx, bundle.archival.heightPx) == 1200)
        #expect(bundle.archival.sha256Hex == PureSHA256.hex(bundle.archival.data))
        #expect(bundle.archival.byteSize == Int64(bundle.archival.data.count))

        #expect(max(bundle.visionAI.widthPx, bundle.visionAI.heightPx) == 768)
        #expect(bundle.visionAI.mimeType == "image/jpeg")
        #expect(bundle.visionAI.sha256Hex == PureSHA256.hex(bundle.visionAI.data))

        for outputData in [bundle.archival.data, bundle.visionAI.data] {
            let outSource = try #require(CGImageSourceCreateWithData(outputData as CFData, nil))
            let outProps = CGImageSourceCopyPropertiesAtIndex(outSource, 0, nil) as? [CFString: Any]
            #expect(outProps?[kCGImagePropertyGPSDictionary] == nil)
        }
    }

    @Test("PhotoProcessor avoids upscaling small images and rejects invalid data")
    func photoProcessorSmallImageAndErrorHandling() throws {
        let smallJPEG = SyntheticImageFactory.makeJPEG(width: 400, height: 300, includeGPSMetadata: false)
        let bundle = try PhotoProcessor.processMealPhoto(smallJPEG, preferHEICForArchival: false)
        #expect(bundle.archival.widthPx == 400)
        #expect(bundle.archival.heightPx == 300)
        #expect(bundle.visionAI.widthPx == 400)
        #expect(bundle.visionAI.heightPx == 300)

        #expect(throws: PhotoProcessingError.invalidImageData) {
            try PhotoProcessor.prepareVisionAICopy(from: Data("not-an-image".utf8))
        }
    }

    @Test("HealthKitMealMapper groups samples and LiveHealthKitService builds idempotent HKCorrelation")
    func healthKitMappingAndCorrelationBuilder() throws {
        let timeZone = TimeZone(secondsFromGMT: 0)!
        let breakfastTime = TestFixtures.fixedDate("2026-11-27T08:15:00Z")
        let samples: [HealthKitDietarySample] = [
            HealthKitDietarySample(kind: .caloriesKcal, value: 420, startDate: breakfastTime, endDate: breakfastTime, foodName: "Oatmeal"),
            HealthKitDietarySample(kind: .proteinG, value: 24, startDate: breakfastTime.addingTimeInterval(30), endDate: breakfastTime.addingTimeInterval(30), foodName: "Oatmeal"),
            HealthKitDietarySample(kind: .carbsG, value: 58, startDate: breakfastTime, endDate: breakfastTime, foodName: "Oatmeal"),
            HealthKitDietarySample(kind: .fatG, value: 10, startDate: breakfastTime, endDate: breakfastTime, foodName: "Oatmeal"),
            HealthKitDietarySample(kind: .fiberG, value: 8, startDate: breakfastTime, endDate: breakfastTime, foodName: "Oatmeal"),
        ]

        let meals = HealthKitMealMapper.groupSamplesIntoMeals(samples, timeZone: timeZone)
        #expect(meals.count == 1)
        let meal = try #require(meals.first)
        #expect(meal.mealType == .breakfast)
        #expect(meal.captureMethod == .importedHealthKit)
        #expect(meal.title == "Oatmeal")
        #expect(meal.totalNutrition.caloriesKcal == 420)
        #expect(meal.totalNutrition.proteinG == 24)
        #expect(meal.totalNutrition.fiberG == 8)
        #expect(meal.dedupeFingerprint?.count == 64)

        #if canImport(HealthKit)
        let correlation = try LiveHealthKitService.makeCorrelation(for: meal)
        #expect(correlation.metadata?[HKMetadataKeySyncIdentifier] as? String == meal.id.uuidString)
        #expect((correlation.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue ?? 0 > 0)
        #expect(correlation.objects.count == 5)
        #expect(LiveHealthKitService.readQuantityTypes.contains(HKQuantityType(.bodyMass)))
        #expect(!LiveHealthKitService.dietaryQuantityTypes.contains(HKQuantityType(.bodyMass)))
        #endif
    }

    @Test("accurate_mode wires onto photo & text AI requests, and parse-nutrition-label decodes VPS & flat formats")
    func accurateModeAndParseNutritionLabelWireContracts() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let capturedBodies = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])
        let parsedFoodId = UUID()

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            if let body {
                capturedBodies.withLock { $0[url.path] = body }
            }

            switch (request.httpMethod, url.path) {
            case ("POST", "/v1/ai/analyze-meal-photo"), ("POST", "/v1/ai/estimate-meal-text"):
                let ai = ServerWireAdapter.ServerAIMealAnalysisResponse(
                    provider: "gemini",
                    model: "gemini-2.5-pro",
                    mealTitle: "Accurate Test",
                    items: [],
                    totalCalories: 400,
                    totalProteinG: 30,
                    totalCarbsG: 40,
                    totalFatG: 12,
                    quotaRemaining: 19,
                    quotaLimit: 20
                )
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200, headers: ["X-AI-Quota-Remaining": "19"]),
                    try TestFixtures.encodeJSON(ai)
                )

            case ("POST", "/v1/ai/parse-nutrition-label"):
                // Return VPS ServerFoodItemDTO wrapped payload
                let serverFood = ServerWireAdapter.ServerFoodItemDTO(
                    id: parsedFoodId,
                    barcodeGTIN: "0012345000012",
                    name: "Organic Hemp Hearts",
                    brand: "Manitoba Harvest",
                    source: "label_ocr",
                    servingSizeG: 30,
                    servingDescription: "3 tbsp (30g)",
                    caloriesPer100g: 600,
                    proteinGPer100g: 33.3,
                    carbsGPer100g: 6.7,
                    fatGPer100g: 50.0,
                    fiberGPer100g: 3.3,
                    sodiumMgPer100g: 0,
                    servingOptions: [
                        ServerWireAdapter.ServerServingOptionDTO(label: "3 tbsp (30g)", grams: 30, isDefault: true),
                    ]
                )
                let wireJSON: [String: Any] = [
                    "food_item": try JSONSerialization.jsonObject(with: try TestFixtures.encodeJSON(serverFood)),
                    "confidence": 0.96,
                    "provider": "gemini",
                    "model": "gemini-2.5-flash",
                    "quota_remaining": 17,
                    "quota_limit": 20,
                ]
                let data = try JSONSerialization.data(withJSONObject: wireJSON)
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200, headers: ["X-AI-Quota-Remaining": "17"]),
                    data
                )

            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        let credentials = InMemoryCredentialStore(initialValues: [.accessToken: "valid-access"])
        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)

        _ = try await client.analyzeMealPhoto(
            AnalyzeMealPhotoRequest(imageBase64: "AAAA", mimeType: "image/jpeg", accurateMode: true)
        )
        _ = try await client.estimateMealText(
            EstimateMealTextRequest(text: "steak and potatoes", mealTypeHint: .dinner, accurateMode: false)
        )

        let (labelResp, remaining) = try await client.parseNutritionLabel(
            ParseNutritionLabelRequest(imageBase64: "LABEL", mimeType: "image/jpeg", barcodeGTIN: "0012345000012")
        )
        #expect(remaining == 17)
        #expect(labelResp.confidence == 0.96)
        #expect(labelResp.provider == "gemini")
        #expect(labelResp.model == "gemini-2.5-flash")
        #expect(labelResp.foodItem.id == parsedFoodId)
        #expect(labelResp.foodItem.name == "Organic Hemp Hearts")
        #expect(labelResp.foodItem.source == .labelOCR)
        #expect(labelResp.foodItem.barcode == "0012345000012")
        #expect(labelResp.foodItem.servingOptions.first?.gramWeight == 30)

        let bodies = capturedBodies.withLock { $0 }
        let photoRawBody = try #require(bodies["/v1/ai/analyze-meal-photo"])
        let photoJSON = try #require(JSONSerialization.jsonObject(with: photoRawBody) as? [String: Any])
        #expect(photoJSON["accurate_mode"] as? Bool == true)

        let textRawBody = try #require(bodies["/v1/ai/estimate-meal-text"])
        let textJSON = try #require(JSONSerialization.jsonObject(with: textRawBody) as? [String: Any])
        #expect(textJSON["accurate_mode"] as? Bool == false)

        let labelRawBody = try #require(bodies["/v1/ai/parse-nutrition-label"])
        let labelJSON = try #require(JSONSerialization.jsonObject(with: labelRawBody) as? [String: Any])
        #expect(labelJSON["image_base64"] as? String == "LABEL")
        #expect(labelJSON["mime_type"] as? String == "image/jpeg")
        #expect(labelJSON["content_type"] as? String == "image/jpeg")
        #expect(labelJSON["barcode_gtin"] as? String == "0012345000012")

        // Verify ServerParseNutritionLabelResponse also decodes flat per-serving fallback responses cleanly
        let flatLabelJSON = Data(
            """
            {
              "name": "Matcha Almond Bar",
              "brand": "NomNom Co",
              "serving_size_g": 50,
              "serving_description": "1 bar (50g)",
              "calories": 220,
              "protein_g": 12,
              "carbs_g": 20,
              "fat_g": 10,
              "confidence": 0.91,
              "provider": "gemini",
              "model": "gemini-2.5-flash"
            }
            """.utf8
        )
        let decodedFlat = try NomNomJSON.makeDecoder().decode(
            ServerWireAdapter.ServerParseNutritionLabelResponse.self,
            from: flatLabelJSON
        )
        #expect(decodedFlat.foodItem.name == "Matcha Almond Bar")
        #expect(decodedFlat.foodItem.source == .labelOCR)
        #expect(decodedFlat.foodItem.nutritionPer100g.caloriesKcal == 440)
        #expect(decodedFlat.foodItem.nutritionPer100g.proteinG == 24)
    }

    @Test("POST /v1/shares and GET /v1/shares/:code handle direct and wrapped payloads across signed-in and public fetches")
    func mealShareWireContracts() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let now = TestFixtures.fixedDate("2026-11-28T12:00:00Z")
        let expires = TestFixtures.fixedDate("2026-12-05T12:00:00Z")
        let sampleItem = MealEntryItem(
            displayName: "Banh Mi",
            servingLabel: "1 sandwich",
            nutrition: NutritionSnapshot(caloriesKcal: 580, proteinG: 28, carbsG: 66, fatG: 22)
        )

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            switch (request.httpMethod, url.path) {
            case ("POST", "/v1/shares"):
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer share-token")
                let incoming = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerCreateMealShareRequest.self,
                    from: try #require(body)
                )
                let responseDict: [String: Any] = [
                    "share_code": "BANH42",
                    "creator_name": "Brian",
                    "title": incoming.title,
                    "meal_type": incoming.mealType.rawValue,
                    "notes": incoming.notes as Any,
                    "servings_count": incoming.servingsCount,
                    "items": try JSONSerialization.jsonObject(with: try TestFixtures.encodeJSON(incoming.items)),
                    "created_at": NomNomJSON.formatISO8601(now),
                    "expires_at": NomNomJSON.formatISO8601(expires),
                ]
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 201),
                    try JSONSerialization.data(withJSONObject: responseDict)
                )

            case ("GET", "/v1/shares/BANH42"):
                // Return wrapped { share_code, expires_at, payload } format
                let inner = MealSharePayload(
                    creatorName: "Brian",
                    title: "Grilled Pork Banh Mi",
                    mealType: .lunch,
                    notes: "Pickled carrots & daikon",
                    servingsCount: 1.0,
                    items: [sampleItem],
                    createdAt: now
                )
                let wrapped: [String: Any] = [
                    "share_code": "BANH42",
                    "expires_at": NomNomJSON.formatISO8601(expires),
                    "payload": try JSONSerialization.jsonObject(with: try TestFixtures.encodeJSON(inner)),
                ]
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200),
                    try JSONSerialization.data(withJSONObject: wrapped)
                )

            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        // Signed-in creation
        let signedInClient = NomNomAPIClient(
            baseURL: baseURL,
            session: session,
            credentialStore: InMemoryCredentialStore(initialValues: [.accessToken: "share-token"])
        )
        let created = try await signedInClient.createMealShare(
            MealSharePayload(
                creatorName: "Brian",
                title: "Grilled Pork Banh Mi",
                mealType: .lunch,
                notes: "Pickled carrots & daikon",
                servingsCount: 1.0,
                items: [sampleItem],
                createdAt: now
            )
        )
        #expect(created.shareCode == "BANH42")
        #expect(created.expiresAt == expires)

        // Signed-out public fetch works cleanly without Authorization header
        let publicClient = NomNomAPIClient(
            baseURL: baseURL,
            session: session,
            credentialStore: InMemoryCredentialStore()
        )
        let fetched = try await publicClient.fetchMealShare(code: " BANH42 ")
        #expect(fetched.shareCode == "BANH42")
        #expect(fetched.title == "Grilled Pork Banh Mi")
        #expect(fetched.items.count == 1)
        #expect(fetched.totalNutrition.caloriesKcal == 580)
        #expect(fetched.expiresAt == expires)
    }

    @Test("HealthKitBodyMassAnalyzer computes smooth OLS weekly weight trends and rejects insufficient spans")
    func bodyMassTrendAnalyzer() {
        let day0 = TestFixtures.fixedDate("2026-11-01T08:00:00Z")
        func sample(_ dayOffset: Double, _ kg: Double) -> HealthKitBodyMassSample {
            HealthKitBodyMassSample(date: day0.addingTimeInterval(dayOffset * 86_400), kilograms: kg)
        }

        // Fewer than 2 samples or same-day samples -> nil
        #expect(HealthKitBodyMassAnalyzer.computeTrend(samples: [sample(0, 75.0)], windowDays: 14) == nil)
        #expect(
            HealthKitBodyMassAnalyzer.computeTrend(
                samples: [sample(0, 75.0), sample(0.25, 74.8)],
                windowDays: 14
            ) == nil
        )

        // Linear -0.5 kg/week loss over 14 days
        let samples = [
            sample(0, 75.0),
            sample(7, 74.5),
            sample(14, 74.0),
        ]
        let trend = HealthKitBodyMassAnalyzer.computeTrend(samples: samples, windowDays: 14)
        #expect(trend != nil)
        #expect(trend?.sampleCount == 3)
        #expect(trend?.latestKg == 74.0)
        #expect(trend?.windowDays == 14)
        #expect(abs((trend?.weeklyChangeKg ?? 0) - (-0.5)) < 1e-6)
    }

    @Test("Daily targets GET/PUT /v1/account/targets and ServerAuthUserDTO goal fields map cleanly")
    func dailyTargetsWireContracts() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let capturedPutJSON = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let userId = UUID()
        let createdAt = TestFixtures.fixedDate("2026-11-01T00:00:00Z")

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, body in
            let url = request.url!
            switch (request.httpMethod, url.path) {
            case ("POST", "/v1/auth/apple"):
                let authRes = ServerWireAdapter.ServerAuthSessionResponse(
                    accessToken: "targets-access",
                    expiresIn: 900,
                    refreshToken: "targets-refresh",
                    user: ServerWireAdapter.ServerAuthUserDTO(
                        id: userId,
                        displayName: "Brian",
                        email: "brian@example.com",
                        isPrivateEmail: false,
                        dailyCalorieGoal: 2400,
                        dailyProteinGoal: 180,
                        dailyCarbsGoal: 250,
                        dailyFatGoal: 75,
                        createdAt: createdAt
                    )
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(authRes))

            case ("GET", "/v1/account/targets"):
                let dto = ServerWireAdapter.ServerDailyTargetsDTO(
                    caloriesKcal: 2350,
                    proteinG: 175,
                    carbsG: 245,
                    fatG: 72,
                    updatedAt: TestFixtures.fixedDate("2026-11-28T10:00:00Z")
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(dto))

            case ("PUT", "/v1/account/targets"):
                capturedPutJSON.withLock { $0 = body }
                let incoming = try NomNomJSON.makeDecoder().decode(
                    ServerWireAdapter.ServerDailyTargetsDTO.self,
                    from: try #require(body)
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(incoming))

            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        let credentials = InMemoryCredentialStore()
        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)

        let auth = try await client.signInWithApple(
            AppleAuthRequest(
                identityToken: "jwt",
                authorizationCode: "code",
                rawNonce: "nonce",
                deviceId: "dev-1"
            )
        )
        #expect(auth.user.dailyCalorieTarget == 2400)
        #expect(auth.user.dailyProteinTargetG == 180)
        #expect(auth.user.dailyCarbsTargetG == 250)
        #expect(auth.user.dailyFatTargetG == 75)

        let fetched = try await client.fetchDailyTargets()
        #expect(fetched == DailyNutritionTargets(caloriesKcal: 2350, proteinG: 175, carbsG: 245, fatG: 72))

        let desired = DailyNutritionTargets(caloriesKcal: 2500, proteinG: 190, carbsG: 260, fatG: 80)
        let updated = try await client.updateDailyTargets(desired)
        #expect(updated == desired)

        let rawPut = try #require(capturedPutJSON.withLock { $0 })
        let json = try #require(JSONSerialization.jsonObject(with: rawPut) as? [String: Any])
        #expect(json["calories_kcal"] as? Int == 2500)
        #expect(json["protein_g"] as? Int == 190)
        #expect(json["carbs_g"] as? Int == 260)
        #expect(json["fat_g"] as? Int == 80)
    }

    @Test("completePhotoUpload and downloadPhotoData enforce clean GET without Authorization and 15 MB ceiling")
    func photoCompleteAndDownloadHardening() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let photoId = UUID()
        let expectedBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x11, 0x22, 0x33])
        let completedObserved = OSAllocatedUnfairLock(initialState: false)

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            let url = request.url!
            if request.httpMethod == "POST", url.path == "/v1/photos/\(photoId.uuidString.lowercased())/complete" {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer photo-token")
                completedObserved.withLock { $0 = true }
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 204), Data())
            }
            if url.host == "r2.example.invalid", url.path == "/ok.jpg" {
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                return (
                    TestFixtures.makeHTTPResponse(url: url, statusCode: 200, headers: ["Content-Type": "image/jpeg"]),
                    expectedBytes
                )
            }
            if url.host == "r2.example.invalid", url.path == "/oversized.jpg" {
                return (
                    TestFixtures.makeHTTPResponse(
                        url: url,
                        statusCode: 200,
                        headers: [
                            "Content-Type": "image/jpeg",
                            "Content-Length": String(NomNomAPIClient.maxPhotoDownloadBytes + 1),
                        ]
                    ),
                    Data([0x00])
                )
            }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let client = NomNomAPIClient(
            baseURL: baseURL,
            session: session,
            credentialStore: InMemoryCredentialStore(initialValues: [.accessToken: "photo-token"])
        )

        try await client.completePhotoUpload(photoId: photoId)
        #expect(completedObserved.withLock { $0 } == true)

        let downloaded = try await client.downloadPhotoData(from: URL(string: "https://r2.example.invalid/ok.jpg")!)
        #expect(downloaded == expectedBytes)

        await #expect(throws: NomNomAPIError.self) {
            _ = try await client.downloadPhotoData(from: URL(string: "https://r2.example.invalid/oversized.jpg")!)
        }
    }

    @Test("Offline signOut clears Keychain and cancels in-flight refresh so Keychain is not repopulated")
    func offlineSignOutCancelsInFlightRefresh() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let user = TestFixtures.makeUser()
        let refreshStarted = OSAllocatedUnfairLock(initialState: false)
        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            let url = request.url!
            if url.path == "/v1/auth/refresh" {
                refreshStarted.withLock { $0 = true }
                // Simulate slow network refresh completing after user taps Sign Out.
                Thread.sleep(forTimeInterval: 0.12)
                let rotated = ServerWireAdapter.ServerAuthSessionResponse(
                    accessToken: "zombified-access",
                    expiresIn: 900,
                    refreshToken: "zombified-refresh",
                    user: ServerWireAdapter.ServerAuthUserDTO(
                        id: user.id,
                        displayName: user.displayName,
                        email: user.email,
                        isPrivateEmail: user.isPrivateEmail,
                        createdAt: user.createdAt
                    )
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(rotated))
            }
            if url.path == "/v1/auth/logout" {
                throw URLError(.notConnectedToInternet)
            }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let credentials = InMemoryCredentialStore(initialValues: [
            .accessToken: "old-access",
            .refreshToken: "old-refresh",
            .deviceId: "stable-device",
            .userId: user.id.uuidString,
        ])
        let client = NomNomAPIClient(baseURL: baseURL, session: session, credentialStore: credentials)

        let refreshTask = Task {
            try await client.refreshSession()
        }

        // Wait until the refresh request is actually in flight on URLProtocol.
        for _ in 0..<50 {
            if refreshStarted.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        // Sign out while offline AND while refresh is still in flight.
        try await client.signOut()
        #expect(credentials.accessToken == nil)
        #expect(credentials.refreshToken == nil)
        #expect(credentials.userId == nil)
        #expect(credentials.deviceId == "stable-device")

        // Wait for the in-flight refresh task to terminate and confirm it did NOT repopulate Keychain.
        let refreshResult = await refreshTask.result
        if case .success = refreshResult {
            Issue.record("Expected cancelled/stale refresh after signOut to throw")
        }
        #expect(credentials.accessToken == nil)
        #expect(credentials.refreshToken == nil)
        #expect(credentials.userId == nil)
    }

    @Test("Security hardening: no URLCache, HTTPS enforcement, strict path-segment encoding, sanitized decode error")
    func clientSecurityHardening() async throws {
        // 1. Default URLSession disables Cache.db and cookies.
        #expect(NomNomAPIClient.defaultSession.configuration.urlCache == nil)
        #expect(NomNomAPIClient.defaultSession.configuration.httpShouldSetCookies == false)

        // 2. HTTPS enforcement in Release mode (allowInsecureHTTP: false).
        #expect(NomNomAPIClient.isAllowedBaseURL(URL(string: "https://api.nomnom.brianphan.dev")!, allowInsecureHTTP: false) == true)
        #expect(NomNomAPIClient.isAllowedBaseURL(URL(string: "http://api.nomnom.brianphan.dev")!, allowInsecureHTTP: false) == false)
        #expect(NomNomAPIClient.isAllowedBaseURL(URL(string: "http://localhost:8080")!, allowInsecureHTTP: true) == true)
        #expect(NomNomAPIClient.isAllowedBaseURL(URL(string: "ftp://example.com")!, allowInsecureHTTP: true) == false)

        // 3. Sanitized decoding error description never leaks internal Swift coding paths.
        let decodingErr = NomNomAPIError.decodingFailed("keyNotFound(CodingKeys(stringValue: \"secret_internal_field\"))")
        #expect(decodingErr.errorDescription == "The server response could not be read. Please try again.")
        #expect(decodingErr.errorDescription?.contains("secret_internal_field") == false)

        // 4. Strict path-segment percent encoding prevents `/` traversal without double-encoding `%`.
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let capturedURLs = OSAllocatedUnfairLock<[String]>(initialState: [])
        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            let url = request.url!
            capturedURLs.withLock { $0.append(url.absoluteString) }
            return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
        }

        let client = NomNomAPIClient(
            baseURL: baseURL,
            session: session,
            credentialStore: InMemoryCredentialStore(initialValues: [.accessToken: "tok"])
        )

        _ = try? await client.fetchMealShare(code: "AB/CD/../admin")
        _ = try await client.lookupBarcode("012/345")

        let urls = capturedURLs.withLock { $0 }
        #expect(urls.count == 2)
        #expect(urls[0].contains("/v1/shares/AB%2FCD%2F..%2Fadmin"))
        #expect(!urls[0].contains("%252F"))
        #expect(urls[1].contains("/v1/foods/barcode/012%2F345"))
        #expect(!urls[1].contains("%252F"))
    }

    #if canImport(HealthKit)
    @Test("LiveHealthKitService uses millisecond HKMetadataKeySyncVersion so rapid edits do not collide")
    func healthKitMillisecondSyncVersion() throws {
        let baseTime = TestFixtures.fixedDate("2026-11-28T12:00:00.100Z")
        var meal = TestFixtures.makeMeal(localDate: "2026-11-28", title: "Oats", calories: 400)
        meal.updatedAt = baseTime
        let c1 = try LiveHealthKitService.makeCorrelation(for: meal)

        meal.updatedAt = baseTime.addingTimeInterval(0.250)
        let c2 = try LiveHealthKitService.makeCorrelation(for: meal)

        let v1 = try #require((c1.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue)
        let v2 = try #require((c2.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue)
        #expect(v2 == v1 + 250)
    }
    #endif

    @Test("HTTP 429 rate_limited maps to serverError(429) while ai_text_quota_exceeded maps to quotaExceeded")
    func http429RateLimitVsQuotaClassification() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            let url = request.url!
            switch url.path {
            case "/v1/foods/search":
                let rateLimitBody = Data(
                    #"{"error":{"code":"rate_limited","message":"Too many requests; slow down."}}"#.utf8
                )
                return (
                    TestFixtures.makeHTTPResponse(
                        url: url,
                        statusCode: 429,
                        headers: ["Retry-After": "12"]
                    ),
                    rateLimitBody
                )

            case "/v1/ai/estimate-meal-text":
                let quotaBody = Data(
                    #"{"error":{"code":"ai_text_quota_exceeded","message":"Daily text AI quota reached."}}"#.utf8
                )
                return (
                    TestFixtures.makeHTTPResponse(
                        url: url,
                        statusCode: 429,
                        headers: ["Retry-After": "1800"]
                    ),
                    quotaBody
                )

            case "/v1/ai/analyze-meal-photo":
                // Even if body lacks a "quota" code, presence of X-AI-Quota-Remaining classifies as quotaExceeded.
                return (
                    TestFixtures.makeHTTPResponse(
                        url: url,
                        statusCode: 429,
                        headers: ["X-AI-Quota-Remaining": "0", "Retry-After": "900"]
                    ),
                    Data(#"{"error":{"code":"too_many_requests","message":"Photo limit reached."}}"#.utf8)
                )

            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        let client = NomNomAPIClient(
            baseURL: baseURL,
            session: session,
            credentialStore: InMemoryCredentialStore(initialValues: [.accessToken: "tok"])
        )

        // 1. RateLimitMiddleware 429 without X-AI-Quota-Remaining -> .serverError(statusCode: 429, ...)
        do {
            _ = try await client.searchFoods(query: "oats")
            Issue.record("Expected NomNomAPIError.serverError(statusCode: 429, ...) for rate_limited")
        } catch let apiError as NomNomAPIError {
            if case let .serverError(statusCode, envelope) = apiError {
                #expect(statusCode == 429)
                #expect(envelope?.code == "rate_limited")
                #expect(envelope?.message == "Too many requests; slow down.")
                #expect(envelope?.details?["retry_after"] == "12")
            } else {
                Issue.record("Expected .serverError(429), got \(apiError)")
            }
        }

        // 2. AI text quota exceeded (code contains "quota", even without header) -> .quotaExceeded
        do {
            _ = try await client.estimateMealText(EstimateMealTextRequest(text: "bowl of ramen"))
            Issue.record("Expected NomNomAPIError.quotaExceeded for ai_text_quota_exceeded")
        } catch let apiError as NomNomAPIError {
            #expect(
                apiError == .quotaExceeded(
                    quotaRemaining: 0,
                    retryAfterSeconds: 1800,
                    message: "Daily text AI quota reached."
                )
            )
        }

        // 3. X-AI-Quota-Remaining header present on 429 -> .quotaExceeded
        do {
            _ = try await client.analyzeMealPhoto(
                AnalyzeMealPhotoRequest(imageBase64: "AAAA", mimeType: "image/jpeg")
            )
            Issue.record("Expected NomNomAPIError.quotaExceeded when X-AI-Quota-Remaining header is present")
        } catch let apiError as NomNomAPIError {
            #expect(
                apiError == .quotaExceeded(
                    quotaRemaining: 0,
                    retryAfterSeconds: 900,
                    message: "Photo limit reached."
                )
            )
        }
    }

    @Test("Request timeouts use 30s default and 90s for AI endpoints, and offline classification separates transient drops")
    func requestTimeoutsAndOfflineErrorClassification() async throws {
        let routeID = UUID().uuidString
        defer { ScopedMockURLProtocol.removeHandler(routeID: routeID) }

        let capturedTimeouts = OSAllocatedUnfairLock<[String: TimeInterval]>(initialState: [:])
        let session = ScopedMockURLProtocol.makeSession(routeID: routeID) { request, _ in
            let url = request.url!
            capturedTimeouts.withLock { $0[url.path] = request.timeoutInterval }
            switch url.path {
            case "/healthz":
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), Data(#"{"status":"ok"}"#.utf8))
            case "/v1/foods/search":
                let payload = ServerWireAdapter.ServerFoodSearchResponse(query: "oats", results: [])
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(payload))
            case "/v1/account/targets":
                let dto = ServerWireAdapter.ServerDailyTargetsDTO(caloriesKcal: 2000, proteinG: 150, carbsG: 200, fatG: 65)
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(dto))
            case "/v1/ai/analyze-meal-photo", "/v1/ai/estimate-meal-text":
                let ai = ServerWireAdapter.ServerAIMealAnalysisResponse(
                    provider: "gemini",
                    model: "gemini-2.5-flash",
                    mealTitle: "Timeout Check",
                    items: [],
                    totalCalories: 300,
                    totalProteinG: 20,
                    totalCarbsG: 30,
                    totalFatG: 10,
                    quotaRemaining: 19,
                    quotaLimit: 20
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), try TestFixtures.encodeJSON(ai))
            case "/v1/ai/parse-nutrition-label":
                let labelJSON = Data(
                    #"{"name":"Test Bar","serving_size_g":50,"calories":200,"protein_g":10,"carbs_g":20,"fat_g":8}"#.utf8
                )
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 200), labelJSON)
            default:
                return (TestFixtures.makeHTTPResponse(url: url, statusCode: 404), Data())
            }
        }

        let client = NomNomAPIClient(
            baseURL: baseURL,
            session: session,
            credentialStore: InMemoryCredentialStore(initialValues: [.accessToken: "tok"])
        )

        _ = try await client.healthCheck()
        _ = try await client.searchFoods(query: "oats")
        _ = try await client.fetchDailyTargets()
        _ = try await client.analyzeMealPhoto(AnalyzeMealPhotoRequest(imageBase64: "AA", mimeType: "image/jpeg"))
        _ = try await client.estimateMealText(EstimateMealTextRequest(text: "toast"))
        _ = try await client.parseNutritionLabel(ParseNutritionLabelRequest(imageBase64: "AA", mimeType: "image/jpeg"))

        let timeouts = capturedTimeouts.withLock { $0 }
        #expect(timeouts["/healthz"] == 30)
        #expect(timeouts["/v1/foods/search"] == 30)
        #expect(timeouts["/v1/account/targets"] == 30)
        #expect(timeouts["/v1/ai/analyze-meal-photo"] == 90)
        #expect(timeouts["/v1/ai/estimate-meal-text"] == 90)
        #expect(timeouts["/v1/ai/parse-nutrition-label"] == 90)

        // Definite offline failures vs transient/background drops.
        let definiteOfflineCodes: [URLError.Code] = [
            .notConnectedToInternet,
            .cannotFindHost,
            .dnsLookupFailed,
            .dataNotAllowed,
            .internationalRoamingOff,
        ]
        for code in definiteOfflineCodes {
            let err = NomNomAPIError.transportError(code: code.rawValue, message: "offline")
            #expect(err.isDefiniteOfflineFailure == true)
            #expect(err.shouldMarkAppOffline == true)
            #expect(err.isConnectivityFailure == true)
        }

        let transientCodes: [URLError.Code] = [
            .timedOut,
            .networkConnectionLost,
            .cancelled,
            .cannotConnectToHost,
        ]
        for code in transientCodes {
            let err = NomNomAPIError.transportError(code: code.rawValue, message: "transient")
            #expect(err.isDefiniteOfflineFailure == false)
            #expect(err.shouldMarkAppOffline == false)
        }
        // Existing isConnectivityFailure behavior remains intact for timedOut & networkConnectionLost.
        #expect(NomNomAPIError.transportError(code: URLError.timedOut.rawValue, message: "t").isConnectivityFailure == true)
        #expect(NomNomAPIError.transportError(code: URLError.networkConnectionLost.rawValue, message: "t").isConnectivityFailure == true)
    }
}
