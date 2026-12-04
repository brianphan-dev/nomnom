import CoreText
import Foundation
import SwiftUI
import Testing
@testable import NomNomDesignSystem

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

@Suite("NomNom Design System")
struct NomNomDesignSystemTests {

    // MARK: - Font Bundling & Registration

    @Test("All 4 bundled .ttf fonts exist in Bundle.module and register with CoreText")
    func bundledFontsRegisterCleanly() {
        for fileName in NNFonts.bundledFontFileNames {
            let url = NNFonts.fontURL(named: fileName)
            #expect(url != nil, "Missing bundled font \(fileName).ttf in Bundle.module")
        }

        let report1 = NNFonts.registerAll()
        let report2 = NNFonts.registerAll()

        #expect(report1.foundURLs.count == 4)
        #expect(report1.registeredCount == 4)
        #expect(report1 == report2, "registerAll() must be idempotent")

        let expectedPostScriptNames = [
            NNFonts.PostScriptName.instrumentSerifRegular,
            NNFonts.PostScriptName.instrumentSerifItalic,
            NNFonts.PostScriptName.geistRegular,
            NNFonts.PostScriptName.geistMedium,
            NNFonts.PostScriptName.geistSemiBold,
            NNFonts.PostScriptName.geistBold,
            NNFonts.PostScriptName.geistMonoRegular,
            NNFonts.PostScriptName.geistMonoMedium,
            NNFonts.PostScriptName.geistMonoSemiBold,
            NNFonts.PostScriptName.geistMonoBold,
        ]

        for name in expectedPostScriptNames {
            #expect(NNFonts.isBundled(postScriptName: name), "Expected PostScript name \(name) in bundled fonts")
            let ctFont = CTFontCreateWithName(name as CFString, 17, nil)
            let resolvedName = CTFontCopyPostScriptName(ctFont) as String
            #expect(resolvedName == name, "CoreText resolved \(resolvedName) instead of \(name)")
        }
    }

    @Test("Typography scale enforces tabular numerals and overline casing")
    func typographyScaleProperties() {
        let numericStyles: [NNTextStyle] = [.numHero, .numLg, .numMd, .numSm, .numXs]
        for style in numericStyles {
            #expect(style.isNumeric, "\(style) must be numeric")
            #expect(style.postScriptName == NNFonts.PostScriptName.geistMonoMedium)
            _ = style.font
        }

        #expect(NNTextStyle.overline.isUppercase)
        #expect(!NNTextStyle.body.isUppercase)
        #expect(NNTextStyle.display.size == 56)
        #expect(NNTextStyle.largeTitle.size == 40)
        #expect(NNTextStyle.body.size == 17)
        #expect(NNTextStyle.body.lineHeight == 22)

        for style in NNTextStyle.allCases {
            #expect(style.size > 0)
            #expect(style.lineHeight >= style.size)
            _ = style.font
        }
    }

    // MARK: - OKLCH -> sRGB Color Accuracy & Contrast Rules

    @Test("OKLCH to sRGB conversions match exact mathematical reference values")
    func oklchToSRGBConversionAccuracy() {
        func assertRGBA(
            _ actual: NNRGBA,
            expectedR: Double,
            expectedG: Double,
            expectedB: Double,
            tolerance: Double = 0.002,
            sourceLocation: SourceLocation = #_sourceLocation
        ) {
            #expect(abs(actual.red - expectedR) < tolerance, sourceLocation: sourceLocation)
            #expect(abs(actual.green - expectedG) < tolerance, sourceLocation: sourceLocation)
            #expect(abs(actual.blue - expectedB) < tolerance, sourceLocation: sourceLocation)
        }

        // Stone neutrals (cool hue 255)
        assertRGBA(NNColor.Primitives.stone100, expectedR: 0.9435, expectedG: 0.9511, expectedB: 0.9611)
        assertRGBA(NNColor.Primitives.stone950, expectedR: 0.0453, expectedG: 0.0526, expectedB: 0.0621)

        // Persimmon brand accent
        assertRGBA(NNColor.Primitives.persimmon500, expectedR: 0.9459, expectedG: 0.3811, expectedB: 0.1531)
        assertRGBA(NNColor.Primitives.persimmon400, expectedR: 0.9922, expectedG: 0.4946, expectedB: 0.2749)

        // Macros & status hues
        assertRGBA(NNColor.Primitives.blueberry500, expectedR: 0.3100, expectedG: 0.5182, expectedB: 0.7281)
        assertRGBA(NNColor.Primitives.matcha500, expectedR: 0.3643, expectedG: 0.6473, expectedB: 0.4300)
        assertRGBA(NNColor.Primitives.plum500, expectedR: 0.6469, expectedG: 0.4100, expectedB: 0.5957)
        assertRGBA(NNColor.Primitives.honey500, expectedR: 0.9053, expectedG: 0.7129, expectedB: 0.2615)
        assertRGBA(NNColor.Primitives.beet500, expectedR: 0.7374, expectedG: 0.2474, expectedB: 0.3240)

        // App icon deep green (#1f4127)
        assertRGBA(
            NNColor.Primitives.appIconGreen,
            expectedR: 31.0 / 255.0,
            expectedG: 65.0 / 255.0,
            expectedB: 39.0 / 255.0,
            tolerance: 0.0005
        )
    }

    @Test("Critical rule: text on persimmon (onAccent) is ALWAYS ink stone950 with high contrast, NEVER white")
    func onAccentIsAlwaysInkWithHighContrast() {
        let onAccentLight = NNColor.SemanticPairs.onAccent.light
        let onAccentDark = NNColor.SemanticPairs.onAccent.dark
        let stone950 = NNColor.Primitives.stone950

        #expect(onAccentLight == stone950)
        #expect(onAccentDark == stone950)

        // Must never be white
        #expect(onAccentLight.relativeLuminance < 0.02)

        // WCAG contrast against light persimmon500 and dark persimmon400
        let lightContrast = onAccentLight.contrastRatio(with: NNColor.SemanticPairs.accent.light)
        let darkContrast = onAccentDark.contrastRatio(with: NNColor.SemanticPairs.accent.dark)
        let whiteContrastLight = NNColor.Primitives.stone0.contrastRatio(with: NNColor.SemanticPairs.accent.light)

        #expect(lightContrast >= 5.5, "Expected >= 5.5:1 contrast on light accent, got \(lightContrast)")
        #expect(darkContrast >= 7.0, "Expected >= 7.0:1 contrast on dark accent, got \(darkContrast)")
        #expect(lightContrast > whiteContrastLight, "Ink must outperform white on persimmon")
    }

    @Test("Semantic light and dark pairs adapt cleanly across themes")
    func adaptiveSemanticPairs() {
        #expect(NNColor.SemanticPairs.bgApp.light == NNColor.Primitives.stone100)
        #expect(NNColor.SemanticPairs.bgApp.dark == NNColor.Primitives.stone950)
        #expect(NNColor.SemanticPairs.surfaceCard.light == NNColor.Primitives.stone0)
        #expect(NNColor.SemanticPairs.surfaceCard.dark == NNColor.Primitives.stone900)
        #expect(NNColor.SemanticPairs.textPrimary.light == NNColor.Primitives.stone950)
        #expect(NNColor.SemanticPairs.textPrimary.dark == NNColor.Primitives.stone50)
        #expect(NNColor.SemanticPairs.ink.light == NNColor.Primitives.stone950)
        #expect(NNColor.SemanticPairs.ink.dark == NNColor.Primitives.stone50)
        #expect(NNColor.SemanticPairs.onInk.light == NNColor.Primitives.stone0)
        #expect(NNColor.SemanticPairs.onInk.dark == NNColor.Primitives.stone950)
        #expect(NNColor.SemanticPairs.accent.light == NNColor.Primitives.persimmon500)
        #expect(NNColor.SemanticPairs.accent.dark == NNColor.Primitives.persimmon400)
    }

