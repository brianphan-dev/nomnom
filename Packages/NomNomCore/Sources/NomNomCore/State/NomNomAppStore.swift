import Foundation
import NomNomShared
import Observation

// MARK: - Supporting State Models

/// Daily aggregated totals powering the iPhone Duo & iPad 7-day trend panel.
public struct DayCaloriePoint: Sendable, Equatable, Identifiable {
    public var id: String { localDate }
    public var localDate: String
    public var date: Date
    public var caloriesKcal: Double
    public var proteinG: Double
    public var carbsG: Double
    public var fatG: Double
    public var mealCount: Int

    public init(
        localDate: String,
        date: Date,
        caloriesKcal: Double,
        proteinG: Double,
        carbsG: Double,
        fatG: Double,
        mealCount: Int
    ) {
        self.localDate = localDate
        self.date = date
        self.caloriesKcal = caloriesKcal
        self.proteinG = proteinG
        self.carbsG = carbsG
        self.fatG = fatG
        self.mealCount = mealCount
    }
}

/// Summary receipt returned after completing a Nom Nom JSON, MyFitnessPal, or Apple Health import.
public struct ImportSummary: Sendable, Equatable {
    public var source: String
    public var importedCount: Int
    public var skippedCount: Int
    public var replacedCount: Int
    public var warnings: [String]

    public init(
        source: String,
        importedCount: Int,
        skippedCount: Int,
        replacedCount: Int = 0,
        warnings: [String] = []
    ) {
        self.source = source
        self.importedCount = importedCount
        self.skippedCount = skippedCount
        self.replacedCount = replacedCount
        self.warnings = warnings
    }
}

// MARK: - Main Observable App Store

/// Unified `@Observable @MainActor` application store powering iPhone, iPhone Duo, and iPad views.
@Observable
@MainActor
public final class NomNomAppStore {
    // MARK: Dependencies

    public let store: LocalDiaryStore
    public let apiClient: any NomNomAPIClientProtocol
    public let syncEngine: SyncEngine
    public let credentialStore: any SessionCredentialStore
    public let healthKitService: any HealthKitSyncing
    public let reachabilityMonitor: NetworkReachabilityMonitor

    private let userDefaults: UserDefaults?
    private let timeZone: TimeZone
    private var reachabilityTask: Task<Void, Never>?
    private var isHydratingRemoteTargets: Bool = false

    // MARK: Auth State

    public private(set) var isSignedIn: Bool = false
    public private(set) var currentUser: UserProfileDTO?
    public var apiBaseURL: URL {
        didSet {
            guard NomNomAPIClient.isAllowedBaseURL(apiBaseURL) else {
                apiBaseURL = oldValue
                return
            }
            #if DEBUG
            userDefaults?.set(apiBaseURL.absoluteString, forKey: DefaultsKey.apiBaseURL)
            #endif
            let updatedURL = apiBaseURL
            Task { await apiClient.setBaseURL(updatedURL) }
        }
    }
    public private(set) var isBackendHealthy: Bool?

    // MARK: Diary State

    public var selectedDate: Date
    public private(set) var weekAnchorDate: Date
    public private(set) var todayMeals: [Meal] = []
    public private(set) var weekCalories: [DayCaloriePoint] = []
    public private(set) var weekMeals: [Meal] = []
    public private(set) var recipes: [Recipe] = []
    public private(set) var recentMealsList: [Meal] = []
    public private(set) var adaptiveEnergyEstimate: AdaptiveEnergyEstimate?
    public var targets: DailyNutritionTargets {
        didSet {
            persistTargets()
            guard !isHydratingRemoteTargets, targets != oldValue, isSignedIn else { return }
            let updatedTargets = targets
            let client = apiClient
            Task {
                _ = try? await client.updateDailyTargets(updatedTargets)
            }
        }
    }

    // MARK: Sync & Connectivity State

    public private(set) var syncStatus: SyncStatus = .synced
    public private(set) var syncProgressText: String?
    public private(set) var queuedCount: Int = 0
    public private(set) var lastSyncedAt: Date?
    public private(set) var quotaRemaining: Int?
    public private(set) var isOffline: Bool = false

    // MARK: Preferences & Transient UI State

    public var openToCamera: Bool {
        didSet { userDefaults?.set(openToCamera, forKey: DefaultsKey.openToCamera) }
    }
    public var healthKitEnabled: Bool {
        didSet { userDefaults?.set(healthKitEnabled, forKey: DefaultsKey.healthKitEnabled) }
    }
    public var obsidianSyncEnabled: Bool {
        didSet { userDefaults?.set(obsidianSyncEnabled, forKey: DefaultsKey.obsidianSyncEnabled) }
    }
    public var accurateModeEnabled: Bool {
        didSet { userDefaults?.set(accurateModeEnabled, forKey: DefaultsKey.accurateModeEnabled) }
    }
    public var autoSavePhotosToLibrary: Bool {
        didSet { userDefaults?.set(autoSavePhotosToLibrary, forKey: DefaultsKey.autoSavePhotosToLibrary) }
    }
    public private(set) var isLoading: Bool = false
    public private(set) var lastErrorMessage: String?

    // MARK: Computed Properties

    public var selectedLocalDate: String {
        Self.localDateString(for: selectedDate, timeZone: timeZone)
    }

    public var todayTotals: NutritionSnapshot {
        NutritionSnapshot.sum(todayMeals.map(\.totalNutrition))
    }

    public var weekTotalCalories: Double {
        weekCalories.reduce(0) { $0 + $1.caloriesKcal }
    }

    public var weekAverageCalories: Double {
        let loggedDays = weekCalories.filter { $0.mealCount > 0 }
        guard !loggedDays.isEmpty else { return 0 }
        let sum = loggedDays.reduce(0.0) { $0 + $1.caloriesKcal }
        return sum / Double(loggedDays.count)
    }

    // MARK: Initialization

