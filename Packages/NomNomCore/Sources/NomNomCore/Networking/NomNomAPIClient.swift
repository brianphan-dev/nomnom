import Foundation
import NomNomShared

// MARK: - API Errors

public enum NomNomAPIError: Error, Sendable, Equatable, LocalizedError {
    case invalidURL(String)
    case invalidResponse
    case missingAccessToken
    case missingRefreshToken
    case unauthorized(APIErrorEnvelope?)
    case forbidden(APIErrorEnvelope?)
    case notFound(APIErrorEnvelope?)
    case quotaExceeded(quotaRemaining: Int, retryAfterSeconds: Int?, message: String)
    case clientError(statusCode: Int, envelope: APIErrorEnvelope?)
    case serverError(statusCode: Int, envelope: APIErrorEnvelope?)
    case decodingFailed(String)
    case transportError(code: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case let .invalidURL(raw):
            "Invalid API URL: \(raw)"
        case .invalidResponse:
            "Received a non-HTTP response from the server."
        case .missingAccessToken:
            "Authentication required: no access token is stored."
        case .missingRefreshToken:
            "Session expired: no refresh token is available."
        case let .unauthorized(envelope):
            envelope?.message ?? "Your session has expired. Please sign in again."
        case let .forbidden(envelope):
            envelope?.message ?? "You do not have permission to perform this action."
        case let .notFound(envelope):
            envelope?.message ?? "The requested resource was not found."
        case let .quotaExceeded(_, _, message):
            message
        case let .clientError(statusCode, envelope):
            envelope?.message ?? "Request failed with HTTP \(statusCode)."
        case let .serverError(statusCode, envelope):
            envelope?.message ?? "Server error (HTTP \(statusCode))."
        case .decodingFailed:
            "The server response could not be read. Please try again."
        case let .transportError(_, message):
            message
        }
    }

    public var isConnectivityFailure: Bool {
        guard case let .transportError(code, _) = self else { return false }
        let offlineCodes: Set<Int> = [
            URLError.notConnectedToInternet.rawValue,
            URLError.networkConnectionLost.rawValue,
            URLError.cannotConnectToHost.rawValue,
            URLError.cannotFindHost.rawValue,
            URLError.dnsLookupFailed.rawValue,
            URLError.timedOut.rawValue,
            URLError.dataNotAllowed.rawValue,
            URLError.internationalRoamingOff.rawValue,
        ]
        return offlineCodes.contains(code)
    }

    /// True only for transport errors that indicate the device/network is definitively offline.
    /// Excludes transient/background-drop errors such as `.timedOut`, `.networkConnectionLost`,
    /// `.cancelled`, and `.cannotConnectToHost` so they never permanently latch global offline state.
    public var isDefiniteOfflineFailure: Bool {
        guard case let .transportError(code, _) = self else { return false }
        let definiteOfflineCodes: Set<Int> = [
            URLError.notConnectedToInternet.rawValue,
            URLError.cannotFindHost.rawValue,
            URLError.dnsLookupFailed.rawValue,
            URLError.dataNotAllowed.rawValue,
            URLError.internationalRoamingOff.rawValue,
        ]
        return definiteOfflineCodes.contains(code)
    }

    /// Whether this API failure should latch global app offline state.
    public var shouldMarkAppOffline: Bool {
        isDefiniteOfflineFailure
    }
}

// MARK: - Account Deletion Receipt

/// Structured result from `DELETE /v1/account` describing whether Apple Sign-In token revocation succeeded.
public struct AccountDeletionReceipt: Codable, Sendable, Equatable {
    public var deleted: Bool
    public var appleTokenRevoked: Bool
    public var requiresManualAppleRevocation: Bool
    public var userID: UUID?

    public init(
        deleted: Bool = true,
        appleTokenRevoked: Bool = false,
        requiresManualAppleRevocation: Bool = false,
        userID: UUID? = nil
    ) {
        self.deleted = deleted
        self.appleTokenRevoked = appleTokenRevoked
        self.requiresManualAppleRevocation = requiresManualAppleRevocation
        self.userID = userID
    }

    public init(from wire: ServerWireAdapter.ServerAccountDeletionResponse) {
        self.deleted = wire.deleted
        self.appleTokenRevoked = wire.appleTokenRevoked
        self.requiresManualAppleRevocation = wire.requiresManualAppleRevocation
        self.userID = wire.userID
    }
}

