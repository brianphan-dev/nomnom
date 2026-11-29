import Foundation
import SwiftUI
import NomNomCore
import NomNomDesignSystem
import NomNomShared

@main
struct NomNomApp: App {
    @Environment(\.scenePhase) private var scenePhase

    @State private var store: NomNomAppStore?
    @State private var storageInitError: String?
    @State private var hasBootstrapped = false
    @State private var hasStartedRevocationMonitor = false

    private let credentialMonitor = AppleCredentialStateMonitor()
    private let isPreviewSignedIn: Bool

    init() {
        _ = NNFonts.registerAll()
        let previewFlag = Self.isPreviewSignedInLaunch()
        self.isPreviewSignedIn = previewFlag

        switch Self.makeStoreResult(previewSignedIn: previewFlag) {
        case let .success(createdStore):
            _store = State(initialValue: createdStore)
            _storageInitError = State(initialValue: nil)
        case let .failure(error):
            _store = State(initialValue: nil)
            _storageInitError = State(initialValue: error.localizedDescription)
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let store {
                    RootView(store: store)
                        .task {
                            await bootstrapAndSync(for: store)
                        }
                        .task {
                            await monitorAppleCredentialRevocation(for: store)
                        }
                } else {
                    storageRecoveryView(errorDetail: storageInitError)
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background, let diaryStore = store?.store {
                    Task {
                        try? await diaryStore.checkpointWAL()
                    }
                }
            }
        }
    }

    private func storageRecoveryView(errorDetail: String?) -> some View {
        VStack(spacing: NNSpacing.s5) {
            Spacer(minLength: 0)

            NNCard(padding: .lg) {
                VStack(alignment: .leading, spacing: NNSpacing.s4) {
                    HStack(spacing: 10) {
                        NNAppIconMark(size: 32)
                        Text("nomnom")
                            .font(NNFont.serif(size: 26, relativeTo: .title2))
                            .foregroundStyle(NNColor.textPrimary)
                    }

                    Text("Local storage unavailable")
                        .nnTextStyle(.title2)
                        .foregroundStyle(NNColor.textPrimary)

                    Text("nomnom could not open your local diary storage. Check available device storage and try again.")
                        .nnTextStyle(.subhead)
                        .foregroundStyle(NNColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let errorDetail, !errorDetail.isEmpty {
                        Text(errorDetail)
                            .nnTextStyle(.caption)
                            .foregroundStyle(NNColor.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    NNButton(
                        "Retry",
                        variant: .primary,
                        size: .md,
                        fullWidth: true
                    ) {
                        retryStorageInitialization()
                    }
                    .padding(.top, NNSpacing.s1)
                }
            }
            .frame(maxWidth: 420)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, NNSpacing.screenMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NNColor.bgApp.ignoresSafeArea())
    }

    @MainActor
    private func retryStorageInitialization() {
        switch Self.makeStoreResult(previewSignedIn: isPreviewSignedIn) {
        case let .success(createdStore):
            storageInitError = nil
            hasBootstrapped = false
            store = createdStore
        case let .failure(error):
            storageInitError = error.localizedDescription
        }
    }

    @MainActor
    private func bootstrapAndSync(for store: NomNomAppStore) async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        if !isPreviewSignedIn {
            store.clearStaleKeychainOnFreshInstallIfNeeded()
        }

        try? await store.bootstrap(startReachability: true)
        _ = await store.checkBackendHealth()

        guard store.isSignedIn, !isPreviewSignedIn else { return }

        await verifyAppleCredentialState(for: store)

        if store.isSignedIn, !store.isOffline {
            Task { @MainActor in
                _ = try? await store.syncNow()
                await store.syncPendingPhotoUploads { photoId in
                    AppPhotoStorage.loadPhotoData(photoId: photoId)
                }
            }
        }
    }

    @MainActor
    private func verifyAppleCredentialState(for store: NomNomAppStore) async {
        guard let appleUserId = store.credentialStore.appleUserId,
              !appleUserId.isEmpty
        else {
            return
        }

        if let state = try? await credentialMonitor.checkCredentialState(forUserID: appleUserId),
           state == .revoked || state == .notFound
        {
            try? await store.signOut()
            LocalAppDataCleaner.clearAllLocalFilesAndCaches()
        }
    }

    @MainActor
    private func monitorAppleCredentialRevocation(for store: NomNomAppStore) async {
        guard !isPreviewSignedIn, !hasStartedRevocationMonitor else { return }
        hasStartedRevocationMonitor = true
        defer { hasStartedRevocationMonitor = false }

        for await _ in credentialMonitor.revocationStream() {
            guard store.isSignedIn else { continue }
            try? await store.signOut()
            LocalAppDataCleaner.clearAllLocalFilesAndCaches()
        }
    }

    private static func isPreviewSignedInLaunch() -> Bool {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        return ProcessInfo.processInfo.arguments.contains("--ui-preview-signed-in")
            || env["NOMNOM_UI_PREVIEW_SIGNED_IN"] == "1"
        #else
        return false
        #endif
    }

    private static func resolvedAPIBaseURL() -> URL {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "API_BASE_URL") as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let url = URL(string: trimmed) {
                return url
            }
        }
        return NomNomAPIClient.defaultBaseURL
    }

    @MainActor
    private static func makeStoreResult(previewSignedIn: Bool) -> Result<NomNomAppStore, Error> {
        let baseURL = resolvedAPIBaseURL()

        #if DEBUG
        if previewSignedIn, let previewStore = try? makePreviewSignedInStore(baseURL: baseURL) {
            return .success(previewStore)
        }
        #endif

        do {
            let liveStore = try NomNomAppStore.makeLive(baseURL: baseURL)
            return .success(liveStore)
        } catch {
            return .failure(error)
        }
    }

    #if DEBUG
    @MainActor
    private static func makePreviewSignedInStore(baseURL: URL) throws -> NomNomAppStore {
        let localStore = try LocalDiaryStore.inMemory()
        let previewCredentials = InMemoryCredentialStore(
            initialValues: [
                .accessToken: "ui-preview-access-token",
                .refreshToken: "ui-preview-refresh-token",
                .userId: UUID().uuidString,
                .deviceId: "ui-preview-device",
                .displayName: "Preview",
                .email: "preview@nomnom.local",
                .isPrivateEmail: "true",
            ]
        )
        let apiClient = NomNomAPIClient(baseURL: baseURL, credentialStore: previewCredentials)
        return NomNomAppStore(
            store: localStore,
            apiClient: apiClient,
            credentialStore: previewCredentials,
            apiBaseURL: baseURL,
            userDefaults: nil
        )
    }
    #endif
}