    public init(
        store: LocalDiaryStore,
        apiClient: any NomNomAPIClientProtocol,
        credentialStore: any SessionCredentialStore = InMemoryCredentialStore(),
        healthKitService: any HealthKitSyncing = NoOpHealthKitService(),
        reachabilityMonitor: NetworkReachabilityMonitor = NetworkReachabilityMonitor(),
        apiBaseURL: URL = NomNomAPIClient.defaultBaseURL,
        selectedDate: Date = Date(),
        timeZone: TimeZone = .current,
        userDefaults: UserDefaults? = nil
    ) {
        self.store = store
        self.apiClient = apiClient
        self.credentialStore = credentialStore
        self.healthKitService = healthKitService
        self.reachabilityMonitor = reachabilityMonitor
        self.syncEngine = SyncEngine(
            store: store,
            apiClient: apiClient,
            credentialStore: credentialStore
        )
        self.timeZone = timeZone
        self.userDefaults = userDefaults
        self.selectedDate = selectedDate
        self.weekAnchorDate = selectedDate

        let sanitizedDefault = NomNomAPIClient.isAllowedBaseURL(apiBaseURL)
            ? apiBaseURL
            : NomNomAPIClient.defaultBaseURL
        #if DEBUG
        if let storedURLString = userDefaults?.string(forKey: DefaultsKey.apiBaseURL),
           let storedURL = URL(string: storedURLString),
           NomNomAPIClient.isAllowedBaseURL(storedURL)
        {
            self.apiBaseURL = storedURL
        } else {
            self.apiBaseURL = sanitizedDefault
        }
        #else
        self.apiBaseURL = sanitizedDefault
        #endif

        self.openToCamera = userDefaults?.bool(forKey: DefaultsKey.openToCamera) ?? false
        self.healthKitEnabled = userDefaults?.bool(forKey: DefaultsKey.healthKitEnabled) ?? false
        self.obsidianSyncEnabled = userDefaults?.bool(forKey: DefaultsKey.obsidianSyncEnabled) ?? false
        self.accurateModeEnabled = (userDefaults?.object(forKey: DefaultsKey.accurateModeEnabled) as? Bool) ?? true
        self.autoSavePhotosToLibrary = userDefaults?.bool(forKey: DefaultsKey.autoSavePhotosToLibrary) ?? false

        if let data = userDefaults?.data(forKey: DefaultsKey.targets),
           let decoded = try? JSONDecoder().decode(DailyNutritionTargets.self, from: data)
        {
            self.targets = decoded
        } else {
            self.targets = .default
        }
    }

    /// Production factory storing SQLite in `storageDirectory` (when provided, e.g. an App Group container)
    /// or Application Support by default, tokens in Keychain, and HealthKit when available.
    public static func makeLive(
        baseURL: URL = NomNomAPIClient.defaultBaseURL,
        storageDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard
    ) throws -> NomNomAppStore {
        let dbURL: URL
        if let storageDirectory {
            dbURL = storageDirectory.appendingPathComponent("diary.sqlite")
        } else {
            let appSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            dbURL = appSupport
                .appendingPathComponent("NomNom", isDirectory: true)
                .appendingPathComponent("diary.sqlite")
        }

        let localStore = try LocalDiaryStore(url: dbURL)
        let keychain = KeychainStore()
        let effectiveURL: URL = {
            #if DEBUG
            if let saved = userDefaults.string(forKey: DefaultsKey.apiBaseURL),
               let parsed = URL(string: saved),
               NomNomAPIClient.isAllowedBaseURL(parsed)
            {
                return parsed
            }
            #endif
            return NomNomAPIClient.isAllowedBaseURL(baseURL) ? baseURL : NomNomAPIClient.defaultBaseURL
        }()
        let client = NomNomAPIClient(baseURL: effectiveURL, credentialStore: keychain)

        #if canImport(HealthKit)
        let healthService: any HealthKitSyncing = LiveHealthKitService()
        #else
        let healthService: any HealthKitSyncing = NoOpHealthKitService()
        #endif

        return NomNomAppStore(
            store: localStore,
            apiClient: client,
            credentialStore: keychain,
            healthKitService: healthService,
            apiBaseURL: effectiveURL,
            userDefaults: userDefaults
        )
    }

    // MARK: - Lifecycle & Reachability

    /// Clears leftover Keychain session tokens on a fresh install detected via the `UserDefaults` sentinel.
    /// Deleting and reinstalling the app wipes `UserDefaults` while Keychain items survive on iOS.
    public func clearStaleKeychainOnFreshInstallIfNeeded() {
        guard let userDefaults else { return }
        if !userDefaults.bool(forKey: DefaultsKey.hasLaunchedBefore) {
            try? credentialStore.clearSession()
            isSignedIn = false
            currentUser = nil
            userDefaults.set(true, forKey: DefaultsKey.hasLaunchedBefore)
        }
    }

    /// Seeds local offline USDA staples on first launch, restores stored session credentials,
    /// and hydrates today's meals, 7-day trend, daily targets, and sync queue counts.
    public func bootstrap(startReachability: Bool = false) async throws {
        isLoading = true
        defer { isLoading = false }

        if credentialStore is KeychainStore {
            clearStaleKeychainOnFreshInstallIfNeeded()
        }

        _ = try await store.seedFoodItemsIfEmpty(DefaultUSDAStaples.catalog())
        restorePersistedSession()
        try await reloadDiaryState()

        if startReachability {
            startReachabilityMonitoring()
        }

        if isSignedIn, !isOffline {
            await hydrateRemoteTargetsIfSignedIn()
        }
    }

    public func startReachabilityMonitoring() {
        reachabilityMonitor.start()
        reachabilityTask?.cancel()
        let monitor = reachabilityMonitor
        reachabilityTask = Task { [weak self] in
            for await online in monitor.updates() {
                guard let self else { break }
                self.isOffline = !online
                await self.syncEngine.setOffline(!online)
                let snap = await self.syncEngine.currentSnapshot()
                self.syncStatus = snap.status
                if online, self.isSignedIn, self.queuedCount > 0 {
                    _ = try? await self.syncNow()
                }
            }
        }
    }

    public func stopReachabilityMonitoring() {
        reachabilityTask?.cancel()
        reachabilityTask = nil
        reachabilityMonitor.stop()
    }

    public func selectDate(_ date: Date, keepWeekWindow: Bool = false) async throws {
        selectedDate = date
        if !keepWeekWindow || !isDate(date, withinWeekWindowEndingAt: weekAnchorDate) {
            weekAnchorDate = date
        }
        try await reloadDiaryState()
    }

    public func setWeekAnchorDate(_ date: Date) async throws {
        weekAnchorDate = date
        let sevenDay = try await loadSevenDayTrend(endingAt: date)
        guard weekAnchorDate == date else { return }
        weekCalories = sevenDay.points
        weekMeals = sevenDay.meals
    }