// MARK: - API Client Protocol

public protocol NomNomAPIClientProtocol: Sendable {
    func getBaseURL() async -> URL
    func setBaseURL(_ url: URL) async
    func healthCheck() async throws -> Bool
    func signInWithApple(_ request: AppleAuthRequest) async throws -> AuthTokenResponse
    func refreshSession() async throws -> AuthTokenResponse
    func signOut() async throws
    func deleteAccount() async throws
    func deleteAccountWithReceipt() async throws -> AccountDeletionReceipt
    func fetchDailyTargets() async throws -> DailyNutritionTargets
    func updateDailyTargets(_ targets: DailyNutritionTargets) async throws -> DailyNutritionTargets
    func pushSync(_ request: SyncPushRequest) async throws -> SyncPushResponse
    func fetchSyncChanges(afterSeq: Int64, limit: Int) async throws -> SyncChangesResponse
    func presignPhotoUpload(_ request: PresignUploadRequest) async throws -> PresignUploadResponse
    func uploadPhotoToPresignedURL(_ url: URL, data: Data, contentType: String) async throws
    func uploadPhotoToPresignedURL(_ url: URL, data: Data, contentType: String, extraHeaders: [String: String]) async throws
    func completePhotoUpload(photoId: UUID) async throws
    func photoDownloadURL(photoId: UUID) async throws -> PhotoDownloadURLResponse
    func downloadPhotoData(from downloadURL: URL) async throws -> Data
    func analyzeMealPhoto(_ request: AnalyzeMealPhotoRequest) async throws -> (AnalyzeMealResponse, quotaRemaining: Int?)
    func estimateMealText(_ request: EstimateMealTextRequest) async throws -> (AnalyzeMealResponse, quotaRemaining: Int?)
    func parseNutritionLabel(_ request: ParseNutritionLabelRequest) async throws -> (ParseNutritionLabelResponse, quotaRemaining: Int?)
    func createMealShare(_ payload: MealSharePayload) async throws -> MealSharePayload
    func fetchMealShare(code: String) async throws -> MealSharePayload
    func lookupBarcode(_ gtin: String) async throws -> BarcodeLookupResponse
    func searchFoods(query: String) async throws -> FoodSearchResponse
}

public extension NomNomAPIClientProtocol {
    func deleteAccountWithReceipt() async throws -> AccountDeletionReceipt {
        try await deleteAccount()
        return AccountDeletionReceipt(deleted: true, appleTokenRevoked: false, requiresManualAppleRevocation: false)
    }

    func fetchDailyTargets() async throws -> DailyNutritionTargets {
        throw NomNomAPIError.clientError(
            statusCode: 501,
            envelope: APIErrorEnvelope(
                code: "not_implemented",
                message: "Daily targets sync is not implemented on this client."
            )
        )
    }

    func updateDailyTargets(_ targets: DailyNutritionTargets) async throws -> DailyNutritionTargets {
        throw NomNomAPIError.clientError(
            statusCode: 501,
            envelope: APIErrorEnvelope(
                code: "not_implemented",
                message: "Daily targets sync is not implemented on this client."
            )
        )
    }

    func uploadPhotoToPresignedURL(
        _ url: URL,
        data: Data,
        contentType: String,
        extraHeaders: [String: String]
    ) async throws {
        try await uploadPhotoToPresignedURL(url, data: data, contentType: contentType)
    }

    func completePhotoUpload(photoId: UUID) async throws {
        throw NomNomAPIError.clientError(
            statusCode: 501,
            envelope: APIErrorEnvelope(
                code: "not_implemented",
                message: "Photo upload completion is not implemented on this client."
            )
        )
    }

    func downloadPhotoData(from downloadURL: URL) async throws -> Data {
        throw NomNomAPIError.clientError(
            statusCode: 501,
            envelope: APIErrorEnvelope(
                code: "not_implemented",
                message: "Photo downloads are not implemented on this client."
            )
        )
    }

    func parseNutritionLabel(
        _ request: ParseNutritionLabelRequest
    ) async throws -> (ParseNutritionLabelResponse, quotaRemaining: Int?) {
        throw NomNomAPIError.clientError(
            statusCode: 501,
            envelope: APIErrorEnvelope(
                code: "not_implemented",
                message: "Nutrition label parsing is not implemented on this client."
            )
        )
    }

