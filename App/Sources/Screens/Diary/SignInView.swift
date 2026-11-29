import Foundation
import SwiftUI
import UIKit
import NomNomCore
import NomNomDesignSystem
import NomNomShared

public struct SignInView: View {
    public let store: NomNomAppStore

    @Environment(\.nnLayoutClass) private var layoutClass
    @State private var appleCoordinator = AppleSignInCoordinator()
    @State private var isSigningIn = false
    @State private var errorMessage: String?

    public init(store: NomNomAppStore) {
        self.store = store
    }

    public var body: some View {
        Group {
            if layoutClass.isDualPane {
                NNDualPaneContainer(showHingeHairline: true) {
                    dualPaneBrandSide
                } right: {
                    dualPaneActionSide
                }
            } else {
                compactLayout
            }
        }
        .background(NNColor.bgApp.ignoresSafeArea())
    }

    // MARK: - Compact (iPhone & iPhone Duo Folded)

    private var compactLayout: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                brandHeader
                    .padding(.top, layoutClass.isCompactCover ? NNSpacing.s3 : NNSpacing.s5)

                if !layoutClass.isCompactCover {
                    productVisualCard(compact: true)
                        .padding(.top, NNSpacing.s5)
                }

                Spacer(minLength: layoutClass.isCompactCover ? NNSpacing.s5 : NNSpacing.s6)

                heroAndPoints(heroSize: layoutClass.isCompactCover ? 38 : 44)
                    .padding(.top, NNSpacing.s2)

