import AppKit
import Foundation
import SwiftUI
import Testing
import ToktokCore
@testable import Toktok

/// 큰 글자 모양 설정(`LargeTypeSettings`)의 기본값·저장·범위와, 설정 → 화면 값(`LargeTypeStyle`) 계산: 글꼴, 정렬, 배경(유리 색조/단색),
/// 자동 글자색, 배경 방식(글자 감싸기/화면 채우기), 토스트, 글자 크기. 창은 띄우지 않는다 (메모리 UserDefaults, 글꼴 찾기는 가짜).
@Suite("LargeTypeSettings")
@MainActor
final class LargeTypeSettingsTests {
    private var suites: [TestSupport.TestDefaults] = []

    deinit {
        for suite in suites { suite.cleanup() }
    }

    private func makeSuite() -> TestSupport.TestDefaults {
        let suite = TestSupport.makeDefaults("largetype")
        suites.append(suite)
        return suite
    }

    private func makeSettings(suite: TestSupport.TestDefaults? = nil) -> LargeTypeSettings {
        LargeTypeSettings(defaults: (suite ?? makeSuite()).defaults)
    }

    /// 설치된 글꼴이 없는 것처럼 (사용자 지정 글꼴은 늘 대체 글꼴)
    private let noFonts: (String) -> String? = { _ in nil }

    private func style(_ settings: LargeTypeSettings, isToast: Bool = false) -> LargeTypeStyle {
        LargeTypeStyle(settings: settings, isToast: isToast, resolveFontName: noFonts)
    }

    // MARK: - 기본값 = 예전 고정 모양

    @Test func defaultsKeepTheOldFixedLook() {
        let settings = makeSettings()
        #expect(settings.font == .rounded)
        #expect(settings.customFontName == "")
        #expect(settings.textColorHex == nil)
        #expect(settings.backgroundMaterial == .glass)
        #expect(settings.backgroundColorHex == nil)
        #expect(settings.alignment == .center)
        #expect(settings.fadeInDuration == 0.12)
        #expect(settings.backgroundStyle == .wrap)

        let look = style(settings)
        #expect(look.face == .system(.rounded))
        #expect(look.textAlignment == .center)
        #expect(look.fill == .glass(tint: nil))
        #expect(look.textColor == nil, "적응형 글자 (.primary)")
        #expect(look.colorScheme == nil, "시스템 모양 그대로")
        #expect(look.dimsScreen)
        #expect(!look.fillsScreen)
        #expect(look.fadeInDuration == 0.12)
    }

    // MARK: - 저장

    @Test func valuesPersistAcrossLaunches() {
        let suite = makeSuite()
        let first = makeSettings(suite: suite)
        first.font = .custom
        first.customFontName = "Menlo"
        first.textColorHex = "#FFCC00"
        first.backgroundMaterial = .solid
        first.backgroundColorHex = "#00000080"
        first.alignment = .trailing
        first.fadeInDuration = 0.3
        first.backgroundStyle = .fill

        let second = makeSettings(suite: suite)
        #expect(second.font == .custom)
        #expect(second.customFontName == "Menlo")
        #expect(second.textColorHex == "#FFCC00")
        #expect(second.backgroundMaterial == .solid)
        #expect(second.backgroundColorHex == "#00000080")
        #expect(second.alignment == .trailing)
        #expect(second.fadeInDuration == 0.3)
        #expect(second.backgroundStyle == .fill)
        #expect(suite.defaults.string(forKey: "largeType.font") == "custom")
        #expect(suite.defaults.string(forKey: "largeType.backgroundStyle") == "fill")

        // 자동·기본으로 돌리면 키를 지운다
        second.textColorHex = nil
        second.backgroundColorHex = nil
        #expect(suite.defaults.object(forKey: "largeType.textColor") == nil)
        #expect(suite.defaults.object(forKey: "largeType.backgroundColor") == nil)
        #expect(makeSettings(suite: suite).textColorHex == nil)
    }

    @Test func unknownStoredValuesFallBackToDefaults() {
        let suite = makeSuite()
        suite.defaults.set("fancy", forKey: "largeType.font")
        suite.defaults.set("justify", forKey: "largeType.alignment")
        suite.defaults.set("blur", forKey: "largeType.backgroundMaterial")
        suite.defaults.set("tile", forKey: "largeType.backgroundStyle")
        suite.defaults.set(2.0, forKey: "largeType.fadeInDuration")
        let settings = makeSettings(suite: suite)
        #expect(settings.font == .rounded)
        #expect(settings.alignment == .center)
        #expect(settings.backgroundMaterial == .glass)
        #expect(settings.backgroundStyle == .wrap)
        #expect(settings.fadeInDuration == 0.5)
    }