    func createMealShare(_ payload: MealSharePayload) async throws -> MealSharePayload {
        throw NomNomAPIError.clientError(
            statusCode: 501,
            envelope: APIErrorEnvelope(
                code: "not_implemented",
                message: "Meal sharing is not implemented on this client."
            )
        )
    }

    func fetchMealShare(code: String) async throws -> MealSharePayload {
        throw NomNomAPIError.notFound(
            APIErrorEnvelope(
                code: "share_not_found",
                message: "Meal share lookup is not implemented on this client."
            )
        )
    }
}

// MARK: - Actor API Client

/// Offline-aware, Swift 6 actor HTTP client communicating with the deployed nomnom VPS API.
/// Preserves clean `NomNomShared` Swift signatures while encoding/decoding the exact server wire
/// format via `ServerWireAdapter`, with automatic Bearer injection and single-flight HTTP 401 refresh.
public actor NomNomAPIClient: NomNomAPIClientProtocol {
    public static let defaultBaseURL = URL(string: "https://api.nomnom.brianphan.dev")!
    public static let maxPhotoDownloadBytes: Int = 15 * 1024 * 1024
    public static let defaultRequestTimeout: TimeInterval = 30
    public static let aiRequestTimeout: TimeInterval = 90

    /// Privacy-hardened default session with `urlCache = nil` so health/diary responses
    /// are never persisted to an unencrypted on-disk `Cache.db`.
    public static let defaultSession: URLSession = makeDefaultSession()

    public static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = Self.aiRequestTimeout
        return URLSession(configuration: config)
    }

    public static var allowsInsecureHTTPByDefault: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// Strict path-segment character set excluding `/` and URL delimiters to prevent path traversal.
    private static let pathSegmentAllowed: CharacterSet = CharacterSet.urlPathAllowed
        .subtracting(CharacterSet(charactersIn: "/?;#%"))

    public static func isAllowedBaseURL(
        _ url: URL,
        allowInsecureHTTP: Bool = NomNomAPIClient.allowsInsecureHTTPByDefault
    ) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host,
              !host.isEmpty
        else {
            return false
        }
        if scheme == "https" {
            return true
        }
        if allowInsecureHTTP, scheme == "http" {
            return true
        }
        return false
    }

    private var baseURL: URL
    private let session: URLSession
    private let credentialStore: any SessionCredentialStore
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var inFlightRefreshTask: Task<AuthTokenResponse, Error>?
    private var sessionGeneration: UInt64 = 0

    public init(
        baseURL: URL = NomNomAPIClient.defaultBaseURL,
        session: URLSession = NomNomAPIClient.defaultSession,
        credentialStore: any SessionCredentialStore = KeychainStore()
    ) {
        self.baseURL = Self.isAllowedBaseURL(baseURL) ? baseURL : Self.defaultBaseURL
        self.session = session
        self.credentialStore = credentialStore
        self.encoder = NomNomJSON.makeEncoder()
        self.decoder = NomNomJSON.makeDecoder()
    }

    public func getBaseURL() -> URL {
        baseURL
    }

    public func setBaseURL(_ url: URL) {
        guard Self.isAllowedBaseURL(url) else { return }
        baseURL = url
    }

    // MARK: - Health

    public func healthCheck() async throws -> Bool {
        let url = try makeURL(path: "/healthz")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = Self.defaultRequestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (_, response) = try await executeRaw(request)
        return (200..<300).contains(response.statusCode)
    }

    // MARK: - Auth

    public func signInWithApple(_ body: AppleAuthRequest) async throws -> AuthTokenResponse {
        let wireBody = ServerWireAdapter.toServerAppleAuthRequest(body)
        let (wireResponse, _): (ServerWireAdapter.ServerAuthSessionResponse, HTTPURLResponse) =
            try await sendUnauthenticated(
                method: "POST",
                path: "/v1/auth/apple",
                body: wireBody
            )
        sessionGeneration &+= 1
        inFlightRefreshTask?.cancel()
        inFlightRefreshTask = nil
        let response = ServerWireAdapter.toDomainAuthTokenResponse(wireResponse)
        try credentialStore.saveAuthSession(response)
        return response
    }

    /// Rotates the current refresh token via `POST /v1/auth/refresh`.
    /// Concurrent callers share a single in-flight refresh network call.
    public func refreshSession() async throws -> AuthTokenResponse {
        try await coalesceRefresh(afterRejectedAccessToken: nil)
    }

    /// Signs out locally and performs best-effort remote session revocation (`POST /v1/auth/logout`).
    /// Always clears local Keychain credentials and cancels any in-flight token refresh even if offline.
    public func signOut() async throws {
        let savedAccessToken = credentialStore.accessToken
        let savedRefreshToken = credentialStore.refreshToken

        sessionGeneration &+= 1
        inFlightRefreshTask?.cancel()
        inFlightRefreshTask = nil

        defer {
            try? credentialStore.clearSession()
        }
        try? credentialStore.clearSession()

        let payload = ServerWireAdapter.ServerLogoutRequest(refreshToken: savedRefreshToken)
        if let request = try? buildRequest(
            method: "POST",
            path: "/v1/auth/logout",
            queryItems: [],
            body: payload,
            accessToken: (savedAccessToken?.isEmpty == false) ? savedAccessToken : nil
        ) {
            _ = try? await executeRaw(request)
        }
    }

    public func deleteAccount() async throws {
        _ = try await deleteAccountWithReceipt()
    }

    /// Permanently deletes the account via `DELETE /v1/account`, returning the server's
    /// Apple token revocation receipt (Guideline 5.1.1(v) / TN3194).
    public func deleteAccountWithReceipt() async throws -> AccountDeletionReceipt {
        let (data, httpResponse) = try await executeAuthenticatedWithRetry(
            method: "DELETE",
            path: "/v1/account",
            queryItems: [],
            body: EmptyBody?.none
        )

        let receipt: AccountDeletionReceipt
        if !data.isEmpty {
            let decoded = try decode(ServerWireAdapter.ServerAccountDeletionResponse.self, from: data)
            guard decoded.deleted else {
                throw NomNomAPIError.serverError(
                    statusCode: httpResponse.statusCode,
                    envelope: APIErrorEnvelope(
                        code: "account_deletion_incomplete",
                        message: "Server did not confirm account deletion."
                    )
                )
            }
            receipt = AccountDeletionReceipt(from: decoded)
        } else {
            receipt = AccountDeletionReceipt(
                deleted: true,
                appleTokenRevoked: false,
                requiresManualAppleRevocation: false,
                userID: nil
            )
        }

        sessionGeneration &+= 1
        inFlightRefreshTask?.cancel()
        inFlightRefreshTask = nil
        try credentialStore.clearSession()
        return receipt
    }

    // MARK: - Account Daily Targets

    public func fetchDailyTargets() async throws -> DailyNutritionTargets {
        let (wireResponse, _): (ServerWireAdapter.ServerDailyTargetsDTO, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "GET",
                path: "/v1/account/targets",
                body: EmptyBody?.none
            )
        return ServerWireAdapter.toDomainDailyTargets(wireResponse)
    }

    public func updateDailyTargets(_ targets: DailyNutritionTargets) async throws -> DailyNutritionTargets {
        let wireBody = ServerWireAdapter.toServerDailyTargets(targets)
        let (wireResponse, _): (ServerWireAdapter.ServerDailyTargetsDTO, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "PUT",
                path: "/v1/account/targets",
                body: wireBody
            )
        return ServerWireAdapter.toDomainDailyTargets(wireResponse)
    }

    // MARK: - Sync

    public func pushSync(_ request: SyncPushRequest) async throws -> SyncPushResponse {
        guard let wireRequest = ServerWireAdapter.toServerSyncPushRequest(request) else {
            // Only non-meal local mutations were present; acknowledge cleanly without a remote call.
            let acks = request.mutations.map { mutation in
                SyncMutationAck(
                    mutationId: mutation.mutationId,
                    entityType: mutation.entityType,
                    entityId: mutation.entityId,
                    status: .applied,
                    syncSeq: nil
                )
            }
            return SyncPushResponse(
                acceptedCount: acks.count,
                latestSyncSeq: 0,
                results: acks,
                serverTime: Date()
            )
        }

        let (wireResponse, _): (ServerWireAdapter.ServerSyncPushResponse, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "POST",
                path: "/v1/sync/push",
                body: wireRequest
            )
        return ServerWireAdapter.toDomainSyncPushResponse(
            wireResponse,
            originalMutations: request.mutations
        )
    }

    public func fetchSyncChanges(afterSeq: Int64, limit: Int = 200) async throws -> SyncChangesResponse {
        let queryItems = [
            URLQueryItem(name: "after_seq", value: String(afterSeq)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        let (wireResponse, _): (ServerWireAdapter.ServerSyncChangesResponse, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "GET",
                path: "/v1/sync/changes",
                queryItems: queryItems,
                body: EmptyBody?.none
            )
        return ServerWireAdapter.toDomainSyncChangesResponse(wireResponse, sinceSeq: afterSeq)
    }

    // MARK: - Photos

    public func presignPhotoUpload(_ request: PresignUploadRequest) async throws -> PresignUploadResponse {
        let wireBody = ServerWireAdapter.toServerPresignUploadRequest(request)
        let (wireResponse, _): (ServerWireAdapter.ServerPhotoPresignUploadResponse, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "POST",
                path: "/v1/photos/presign-upload",
                body: wireBody
            )
        return ServerWireAdapter.toDomainPresignUploadResponse(wireResponse)
    }

    public func uploadPhotoToPresignedURL(_ url: URL, data: Data, contentType: String) async throws {
        try await uploadPhotoToPresignedURL(url, data: data, contentType: contentType, extraHeaders: [:])
    }

    public func uploadPhotoToPresignedURL(
        _ url: URL,
        data: Data,
        contentType: String,
        extraHeaders: [String: String]
    ) async throws {
        guard Self.isAllowedBaseURL(url) else {
            throw NomNomAPIError.invalidURL(url.absoluteString)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = Self.defaultRequestTimeout
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        for (header, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        request.httpBody = data

        let (responseData, httpResponse) = try await executeRaw(request)
        try validateStatusCode(httpResponse: httpResponse, data: responseData)
    }

    public func completePhotoUpload(photoId: UUID) async throws {
        _ = try await executeAuthenticatedWithRetry(
            method: "POST",
            path: "/v1/photos/\(photoId.uuidString.lowercased())/complete",
            queryItems: [],
            body: EmptyBody?.none
        )
    }

    public func photoDownloadURL(photoId: UUID) async throws -> PhotoDownloadURLResponse {
        let (wireResponse, _): (ServerWireAdapter.ServerPhotoDownloadURLResponse, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "GET",
                path: "/v1/photos/\(photoId.uuidString.lowercased())/url",
                body: EmptyBody?.none
            )
        return ServerWireAdapter.toDomainPhotoDownloadURLResponse(wireResponse)
    }

    /// Downloads raw photo bytes from a presigned R2 URL without attaching any `Authorization` header,
    /// enforcing a 15 MB safety ceiling.
    public func downloadPhotoData(from downloadURL: URL) async throws -> Data {
        guard Self.isAllowedBaseURL(downloadURL) else {
            throw NomNomAPIError.invalidURL(downloadURL.absoluteString)
        }
        var request = URLRequest(url: downloadURL)
        request.httpMethod = "GET"
        request.timeoutInterval = Self.defaultRequestTimeout

        let (data, httpResponse) = try await executeRaw(request)
        try validateStatusCode(httpResponse: httpResponse, data: data)

        if httpResponse.expectedContentLength > Int64(Self.maxPhotoDownloadBytes)
            || data.count > Self.maxPhotoDownloadBytes
        {
            throw NomNomAPIError.clientError(
                statusCode: 413,
                envelope: APIErrorEnvelope(
                    code: "photo_too_large",
                    message: "Photo exceeds maximum download size of 15 MB."
                )
            )
        }
        return data
    }

    // MARK: - AI Analysis

    public func analyzeMealPhoto(
        _ request: AnalyzeMealPhotoRequest
    ) async throws -> (AnalyzeMealResponse, quotaRemaining: Int?) {
        let wireBody = ServerWireAdapter.toServerAnalyzeMealPhotoRequest(request)
        let (wireResponse, httpResponse): (ServerWireAdapter.ServerAIMealAnalysisResponse, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "POST",
                path: "/v1/ai/analyze-meal-photo",
                body: wireBody,
                timeoutInterval: Self.aiRequestTimeout
            )
        let domainResponse = ServerWireAdapter.toDomainAnalyzeMealResponse(wireResponse)
        let quotaRemaining = parseQuotaRemaining(from: httpResponse) ?? wireResponse.quotaRemaining
        return (domainResponse, quotaRemaining)
    }

    public func estimateMealText(
        _ request: EstimateMealTextRequest
    ) async throws -> (AnalyzeMealResponse, quotaRemaining: Int?) {
        let wireBody = ServerWireAdapter.toServerEstimateMealTextRequest(request)
        let (wireResponse, httpResponse): (ServerWireAdapter.ServerAIMealAnalysisResponse, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "POST",
                path: "/v1/ai/estimate-meal-text",
                body: wireBody,
                timeoutInterval: Self.aiRequestTimeout
            )
        let domainResponse = ServerWireAdapter.toDomainAnalyzeMealResponse(wireResponse)
        let quotaRemaining = parseQuotaRemaining(from: httpResponse) ?? wireResponse.quotaRemaining
        return (domainResponse, quotaRemaining)
    }

    public func parseNutritionLabel(
        _ request: ParseNutritionLabelRequest
    ) async throws -> (ParseNutritionLabelResponse, quotaRemaining: Int?) {
        let wireBody = ServerWireAdapter.toServerParseNutritionLabelRequest(request)
        let (wireResponse, httpResponse): (ServerWireAdapter.ServerParseNutritionLabelResponse, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "POST",
                path: "/v1/ai/parse-nutrition-label",
                body: wireBody,
                timeoutInterval: Self.aiRequestTimeout
            )
        let domainResponse = ServerWireAdapter.toDomainParseNutritionLabelResponse(wireResponse)
        let quotaRemaining = parseQuotaRemaining(from: httpResponse) ?? wireResponse.quotaRemaining
        return (domainResponse, quotaRemaining)
    }

    // MARK: - Meal & Recipe Shares

    public func createMealShare(_ payload: MealSharePayload) async throws -> MealSharePayload {
        let wireBody = ServerWireAdapter.toServerCreateMealShareRequest(payload)
        let (wireResponse, _): (ServerWireAdapter.ServerMealShareResponse, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "POST",
                path: "/v1/shares",
                body: wireBody
            )
        return ServerWireAdapter.toDomainMealSharePayload(wireResponse)
    }

    public func fetchMealShare(code: String) async throws -> MealSharePayload {
        let cleaned = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = cleaned.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? cleaned
        let path = "/v1/shares/\(encoded)"

        let hasStoredSession = (credentialStore.accessToken?.isEmpty == false)
            || (credentialStore.refreshToken?.isEmpty == false)
        if hasStoredSession {
            let (wireResponse, _): (ServerWireAdapter.ServerMealShareResponse, HTTPURLResponse) =
                try await sendAuthenticated(
                    method: "GET",
                    path: path,
                    body: EmptyBody?.none
                )
            return ServerWireAdapter.toDomainMealSharePayload(wireResponse)
        } else {
            let (wireResponse, _): (ServerWireAdapter.ServerMealShareResponse, HTTPURLResponse) =
                try await sendUnauthenticated(
                    method: "GET",
                    path: path,
                    body: EmptyBody?.none
                )
            return ServerWireAdapter.toDomainMealSharePayload(wireResponse)
        }
    }

    // MARK: - Food & Barcode Lookup

    public func lookupBarcode(_ gtin: String) async throws -> BarcodeLookupResponse {
        let cleaned = gtin.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = cleaned.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? cleaned
        do {
            let (wireFood, _): (ServerWireAdapter.ServerFoodItemDTO, HTTPURLResponse) =
                try await sendAuthenticated(
                    method: "GET",
                    path: "/v1/foods/barcode/\(encoded)",
                    body: EmptyBody?.none
                )
            return ServerWireAdapter.toDomainBarcodeLookupResponse(wireFood, requestedGTIN: cleaned)
        } catch NomNomAPIError.notFound {
            return BarcodeLookupResponse(
                barcode: cleaned,
                found: false,
                foodItem: nil,
                source: nil,
                cached: false
            )
        }
    }

    public func searchFoods(query: String) async throws -> FoodSearchResponse {
        let queryItems = [
            URLQueryItem(name: "q", value: query),
        ]
        let (wireResponse, _): (ServerWireAdapter.ServerFoodSearchResponse, HTTPURLResponse) =
            try await sendAuthenticated(
                method: "GET",
                path: "/v1/foods/search",
                queryItems: queryItems,
                body: EmptyBody?.none
            )
        return ServerWireAdapter.toDomainFoodSearchResponse(wireResponse)
    }

    // MARK: - Internal Transport & Single-Flight Refresh

    private struct EmptyBody: Encodable {}

    private func coalesceRefresh(afterRejectedAccessToken rejectedToken: String?) async throws -> AuthTokenResponse {
        if let existingTask = inFlightRefreshTask {
            return try await existingTask.value
        }

        // If another request just finished rotating the access token while we were awaiting
        // our 401 response, avoid triggering a duplicate rotation with a stale refresh token.
        if let rejectedToken,
           let currentToken = credentialStore.accessToken,
           !currentToken.isEmpty,
           currentToken != rejectedToken
        {
            return AuthTokenResponse(
                accessToken: currentToken,
                refreshToken: credentialStore.refreshToken ?? "",
                tokenType: "Bearer",
                expiresInSeconds: 0,
                user: UserProfileDTO(
                    id: credentialStore.userId.flatMap(UUID.init(uuidString:)) ?? UUID(),
                    displayName: credentialStore.displayName,
                    email: credentialStore.email,
                    isPrivateEmail: credentialStore.isPrivateEmail
                )
            )
        }

        guard let refreshToken = credentialStore.refreshToken, !refreshToken.isEmpty else {
            throw NomNomAPIError.missingRefreshToken
        }
        let deviceId = try credentialStore.getOrCreateDeviceId()
        let expectedGeneration = sessionGeneration

        let task = Task<AuthTokenResponse, Error> {
            defer {
                if self.sessionGeneration == expectedGeneration {
                    self.inFlightRefreshTask = nil
                }
            }
            let wirePayload = ServerWireAdapter.ServerRefreshTokenRequest(
                refreshToken: refreshToken,
                deviceID: deviceId
            )
            let (wireRefreshed, _): (ServerWireAdapter.ServerAuthSessionResponse, HTTPURLResponse) =
                try await self.sendUnauthenticated(
                    method: "POST",
                    path: "/v1/auth/refresh",
                    body: wirePayload
                )
            guard self.sessionGeneration == expectedGeneration, !Task.isCancelled else {
                throw NomNomAPIError.unauthorized(nil)
            }
            let refreshed = ServerWireAdapter.toDomainAuthTokenResponse(wireRefreshed)
            try self.credentialStore.saveAuthSession(refreshed)
            return refreshed
        }

        inFlightRefreshTask = task
        return try await task.value
    }

    private func sendUnauthenticated<Body: Encodable, Response: Decodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Body?,
        timeoutInterval: TimeInterval = NomNomAPIClient.defaultRequestTimeout
    ) async throws -> (Response, HTTPURLResponse) {
        let request = try buildRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            body: body,
            accessToken: nil,
            timeoutInterval: timeoutInterval
        )
        let (data, httpResponse) = try await executeRaw(request)
        try validateStatusCode(httpResponse: httpResponse, data: data)
        let decoded = try decode(Response.self, from: data)
        return (decoded, httpResponse)
    }

    private func sendAuthenticated<Body: Encodable, Response: Decodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Body?,
        timeoutInterval: TimeInterval = NomNomAPIClient.defaultRequestTimeout
    ) async throws -> (Response, HTTPURLResponse) {
        let (data, httpResponse) = try await executeAuthenticatedWithRetry(
            method: method,
            path: path,
            queryItems: queryItems,
            body: body,
            timeoutInterval: timeoutInterval
        )
        let decoded = try decode(Response.self, from: data)
        return (decoded, httpResponse)
    }

    private func executeAuthenticatedWithRetry<Body: Encodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Body?,
        timeoutInterval: TimeInterval = NomNomAPIClient.defaultRequestTimeout
    ) async throws -> (Data, HTTPURLResponse) {
        let initialToken: String
        if let stored = credentialStore.accessToken, !stored.isEmpty {
            initialToken = stored
        } else if credentialStore.refreshToken != nil {
            let refreshed = try await coalesceRefresh(afterRejectedAccessToken: nil)
            initialToken = refreshed.accessToken
        } else {
            throw NomNomAPIError.missingAccessToken
        }

        let firstRequest = try buildRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            body: body,
            accessToken: initialToken,
            timeoutInterval: timeoutInterval
        )

        let (firstData, firstResponse) = try await executeRaw(firstRequest)
        if firstResponse.statusCode != 401 {
            try validateStatusCode(httpResponse: firstResponse, data: firstData)
            return (firstData, firstResponse)
        }

        // Single-flight refresh and retry exactly once.
        let refreshed: AuthTokenResponse
        do {
            refreshed = try await coalesceRefresh(afterRejectedAccessToken: initialToken)
        } catch NomNomAPIError.missingRefreshToken {
            throw NomNomAPIError.unauthorized(decodeEnvelope(from: firstData))
        }

        let retryRequest = try buildRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            body: body,
            accessToken: refreshed.accessToken,
            timeoutInterval: timeoutInterval
        )
        let (retryData, retryResponse) = try await executeRaw(retryRequest)
        try validateStatusCode(httpResponse: retryResponse, data: retryData)
        return (retryData, retryResponse)
    }

    private func buildRequest<Body: Encodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Body?,
        accessToken: String?,
        timeoutInterval: TimeInterval = NomNomAPIClient.defaultRequestTimeout
    ) throws -> URLRequest {
        let url = try makeURL(path: path, queryItems: queryItems)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accessToken {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try encoder.encode(body)
        }
        return request
    }

    private func makeURL(path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        guard Self.isAllowedBaseURL(baseURL),
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        else {
            throw NomNomAPIError.invalidURL(baseURL.absoluteString)
        }
        let existingEncodedBase = components.percentEncodedPath
        let normalizedBase = existingEncodedBase.hasSuffix("/")
            ? String(existingEncodedBase.dropLast())
            : existingEncodedBase
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        components.percentEncodedPath = normalizedBase + normalizedPath
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url, Self.isAllowedBaseURL(url) else {
            throw NomNomAPIError.invalidURL(normalizedBase + normalizedPath)
        }
        return url
    }

    private func executeRaw(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            throw NomNomAPIError.transportError(
                code: urlError.errorCode,
                message: urlError.localizedDescription
            )
        } catch {
            throw NomNomAPIError.transportError(
                code: (error as NSError).code,
                message: error.localizedDescription
            )
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw NomNomAPIError.invalidResponse
        }
        return (data, httpResponse)
    }

    private func validateStatusCode(httpResponse: HTTPURLResponse, data: Data) throws {
        let status = httpResponse.statusCode
        if (200..<300).contains(status) {
            return
        }

        let envelope = decodeEnvelope(from: data)
        switch status {
        case 401:
            throw NomNomAPIError.unauthorized(envelope)
        case 403:
            throw NomNomAPIError.forbidden(envelope)
        case 404:
            throw NomNomAPIError.notFound(envelope)
        case 429:
            let headerQuotaRemaining = parseQuotaRemaining(from: httpResponse)
            let isQuotaError = headerQuotaRemaining != nil
                || (envelope?.code.localizedCaseInsensitiveContains("quota") == true)
            let retryAfter = httpResponse.value(forHTTPHeaderField: "Retry-After")
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if isQuotaError {
                let remaining = headerQuotaRemaining ?? 0
                let message = envelope?.message
                    ?? "Daily AI analysis quota reached. Barcode and manual entry remain unlimited."
                throw NomNomAPIError.quotaExceeded(
                    quotaRemaining: remaining,
                    retryAfterSeconds: retryAfter,
                    message: message
                )
            } else {
                var details = envelope?.details ?? [:]
                if let retryAfter {
                    details["retry_after"] = String(retryAfter)
                }
                let rateLimitEnvelope = APIErrorEnvelope(
                    code: envelope?.code ?? "rate_limited",
                    message: envelope?.message ?? "Too many requests. Please try again in a moment.",
                    requestId: envelope?.requestId,
                    details: details.isEmpty ? nil : details
                )
                throw NomNomAPIError.serverError(statusCode: 429, envelope: rateLimitEnvelope)
            }
        case 400..<500:
            throw NomNomAPIError.clientError(statusCode: status, envelope: envelope)
        default:
            throw NomNomAPIError.serverError(statusCode: status, envelope: envelope)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw NomNomAPIError.decodingFailed(String(describing: error))
        }
    }

    private func decodeEnvelope(from data: Data) -> APIErrorEnvelope? {
        ServerWireAdapter.decodeErrorEnvelope(from: data, decoder: decoder)
    }

    private func parseQuotaRemaining(from response: HTTPURLResponse) -> Int? {
        guard let raw = response.value(forHTTPHeaderField: "X-AI-Quota-Remaining") else {
            return nil
        }
        return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