    // MARK: - Formatting & Content Fundamentals

    @Test("NNFormatting enforces nomnom numeral, unit, multiplier, and calm neutral copy rules")
    func formattingRules() {
        #expect(NNFormatting.kcal(1118) == "1,118")
        #expect(NNFormatting.kcal(1118.4) == "1,118")
        #expect(NNFormatting.kcal(1118.6) == "1,119")
        #expect(NNFormatting.kcal(0) == "0")
        #expect(NNFormatting.kcalWithUnit(612) == "612 kcal")

        #expect(NNFormatting.grams(14) == "14 g")
        #expect(NNFormatting.grams(14.2) == "14 g")
        #expect(NNFormatting.gramsCompact(62, target: 120) == "62/120g")
        #expect(NNFormatting.gramsCompact(38) == "38g")

        #expect(NNFormatting.multiplier(0.5) == "0.5×")
        #expect(NNFormatting.multiplier(0.75) == "0.75×")
        #expect(NNFormatting.multiplier(1.0) == "1×")
        #expect(NNFormatting.multiplier(1.25) == "1.25×")
        #expect(NNFormatting.multiplier(1.5) == "1.5×")
        #expect(NNFormatting.multiplier(2.0) == "2×")
        #expect(!NNFormatting.multiplier(1.5).contains("x"))

        let leftCopy = NNFormatting.remainingText(consumed: 1780, target: 2100)
        let overCopy = NNFormatting.remainingText(consumed: 2240, target: 2100)
        let exactCopy = NNFormatting.remainingText(consumed: 2100, target: 2100)
        #expect(leftCopy == "320 left")
        #expect(overCopy == "140 over")
        #expect(exactCopy == "0 left")

        let macroLine = NNFormatting.macroCompact(p: 38, c: 58, f: 24)
        #expect(macroLine == "P38 C58 F24")
        #expect(NNFormatting.macroCompact(p: nil, c: 12, f: nil) == "P– C12 F–")

        #expect(NNFormatting.metadataLine(["Lunch", "12:40"]) == "Lunch · 12:40")
        #expect(NNFormatting.metadataLine("Lunch", "12:40") == "Lunch · 12:40")
        #expect(NNFormatting.metadataLine(["Lunch", nil, "", "  ", "12:40"]) == "Lunch · 12:40")
        #expect(NNFormatting.saveButtonTitle(kcal: 697) == "Save 697 kcal to diary")
        #expect(NNFormatting.extrasSummary(count: 3, addedKcal: 122) == "3 · +122")
        #expect(NNFormatting.syncOfflineLabel(queued: 2) == "Offline · 2 queued")
        #expect(NNFormatting.syncOfflineLabel(queued: nil) == "Offline · Queued")

        // Verify calm tone: zero exclamation marks, zero emoji across generated copy
        let allSamples = [
            leftCopy,
            overCopy,
            exactCopy,
            macroLine,
            NNFormatting.saveButtonTitle(kcal: 697),
            NNFormatting.syncOfflineLabel(queued: 3),
        ]
        for text in allSamples {
            #expect(!text.contains("!"), "Copy must never include exclamation marks: \(text)")
            for scalar in text.unicodeScalars {
                #expect(!scalar.properties.isEmojiPresentation, "Copy must never include emoji: \(text)")
            }
        }
    }

    // MARK: - SF Symbols Validation