    @Test(arguments: [(-1.0, 0.0), (0.0, 0.0), (0.25, 0.25), (0.9, 0.5), (Double.nan, 0.12), (Double.infinity, 0.12)])
    func fadeInIsClampedWhenSet(input: Double, expected: Double) {
        let settings = makeSettings()
        settings.fadeInDuration = input
        #expect(settings.fadeInDuration == expected)
    }

    @Test func restoreDefaultsBringsBackTheOldLook() {
        let settings = makeSettings()
        settings.font = .serif
        settings.textColorHex = "#FF0000"
        settings.backgroundMaterial = .solid
        settings.backgroundColorHex = "#112233"
        settings.alignment = .leading
        settings.fadeInDuration = 0
        settings.backgroundStyle = .fill
        settings.restoreDefaults()
        #expect(style(settings) == style(makeSettings()))
        #expect(settings.customFontName == "")
    }

    // MARK: - 글꼴

    @Test func systemFontChoicesMapToDesigns() {
        let expected: [(LargeTypeFont, Font.Design)] = [(.system, .default), (.rounded, .rounded), (.monospaced, .monospaced), (.serif, .serif)]
        for (font, design) in expected {
            #expect(LargeTypeStyle.fontFace(for: font, customName: "Menlo", resolveFontName: { $0 }) == .system(design), "\(font)")
        }
    }

    @Test func customFontUsesTheInstalledNameOrFallsBackToRounded() {
        let resolver: (String) -> String? = { $0 == "Some Family" ? "SomeFamily-Regular" : nil }
        #expect(LargeTypeStyle.fontFace(for: .custom, customName: " Some Family ", resolveFontName: resolver) == .named("SomeFamily-Regular"))
        #expect(LargeTypeStyle.fontFace(for: .custom, customName: "Nope", resolveFontName: resolver) == .system(.rounded))
        #expect(LargeTypeStyle.fontFace(for: .custom, customName: "  ", resolveFontName: resolver) == .system(.rounded))
    }

    @Test func installedFontLookupFindsFamiliesAndPostScriptNames() {
        // macOS 에 늘 있는 글꼴: Helvetica(PostScript 이름이기도 하다), Apple SD Gothic Neo(가족 이름)
        #expect(LargeTypeStyle.installedFontName("Helvetica-Bold") == "Helvetica-Bold")
        #expect(LargeTypeStyle.installedFontName("Apple SD Gothic Neo") != nil)
        #expect(LargeTypeStyle.installedFontName("No Such Font Toktok") == nil)
        #expect(LargeTypeStyle.installedFontName("   ") == nil)
    }

    @Test func customFontWarningExplainsTheFallback() {
        #expect(LargeTypeSettingsSection.customFontWarning(name: "", resolveFontName: noFonts)?.contains("고르세요") == true)
        #expect(LargeTypeSettingsSection.customFontWarning(name: "Nope", resolveFontName: noFonts)?.contains("Nope") == true)
        #expect(LargeTypeSettingsSection.customFontWarning(name: "Menlo", resolveFontName: { $0 }) == nil)
    }

    // MARK: - 정렬

    @Test func alignmentMapsToTextAndFramePlacement() {
        #expect(LargeTypeStyle.alignments(for: .leading).text == .leading)
        #expect(LargeTypeStyle.alignments(for: .leading).frame == .leading)
        #expect(LargeTypeStyle.alignments(for: .center).text == .center)
        #expect(LargeTypeStyle.alignments(for: .center).frame == .center)
        #expect(LargeTypeStyle.alignments(for: .trailing).text == .trailing)
        #expect(LargeTypeStyle.alignments(for: .trailing).frame == .trailing)
    }

    // MARK: - 배경과 글자색

    @Test func glassBackgroundColorBecomesTheTint() {
        let plain = LargeTypeStyle.background(material: .glass, colorHex: nil)
        #expect(plain.fill == .glass(tint: nil))
        #expect(plain.backing == nil)
        #expect(LargeTypeStyle.background(material: .glass, colorHex: "#FF000000").fill == .glass(tint: nil), "완전히 투명하면 색조 없음")
        #expect(LargeTypeStyle.background(material: .glass, colorHex: "not a color").fill == .glass(tint: nil))

        let red = LargeTypeStyle.background(material: .glass, colorHex: "#FF000080")
        #expect(red.backing == HexColor(hex: "#FF000080"))
        guard case .glass(let tint?) = red.fill else {
            Issue.record("색조가 있어야 한다: \(red.fill)")
            return
        }
        #expect(tint == HexColor(hex: "#FF000080")?.color)
    }

