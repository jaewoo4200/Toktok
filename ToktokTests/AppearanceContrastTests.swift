import Foundation
import SwiftUI
import Testing
import ToktokCore
@testable import Toktok

/// 설정 "모양" 의 글자 대비·그림자, 맑음 유리 기본값, 설정 → 패널 모양(`PanelGlassAppearance`) 매핑
@Suite("AppearanceContrast")
@MainActor
final class AppearanceContrastTests {
    /// 이 테스트가 만든 UserDefaults 도메인. 테스트가 끝나면(인스턴스 해제) 값과 plist 파일을 지운다.
    private var suites: [TestSupport.TestDefaults] = []

    deinit {
        for suite in suites { suite.cleanup() }
    }

    private func makeSuite() -> TestSupport.TestDefaults {
        let suite = TestSupport.makeDefaults("appearance")
        suites.append(suite)
        return suite
    }

    /// `suite` 를 넘기면 같은 도메인으로 새 설정을 만든다 (저장 → 다음 실행 흉내)
    private func makeStore(_ preset: [String: Any] = [:], suite: TestSupport.TestDefaults? = nil) -> SettingsStore {
        let suite = suite ?? makeSuite()
        for (key, value) in preset { suite.defaults.set(value, forKey: key) }
        return SettingsStore(defaults: suite.defaults)
    }

    // MARK: - 저장값과 기본값

    @Test func regularGlassDefaultsAreUnchanged() {
        let store = makeStore()
        #expect(store.glassStyle == .regular)
        #expect(store.glassDimming == 0)
        #expect(store.textContrast == .automatic)
        #expect(store.textShadow == false)
    }

    @Test func storedClearStyleWithoutDimmingGetsClearDefaults() {
        // 예전 버전에서 맑음만 고르고 어둡기·그림자를 건드리지 않은 경우
        let store = makeStore(["ui.glassStyle": "clear"])
        #expect(store.glassDimming == SettingsStore.clearGlassDimming)
        #expect(store.textShadow == true)
    }

    @Test func storedValuesWinOverClearDefaults() {
        let store = makeStore(["ui.glassStyle": "clear", "ui.glassDimming": 0.1, "ui.textShadow": false])
        #expect(store.glassDimming == 0.1)
        #expect(store.textShadow == false)
    }

    @Test func contrastSettingsPersist() {
        let suite = makeSuite()
        let first = makeStore(suite: suite)
        first.textContrast = .dark
        first.textShadow = true
        let second = makeStore(suite: suite)
        #expect(second.textContrast == .dark)
        #expect(second.textShadow == true)
    }

    // MARK: - 유리 스타일 바꾸기

    @Test func selectingClearRaisesDimmingAndEnablesShadow() {
        let store = makeStore()
        store.selectGlassStyle(.clear)
        #expect(store.glassStyle == .clear)
        #expect(store.glassDimming == SettingsStore.clearGlassDimming)
        #expect(store.textShadow == true)
    }

    @Test func selectingClearKeepsHigherDimming() {
        let store = makeStore(["ui.glassDimming": 0.4])
        store.selectGlassStyle(.clear)
        #expect(store.glassDimming == 0.4)
    }

    @Test func returningToRegularRestoresUntouchedValues() {
        let store = makeStore(["ui.glassDimming": 0.1])
        store.selectGlassStyle(.clear)
        store.selectGlassStyle(.regular)
        #expect(store.glassStyle == .regular)
        #expect(store.glassDimming == 0.1)
        #expect(store.textShadow == false)
    }

    @Test func returningToRegularKeepsUserAdjustments() {
        let store = makeStore()
        store.selectGlassStyle(.clear)
        store.glassDimming = 0.3
        store.selectGlassStyle(.regular)
        #expect(store.glassDimming == 0.3)
        #expect(store.textShadow == true)
    }

    @Test func restoreDefaultAppearanceResetsContrastAndShadow() {
        let store = makeStore()
        store.selectGlassStyle(.clear)
        store.textContrast = .light
        store.restoreDefaultAppearance()
        #expect(store.glassStyle == .regular)
        #expect(store.glassDimming == 0)
        #expect(store.textContrast == .automatic)
        #expect(store.textShadow == false)
    }

    // MARK: - 패널 모양

    @Test(arguments: [ColorScheme.light, .dark])
    func regularAutomaticKeepsSystemScheme(system: ColorScheme) {
        let appearance = PanelGlassAppearance(settings: makeStore(), systemScheme: system)
        // 다크 모드는 밝은 고정 글자, 라이트 모드는 적응형 (유리가 뒤 배경에 맞춰 글자를 뒤집는다)
        #expect(appearance.text.tone == (system == .dark ? .light : nil))
        // 일반 유리 + 자동은 예전처럼 시스템 모양 그대로
        #expect(appearance.colorScheme == system)
        #expect(appearance.tint == nil)
    }

    @Test func adaptiveTextNeverDrawsShadowAndUsesSystemLabelColors() {
        let store = makeStore(["ui.textShadow": true])
        let appearance = PanelGlassAppearance(settings: store, systemScheme: .light)
        #expect(appearance.text.tone == nil)
        #expect(appearance.text.shadow)
        #expect(appearance.text.drawsShadow == false)
        #expect(appearance.text.nsShadow == nil)
        #expect(appearance.text.nsPrimary == .labelColor)
        #expect(appearance.text.backing == nil)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func clearAutomaticUsesLightTextOverBlackDimming(system: ColorScheme) {
        let store = makeStore()
        store.selectGlassStyle(.clear)
        let appearance = PanelGlassAppearance(settings: store, systemScheme: system)
        #expect(appearance.text.tone == .light)
        #expect(appearance.text.shadow)
        #expect(appearance.colorScheme == .dark)
        #expect(appearance.text.backing == .black)
        #expect(appearance.dimming == SettingsStore.clearGlassDimming)
    }

    @Test func manualDarkTextOnClearGlassUsesWhiteLayer() {
        let store = makeStore()
        store.selectGlassStyle(.clear)
        store.textContrast = .dark
        let appearance = PanelGlassAppearance(settings: store, systemScheme: .dark)
        #expect(appearance.text.tone == .dark)
        #expect(appearance.colorScheme == .light)
        #expect(appearance.text.backing == .white)
    }

    @Test func strongTintDecidesToneByItsLuminance() {
        let store = makeStore(["ui.glassTintStrength": 0.8, "ui.glassTintHex": "#FFCC00"])
        #expect(PanelGlassAppearance(settings: store, systemScheme: .dark).text.tone == .dark)
        store.glassTintHex = "#0A84FF"
        #expect(PanelGlassAppearance(settings: store, systemScheme: .light).text.tone == .light)
    }

    @Test func weakTintKeepsSystemTone() {
        let store = makeStore(["ui.glassTintStrength": 0.2, "ui.glassTintHex": "#FFCC00"])
        let appearance = PanelGlassAppearance(settings: store, systemScheme: .dark)
        #expect(appearance.tint != nil)
        #expect(appearance.text.tone == .light)
    }

    @Test func paletteOpacitiesStayWithinReadableRange() {
        // 부제·배지·힌트는 주 글자색의 0.7~0.8 (회색으로 묻히지 않게)
        #expect((0.7...0.8).contains(Theme.secondaryTextOpacity))
        #expect((0.7...0.8).contains(Theme.tertiaryTextOpacity))
        #expect(LauncherTextPalette(tone: .light, shadow: false).nsShadow == nil)
        #expect(LauncherTextPalette(tone: .dark, shadow: true).drawsShadow)
        #expect(LauncherTextPalette(tone: .light, shadow: true).nsShadow != nil)
    }
}