    @Test("Every NNIcon maps to a valid, non-empty native SF Symbol with zero emoji")
    func iconSymbolsAreValid() {
        #expect(!NNIcon.allCases.isEmpty)

        for icon in NNIcon.allCases {
            let regular = icon.systemName
            let filled = icon.filledSystemName

            #expect(!regular.isEmpty, "Icon \(icon) has empty systemName")
            #expect(!filled.isEmpty, "Icon \(icon) has empty filledSystemName")
            #expect(!regular.contains(" "), "Icon \(icon) systemName contains whitespace")

            for scalar in (regular + filled).unicodeScalars {
                #expect(!scalar.properties.isEmojiPresentation, "Icon \(icon) must not use emoji")
            }

            #if canImport(AppKit)
            #expect(
                NSImage(systemSymbolName: regular, accessibilityDescription: nil) != nil,
                "Invalid macOS SF Symbol '\(regular)' for NNIcon.\(icon)"
            )
            #expect(
                NSImage(systemSymbolName: filled, accessibilityDescription: nil) != nil,
                "Invalid macOS filled SF Symbol '\(filled)' for NNIcon.\(icon)"
            )
            #elseif canImport(UIKit)
            #expect(
                UIImage(systemName: regular) != nil,
                "Invalid iOS SF Symbol '\(regular)' for NNIcon.\(icon)"
            )
            #expect(
                UIImage(systemName: filled) != nil,
                "Invalid iOS filled SF Symbol '\(filled)' for NNIcon.\(icon)"
            )
            #endif
        }
    }

    // MARK: - Layout Tokens & Component Construction

    @Test("Spacing, radius, motion tokens, and component presets match spec")
    @MainActor
    func layoutAndComponentSanity() {
        #expect(NNSpacing.half == 2)
        #expect(NNSpacing.s1 == 4)
        #expect(NNSpacing.screenMargin == 20)
        #expect(NNSpacing.tapMin == 44)
        #expect(NNSpacing.controlSm == 32)
        #expect(NNSpacing.controlMd == 44)
        #expect(NNSpacing.controlLg == 56)
        #expect(NNSpacing.shutter == 72)
        #expect(NNSpacing.duoHingeClearance == 20)

        #expect(NNRadius.thumb == 16)
        #expect(NNRadius.banner == 20)
        #expect(NNRadius.card == 28)
        #expect(NNRadius.sheet == 36)

        #expect(NNMotion.durFast == 0.12)
        #expect(NNMotion.durBase == 0.22)
        #expect(NNMotion.durSheet == 0.42)
        #expect(NNMotion.pressScale == 0.97)
        #expect(NNFoodItemRow.defaultPortions == [0.5, 1.0, 1.5, 2.0])

        // Smoke-instantiate all component families to validate public API signatures
        _ = NNButton("Save 697 kcal to diary", variant: .accent, size: .lg, fullWidth: true) {}
        _ = NNIconButton(icon: .settings, label: "Settings", variant: .filled) {}
        _ = NNBadge(method: .photoAI)
        _ = NNChip("light oil", selected: true) {}
        _ = NNCard { Text("Card") }
        _ = NNTextField("Search foods", text: .constant(""), icon: .search)
        _ = NNCheckbox(isChecked: .constant(false), label: "Olive oil", description: "2 tsp", trailing: "+80", dimUnchecked: true)
        _ = NNSwitch(isOn: .constant(true), label: "Apple Health")
        _ = NNStepper(value: .constant(1.5))
        _ = NNStepper(value: .constant(0.75), step: 0.25, in: 0.05...20.0, label: "Portion multiplier", suffix: "\u{00D7}")
        _ = NNStepper(value: .constant(2100), step: 50, in: 1000...5000, label: "Calories") { NNFormatting.kcal($0) }
        _ = NNSegmentedControl(
            options: [NNSegmentOption(value: 1, label: "Photo AI", icon: .sparkle), NNSegmentOption(value: 2, label: "Barcode", icon: .barcode)],
            selection: .constant(1),
            tone: .dark
        )
        _ = NNSyncPill(status: .offline(queued: 2))
        _ = NNProgressBar(value: 1125, max: 2100, tone: .accent)
        _ = NNBanner(tone: .info, icon: .info, title: "Title", message: "Body")
        _ = NNDialog(title: "Delete your account?", message: "Permanent action.", actions: [NNDialogAction(label: "Delete", variant: .destructive) {}])
        _ = NNSheetHeader(title: "Dark chocolate almond bar")
        _ = NNSheetContainer(title: "Serving") { Text("Body") } footer: { NNButton("Add", variant: .accent) {} }
        _ = NNNavBar(largeTitle: "Today", subtitle: "Friday, 27 November")
        _ = NNListRow(icon: .appleHealth, title: "Apple Health", subtitle: "Write meals to Health")
        _ = NNCaptureDock(compact: true, onBarcode: {}, onSnap: {}, onManual: {})
        _ = NNMealPhoto(label: "captured photo")
        _ = NNMacroLine(protein: 38, carbs: 58, fat: 24)
        _ = NNMacroBar(macro: .protein, value: 62, target: 120)
        _ = NNDailySummary(
            kcal: 2240,
            target: 2100,
            protein: .init(value: 104, target: 120),
            carbs: .init(value: 212, target: 240),
            fat: .init(value: 66, target: 70),
            micros: [NNMicroValue(label: "Fiber", value: "14 g")]
        )
        _ = NNMealRow(title: "Salmon rice bowl", mealType: "Lunch", time: "12:40", kcal: 642, method: .photoAI) {}
        _ = NNFoodItemRow(
            name: "Broccolini",
            serving: "1 cup (~90g)",
            kcal: 40,
            confidence: 0.71,
            multiplier: 1.0,
            onMultiplier: { _ in },
            expanded: true,
            onToggle: {}
        )
        _ = NNWeekTrend(
            dateRange: "21 – 27 November",
            days: [
                NNWeekDayPoint(label: "Sat", kcal: 1840),
                NNWeekDayPoint(label: "Fri", kcal: 1125, isToday: true),
            ],
            targetKcal: 2100,
            averageProtein: .init(value: 104, target: 120),
            averageCarbs: .init(value: 212, target: 240),
            averageFat: .init(value: 66, target: 70)
        )
        _ = Text("Analyzing").modifier(NNShimmer())
    }

    @Test("NNCaptureDock supports unified single-button pill mode alongside legacy camera and manual modes")
    @MainActor
    func captureDockUnifiedAndLegacyModes() {
        var didTapLogMeal = false
        let unifiedRegular = NNCaptureDock(compact: false, label: "Log meal") {
            didTapLogMeal = true
        }
        #expect(unifiedRegular.primary == .unified)
        #expect(unifiedRegular.compact == false)
        #expect(unifiedRegular.unifiedLabel == "Log meal")
        #expect(!unifiedRegular.unifiedLabel.contains("!"))
        for scalar in unifiedRegular.unifiedLabel.unicodeScalars {
            #expect(!scalar.properties.isEmojiPresentation)
        }
        unifiedRegular.onManual()
        #expect(didTapLogMeal)
        _ = unifiedRegular.body

        let unifiedCompact = NNCaptureDock(compact: true, label: "Log meal", onLogMeal: {})
        #expect(unifiedCompact.primary == .unified)
        #expect(unifiedCompact.compact == true)
        #expect(unifiedCompact.unifiedLabel == "Log meal")
        _ = unifiedCompact.body

        let unifiedDefaultLabel = NNCaptureDock(compact: true, onLogMeal: {})
        #expect(unifiedDefaultLabel.primary == .unified)
        #expect(unifiedDefaultLabel.unifiedLabel == "Log meal")
        _ = unifiedDefaultLabel.body

        let cameraDock = NNCaptureDock(
            compact: false,
            primary: .camera,
            onBarcode: {},
            onSnap: {},
            onManual: {}
        )
        #expect(cameraDock.primary == .camera)
        #expect(cameraDock.unifiedLabel == "Log meal")
        _ = cameraDock.body

        let manualDock = NNCaptureDock(
            compact: true,
            primary: .manual,
            onBarcode: {},
            onSnap: {},
            onManual: {}
        )
        #expect(manualDock.primary == .manual)
        #expect(manualDock.unifiedLabel == "Log meal")
        _ = manualDock.body
    }

    @Test("NNMealRow supports live analyzing state while preserving offline pending and logged states")
    @MainActor
    func mealRowAnalyzingAndPendingStates() {
        let analyzingRow = NNMealRow(
            title: "Salmon rice bowl",
            mealType: "Lunch",
            time: "12:40",
            kcal: 0,
            method: .photoAI,
            pending: true,
            analyzing: true,
            onTap: {}
        )
        #expect(analyzingRow.pending == true)
        #expect(analyzingRow.analyzing == true)
        #expect(analyzingRow.selected == false)
        _ = analyzingRow.body

        let offlinePendingRow = NNMealRow(
            title: "Matcha latte",
            mealType: "Snack",
            time: "15:10",
            pending: true,
            onTap: {}
        )
        #expect(offlinePendingRow.pending == true)
        #expect(offlinePendingRow.analyzing == false)
        _ = offlinePendingRow.body

        let loggedRow = NNMealRow(
            title: "Salmon rice bowl",
            mealType: "Lunch",
            time: "12:40",
            kcal: 642,
            protein: 38,
            carbs: 58,
            fat: 24,
            method: .photoAI,
            onTap: {}
        )
        #expect(loggedRow.pending == false)
        #expect(loggedRow.analyzing == false)
        _ = loggedRow.body
    }

    // MARK: - NNWeekDayPoint & Interactive NNWeekTrend

    @Test("NNWeekDayPoint preserves legacy initializer defaults and stores extended inspection metadata")
    func weekDayPointFieldsAndDefaults() {
        let legacy = NNWeekDayPoint(label: "Sat", kcal: 1840)
        #expect(legacy.id == "Sat")
        #expect(legacy.label == "Sat")
        #expect(legacy.kcal == 1840)
        #expect(legacy.isToday == false)
        #expect(legacy.fullDateLabel == nil)
        #expect(legacy.proteinG == nil)
        #expect(legacy.carbsG == nil)
        #expect(legacy.fatG == nil)
        #expect(legacy.mealCount == nil)

        let detailed = NNWeekDayPoint(
            id: "2026-11-25",
            label: "Wed",
            kcal: 2180,
            isToday: false,
            fullDateLabel: "Wed, Nov 25",
            proteinG: 142,
            carbsG: 215,
            fatG: 68,
            mealCount: 3
        )
        #expect(detailed.id == "2026-11-25")
        #expect(detailed.label == "Wed")
        #expect(detailed.kcal == 2180)
        #expect(detailed.isToday == false)
        #expect(detailed.fullDateLabel == "Wed, Nov 25")
        #expect(detailed.proteinG == 142)
        #expect(detailed.carbsG == 215)
        #expect(detailed.fatG == 68)
        #expect(detailed.mealCount == 3)

        let identicalCopy = NNWeekDayPoint(
            id: "2026-11-25",
            label: "Wed",
            kcal: 2180,
            isToday: false,
            fullDateLabel: "Wed, Nov 25",
            proteinG: 142,
            carbsG: 215,
            fatG: 68,
            mealCount: 3
        )
        #expect(detailed == identicalCopy)
        #expect(detailed != legacy)
    }

    @Test("NNWeekTrend.completedDaysAverage ignores unlogged zero days and incomplete today cleanly")
    @MainActor
    func weekTrendCompletedDaysAverage() {
        let avgP = NNMacroProgress(value: 110, target: 130)
        let avgC = NNMacroProgress(value: 210, target: 240)
        let avgF = NNMacroProgress(value: 65, target: 70)

        // Current partial week: 3 logged prior days, 3 unlogged prior days, plus incomplete today
        let currentPartialWeek = NNWeekTrend(
            days: [
                NNWeekDayPoint(id: "d1", label: "Sat", kcal: 0),
                NNWeekDayPoint(id: "d2", label: "Sun", kcal: 1800),
                NNWeekDayPoint(id: "d3", label: "Mon", kcal: 2000),
                NNWeekDayPoint(id: "d4", label: "Tue", kcal: 0),
                NNWeekDayPoint(id: "d5", label: "Wed", kcal: 2200),
                NNWeekDayPoint(id: "d6", label: "Thu", kcal: 0),
                NNWeekDayPoint(id: "d7", label: "Fri", kcal: 640, isToday: true),
            ],
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF
        )
        #expect(currentPartialWeek.completedDaysAverage == 2000)

        // Historical week with no isToday and mix of logged/unlogged days
        let historicalPartialWeek = NNWeekTrend(
            days: [
                NNWeekDayPoint(id: "h1", label: "Sat", kcal: 1900),
                NNWeekDayPoint(id: "h2", label: "Sun", kcal: 0),
                NNWeekDayPoint(id: "h3", label: "Mon", kcal: 2100),
                NNWeekDayPoint(id: "h4", label: "Tue", kcal: 2300),
                NNWeekDayPoint(id: "h5", label: "Wed", kcal: 0),
                NNWeekDayPoint(id: "h6", label: "Thu", kcal: 1700),
                NNWeekDayPoint(id: "h7", label: "Fri", kcal: 0),
            ],
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF
        )
        #expect(historicalPartialWeek.completedDaysAverage == 2000)

        // Current week where only today has logged calories -> falls back to today
        let onlyTodayLogged = NNWeekTrend(
            days: [
                NNWeekDayPoint(id: "t1", label: "Sat", kcal: 0),
                NNWeekDayPoint(id: "t2", label: "Sun", kcal: 0),
                NNWeekDayPoint(id: "t3", label: "Fri", kcal: 1250, isToday: true),
            ],
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF
        )
        #expect(onlyTodayLogged.completedDaysAverage == 1250)

        // All zero days -> 0
        let allZeroWeek = NNWeekTrend(
            days: [
                NNWeekDayPoint(id: "z1", label: "Sat", kcal: 0),
                NNWeekDayPoint(id: "z2", label: "Fri", kcal: 0, isToday: true),
            ],
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF
        )
        #expect(allZeroWeek.completedDaysAverage == 0)

        // Empty days array -> 0
        let emptyWeek = NNWeekTrend(
            days: [],
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF
        )
        #expect(emptyWeek.completedDaysAverage == 0)
    }

    @Test("NNWeekTrend supports interactive day selection, inspection strip states, callbacks, and accessibility")
    @MainActor
    func weekTrendInteractiveSelectionAndCallbacks() {
        let wed = NNWeekDayPoint(
            id: "2026-11-25",
            label: "Wed",
            kcal: 2180,
            isToday: false,
            fullDateLabel: "Wed, Nov 25",
            proteinG: 142,
            carbsG: 215,
            fatG: 68,
            mealCount: 3
        )
        let thu = NNWeekDayPoint(
            id: "2026-11-26",
            label: "Thu",
            kcal: 0,
            isToday: false,
            fullDateLabel: "Thu, Nov 26",
            mealCount: 0
        )
        let fri = NNWeekDayPoint(
            id: "2026-11-27",
            label: "Fri",
            kcal: 1125,
            isToday: true,
            fullDateLabel: "Fri, Nov 27",
            proteinG: 74,
            carbsG: 118,
            fatG: 39,
            mealCount: 1
        )
        let days = [wed, thu, fri]
        let avgP = NNMacroProgress(value: 108, target: 130)
        let avgC = NNMacroProgress(value: 195, target: 240)
        let avgF = NNMacroProgress(value: 62, target: 70)

        // Legacy non-interactive initialization
        let legacyTrend = NNWeekTrend(
            dateRange: "21 – 27 November",
            days: days,
            targetKcal: 2100,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF
        )
        #expect(legacyTrend.selectedDayId == nil)
        #expect(legacyTrend.openDayLabel == nil)
        #expect(legacyTrend.onSelectDay == nil)
        #expect(legacyTrend.onOpenDay == nil)
        #expect(legacyTrend.selectedDay == nil)
        #expect(legacyTrend.resolvedOpenDayLabel == "Open day")
        #expect(legacyTrend.barOpacity(for: wed) == 1.0)
        #expect(legacyTrend.barOpacity(for: fri) == 1.0)
        _ = legacyTrend.body

        // Interactive trend with selected day, macros, meal count, and callbacks
        var selectedCallbackDay: NNWeekDayPoint?
        var openedCallbackDay: NNWeekDayPoint?
        let interactiveTrend = NNWeekTrend(
            dateRange: "21 – 27 November",
            days: days,
            targetKcal: 2100,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF,
            showHeader: false,
            helperNote: nil,
            selectedDayId: wed.id,
            openDayLabel: "View diary",
            onSelectDay: { selectedCallbackDay = $0 },
            onOpenDay: { openedCallbackDay = $0 }
        )

        #expect(interactiveTrend.selectedDay == wed)
        #expect(interactiveTrend.resolvedOpenDayLabel == "View diary")
        #expect(interactiveTrend.barOpacity(for: wed) == 1.0)
        #expect(interactiveTrend.barOpacity(for: thu) == 0.72)
        #expect(interactiveTrend.barOpacity(for: fri) == 0.72)

        #expect(interactiveTrend.displayDateLabel(for: wed) == "Wed, Nov 25")
        #expect(interactiveTrend.displayDateLabel(for: NNWeekDayPoint(label: "Sat", kcal: 1840)) == "Sat")
        #expect(interactiveTrend.mealCountLabel(for: nil) == nil)
        #expect(interactiveTrend.mealCountLabel(for: 0) == "No meals logged")
        #expect(interactiveTrend.mealCountLabel(for: 1) == "1 meal")
        #expect(interactiveTrend.mealCountLabel(for: 3) == "3 meals")

        #expect(interactiveTrend.dayAccessibilityLabel(for: wed) == "Wed, Nov 25, 2,180 kcal")
        #expect(interactiveTrend.dayAccessibilityLabel(for: fri) == "Fri, Nov 27, 1,125 kcal, today")
        #expect(
            interactiveTrend.dayAccessibilityLabel(for: NNWeekDayPoint(label: "Sat", kcal: 1840))
                == "Sat, 1,840 kcal"
        )

        interactiveTrend.onSelectDay?(thu)
        interactiveTrend.onOpenDay?(wed)
        #expect(selectedCallbackDay == thu)
        #expect(openedCallbackDay == wed)
        _ = interactiveTrend.body

        // Selected unlogged day without macros and without onOpenDay
        let unloggedSelectedTrend = NNWeekTrend(
            days: days,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF,
            selectedDayId: thu.id,
            openDayLabel: "   ",
            onSelectDay: { _ in }
        )
        #expect(unloggedSelectedTrend.selectedDay == thu)
        #expect(unloggedSelectedTrend.resolvedOpenDayLabel == "Open day")
        _ = unloggedSelectedTrend.body

        // Unmatched selectedDayId gracefully falls back to unselected state
        let staleSelectionTrend = NNWeekTrend(
            days: days,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF,
            selectedDayId: "2026-11-01",
            onSelectDay: { _ in }
        )
        #expect(staleSelectionTrend.selectedDay == nil)
        #expect(staleSelectionTrend.barOpacity(for: wed) == 1.0)
        #expect(staleSelectionTrend.barOpacity(for: fri) == 1.0)
        _ = staleSelectionTrend.body
    }

    // MARK: - NNMonthDayCell & NNMonthCalendarTrend

    @Test("NNMonthDayCell preserves memberwise defaults and Equatable/Hashable identity")
    func monthDayCellFieldsAndDefaults() {
        let minimal = NNMonthDayCell(
            id: "2026-11-01",
            dayNumber: 1,
            fullDateLabel: "Sun, Nov 1",
            kcal: 0
        )
        #expect(minimal.id == "2026-11-01")
        #expect(minimal.dayNumber == 1)
        #expect(minimal.fullDateLabel == "Sun, Nov 1")
        #expect(minimal.kcal == 0)
        #expect(minimal.proteinG == nil)
        #expect(minimal.carbsG == nil)
        #expect(minimal.fatG == nil)
        #expect(minimal.mealCount == 0)
        #expect(minimal.isToday == false)
        #expect(minimal.isFuture == false)

        let detailed = NNMonthDayCell(
            id: "2026-11-25",
            dayNumber: 25,
            fullDateLabel: "Wed, Nov 25",
            kcal: 2180,
            proteinG: 142,
            carbsG: 215,
            fatG: 68,
            mealCount: 3,
            isToday: true,
            isFuture: false
        )
        let copy = NNMonthDayCell(
            id: "2026-11-25",
            dayNumber: 25,
            fullDateLabel: "Wed, Nov 25",
            kcal: 2180,
            proteinG: 142,
            carbsG: 215,
            fatG: 68,
            mealCount: 3,
            isToday: true,
            isFuture: false
        )
        #expect(detailed == copy)
        #expect(detailed.hashValue == copy.hashValue)
        #expect(detailed != minimal)
    }

    @Test("NNMonthCalendarTrend.compactCellKcal formats compact cell readouts cleanly across ranges")
    func monthCalendarCompactCellKcal() {
        #expect(NNMonthCalendarTrend.compactCellKcal(0) == "0")
        #expect(NNMonthCalendarTrend.compactCellKcal(-120) == "0")
        #expect(NNMonthCalendarTrend.compactCellKcal(.nan) == "0")
        #expect(NNMonthCalendarTrend.compactCellKcal(.infinity) == "0")

        #expect(NNMonthCalendarTrend.compactCellKcal(85) == "85")
        #expect(NNMonthCalendarTrend.compactCellKcal(840) == "840")
        #expect(NNMonthCalendarTrend.compactCellKcal(840.4) == "840")
        #expect(NNMonthCalendarTrend.compactCellKcal(840.6) == "841")
        #expect(NNMonthCalendarTrend.compactCellKcal(999) == "999")

        #expect(NNMonthCalendarTrend.compactCellKcal(999.6) == "1.0k")
        #expect(NNMonthCalendarTrend.compactCellKcal(1000) == "1.0k")
        #expect(NNMonthCalendarTrend.compactCellKcal(1049) == "1.0k")
        #expect(NNMonthCalendarTrend.compactCellKcal(1050) == "1.1k")
        #expect(NNMonthCalendarTrend.compactCellKcal(1840) == "1.8k")
        #expect(NNMonthCalendarTrend.compactCellKcal(2000) == "2.0k")
        #expect(NNMonthCalendarTrend.compactCellKcal(2100) == "2.1k")
        #expect(NNMonthCalendarTrend.compactCellKcal(2140) == "2.1k")
        #expect(NNMonthCalendarTrend.compactCellKcal(2150) == "2.2k")
        #expect(NNMonthCalendarTrend.compactCellKcal(9949) == "9.9k")

        #expect(NNMonthCalendarTrend.compactCellKcal(9950) == "10k")
        #expect(NNMonthCalendarTrend.compactCellKcal(10200) == "10k")
        #expect(NNMonthCalendarTrend.compactCellKcal(12400) == "12k")

        // All compact strings up to 99k fit inside 4 characters for 42–48pt Duo folded tiles
        for sample in [85.0, 840.0, 999.0, 1000.0, 2140.0, 3450.0, 9950.0, 12400.0] {
            #expect(NNMonthCalendarTrend.compactCellKcal(sample).count <= 4)
        }
    }

    @Test("NNMonthCalendarTrend.intensityTier maps target-relative ratios and edge cases accurately")
    func monthCalendarIntensityTiers() {
        // Unlogged days always map to .none regardless of kcal
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 0, targetKcal: 2000, mealCount: 0) == .none)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 2100, targetKcal: 2000, mealCount: 0) == .none)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 1500, targetKcal: 2000, mealCount: -1) == .none)

        // Logged light: ratio < 0.65
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 0, targetKcal: 2000, mealCount: 1) == .light)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 840, targetKcal: 2000, mealCount: 1) == .light)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 1299, targetKcal: 2000, mealCount: 2) == .light)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 1364, targetKcal: 2100, mealCount: 2) == .light)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: .nan, targetKcal: 2100, mealCount: 1) == .light)

        // Logged on-target: 0.65...1.15 inclusive
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 1300, targetKcal: 2000, mealCount: 2) == .onTarget)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 1365, targetKcal: 2100, mealCount: 2) == .onTarget)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 2000, targetKcal: 2000, mealCount: 3) == .onTarget)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 2300, targetKcal: 2000, mealCount: 3) == .onTarget)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 2415, targetKcal: 2100, mealCount: 3) == .onTarget)

        // Logged high: ratio > 1.15
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 2301, targetKcal: 2000, mealCount: 4) == .high)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 2416, targetKcal: 2100, mealCount: 4) == .high)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 3400, targetKcal: 2100, mealCount: 5) == .high)

        // Degenerate targetKcal safely avoids division by zero / NaN
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 1800, targetKcal: 0, mealCount: 2) == .onTarget)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 0, targetKcal: 0, mealCount: 1) == .light)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 1800, targetKcal: .nan, mealCount: 2) == .onTarget)
        #expect(NNMonthCalendarTrend.intensityTier(kcal: 1800, targetKcal: -500, mealCount: 2) == .onTarget)

        // Monday-first headers and leading empty clamping
        #expect(NNMonthCalendarTrend.weekdayHeaders == ["M", "T", "W", "T", "F", "S", "S"])
        #expect(NNMonthCalendarTrend.clampedLeadingEmptyDays(-2) == 0)
        #expect(NNMonthCalendarTrend.clampedLeadingEmptyDays(0) == 0)
        #expect(NNMonthCalendarTrend.clampedLeadingEmptyDays(4) == 4)
        #expect(NNMonthCalendarTrend.clampedLeadingEmptyDays(6) == 6)
        #expect(NNMonthCalendarTrend.clampedLeadingEmptyDays(9) == 6)
    }

    @Test("NNMonthCalendarTrend supports selection, inspection strip, callbacks, and VoiceOver labels")
    @MainActor
    func monthCalendarTrendInteractiveStatesAndAccessibility() {
        let wed = NNMonthDayCell(
            id: "2026-11-25",
            dayNumber: 25,
            fullDateLabel: "Wed, Nov 25",
            kcal: 2180,
            proteinG: 142,
            carbsG: 215,
            fatG: 68,
            mealCount: 3
        )
        let thu = NNMonthDayCell(
            id: "2026-11-26",
            dayNumber: 26,
            fullDateLabel: "Thu, Nov 26",
            kcal: 0,
            mealCount: 0
        )
        let fri = NNMonthDayCell(
            id: "2026-11-27",
            dayNumber: 27,
            fullDateLabel: "Fri, Nov 27",
            kcal: 1125,
            proteinG: 74,
            carbsG: 118,
            fatG: 39,
            mealCount: 1,
            isToday: true
        )
        let satFuture = NNMonthDayCell(
            id: "2026-11-28",
            dayNumber: 28,
            fullDateLabel: "Sat, Nov 28",
            kcal: 0,
            mealCount: 0,
            isFuture: true
        )
        let pendingZero = NNMonthDayCell(
            id: "2026-11-24",
            dayNumber: 24,
            fullDateLabel: "Tue, Nov 24",
            kcal: 0,
            mealCount: 1
        )
        let days = [pendingZero, wed, thu, fri, satFuture]
        let avgP = NNMacroProgress(value: 116, target: 130)
        let avgC = NNMacroProgress(value: 205, target: 240)
        let avgF = NNMacroProgress(value: 64, target: 70)

        // Non-interactive default state
        let passiveMonth = NNMonthCalendarTrend(
            days: days,
            leadingEmptyDays: 6,
            targetKcal: 2100,
            averageDailyKcal: 2040,
            loggedDayCount: 24,
            daysInMonth: 30,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF
        )
        #expect(passiveMonth.selectedDay == nil)
        #expect(passiveMonth.resolvedOpenDayLabel == "Open day")
        #expect(passiveMonth.shouldShowCellKcal(for: wed) == true)
        #expect(passiveMonth.shouldShowCellKcal(for: thu) == false)
        #expect(passiveMonth.shouldShowCellKcal(for: pendingZero) == false)
        _ = passiveMonth.body

        // Interactive state with selection, callbacks, custom CTA label, and helper note
        var selectedCell: NNMonthDayCell?
        var openedCell: NNMonthDayCell?
        let interactiveMonth = NNMonthCalendarTrend(
            days: days,
            leadingEmptyDays: 6,
            targetKcal: 2100,
            averageDailyKcal: 2040,
            loggedDayCount: 24,
            daysInMonth: 30,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF,
            selectedDayId: wed.id,
            openDayLabel: "View day",
            helperNote: "Tap a day to inspect meals and macros.",
            onSelectDay: { selectedCell = $0 },
            onOpenDay: { openedCell = $0 }
        )

        #expect(interactiveMonth.selectedDay == wed)
        #expect(interactiveMonth.resolvedOpenDayLabel == "View day")
        #expect(interactiveMonth.mealCountLabel(for: 0) == "No meals logged")
        #expect(interactiveMonth.mealCountLabel(for: 1) == "1 meal")
        #expect(interactiveMonth.mealCountLabel(for: 3) == "3 meals")
        #expect(interactiveMonth.dayAccessibilityLabel(for: wed) == "Wed, Nov 25, 2,180 kcal, 3 meals")
        #expect(interactiveMonth.dayAccessibilityLabel(for: fri) == "Fri, Nov 27, 1,125 kcal, 1 meal, today")
        #expect(interactiveMonth.dayAccessibilityLabel(for: thu) == "Thu, Nov 26, no meals logged")
        #expect(
            interactiveMonth.displayDateLabel(
                for: NNMonthDayCell(id: "blank", dayNumber: 9, fullDateLabel: "   ", kcal: 0)
            ) == "Day 9"
        )

        interactiveMonth.onSelectDay?(fri)
        interactiveMonth.onOpenDay?(wed)
        #expect(selectedCell == fri)
        #expect(openedCell == wed)
        _ = interactiveMonth.body

        // Selected unlogged day without onOpenDay and blank openDayLabel
        let unloggedSelected = NNMonthCalendarTrend(
            days: days,
            leadingEmptyDays: 0,
            averageDailyKcal: .nan,
            loggedDayCount: 0,
            daysInMonth: 30,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF,
            selectedDayId: thu.id,
            openDayLabel: "   ",
            onSelectDay: { _ in }
        )
        #expect(unloggedSelected.selectedDay == thu)
        #expect(unloggedSelected.resolvedOpenDayLabel == "Open day")
        _ = unloggedSelected.body

        // Stale selectedDayId safely clears selection
        let staleSelected = NNMonthCalendarTrend(
            days: days,
            leadingEmptyDays: 10,
            averageDailyKcal: 2040,
            loggedDayCount: 24,
            daysInMonth: 30,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF,
            selectedDayId: "2026-10-01",
            onSelectDay: { _ in }
        )
        #expect(staleSelected.selectedDay == nil)
        _ = staleSelected.body

        // Verify calm copy (no exclamation marks or emoji)
        let copySamples = [
            interactiveMonth.resolvedOpenDayLabel,
            interactiveMonth.mealCountLabel(for: 0),
            interactiveMonth.mealCountLabel(for: 1),
            interactiveMonth.mealCountLabel(for: 3),
            interactiveMonth.dayAccessibilityLabel(for: wed),
            interactiveMonth.dayAccessibilityLabel(for: fri),
            interactiveMonth.dayAccessibilityLabel(for: thu),
        ]
        for text in copySamples {
            #expect(!text.contains("!"), "Copy must never include exclamation marks: \(text)")
            for scalar in text.unicodeScalars {
                #expect(!scalar.properties.isEmojiPresentation, "Copy must never include emoji: \(text)")
            }
        }
    }

    // MARK: - NNYearMonthPoint & NNYearTrend

    @Test("NNYearMonthPoint preserves defaults and Equatable/Hashable identity")
    func yearMonthPointFieldsAndDefaults() {
        let minimal = NNYearMonthPoint(
            id: "2024-01",
            month: 1,
            shortLabel: "J",
            fullMonthLabel: "January 2024",
            averageKcal: 0
        )
        #expect(minimal.id == "2024-01")
        #expect(minimal.month == 1)
        #expect(minimal.shortLabel == "J")
        #expect(minimal.fullMonthLabel == "January 2024")
        #expect(minimal.averageKcal == 0)
        #expect(minimal.averageProteinG == 0)
        #expect(minimal.averageCarbsG == 0)
        #expect(minimal.averageFatG == 0)
        #expect(minimal.loggedDayCount == 0)
        #expect(minimal.daysInMonth == 30)
        #expect(minimal.mealCount == 0)
        #expect(minimal.isCurrentMonth == false)

        let october = NNYearMonthPoint(
            id: "2024-10",
            month: 10,
            shortLabel: "O",
            fullMonthLabel: "October 2024",
            averageKcal: 2140,
            averageProteinG: 132,
            averageCarbsG: 218,
            averageFatG: 66,
            loggedDayCount: 29,
            daysInMonth: 31,
            mealCount: 87,
            isCurrentMonth: false
        )
        let octoberCopy = NNYearMonthPoint(
            id: "2024-10",
            month: 10,
            shortLabel: "O",
            fullMonthLabel: "October 2024",
            averageKcal: 2140,
            averageProteinG: 132,
            averageCarbsG: 218,
            averageFatG: 66,
            loggedDayCount: 29,
            daysInMonth: 31,
            mealCount: 87,
            isCurrentMonth: false
        )
        #expect(october == octoberCopy)
        #expect(october.hashValue == octoberCopy.hashValue)
        #expect(october != minimal)
    }

    @Test("NNYearTrend supports 12-month bars, selection dimming, inspection strip, callbacks, and VoiceOver")
    @MainActor
    func yearTrendInteractiveStatesAndAccessibility() {
        let oct = NNYearMonthPoint(
            id: "2024-10",
            month: 10,
            shortLabel: "O",
            fullMonthLabel: "October 2024",
            averageKcal: 2140,
            averageProteinG: 132,
            averageCarbsG: 218,
            averageFatG: 66,
            loggedDayCount: 29,
            daysInMonth: 31,
            mealCount: 87,
            isCurrentMonth: false
        )
        let nov = NNYearMonthPoint(
            id: "2024-11",
            month: 11,
            shortLabel: "N",
            fullMonthLabel: "November 2024",
            averageKcal: 2010,
            averageProteinG: 124,
            averageCarbsG: 205,
            averageFatG: 62,
            loggedDayCount: 26,
            daysInMonth: 30,
            mealCount: 74,
            isCurrentMonth: true
        )
        let dec = NNYearMonthPoint(
            id: "2024-12",
            month: 12,
            shortLabel: "D",
            fullMonthLabel: "December 2024",
            averageKcal: 0,
            loggedDayCount: 0,
            daysInMonth: 31,
            mealCount: 0,
            isCurrentMonth: false
        )
        let months = [oct, nov, dec]
        let avgP = NNMacroProgress(value: 126, target: 130)
        let avgC = NNMacroProgress(value: 212, target: 240)
        let avgF = NNMacroProgress(value: 64, target: 70)

        // Static formatting helpers
        #expect(NNYearTrend.loggedDaysSummary(loggedDayCount: 0) == "0 days logged")
        #expect(NNYearTrend.loggedDaysSummary(loggedDayCount: 1) == "1 day logged")
        #expect(NNYearTrend.loggedDaysSummary(loggedDayCount: 286) == "286 days logged")
        #expect(NNYearTrend.loggedDaysSummary(loggedDayCount: -5) == "0 days logged")

        #expect(NNYearTrend.monthLoggedDaysLabel(loggedDayCount: 0, daysInMonth: 31) == "No meals logged")
        #expect(NNYearTrend.monthLoggedDaysLabel(loggedDayCount: 29, daysInMonth: 31) == "29/31 days")
        #expect(NNYearTrend.monthLoggedDaysLabel(loggedDayCount: 1, daysInMonth: 28) == "1/28 days")

        // Passive non-interactive state
        let passiveYear = NNYearTrend(
            months: months,
            targetKcal: 2100,
            averageDailyKcal: 2075,
            loggedDayCount: 55,
            totalMealCount: 161,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF
        )
        #expect(passiveYear.selectedMonth == nil)
        #expect(passiveYear.resolvedOpenMonthLabel == "Open month")
        #expect(passiveYear.barOpacity(for: oct) == 1.0)
        #expect(passiveYear.barOpacity(for: nov) == 1.0)
        #expect(passiveYear.chartMaxKcal == 2140 * 1.08)
        _ = passiveYear.body

        // Interactive state with October selected while November is current month
        var selectedMonthCallback: NNYearMonthPoint?
        var openedMonthCallback: NNYearMonthPoint?
        let interactiveYear = NNYearTrend(
            months: months,
            targetKcal: 2100,
            averageDailyKcal: 2075,
            loggedDayCount: 55,
            totalMealCount: 161,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF,
            selectedMonthId: oct.id,
            openMonthLabel: "Inspect month",
            helperNote: "Tap a month to see its daily averages.",
            onSelectMonth: { selectedMonthCallback = $0 },
            onOpenMonth: { openedMonthCallback = $0 }
        )

        #expect(interactiveYear.selectedMonth == oct)
        #expect(interactiveYear.resolvedOpenMonthLabel == "Inspect month")
        #expect(interactiveYear.barOpacity(for: oct) == 1.0)
        #expect(interactiveYear.barOpacity(for: nov) == 0.72)
        #expect(interactiveYear.barOpacity(for: dec) == 0.72)

        #expect(
            interactiveYear.monthAccessibilityLabel(for: oct)
                == "October 2024, 2,140 avg kcal a day, 29 of 31 days logged"
        )
        #expect(
            interactiveYear.monthAccessibilityLabel(for: nov)
                == "November 2024, 2,010 avg kcal a day, 26 of 30 days logged, current month"
        )
        #expect(
            interactiveYear.monthAccessibilityLabel(for: dec)
                == "December 2024, no meals logged"
        )
        #expect(
            interactiveYear.displayMonthLabel(
                for: NNYearMonthPoint(id: "blank", month: 5, shortLabel: "M", fullMonthLabel: "   ", averageKcal: 0)
            ) == "M"
        )

        interactiveYear.onSelectMonth?(nov)
        interactiveYear.onOpenMonth?(oct)
        #expect(selectedMonthCallback == nov)
        #expect(openedMonthCallback == oct)
        _ = interactiveYear.body

        // Selected unlogged month without onOpenMonth and whitespace openMonthLabel
        let unloggedYear = NNYearTrend(
            months: months,
            targetKcal: 2100,
            averageDailyKcal: 0,
            loggedDayCount: 0,
            totalMealCount: 0,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF,
            selectedMonthId: dec.id,
            openMonthLabel: "  ",
            onSelectMonth: { _ in }
        )
        #expect(unloggedYear.selectedMonth == dec)
        #expect(unloggedYear.resolvedOpenMonthLabel == "Open month")
        _ = unloggedYear.body

        // Empty / stale / non-finite resilience
        let emptyYear = NNYearTrend(
            months: [],
            targetKcal: .nan,
            averageDailyKcal: .infinity,
            loggedDayCount: 0,
            totalMealCount: 0,
            averageProtein: avgP,
            averageCarbs: avgC,
            averageFat: avgF,
            selectedMonthId: "2024-05",
            onSelectMonth: { _ in }
        )
        #expect(emptyYear.selectedMonth == nil)
        #expect(emptyYear.chartMaxKcal == 1.08)
        _ = emptyYear.body

        // Verify calm copy (no exclamation marks or emoji)
        let copySamples = [
            NNYearTrend.loggedDaysSummary(loggedDayCount: 1),
            NNYearTrend.loggedDaysSummary(loggedDayCount: 286),
            NNYearTrend.monthLoggedDaysLabel(loggedDayCount: 0, daysInMonth: 31),
            NNYearTrend.monthLoggedDaysLabel(loggedDayCount: 29, daysInMonth: 31),
            interactiveYear.resolvedOpenMonthLabel,
            interactiveYear.monthAccessibilityLabel(for: oct),
            interactiveYear.monthAccessibilityLabel(for: nov),
            interactiveYear.monthAccessibilityLabel(for: dec),
        ]
        for text in copySamples {
            #expect(!text.contains("!"), "Copy must never include exclamation marks: \(text)")
            for scalar in text.unicodeScalars {
                #expect(!scalar.properties.isEmojiPresentation, "Copy must never include emoji: \(text)")
            }
        }
    }

    // MARK: - Portion Number Parsing, Editable NNStepper & NNFoodItemRow

    @Test("NNFormatting.parsePortionNumber parses decimals, commas, fractions, Unicode fractions, and suffixes cleanly")
    func parsePortionNumberValidAndInvalidInputs() {
        func expectClose(
            _ raw: String,
            expected: Double,
            tolerance: Double = 0.0001,
            sourceLocation: SourceLocation = #_sourceLocation
        ) {
            let parsed = NNFormatting.parsePortionNumber(raw)
            #expect(parsed != nil, "Expected '\(raw)' to parse to \(expected)", sourceLocation: sourceLocation)
            if let parsed {
                #expect(
                    abs(parsed - expected) < tolerance,
                    "Expected '\(raw)' -> \(expected), got \(parsed)",
                    sourceLocation: sourceLocation
                )
            }
        }

        // Integers and decimals with "."
        expectClose("1", expected: 1.0)
        expectClose("3", expected: 3.0)
        expectClose(" 20 ", expected: 20.0)
        expectClose("0.5", expected: 0.5)
        expectClose(".75", expected: 0.75)
        expectClose("1.25", expected: 1.25)
        expectClose("1.33", expected: 1.33)
        expectClose("0.05", expected: 0.05)
        expectClose("2.", expected: 2.0)

        // Decimals with ","
        expectClose("2,5", expected: 2.5)
        expectClose("0,75", expected: 0.75)
        expectClose(",5", expected: 0.5)
        expectClose("1,25", expected: 1.25)

        // Optional trailing x / X / ×
        expectClose("0.5×", expected: 0.5)
        expectClose("1.5x", expected: 1.5)
        expectClose("2X", expected: 2.0)
        expectClose("1.25 ×", expected: 1.25)
        expectClose("2,5×", expected: 2.5)
        expectClose("1/2×", expected: 0.5)
        expectClose("1 1/2x", expected: 1.5)
        expectClose("½×", expected: 0.5)
        expectClose("1½×", expected: 1.5)

        // Simple fractions (ASCII and Unicode fraction slash)
        expectClose("1/2", expected: 0.5)
        expectClose("1/3", expected: 1.0 / 3.0)
        expectClose("2/3", expected: 2.0 / 3.0)
        expectClose("1/4", expected: 0.25)
        expectClose("3/4", expected: 0.75)
        expectClose(" 3 / 4 ", expected: 0.75)
        expectClose("5/2", expected: 2.5)
        expectClose("1\u{2044}2", expected: 0.5)

        // Mixed fractions
        expectClose("1 1/2", expected: 1.5)
        expectClose("2 3/4", expected: 2.75)
        expectClose("1 1/3", expected: 1.0 + (1.0 / 3.0))
        expectClose("1  2/3", expected: 1.0 + (2.0 / 3.0))
        expectClose("0 1/2", expected: 0.5)

        // Unicode vulgar fractions (standalone and mixed)
        expectClose("½", expected: 0.5)
        expectClose("¼", expected: 0.25)
        expectClose("¾", expected: 0.75)
        expectClose("⅓", expected: 1.0 / 3.0)
        expectClose("⅔", expected: 2.0 / 3.0)
        expectClose("⅛", expected: 0.125)
        expectClose("⅜", expected: 0.375)
        expectClose("⅝", expected: 0.625)
        expectClose("⅞", expected: 0.875)
        expectClose("1½", expected: 1.5)
        expectClose("2 ¼", expected: 2.25)
        expectClose("3¾", expected: 3.75)

        // Invalid inputs: empty, <= 0, division by zero, NaN/Inf, malformed
        let invalidInputs = [
            "",
            "   ",
            "\n\t",
            "0",
            "0.0",
            "0,0",
            "-1",
            "-0.5",
            "-1/2",
            "-½",
            "-1 1/2",
            "x",
            "×",
            "0×",
            "1/0",
            "0/0",
            "1 1/0",
            "3/0.0",
            "0/2",
            "1 0/2",
            "1/2/3",
            "/2",
            "1/",
            "1 2 3/4",
            "1.5 1/2",
            "abc",
            "nan",
            "NaN",
            "inf",
            "Infinity",
            "+inf",
            "1e5",
            "1e309",
            "0x10",
            "1xx",
            "1.2.3",
            "1,2,3",
            "1.2,3",
            ".",
            ",",
            "½½",
            "1.5½",
            "a½",
            "1 2",
            "1" + String(repeating: "0", count: 400),
        ]
        for raw in invalidInputs {
            #expect(NNFormatting.parsePortionNumber(raw) == nil, "Expected '\(raw)' to be rejected")
        }
    }

    @Test("NNStepper direct typing resolves, clamps, and reverts cleanly and NNFoodItemRow uses 4 spacious presets")
    @MainActor
    func editableStepperAndFoodItemRowCustomPortions() {
        let portionRange = NNFoodItemRow.customPortionRange
        #expect(portionRange == 0.05...20.0)

        // Live typing updates only when positive and already within range
        #expect(NNStepper.resolveLiveValue(from: "0.75", in: portionRange) == 0.75)
        #expect(NNStepper.resolveLiveValue(from: "1/2", in: portionRange) == 0.5)
        #expect(NNStepper.resolveLiveValue(from: "1/3", in: portionRange) == 0.33)
        #expect(NNStepper.resolveLiveValue(from: "2/3", in: portionRange) == 0.67)
        #expect(NNStepper.resolveLiveValue(from: "1 1/2", in: portionRange) == 1.5)
        #expect(NNStepper.resolveLiveValue(from: "2,5", in: portionRange) == 2.5)
        #expect(NNStepper.resolveLiveValue(from: "1½", in: portionRange) == 1.5)
        #expect(NNStepper.resolveLiveValue(from: "0.01", in: portionRange) == nil)
        #expect(NNStepper.resolveLiveValue(from: "25", in: portionRange) == nil)
        #expect(NNStepper.resolveLiveValue(from: "", in: portionRange) == nil)
        #expect(NNStepper.resolveLiveValue(from: "0", in: portionRange) == nil)
        #expect(NNStepper.resolveLiveValue(from: "0.", in: portionRange) == nil)

        // Commit clamps valid positive values into range and returns nil for invalid/empty (to revert)
        #expect(NNStepper.resolveCommittedValue(from: "0.01", in: portionRange) == 0.05)
        #expect(NNStepper.resolveCommittedValue(from: "25", in: portionRange) == 20.0)
        #expect(NNStepper.resolveCommittedValue(from: "1.333", in: portionRange) == 1.33)
        #expect(NNStepper.resolveCommittedValue(from: "3", in: portionRange) == 3.0)
        #expect(NNStepper.resolveCommittedValue(from: "", in: portionRange) == nil)
        #expect(NNStepper.resolveCommittedValue(from: "abc", in: portionRange) == nil)
        #expect(NNStepper.resolveCommittedValue(from: "0", in: portionRange) == nil)

        // Default formatting strips trailing zeros cleanly
        #expect(NNStepper.defaultFormat(1.0) == "1")
        #expect(NNStepper.defaultFormat(0.5) == "0.5")
        #expect(NNStepper.defaultFormat(0.75) == "0.75")
        #expect(NNStepper.defaultFormat(1.3) == "1.3")
        #expect(NNStepper.defaultFormat(1.333) == "1.33")
        #expect(NNStepper.defaultFormat(2.5) == "2.5")

        // 4 spacious quick-pick presets never truncate on narrow 375pt Duo screens
        #expect(NNFoodItemRow.defaultPortions == [0.5, 1.0, 1.5, 2.0])
        let presetLabels = NNFoodItemRow.defaultPortions.map(NNFormatting.multiplier)
        #expect(presetLabels == ["0.5×", "1×", "1.5×", "2×"])
        for label in presetLabels {
            #expect(label.count <= 4, "Quick-pick label '\(label)' should stay compact for narrow screens")
            #expect(label.hasSuffix("\u{00D7}"))
        }

        // Custom multipliers format cleanly without truncation and don't highlight a mismatched preset
        let customSamples: [(Double, String)] = [
            (0.33, "0.33×"),
            (0.6, "0.6×"),
            (0.75, "0.75×"),
            (1.25, "1.25×"),
            (1.33, "1.33×"),
            (2.5, "2.5×"),
            (3.0, "3×"),
        ]
        for (multiplier, expectedLabel) in customSamples {
            let formatted = NNFormatting.multiplier(multiplier)
            #expect(formatted == expectedLabel)
            #expect(!formatted.contains("x"))

            let row = NNFoodItemRow(
                name: "Grilled salmon fillet",
                serving: "1 fillet (~170g)",
                kcal: 360,
                confidence: 0.92,
                multiplier: multiplier,
                onMultiplier: { _ in },
                expanded: true,
                onToggle: {},
                onSwap: {},
                onRemove: {}
            )
            #expect(row.matchedPresetPortion == nil)
            _ = row.body
        }

        // Preset multipliers match their quick-pick option cleanly
        for preset in NNFoodItemRow.defaultPortions {
            let row = NNFoodItemRow(
                name: "Steamed jasmine rice",
                serving: "1 cup (~158g)",
                kcal: 205,
                multiplier: preset,
                onMultiplier: { _ in },
                expanded: true,
                onToggle: {}
            )
            #expect(row.matchedPresetPortion == preset)
            _ = row.body
        }

        // Stepper body renders cleanly with and without suffix
        let plainStepper = NNStepper(value: .constant(1.5))
        #expect(plainStepper.suffix == "")
        _ = plainStepper.body

        let portionStepper = NNStepper(
            value: .constant(0.75),
            step: 0.25,
            in: portionRange,
            label: "Portion multiplier",
            suffix: "\u{00D7}"
        )
        #expect(portionStepper.suffix == "\u{00D7}")
        _ = portionStepper.body
    }
}