    @Test func solidBackgroundDefaultsToTheNearBlackColor() {
        let solid = LargeTypeStyle.background(material: .solid, colorHex: nil)
        #expect(solid.backing == HexColor(hex: LargeTypeSettings.defaultSolidColorHex))
        #expect(solid.fill == .solid(HexColor(hex: LargeTypeSettings.defaultSolidColorHex)!.color))
        let blue = LargeTypeStyle.background(material: .solid, colorHex: "#0A84FF")
        #expect(blue.fill == .solid(HexColor(hex: "#0A84FF")!.color))
    }

    @Test func automaticTextToneFollowsOnlyStrongBackgrounds() {
        #expect(LargeTypeStyle.textTone(customText: nil, backing: nil) == nil)
        #expect(LargeTypeStyle.textTone(customText: nil, backing: HexColor(hex: "#000000")) == .light)
        #expect(LargeTypeStyle.textTone(customText: nil, backing: HexColor(hex: "#FFCC00")) == .dark)
        #expect(LargeTypeStyle.textTone(customText: nil, backing: HexColor(hex: "#00000033")) == nil, "옅은 배경은 적응형")
        // 직접 고른 글자색은 그 밝기로 (밝은 색 → 밝은 글자)
        #expect(LargeTypeStyle.textTone(customText: HexColor(hex: "#FFFFFF"), backing: nil) == .light)
        #expect(LargeTypeStyle.textTone(customText: HexColor(hex: "#202020"), backing: HexColor(hex: "#000000")) == .dark)
    }

    @Test func solidDarkBackgroundGetsWhiteAutomaticText() {
        let settings = makeSettings()
        settings.backgroundMaterial = .solid
        let look = style(settings)
        #expect(look.textColor == .white)
        #expect(look.colorScheme == .dark)
    }

    @Test func customTextColorIsOpaqueAndSetsTheScheme() {
        let settings = makeSettings()
        settings.textColorHex = "#20202080"
        let look = style(settings)
        #expect(look.textColor == HexColor(hex: "#202020")?.color, "글자색은 불투명하게 그린다")
        #expect(look.colorScheme == .light, "어두운 글자면 유리를 라이트로")
    }

    // MARK: - 배경 방식과 토스트

    @Test func fillStyleCoversTheScreenButToastsOnlyWrap() {
        let settings = makeSettings()
        settings.backgroundStyle = .fill
        let shown = style(settings)
        #expect(shown.fillsScreen)
        #expect(!shown.dimsScreen)

        settings.font = .serif
        settings.textColorHex = "#FFCC00"
        let toast = style(settings, isToast: true)
        #expect(!toast.fillsScreen, "토스트는 배경 방식(화면 덮기)을 무시한다")
        #expect(!toast.dimsScreen, "토스트는 화면을 어둡게 덮지 않는다")
        #expect(toast.face == .system(.serif), "글꼴·색은 토스트도 설정대로")
        #expect(toast.textColor == HexColor(hex: "#FFCC00")?.color)
    }

    @Test func wrapToastNeverDimsTheScreen() {
        let toast = style(makeSettings(), isToast: true)
        #expect(!toast.dimsScreen)
        #expect(!toast.fillsScreen)
    }

    // MARK: - 글자 크기

    @Test func fontSizeShrinksWithTheLongestLine() {
        let screen = CGSize(width: 1440, height: 900)
        let short = LargeTypeStyle.fittingFontSize(for: "42", screenSize: screen)
        let long = LargeTypeStyle.fittingFontSize(for: String(repeating: "가", count: 40), screenSize: screen)
        #expect(short == screen.height * 0.32, "짧은 글자는 화면 높이의 32% 에서 멈춘다")
        #expect(long < short)
        #expect(long >= 28)
        #expect(LargeTypeStyle.fittingFontSize(for: "가\n" + String(repeating: "가", count: 40), screenSize: screen) == long, "여러 줄은 가장 긴 줄로")
    }

    // MARK: - 색 문자열

    @Test func hexColorParsesAndPrintsOpacity() {
        #expect(HexColor(hex: "#FF8000")?.alpha == 1)
        #expect(HexColor(hex: "#FF8000")?.hex == "#FF8000", "불투명하면 6자리")
        #expect(HexColor(hex: "ff800080")?.hex == "#FF800080")
        #expect(HexColor(hex: "#FF800080")?.alpha == 128.0 / 255)
        #expect(HexColor(hex: "#FFF") == nil)
        #expect(HexColor(hex: "#GG0000") == nil)
        #expect(HexColor(hex: "#FF0000ZZ") == nil)
        #expect(HexColor(rgb: RGB(r: 0, g: 0, b: 0), alpha: 2).alpha == 1)
        #expect(HexColor(rgb: RGB(r: 0, g: 0, b: 0), alpha: .nan).alpha == 1)
    }
}