    public func stepWeek(by weeks: Int) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        var target = calendar.date(byAdding: .day, value: weeks * 7, to: weekAnchorDate) ?? weekAnchorDate
        if weeks > 0 {
            let maxAnchorDay = max(
                calendar.startOfDay(for: Date()),
                calendar.startOfDay(for: selectedDate)
            )
            if calendar.startOfDay(for: target) > maxAnchorDay {
                target = maxAnchorDay
            }
        }
        try await setWeekAnchorDate(target)
    }

    /// Returns the earliest and latest active (non-deleted) meal `localDate` (`YYYY-MM-DD`) in local SQLite.
    public func loggedDateBounds() async throws -> (earliest: String?, latest: String?) {
        try await store.loggedDateBounds()
    }

    /// Returns active (non-deleted) meals with `aiStatus == .pending` across all dates.
    public func allPendingMeals(limit: Int = 50) async throws -> [Meal] {
        try await store.pendingMeals(limit: limit)
    }

    /// Loads an off-main-actor aggregated calendar-month nutrition trend snapshot using the store's time zone.
    public func loadMonthTrend(year: Int, month: Int) async throws -> MonthTrendSnapshot {
        try await store.aggregatedMonthTrend(year: year, month: month, timeZone: timeZone)
    }

    /// Loads an off-main-actor aggregated calendar-year nutrition trend snapshot using the store's time zone.
    public func loadYearTrend(year: Int) async throws -> YearTrendSnapshot {
        try await store.aggregatedYearTrend(year: year, timeZone: timeZone)
    }

    /// Updates daily calorie and macro targets locally and syncs them to the cloud when signed in.
    public func updateTargets(_ newTargets: DailyNutritionTargets) async {
        applyHydratedTargets(newTargets)
        guard isSignedIn else { return }
        if let synced = try? await apiClient.updateDailyTargets(newTargets) {
            applyHydratedTargets(synced)
        }
    }

    // MARK: - Auth Actions

    @discardableResult
    public func signInWithApple(_ request: AppleAuthRequest) async throws -> AuthTokenResponse {
        isLoading = true
        lastErrorMessage = nil
        defer { isLoading = false }

        do {
            let response = try await apiClient.signInWithApple(request)
            isSignedIn = true
            currentUser = response.user
            applyUserTargetsIfPresent(response.user)
            await hydrateRemoteTargetsIfSignedIn()
            try await reloadDiaryState()
            return response
        } catch {
            lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    public func signOut() async throws {
        isLoading = true
        lastErrorMessage = nil
        defer { isLoading = false }

        // Best-effort remote sign-out; always clears local credentials, SQLite, and user preferences
        // so the user is never trapped signed in offline and a subsequent Apple ID starts clean.
        try? await apiClient.signOut()
        try? credentialStore.clearSession()

        isSignedIn = false
        currentUser = nil
        quotaRemaining = nil
        lastSyncedAt = nil
        adaptiveEnergyEstimate = nil
        weekAnchorDate = selectedDate
        syncStatus = .synced
        syncProgressText = nil

        try? await store.clearAllData()
        _ = try? await store.seedFoodItemsIfEmpty(DefaultUSDAStaples.catalog())
        resetUserDefaultsState(clearAPIBaseURLOverride: false)
        try? await reloadDiaryState()
    }

    @discardableResult
    public func deleteAccount() async throws -> AccountDeletionReceipt {
        isLoading = true
        lastErrorMessage = nil
        defer { isLoading = false }

        do {
            let receipt = try await apiClient.deleteAccountWithReceipt()
            try? credentialStore.clearSession()
            try await store.clearAllData()
            _ = try await store.seedFoodItemsIfEmpty(DefaultUSDAStaples.catalog())
            isSignedIn = false
            currentUser = nil
            quotaRemaining = nil
            lastSyncedAt = nil
            adaptiveEnergyEstimate = nil
            weekAnchorDate = selectedDate
            syncStatus = .synced
            syncProgressText = nil
            resetUserDefaultsState(clearAPIBaseURLOverride: true)
            try await reloadDiaryState()
            return receipt
        } catch {
            lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    public func checkBackendHealth() async -> Bool {
        do {
            let healthy = try await apiClient.healthCheck()
            isBackendHealthy = healthy
            if healthy {
                await markConnectivityRestored()
            }
            return healthy
        } catch let apiError as NomNomAPIError where apiError.shouldMarkAppOffline {
            isBackendHealthy = false
            await markDefiniteOffline()
            return false
        } catch {
            isBackendHealthy = false
            return false
        }
    }

    /// Reconciles local connectivity state against `reachabilityMonitor` and a live `/healthz` check,
    /// clearing any latched `isOffline` state when the network and backend are healthy again.
    @discardableResult
    public func reconcileConnectivity() async -> Bool {
        guard reachabilityMonitor.isOnline else {
            isBackendHealthy = false
            await markDefiniteOffline()
            return false
        }

        let healthy = await checkBackendHealth()
        if healthy {
            isOffline = false
            await syncEngine.setOffline(false)
            let snap = await syncEngine.currentSnapshot()
            syncStatus = snap.status
            return true
        }
        return false
    }

    public func updateAPIBaseURL(_ url: URL) async {
        guard NomNomAPIClient.isAllowedBaseURL(url) else { return }
        apiBaseURL = url
        await apiClient.setBaseURL(url)
    }

    // MARK: - Diary CRUD

    public func logMeal(_ meal: Meal) async throws {
        lastErrorMessage = nil
        var mealToSave = meal
        if mealToSave.localDate.isEmpty {
            mealToSave.localDate = Self.localDateString(for: mealToSave.eatenAt, timeZone: timeZone)
        }

        if healthKitEnabled, healthKitService.isHealthDataAvailable {
            if let correlationId = try? await healthKitService.syncMeal(mealToSave) {
                mealToSave.healthKitCorrelationId = correlationId
            }
        }

        try await store.saveMeal(mealToSave, enqueueSync: true)
        try await reloadDiaryState()
    }

    public func updateMeal(_ meal: Meal) async throws {
        lastErrorMessage = nil
        var updated = meal
        updated.localDate = Self.localDateString(for: updated.eatenAt, timeZone: timeZone)
        updated.updatedAt = Date()

        if healthKitEnabled, healthKitService.isHealthDataAvailable {
            if let correlationId = try? await healthKitService.syncMeal(updated) {
                updated.healthKitCorrelationId = correlationId
            }
        }

        try await store.saveMeal(updated, enqueueSync: true)
        try await reloadDiaryState()
    }

    public func deleteMeal(id: UUID) async throws {
        lastErrorMessage = nil
        try await store.softDeleteMeal(id: id, at: Date(), enqueueSync: true)

        if healthKitEnabled, healthKitService.isHealthDataAvailable {
            try? await healthKitService.deleteSyncedMeal(mealId: id)
        }

        try await reloadDiaryState()
    }

    /// Re-logs an existing meal at `eatenAt` with fresh UUIDs and optional portion scaling.
    @discardableResult
    public func logMealAgain(
        _ source: Meal,
        mealType: MealType,
        eatenAt: Date = Date(),
        portionMultiplier: Double = 1.0
    ) async throws -> Meal {
        lastErrorMessage = nil
        let newMealId = UUID()
        let now = Date()
        let safeScale = portionMultiplier.isFinite ? max(0, portionMultiplier) : 0

        let clonedItems: [MealEntryItem] = source.items.map { item in
            let safePortion = item.portionMultiplier.isFinite ? max(0, item.portionMultiplier) : 1.0
            let baseScale = safePortion * safeScale
            let clonedIngredients = item.ingredients.map { ingredient in
                let ingredientScale = ingredient.isOptionalEstimate ? safeScale : baseScale
                return IngredientEstimate(
                    id: UUID(),
                    name: ingredient.name,
                    category: ingredient.category,
                    estimatedGrams: ingredient.estimatedGrams.map { $0 * ingredientScale },
                    nutrition: ingredient.nutrition.scaled(by: ingredientScale),
                    isOptionalEstimate: ingredient.isOptionalEstimate,
                    isIncluded: ingredient.isIncluded
                )
            }
            return MealEntryItem(
                id: UUID(),
                mealId: newMealId,
                foodItemId: item.foodItemId,
                displayName: item.displayName,
                brand: item.brand,
                servingLabel: item.servingLabel,
                quantity: item.quantity * baseScale,
                gramWeight: item.gramWeight.map { $0 * baseScale },
                portionMultiplier: 1.0,
                confidence: item.confidence,
                nutrition: item.nutrition.scaled(by: baseScale),
                ingredients: clonedIngredients
            )
        }

        let clonedMeal = Meal(
            id: newMealId,
            localDate: Self.localDateString(for: eatenAt, timeZone: timeZone),
            eatenAt: eatenAt,
            timezoneId: timeZone.identifier,
            mealType: mealType,
            title: source.title,
            notes: source.notes,
            captureMethod: .manualDB,
            aiStatus: .none,
            items: clonedItems,
            photoIds: [],
            createdAt: now,
            updatedAt: now
        )

        try await logMeal(clonedMeal)
        return clonedMeal
    }

    // MARK: - Recipes

    public func saveRecipe(_ recipe: Recipe) async throws {
        lastErrorMessage = nil
        try await store.saveRecipe(recipe, enqueueSync: true)
        recipes = try await store.allRecipes()
        queuedCount = try await store.pendingOutboxCount()
        triggerBackgroundSyncIfOnline()
    }

    public func deleteRecipe(id: UUID) async throws {
        lastErrorMessage = nil
        try await store.deleteRecipe(id: id, at: Date(), enqueueSync: true)
        recipes = try await store.allRecipes()
        queuedCount = try await store.pendingOutboxCount()
        triggerBackgroundSyncIfOnline()
    }

    // MARK: - AI Capture, Barcode & Food Search

    /// Resizes and EXIF-strips one or more captured photos to <= 768px JPEG before submitting to Vision AI.
    public func analyzePhotos(
        jpegs: [Data],
        hint: String? = nil,
        mealTypeHint: MealType? = nil
    ) async throws -> AnalyzeMealResponse {
        lastErrorMessage = nil
        guard let first = jpegs.first else {
            return try await estimateTextMeal(hint ?? "", mealTypeHint: mealTypeHint)
        }

        let processedPrimary = try PhotoProcessor.prepareVisionAICopy(from: first)
        let extraBase64: [String] = try jpegs.dropFirst().prefix(5).map { data in
            let processed = try PhotoProcessor.prepareVisionAICopy(from: data)
            return processed.data.base64EncodedString()
        }

        let request = AnalyzeMealPhotoRequest(
            imageBase64: processedPrimary.data.base64EncodedString(),
            additionalImagesBase64: extraBase64.isEmpty ? nil : extraBase64,
            mimeType: processedPrimary.mimeType,
            contextHint: hint,
            mealTypeHint: mealTypeHint,
            locale: Locale.current.identifier,
            accurateMode: accurateModeEnabled
        )

        do {
            let (response, remaining) = try await apiClient.analyzeMealPhoto(request)
            await markConnectivityRestored()
            if let remaining {
                quotaRemaining = remaining
            }
            return response
        } catch let apiError as NomNomAPIError {
            if case let .quotaExceeded(remaining, _, _) = apiError {
                quotaRemaining = remaining
                lastErrorMessage = apiError.localizedDescription
            } else if apiError.shouldMarkAppOffline {
                await markDefiniteOffline()
                lastErrorMessage = apiError.localizedDescription
            } else if !handleTerminalAuthExpiryIfNeeded(apiError) {
                lastErrorMessage = apiError.localizedDescription
            }
            throw apiError
        }
    }

    /// Resizes and EXIF-strips the captured photo to <= 768px JPEG before submitting to Vision AI.
    public func analyzePhoto(
        jpegData: Data,
        hint: String? = nil,
        mealTypeHint: MealType? = nil
    ) async throws -> AnalyzeMealResponse {
        try await analyzePhotos(jpegs: [jpegData], hint: hint, mealTypeHint: mealTypeHint)
    }

    public func estimateTextMeal(
        _ text: String,
        mealTypeHint: MealType? = nil
    ) async throws -> AnalyzeMealResponse {
        lastErrorMessage = nil
        let request = EstimateMealTextRequest(
            text: text,
            mealTypeHint: mealTypeHint,
            locale: Locale.current.identifier,
            accurateMode: accurateModeEnabled
        )

        do {
            let (response, remaining) = try await apiClient.estimateMealText(request)
            await markConnectivityRestored()
            if let remaining {
                quotaRemaining = remaining
            }
            return response
        } catch let apiError as NomNomAPIError {
            if case let .quotaExceeded(remaining, _, _) = apiError {
                quotaRemaining = remaining
                lastErrorMessage = apiError.localizedDescription
            } else if apiError.shouldMarkAppOffline {
                await markDefiniteOffline()
                lastErrorMessage = apiError.localizedDescription
            } else if !handleTerminalAuthExpiryIfNeeded(apiError) {
                lastErrorMessage = apiError.localizedDescription
            }
            throw apiError
        }
    }

    /// Strips EXIF GPS while keeping crisp resolution (<= 1200px JPEG) for Nutrition Facts label OCR
    /// and caches the parsed `FoodItem` into local SQLite for instant future search & barcode hits.
    public func parseNutritionLabel(
        jpegData: Data,
        barcode: String? = nil
    ) async throws -> ParseNutritionLabelResponse {
        lastErrorMessage = nil
        let processed = try PhotoProcessor.prepareVisionAICopy(
            from: jpegData,
            maxLongEdgePx: PhotoProcessor.archivalMaxLongEdgePx,
            compressionQuality: 0.85
        )
        let cleanedBarcode = barcode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = ParseNutritionLabelRequest(
            imageBase64: processed.data.base64EncodedString(),
            mimeType: processed.mimeType,
            barcodeGTIN: cleanedBarcode?.isEmpty == false ? cleanedBarcode : nil
        )

        do {
            let (response, remaining) = try await apiClient.parseNutritionLabel(request)
            await markConnectivityRestored()
            if let remaining {
                quotaRemaining = remaining
            }
            try await store.saveFoodItem(response.foodItem, enqueueSync: false)
            return response
        } catch let apiError as NomNomAPIError {
            if case let .quotaExceeded(remaining, _, _) = apiError {
                quotaRemaining = remaining
                lastErrorMessage = apiError.localizedDescription
            } else if apiError.shouldMarkAppOffline {
                await markDefiniteOffline()
                lastErrorMessage = apiError.localizedDescription
            } else if !handleTerminalAuthExpiryIfNeeded(apiError) {
                lastErrorMessage = apiError.localizedDescription
            }
            throw apiError
        }
    }

    // MARK: - Meal & Recipe Sharing

    /// Creates a shareable `MealSharePayload`, publishing to VPS `POST /v1/shares` when signed in & online,
    /// or returning a portable local `.nomnommeal` payload when signed out or offline.
    public func createMealShare(
        from meal: Meal,
        servingsCount: Double = 1.0
    ) async throws -> MealSharePayload {
        lastErrorMessage = nil
        let draft = MealSharePayload(
            shareCode: nil,
            creatorName: currentUser?.displayName,
            title: meal.title,
            mealType: meal.mealType,
            notes: meal.notes,
            servingsCount: max(servingsCount.isFinite ? servingsCount : 1.0, 0.25),
            items: meal.items,
            createdAt: Date(),
            expiresAt: nil
        )
        return try await publishMealShare(draft)
    }

    /// Creates a shareable `MealSharePayload` from a multi-serving `Recipe`.
    public func createRecipeShare(from recipe: Recipe) async throws -> MealSharePayload {
        lastErrorMessage = nil
        let draft = MealSharePayload(
            shareCode: nil,
            creatorName: currentUser?.displayName,
            title: recipe.name,
            mealType: recipe.defaultMealType,
            notes: recipe.notes,
            servingsCount: recipe.effectiveTotalServings,
            items: recipe.items,
            createdAt: Date(),
            expiresAt: nil
        )
        return try await publishMealShare(draft)
    }

    public func fetchMealShare(code: String) async throws -> MealSharePayload {
        lastErrorMessage = nil
        do {
            let payload = try await apiClient.fetchMealShare(code: code)
            await markConnectivityRestored()
            return payload
        } catch let apiError as NomNomAPIError {
            if apiError.shouldMarkAppOffline {
                await markDefiniteOffline()
            }
            lastErrorMessage = apiError.localizedDescription
            throw apiError
        }
    }

    private func publishMealShare(_ draft: MealSharePayload) async throws -> MealSharePayload {
        guard isSignedIn else {
            return draft
        }

        do {
            let shared = try await apiClient.createMealShare(draft)
            await markConnectivityRestored()
            return shared
        } catch let apiError as NomNomAPIError where apiError.isConnectivityFailure {
            if apiError.shouldMarkAppOffline {
                await markDefiniteOffline()
            }
            return draft
        } catch {
            lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    public func lookupBarcode(_ gtin: String) async throws -> BarcodeLookupResponse {
        lastErrorMessage = nil
        let cleaned = gtin.trimmingCharacters(in: .whitespacesAndNewlines)

        if let cached = try await store.foodItem(byBarcode: cleaned) {
            return BarcodeLookupResponse(
                barcode: cleaned,
                found: true,
                foodItem: cached,
                source: cached.source,
                cached: true
            )
        }

        let response = try await apiClient.lookupBarcode(cleaned)
        await markConnectivityRestored()
        if response.found, let item = response.foodItem {
            try await store.saveFoodItem(item, enqueueSync: false)
        }
        return response
    }

    /// Searches local FTS5 foods immediately (<10ms offline), and merges backend results when online & signed in.
    public func searchFoods(_ query: String) async throws -> [FoodItem] {
        lastErrorMessage = nil
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let localMatches = try await store.searchLocalFoods(query: trimmed, limit: 25)

        guard !trimmed.isEmpty, isSignedIn, !isOffline else {
            return localMatches
        }

        do {
            let remote = try await apiClient.searchFoods(query: trimmed)
            await markConnectivityRestored()
            var merged = localMatches
            var seenIds = Set(localMatches.map(\.id))

            for item in remote.items {
                try await store.saveFoodItem(item, enqueueSync: false)
                if seenIds.insert(item.id).inserted {
                    merged.append(item)
                }
            }
            return merged
        } catch {
            // Never latch global offline state from a best-effort food search failure;
            // preserve instant offline-first UX by returning local FTS5 matches.
            return localMatches
        }
    }

    public func recentFoods(limit: Int = 20) async throws -> [FoodItem] {
        try await store.recentFoods(limit: limit)
    }

    // MARK: - External Importers

    public func importDiaryJSON(
        _ data: Data,
        policy: DuplicatePolicy = .skip
    ) async throws -> ImportSummary {
        let parsed = try DiaryJSONImporter.parse(data: data)
        return try await importParsedDiaryJSON(parsed, policy: policy)
    }

    /// Imports an already-parsed `DiaryJSONParseResult` without re-parsing JSON bytes,
    /// restoring active meals, custom food items, non-duplicate recipes, and optional targets.
    public func importParsedDiaryJSON(
        _ parsed: DiaryJSONParseResult,
        policy: DuplicatePolicy = .skip
    ) async throws -> ImportSummary {
        lastErrorMessage = nil
        let existingMeals = try await store.allMeals(includeDeleted: false)

        let reconciled = DiaryJSONImporter.reconcile(
            parsed: parsed,
            existingMeals: existingMeals,
            policy: policy
        )

        var mealsToInsert = reconciled.mealsToInsert
        var skippedCount = reconciled.skippedCount

        // Also guard against already-recorded import fingerprints when skipping duplicates.
        if policy == .skip {
            let recordedFingerprints = try await store.existingImportFingerprints()
            var filtered: [Meal] = []
            filtered.reserveCapacity(mealsToInsert.count)
            for meal in mealsToInsert {
                let computedFp = DiaryJSONImporter.fingerprint(for: meal)
                let matchesStored = meal.dedupeFingerprint.map { recordedFingerprints.contains($0) } ?? false
                if matchesStored || recordedFingerprints.contains(computedFp) {
                    skippedCount += 1
                } else {
                    filtered.append(meal)
                }
            }
            mealsToInsert = filtered
        }

        // Restore non-duplicate recipes cleanly when present in the archive.
        var recipesToUpsert: [Recipe] = []
        if !reconciled.recipesToUpsert.isEmpty {
            let existingRecipes = try await store.allRecipes(includeDeleted: false)
            let existingIds = Set(existingRecipes.map(\.id))
            let existingNames = Set(
                existingRecipes.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            )
            var seenIds = existingIds
            var seenNames = existingNames
            for recipe in reconciled.recipesToUpsert where !recipe.isDeleted {
                let normalizedName = recipe.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if seenIds.contains(recipe.id) || (policy == .skip && seenNames.contains(normalizedName)) {
                    continue
                }
                seenIds.insert(recipe.id)
                seenNames.insert(normalizedName)
                recipesToUpsert.append(recipe)
            }
        }

        try await store.applyImport(
            mealsToInsert: mealsToInsert,
            mealIdsToDelete: reconciled.mealIdsToDelete,
            foodItemsToUpsert: reconciled.foodItemsToUpsert,
            recipesToUpsert: recipesToUpsert,
            source: "nomnom_json",
            enqueueSync: true
        )

        if let importedTargets = reconciled.targets {
            targets = importedTargets
        }

        try await reloadDiaryState()

        return ImportSummary(
            source: "Nom Nom JSON",
            importedCount: mealsToInsert.count,
            skippedCount: skippedCount,
            replacedCount: reconciled.replacedCount,
            warnings: parsed.warnings
        )
    }

    public func importMyFitnessPalCSV(
        _ csv: String,
        policy: DuplicatePolicy = .skip
    ) async throws -> ImportSummary {
        let parsed = try MyFitnessPalParser.parse(csv: csv)
        return try await importParsedMyFitnessPal(parsed, policy: policy)
    }

    /// Imports an already-parsed `MyFitnessPalParseResult` without re-parsing the CSV string.
    public func importParsedMyFitnessPal(
        _ parsed: MyFitnessPalParseResult,
        policy: DuplicatePolicy = .skip
    ) async throws -> ImportSummary {
        lastErrorMessage = nil
        let existingMeals = try await store.allMeals(includeDeleted: false)

        let reconciled = MyFitnessPalParser.reconcile(
            importedRows: parsed.rows,
            existingMeals: existingMeals,
            policy: policy,
            timezoneId: timeZone.identifier
        )

        var mealsToInsert = reconciled.mealsToInsert
        var skippedCount = reconciled.skippedCount

        // Also guard against already-recorded import fingerprints when skipping duplicates.
        if policy == .skip {
            let recordedFingerprints = try await store.existingImportFingerprints()
            var filtered: [Meal] = []
            filtered.reserveCapacity(mealsToInsert.count)
            for meal in mealsToInsert {
                if let fp = meal.dedupeFingerprint, recordedFingerprints.contains(fp) {
                    skippedCount += 1
                } else {
                    filtered.append(meal)
                }
            }
            mealsToInsert = filtered
        }

        try await store.applyImport(
            mealsToInsert: mealsToInsert,
            mealIdsToDelete: reconciled.mealIdsToDelete,
            source: CaptureMethod.importedMFP.rawValue,
            enqueueSync: true
        )
        try await reloadDiaryState()

        return ImportSummary(
            source: "MyFitnessPal",
            importedCount: mealsToInsert.count,
            skippedCount: skippedCount,
            replacedCount: reconciled.replacedCount,
            warnings: parsed.warnings
        )
    }

    public func importFromHealthKit(days: Int = 30) async throws -> ImportSummary {
        lastErrorMessage = nil
        let safeDays = max(1, days)
        let endDate = Date()
        let startDate = Calendar(identifier: .gregorian).date(
            byAdding: .day,
            value: -safeDays,
            to: endDate
        ) ?? endDate.addingTimeInterval(-Double(safeDays) * 86_400)

        try await healthKitService.requestAuthorization()
        let importedMeals = try await healthKitService.importMeals(from: startDate, to: endDate)

        let existingFingerprints = try await store.existingImportFingerprints()
        var existingActiveFingerprints = Set(
            try await store.allMeals(includeDeleted: false).compactMap(\.dedupeFingerprint)
        )
        existingActiveFingerprints.formUnion(existingFingerprints)

        var mealsToInsert: [Meal] = []
        var skippedCount = 0

        for meal in importedMeals {
            if let fp = meal.dedupeFingerprint, existingActiveFingerprints.contains(fp) {
                skippedCount += 1
            } else {
                if let fp = meal.dedupeFingerprint {
                    existingActiveFingerprints.insert(fp)
                }
                mealsToInsert.append(meal)
            }
        }

        try await store.applyImport(
            mealsToInsert: mealsToInsert,
            mealIdsToDelete: [],
            source: CaptureMethod.importedHealthKit.rawValue,
            enqueueSync: true
        )
        try await reloadDiaryState()

        return ImportSummary(
            source: "Apple Health",
            importedCount: mealsToInsert.count,
            skippedCount: skippedCount,
            replacedCount: 0,
            warnings: []
        )
    }

    // MARK: - Portable Exports

    public func exportDiaryJSON(appVersion: String = "1.0.0") async throws -> Data {
        let meals = try await store.allMeals(includeDeleted: false)
        let foodItems = try await store.allFoodItems(includeDeleted: false)
        let photoAssets = try await store.allPhotoAssets(includeDeleted: false)
        let savedRecipes = try await store.allRecipes()
        let export = PortableExporter.makeDiaryExport(
            meals: meals,
            foodItems: foodItems,
            photoAssets: photoAssets,
            recipes: savedRecipes,
            targets: targets,
            appVersion: appVersion
        )
        return try PortableExporter.encodeJSON(export, prettyPrinted: true)
    }

    public func exportObsidianMarkdown(for localDate: String) async throws -> String {
        let dayMeals = try await store.meals(forLocalDate: localDate)
        return PortableExporter.obsidianDailyMarkdown(date: localDate, meals: dayMeals)
    }

    public func exportObsidianMarkdown(for date: Date? = nil) async throws -> String {
        let targetDate = Self.localDateString(for: date ?? selectedDate, timeZone: timeZone)
        return try await exportObsidianMarkdown(for: targetDate)
    }

    public func exportMealsCSV() async throws -> String {
        let meals = try await store.allMeals(includeDeleted: false)
        return PortableExporter.mealsCSV(meals: meals)
    }

    public func exportFullArchiveZIP(
        photosById: [UUID: Data] = [:],
        appVersion: String = "1.0.0"
    ) async throws -> Data {
        let meals = try await store.allMeals(includeDeleted: false)
        let foodItems = try await store.allFoodItems(includeDeleted: false)
        let savedRecipes = try await store.allRecipes()
        return try PortableArchiveBuilder.buildFullArchiveZIP(
            meals: meals,
            foodItems: foodItems,
            recipes: savedRecipes,
            targets: targets,
            photosById: photosById,
            appVersion: appVersion
        )
    }

    // MARK: - Adaptive Energy Guidance

    /// Refreshes `adaptiveEnergyEstimate` from 7–28 days of logged diary totals paired with
    /// Apple Health body-mass trend data (when available).
    public func refreshAdaptiveEnergyEstimate() async {
        guard let bodyMassTrend = try? await healthKitService.fetchBodyMassTrend(days: 28) else {
            adaptiveEnergyEstimate = nil
            return
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let anchorStart = calendar.startOfDay(for: selectedDate)
        guard let startDate = calendar.date(byAdding: .day, value: -27, to: anchorStart) else {
            adaptiveEnergyEstimate = nil
            return
        }

        let startLocalDate = Self.localDateString(for: startDate, timeZone: timeZone)
        let endLocalDate = Self.localDateString(for: anchorStart, timeZone: timeZone)
        let rangeMeals = (try? await store.mealsInDateRange(from: startLocalDate, to: endLocalDate)) ?? []

        let activeCompletedMeals = rangeMeals.filter { !$0.isDeleted && $0.aiStatus != .pending }
        let grouped = Dictionary(grouping: activeCompletedMeals, by: \.localDate)
        let dailyIntakes: [Double] = grouped.keys.sorted().compactMap { localDate in
            let dayMeals = grouped[localDate] ?? []
            let totalKcal = NutritionSnapshot.sum(dayMeals.map(\.totalNutrition)).caloriesKcal
            return totalKcal > 0 ? totalKcal : nil
        }

        adaptiveEnergyEstimate = AdaptiveEnergyEstimate.estimate(
            dailyIntakesKcal: dailyIntakes,
            currentTargetKcal: targets.caloriesKcal,
            bodyMassTrend: bodyMassTrend
        )
    }

    // MARK: - Cloud Photo Sync (Cloudflare R2)

    /// Uploads a local meal JPEG photo to Cloudflare R2 using presign → PUT → complete,
    /// preserving the local `photoId` as the canonical server `photo_assets.id`.
    public func uploadMealPhotoToCloud(
        photoId: UUID,
        jpegData: Data,
        mealId: UUID? = nil
    ) async throws {
        guard isSignedIn else {
            throw NomNomAPIError.missingAccessToken
        }
        let hash = PureSHA256.hex(jpegData)
        let request = PresignUploadRequest(
            photoId: photoId,
            mealId: mealId ?? photoId,
            mimeType: "image/jpeg",
            byteSize: Int64(jpegData.count),
            sha256Hash: hash
        )
        let presigned = try await apiClient.presignPhotoUpload(request)
        guard let uploadURL = URL(string: presigned.uploadUrl) else {
            throw NomNomAPIError.invalidURL(presigned.uploadUrl)
        }
        try await apiClient.uploadPhotoToPresignedURL(
            uploadURL,
            data: jpegData,
            contentType: "image/jpeg",
            extraHeaders: presigned.requiredHeaders
        )
        try await apiClient.completePhotoUpload(photoId: presigned.photoId)
    }

    /// Downloads a synced meal photo's bytes from Cloudflare R2 via a short-lived presigned GET URL.
    public func downloadMealPhotoFromCloud(photoId: UUID) async throws -> Data {
        guard isSignedIn else {
            throw NomNomAPIError.missingAccessToken
        }
        let downloadInfo = try await apiClient.photoDownloadURL(photoId: photoId)
        guard let downloadURL = URL(string: downloadInfo.downloadUrl) else {
            throw NomNomAPIError.invalidURL(downloadInfo.downloadUrl)
        }
        return try await apiClient.downloadPhotoData(from: downloadURL)
    }

    /// Uploads any locally tracked `PhotoAsset` rows that have not yet reached `.synced` state.
    public func syncPendingPhotoUploads(photoLoader: @Sendable (UUID) -> Data?) async {
        guard isSignedIn, !isOffline else { return }
        guard let assets = try? await store.allPhotoAssets(includeDeleted: false) else { return }
        for var asset in assets where asset.uploadState != .synced {
            guard let jpegData = photoLoader(asset.id) else { continue }
            do {
                try await uploadMealPhotoToCloud(
                    photoId: asset.id,
                    jpegData: jpegData,
                    mealId: asset.mealId
                )
                asset.uploadState = .synced
                asset.updatedAt = Date()
                try? await store.upsertRemotePhotoAsset(asset)
            } catch {
                continue
            }
        }
    }

    // MARK: - Cloud Sync

    @discardableResult
    public func syncNow() async throws -> SyncReport {
        lastErrorMessage = nil
        syncStatus = .syncing
        let engine = syncEngine
        let progressTask = Task { [weak self] in
            let stream = await engine.snapshots()
            for await snapshot in stream {
                guard let self, !Task.isCancelled else { break }
                self.applySyncSnapshot(snapshot)
            }
        }
        defer {
            progressTask.cancel()
            syncProgressText = nil
        }

        do {
            let report = try await syncEngine.syncNow()
            isOffline = false
            isBackendHealthy = true
            await hydrateRemoteTargetsIfSignedIn()
            try await reloadDiaryState()
            let snapshot = await syncEngine.currentSnapshot()
            applySyncSnapshot(snapshot)
            return report
        } catch {
            let snapshot = await syncEngine.currentSnapshot()
            applySyncSnapshot(snapshot)
            if snapshot.status == .offline {
                isOffline = true
            }
            if !handleTerminalAuthExpiryIfNeeded(error) {
                lastErrorMessage = error.localizedDescription
            }
            throw error
        }
    }

    // MARK: - Internal Helpers

    private func markConnectivityRestored() async {
        let wasOffline = isOffline || syncStatus == .offline
        isOffline = false
        isBackendHealthy = true
        if wasOffline {
            await syncEngine.setOffline(false)
            let snap = await syncEngine.currentSnapshot()
            syncStatus = snap.status
        }
    }

    private func markDefiniteOffline() async {
        isOffline = true
        await syncEngine.setOffline(true)
        syncStatus = .offline
    }

    /// Handles terminal authentication expiry (`.unauthorized` / `.missingRefreshToken` after refresh rotation failed)
    /// by clearing stored tokens and marking the user signed out while preserving all local SQLite diary data.
    @discardableResult
    private func handleTerminalAuthExpiryIfNeeded(_ error: Error) -> Bool {
        guard let apiError = error as? NomNomAPIError else { return false }
        switch apiError {
        case .missingRefreshToken, .unauthorized:
            try? credentialStore.clearSession()
            isSignedIn = false
            currentUser = nil
            lastErrorMessage = "Your session expired. Sign in with Apple to resume AI and cloud sync."
            return true
        default:
            return false
        }
    }

    private func applySyncSnapshot(_ snapshot: SyncSnapshot) {
        syncStatus = snapshot.status
        queuedCount = snapshot.queuedCount
        lastSyncedAt = snapshot.lastSyncedAt
        if snapshot.status == .syncing {
            if snapshot.totalToPush > 0 {
                syncProgressText = "Syncing \(snapshot.pushedSoFar) of \(snapshot.totalToPush)..."
            } else {
                syncProgressText = "Checking for updates..."
            }
        } else {
            syncProgressText = nil
        }
    }

    private func triggerBackgroundSyncIfOnline() {
        guard isSignedIn, !isOffline else { return }
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.syncEngine.syncNow()
            let snapshot = await self.syncEngine.currentSnapshot()
            self.queuedCount = snapshot.queuedCount
            if snapshot.status == .synced {
                self.syncStatus = .synced
                self.lastSyncedAt = snapshot.lastSyncedAt
                try? await self.reloadDiaryState()
            }
        }
    }

    private func restorePersistedSession() {
        guard let creds = try? credentialStore.loadCredentials(), creds.isSignedIn else {
            isSignedIn = false
            currentUser = nil
            return
        }

        isSignedIn = true
        if currentUser == nil, let idString = creds.userId, let uuid = UUID(uuidString: idString) {
            currentUser = UserProfileDTO(
                id: uuid,
                displayName: creds.displayName,
                email: creds.email,
                isPrivateEmail: creds.isPrivateEmail
            )
        }
    }

    private func applyHydratedTargets(_ remote: DailyNutritionTargets) {
        isHydratingRemoteTargets = true
        targets = remote
        isHydratingRemoteTargets = false
        persistTargets()
    }

    private func applyUserTargetsIfPresent(_ user: UserProfileDTO) {
        var updated = targets
        var changed = false
        if let kcal = user.dailyCalorieTarget { updated.caloriesKcal = kcal; changed = true }
        if let protein = user.dailyProteinTargetG { updated.proteinG = protein; changed = true }
        if let carbs = user.dailyCarbsTargetG { updated.carbsG = carbs; changed = true }
        if let fat = user.dailyFatTargetG { updated.fatG = fat; changed = true }
        if changed {
            applyHydratedTargets(updated)
        }
    }

    private func hydrateRemoteTargetsIfSignedIn() async {
        guard isSignedIn, !isOffline else { return }
        if let remoteTargets = try? await apiClient.fetchDailyTargets() {
            applyHydratedTargets(remoteTargets)
        }
    }

    private func resetUserDefaultsState(clearAPIBaseURLOverride: Bool) {
        isHydratingRemoteTargets = true
        targets = .default
        isHydratingRemoteTargets = false

        openToCamera = false
        healthKitEnabled = false
        obsidianSyncEnabled = false
        accurateModeEnabled = true
        autoSavePhotosToLibrary = false

        guard let userDefaults else { return }
        userDefaults.removeObject(forKey: DefaultsKey.targets)
        userDefaults.removeObject(forKey: DefaultsKey.openToCamera)
        userDefaults.removeObject(forKey: DefaultsKey.healthKitEnabled)
        userDefaults.removeObject(forKey: DefaultsKey.obsidianSyncEnabled)
        userDefaults.removeObject(forKey: DefaultsKey.accurateModeEnabled)
        userDefaults.removeObject(forKey: DefaultsKey.autoSavePhotosToLibrary)
        if clearAPIBaseURLOverride {
            userDefaults.removeObject(forKey: DefaultsKey.apiBaseURL)
        }
    }

    private func reloadDiaryState() async throws {
        let targetLocalDate = selectedLocalDate
        todayMeals = try await store.meals(forLocalDate: targetLocalDate)
        let sevenDay = try await loadSevenDayTrend(endingAt: weekAnchorDate)
        weekCalories = sevenDay.points
        weekMeals = sevenDay.meals
        recipes = try await store.allRecipes()
        recentMealsList = try await store.recentMeals(limit: 20)
        queuedCount = try await store.pendingOutboxCount()
        lastSyncedAt = try await store.lastSyncedAt()
    }

    private func isDate(_ date: Date, withinWeekWindowEndingAt anchorDate: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let anchorStart = calendar.startOfDay(for: anchorDate)
        guard let windowStart = calendar.date(byAdding: .day, value: -6, to: anchorStart) else {
            return false
        }

        let targetLocalDate = Self.localDateString(for: date, timeZone: timeZone)
        let startLocalDate = Self.localDateString(for: windowStart, timeZone: timeZone)
        let endLocalDate = Self.localDateString(for: anchorStart, timeZone: timeZone)
        return targetLocalDate >= startLocalDate && targetLocalDate <= endLocalDate
    }

    private func loadSevenDayTrend(
        endingAt anchorDate: Date
    ) async throws -> (points: [DayCaloriePoint], meals: [Meal]) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let anchorStart = calendar.startOfDay(for: anchorDate)
        let days: [(date: Date, localDate: String)] = (-6...0).compactMap { offset in
            guard let dayDate = calendar.date(byAdding: .day, value: offset, to: anchorStart) else {
                return nil
            }
            return (dayDate, Self.localDateString(for: dayDate, timeZone: timeZone))
        }

        guard let firstDay = days.first?.localDate, let lastDay = days.last?.localDate else {
            return ([], [])
        }

        let rangeMeals = try await store.mealsInDateRange(from: firstDay, to: lastDay)
        let grouped = Dictionary(grouping: rangeMeals, by: \.localDate)

        let points = days.map { entry in
            let mealsForDay = grouped[entry.localDate] ?? []
            let total = NutritionSnapshot.sum(mealsForDay.map(\.totalNutrition))
            return DayCaloriePoint(
                localDate: entry.localDate,
                date: entry.date,
                caloriesKcal: total.caloriesKcal,
                proteinG: total.proteinG,
                carbsG: total.carbsG,
                fatG: total.fatG,
                mealCount: mealsForDay.count
            )
        }
        return (points, rangeMeals)
    }

    private func persistTargets() {
        guard let userDefaults else { return }
        if let encoded = try? JSONEncoder().encode(targets) {
            userDefaults.set(encoded, forKey: DefaultsKey.targets)
        }
    }

    public nonisolated static func localDateString(for date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private enum DefaultsKey {
        static let hasLaunchedBefore = "nomnom.hasLaunchedBefore"
        static let apiBaseURL = "nomnom.apiBaseURL"
        static let openToCamera = "nomnom.openToCamera"
        static let healthKitEnabled = "nomnom.healthKitEnabled"
        static let obsidianSyncEnabled = "nomnom.obsidianSyncEnabled"
        static let accurateModeEnabled = "nomnom.accurateModeEnabled"
        static let autoSavePhotosToLibrary = "nomnom.autoSavePhotosToLibrary"
        static let targets = "nomnom.dailyNutritionTargets"
    }
}