                actionsBlock
                    .padding(.top, layoutClass.isCompactCover ? NNSpacing.s5 : NNSpacing.s6)
            }
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.bottom, NNSpacing.s6)
            .frame(maxWidth: 460, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Dual Pane (iPhone Duo Unfolded & iPad)

    private var dualPaneBrandSide: some View {
        VStack(alignment: .leading, spacing: NNSpacing.s5) {
            brandHeader
                .padding(.top, NNSpacing.s4)

            Spacer(minLength: 0)

            productVisualCard(compact: false)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, NNSpacing.screenMargin)
        .padding(.bottom, NNSpacing.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var dualPaneActionSide: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: NNSpacing.s6) {
                Spacer(minLength: NNSpacing.s6)

                heroAndPoints(heroSize: 44)

                actionsBlock
            }
            .padding(.horizontal, NNSpacing.screenMargin)
            .padding(.bottom, NNSpacing.s6)
            .frame(maxWidth: 440, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Building Blocks

    private var brandHeader: some View {
        HStack(spacing: 10) {
            NNAppIconMark(size: 32)
            Text("nomnom")
                .font(NNFont.serif(size: 28, relativeTo: .title2))
                .tracking(-0.01 * 28)
                .foregroundStyle(NNColor.textPrimary)
        }
    }

    private func heroAndPoints(heroSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: NNSpacing.s5) {
            (
                Text("A food diary you can ")
                    .font(NNFont.serif(size: heroSize, relativeTo: .largeTitle))
                +
                Text("keep up with.")
                    .font(NNFont.serif(size: heroSize, italic: true, relativeTo: .largeTitle))
            )
            .tracking(-0.01 * heroSize)
            .foregroundStyle(NNColor.textPrimary)
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                valuePoint(
                    icon: .camera,
                    text: "Snap a plate, scan a barcode, or log what you ate in seconds."
                )
                valuePoint(
                    icon: .cloudCheck,
                    text: "Works offline and syncs across your devices."
                )
                valuePoint(
                    icon: .exportArchive,
                    text: "Your history stays private and portable. Export it any time."
                )
            }
        }
    }

    private func valuePoint(icon: NNIcon, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            NNIconView(icon, size: 18, weight: .regular, color: NNColor.textPrimary)
                .padding(.top, 2)
            Text(text)
                .nnTextStyle(.subhead)
                .foregroundStyle(NNColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionsBlock: some View {
        VStack(spacing: NNSpacing.s3) {
            if let errorMessage, !errorMessage.isEmpty {
                NNBanner(
                    tone: .check,
                    icon: .info,
                    title: "Sign in did not complete",
                    message: errorMessage
                )
            }

            NNButton(
                "Continue with Apple",
                variant: .primary,
                size: .lg,
                icon: .appleLogo,
                iconWeight: .fill,
                fullWidth: true,
                loading: isSigningIn,
                action: beginAppleSignIn
            )

            Text("No ads. No streaks. Delete your account any time.")
                .nnTextStyle(.caption)
                .foregroundStyle(NNColor.textTertiary)
                .multilineTextAlignment(.center)
                .padding(.top, 2)

            backendStatusPill
                .padding(.top, 2)
        }
    }

    private var backendStatusPill: some View {
        let host = store.apiBaseURL.host() ?? "api.nomnom.brianphan.dev"
        let statusLabel: String
        let dotColor: Color

        switch store.isBackendHealthy {
        case true:
            statusLabel = "Online"
            dotColor = NNColor.positive
        case false:
            statusLabel = "Offline"
            dotColor = NNColor.textTertiary
        case nil:
            statusLabel = "Checking\u{2026}"
            dotColor = NNColor.textTertiary
        }

        return Button {
            Task {
                _ = await store.checkBackendHealth()
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)

                Text(NNFormatting.metadataLine(host, statusLabel))
                    .font(NNFont.mono(size: 11, weight: .regular, relativeTo: .caption2))
                    .foregroundStyle(NNColor.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(NNColor.fill1, in: Capsule())
        }
        .buttonStyle(NNPressScaleButtonStyle(scale: NNMotion.pressScale))
        .accessibilityLabel("Server status: \(host) \(statusLabel)")
    }

    private func productVisualCard(compact: Bool) -> some View {
        NNCard(tone: .default, padding: compact ? .md : .lg) {
            VStack(alignment: .leading, spacing: compact ? 12 : 16) {
                HStack(alignment: .center, spacing: 12) {
                    NNAppIconMark(size: compact ? 40 : 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("A quiet food diary.")
                            .nnTextStyle(compact ? .headline : .title2)
                            .foregroundStyle(NNColor.textPrimary)
                        Text("Today \u{00B7} Synced")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                    }
                    Spacer(minLength: 0)
                    NNBadge(method: .photoAI)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("1,125")
                            .font(NNFont.mono(size: compact ? 28 : 34, weight: .medium, relativeTo: .title))
                            .tracking(-0.04 * (compact ? 28 : 34))
                            .foregroundStyle(NNColor.textPrimary)
                        Text("of 2,100 kcal")
                            .nnTextStyle(.footnote)
                            .foregroundStyle(NNColor.textSecondary)
                        Spacer(minLength: 4)
                        Text("975 left")
                            .nnTextStyle(.numSm)
                            .foregroundStyle(NNColor.textSecondary)
                    }

                    NNProgressBar(value: 1125, max: 2100, tone: .accent, height: 8, label: "Sample calories")

                    HStack(spacing: 12) {
                        NNMacroBar(macro: .protein, value: 68, target: 150, compact: false)
                        NNMacroBar(macro: .carbs, value: 122, target: 215, compact: false)
                        NNMacroBar(macro: .fat, value: 43, target: 70, compact: false)
                    }
                    .padding(.top, 2)
                }

                if !compact {
                    Rectangle()
                        .fill(NNColor.borderHairline)
                        .frame(height: 1)

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Salmon rice bowl")
                                .nnTextStyle(.headline)
                                .foregroundStyle(NNColor.textPrimary)
                            Text("Lunch \u{00B7} 12:40")
                                .nnTextStyle(.footnote)
                                .foregroundStyle(NNColor.textSecondary)
                        }
                        Spacer(minLength: 8)
                        NNMacroLine(protein: 38, carbs: 58, fat: 27, size: .sm)
                        Text("642")
                            .nnTextStyle(.numMd)
                            .foregroundStyle(NNColor.textPrimary)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Sign in with Apple Action

    private func beginAppleSignIn() {
        guard !isSigningIn else { return }
        errorMessage = nil
        isSigningIn = true

        Task {
            defer { isSigningIn = false }
            do {
                let deviceId = resolveDeviceId()
                let deviceName = UIDevice.current.name
                let result = try await appleCoordinator.signInWithResult(
                    deviceId: deviceId,
                    deviceName: deviceName
                )
                _ = try await store.signInWithApple(result.request)
                try? store.credentialStore.setAppleUserId(result.appleUserId)
                Task {
                    _ = try? await store.syncNow()
                }
            } catch AppleSignInError.cancelled {
                // User dismissed the Apple sheet intentionally.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func resolveDeviceId() -> String {
        if let existing = try? store.credentialStore.loadCredentials().deviceId, !existing.isEmpty {
            return existing
        }
        if let generated = try? store.credentialStore.getOrCreateDeviceId(), !generated.isEmpty {
            return generated
        }
        return UUID().uuidString.lowercased()
    }
}

// MARK: - Onigiri Brand Mark

/// Vector rendering of the nomnom app icon (`design-system/assets/app-icon.svg` and
/// `app-icon-dark.svg`): an onigiri on matcha green (light) or obsidian stone (dark).
public struct NNAppIconMark: View {
    public let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    public init(size: CGFloat = 32) {
        self.size = size
    }

    public var body: some View {
        let cornerRadius = size * 0.2237
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark

        Canvas { context, canvasSize in
            let scale = min(canvasSize.width, canvasSize.height) / 100.0
            context.scaleBy(x: scale, y: scale)

            let bgColor = isDark
                ? Color(.sRGB, red: 0x0C / 255.0, green: 0x0D / 255.0, blue: 0x10 / 255.0)
                : Color(.sRGB, red: 0x2B / 255.0, green: 0x63 / 255.0, blue: 0x3A / 255.0)
            let shadowColor = isDark
                ? Color(.sRGB, red: 0x39 / 255.0, green: 0x3E / 255.0, blue: 0x43 / 255.0)
                : Color(.sRGB, red: 0x1F / 255.0, green: 0x41 / 255.0, blue: 0x27 / 255.0)
            let riceColor = Color(.sRGB, red: 0xF9 / 255.0, green: 0xFA / 255.0, blue: 0xFB / 255.0)
            let noriColor = isDark
                ? Color(.sRGB, red: 0x39 / 255.0, green: 0x3E / 255.0, blue: 0x43 / 255.0)
                : Color(.sRGB, red: 0x0C / 255.0, green: 0x0D / 255.0, blue: 0x10 / 255.0)
            let fillingColor = Color(.sRGB, red: 0xF1 / 255.0, green: 0x61 / 255.0, blue: 0x27 / 255.0)

            // Background ground
            context.fill(Path(CGRect(x: 0, y: 0, width: 100, height: 100)), with: .color(bgColor))

            let strokeStyle = StrokeStyle(lineWidth: 16, lineCap: .round, lineJoin: .round)

            func trianglePath(offsetY: CGFloat) -> Path {
                var p = Path()
                p.move(to: CGPoint(x: 50, y: 26 + offsetY))
                p.addLine(to: CGPoint(x: 78, y: 74 + offsetY))
                p.addLine(to: CGPoint(x: 22, y: 74 + offsetY))
                p.closeSubpath()
                return p
            }

            // Shadow triangle translated (0, 3)
            let shadowTri = trianglePath(offsetY: 3)
            context.fill(shadowTri, with: .color(shadowColor))
            context.stroke(shadowTri, with: .color(shadowColor), style: strokeStyle)

            // Rice triangle
            let riceTri = trianglePath(offsetY: 0)
            context.fill(riceTri, with: .color(riceColor))
            context.stroke(riceTri, with: .color(riceColor), style: strokeStyle)

            // Nori wrap: M36 85 V62 a3 3 0 0 1 3-3 h22 a3 3 0 0 1 3 3 V85 Z
            var nori = Path()
            nori.move(to: CGPoint(x: 36, y: 85))
            nori.addLine(to: CGPoint(x: 36, y: 62))
            nori.addArc(tangent1End: CGPoint(x: 36, y: 59), tangent2End: CGPoint(x: 39, y: 59), radius: 3)
            nori.addLine(to: CGPoint(x: 61, y: 59))
            nori.addArc(tangent1End: CGPoint(x: 64, y: 59), tangent2End: CGPoint(x: 64, y: 62), radius: 3)
            nori.addLine(to: CGPoint(x: 64, y: 85))
            nori.closeSubpath()
            context.fill(nori, with: .color(noriColor))

            // Persimmon filling dot (cx=50, cy=42, r=5.5)
            let dot = Path(ellipseIn: CGRect(x: 50 - 5.5, y: 42 - 5.5, width: 11, height: 11))
            context.fill(dot, with: .color(fillingColor))
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}
