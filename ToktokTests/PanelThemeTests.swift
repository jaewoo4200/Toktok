import Foundation
import SwiftUI
import Testing
import ToktokCore
@testable import Toktok

/// 설정 "모양" 의 테마 슬롯: 라이트(공용, 예전 `ui.*` 키)와 다크(`appearance.darkTheme`), 처음 켤 때 복사, 시스템 모양에 따른 전환,
/// 슬롯별 유리 스타일 바꾸기·기본값 복원, 저장 형식(JSON). 실제 설정은 건드리지 않는다 (메모리 UserDefaults).
@Suite("PanelTheme")
@MainActor
final class PanelThemeTests {
    private var suites: [TestSupport.TestDefaults] = []

    deinit {
        for suite in suites { suite.cleanup() }
    }

    private func makeSuite() -> TestSupport.TestDefaults {
        let suite = TestSupport.makeDefaults("theme")
        suites.append(suite)
        return suite
    }

    /// `suite` 를 넘기면 같은 도메인으로 새 설정을 만든다 (저장 → 다음 실행 흉내)
    private func makeStore(_ preset: [String: Any] = [:], suite: TestSupport.TestDefaults? = nil) -> SettingsStore {
        let suite = suite ?? makeSuite()
        for (key, value) in preset { suite.defaults.set(value, forKey: key) }
        return SettingsStore(defaults: suite.defaults)
    }

    // MARK: - 기본값과 슬롯 고르기

    @Test func separateDarkThemeIsOffAndTheDarkSlotFollowsLight() {
        let store = makeStore()
        #expect(store.separateDarkTheme == false)
        #expect(store.storedDarkTheme == nil)
        #expect(store.lightTheme == .standard)
        #expect(store.theme(for: .dark) == store.lightTheme)
    }

    @Test(arguments: [
        (false, false, PanelThemeSlot.light),
        (false, true, .light),
        (true, false, .light),
        (true, true, .dark),
    ] as [(Bool, Bool, PanelThemeSlot)])
    func activeSlotNeedsBothSeparateThemeAndDarkMode(separate: Bool, systemIsDark: Bool, slot: PanelThemeSlot) {
        #expect(PanelThemeSlot.active(separateDarkTheme: separate, systemIsDark: systemIsDark) == slot)
    }

    @Test func editingTargetPreviewsTheChosenSlotInItsOwnScheme() {
        let single = PanelThemeSlot.editingTarget(separateDarkTheme: false, selected: .dark, systemScheme: .dark)
        #expect(single.slot == .light, "한 벌이면 라이트(공용) 슬롯만 고친다")
        #expect(single.previewScheme == .dark, "한 벌이면 지금 시스템 모양으로 미리 본다")
        let dark = PanelThemeSlot.editingTarget(separateDarkTheme: true, selected: .dark, systemScheme: .light)
        #expect(dark.slot == .dark)
        #expect(dark.previewScheme == .dark)
        let light = PanelThemeSlot.editingTarget(separateDarkTheme: true, selected: .light, systemScheme: .dark)
        #expect(light.slot == .light)
        #expect(light.previewScheme == .light)
    }

    // MARK: - 처음 켤 때 복사, 저장

    @Test func firstEnablingCopiesTheLightThemeIntoTheDarkSlot() throws {
        let suite = makeSuite()
        let store = makeStore(
            ["ui.glassStyle": "clear", "ui.glassTintStrength": 0.6, "ui.glassTintHex": "#FFCC00", "ui.textContrast": "dark"],
            suite: suite
        )
        let light = store.lightTheme
        store.separateDarkTheme = true
        #expect(store.storedDarkTheme == light)
        #expect(suite.defaults.object(forKey: "appearance.separateDarkTheme") as? Bool == true)
        let data = try #require(suite.defaults.data(forKey: "appearance.darkTheme"))
        #expect(try JSONDecoder().decode(PanelTheme.self, from: data) == light)

        // 다음 실행: 두 슬롯이 같은 값으로 이어진다
        let reloaded = makeStore(suite: suite)
        #expect(reloaded.separateDarkTheme)
        #expect(reloaded.theme(for: .dark) == light)
        #expect(reloaded.lightTheme == light)
    }

    @Test func reEnablingKeepsTheEditedDarkSlot() {
        let store = makeStore()
        store.separateDarkTheme = true
        store.updateTheme(for: .dark) { $0.setting(\.glassStyle, to: .clear) }
        store.separateDarkTheme = false
        store.glassTintStrength = 0.4
        store.separateDarkTheme = true
        #expect(store.theme(for: .dark).glassStyle == .clear, "전에 고친 다크 슬롯을 그대로 쓴다")
        #expect(store.theme(for: .dark).glassTintStrength == 0, "라이트에서 고친 값을 다시 복사하지 않는다")
    }

    @Test func editingOneSlotLeavesTheOtherAlone() {
        let suite = makeSuite()
        let store = makeStore(suite: suite)
        store.separateDarkTheme = true
        store.updateTheme(for: .dark) { $0.setting(\.glassDimming, to: 0.3).setting(\.textContrast, to: .light) }
        #expect(store.theme(for: .dark).glassDimming == 0.3)
        #expect(store.theme(for: .dark).textContrast == .light)
        #expect(store.glassDimming == 0)
        #expect(suite.defaults.object(forKey: "ui.glassDimming") == nil, "다크 슬롯을 고쳐도 ui.* 키는 쓰지 않는다")
        #expect(suite.defaults.object(forKey: "ui.textContrast") == nil)

        store.updateTheme(for: .light) { $0.setting(\.glassTintStrength, to: 0.5) }
        #expect(store.glassTintStrength == 0.5)
        #expect(suite.defaults.object(forKey: "ui.glassTintStrength") as? Double == 0.5)
        #expect(store.theme(for: .dark).glassTintStrength == 0)
    }

    @Test func lightSlotKeepsTheOldKeyNamesAndWritesOnlyChangedValues() {
        let suite = makeSuite()
        let store = makeStore(suite: suite)
        store.setTheme(PanelTheme.standard.setting(\.glassStyle, to: .clear).setting(\.textShadow, to: true), for: .light)
        #expect(suite.defaults.string(forKey: "ui.glassStyle") == "clear")
        #expect(suite.defaults.object(forKey: "ui.textShadow") as? Bool == true)
        #expect(suite.defaults.object(forKey: "ui.glassTintHex") == nil, "바뀌지 않은 값은 쓰지 않는다")
        #expect(suite.defaults.object(forKey: "appearance.darkTheme") == nil)
    }

    @Test func storedPartialDarkThemeIsReadWithDefaults() {
        let suite = makeSuite()
        suite.defaults.set(Data(#"{"glassStyle":"clear","glassDimming":0.2}"#.utf8), forKey: "appearance.darkTheme")
        suite.defaults.set(true, forKey: "appearance.separateDarkTheme")
        let store = makeStore(suite: suite)
        let dark = store.theme(for: .dark)
        #expect(dark.glassStyle == .clear)
        #expect(dark.glassDimming == 0.2)
        #expect(dark.textContrast == .automatic)
        #expect(dark.glassTintHex == PanelTheme.defaultGlassTintHex)
        #expect(store.lightTheme == .standard)
    }

    // MARK: - 런처 모양

    @Test func panelUsesTheDarkSlotOnlyInDarkModeWhenSeparate() {
        let store = makeStore()
        store.separateDarkTheme = true
        store.selectGlassStyle(.clear, slot: .dark)

        let dark = PanelGlassAppearance(settings: store, systemScheme: .dark)
        #expect(dark.style == .clear)
        #expect(dark.dimming == SettingsStore.clearGlassDimming)
        #expect(dark.text.shadow)

        let light = PanelGlassAppearance(settings: store, systemScheme: .light)
        #expect(light.style == .regular)
        #expect(light.dimming == 0)

        // 끄면 다크 모드에서도 라이트(공용) 슬롯
        store.separateDarkTheme = false
        #expect(PanelGlassAppearance(settings: store, systemScheme: .dark).style == .regular)
    }

    @Test func themeInitMatchesTheSettingsInit() {
        let store = makeStore(["ui.glassTintStrength": 0.8, "ui.glassTintHex": "#FFCC00"])
        for scheme in [ColorScheme.light, .dark] {
            #expect(PanelGlassAppearance(theme: store.lightTheme, systemScheme: scheme) == PanelGlassAppearance(settings: store, systemScheme: scheme))
        }
    }

    // MARK: - 슬롯별 유리 스타일·기본값 복원

    @Test func eachSlotRemembersItsOwnClearAdjustment() {
        let store = makeStore(["ui.glassDimming": 0.1])
        store.separateDarkTheme = true // 다크 = 라이트 복사 (어둡기 0.1)
        store.selectGlassStyle(.clear, slot: .dark)
        store.selectGlassStyle(.clear, slot: .light)
        store.updateTheme(for: .light) { $0.setting(\.glassDimming, to: 0.45) } // 라이트만 손댐
        store.selectGlassStyle(.regular, slot: .dark)
        store.selectGlassStyle(.regular, slot: .light)
        #expect(store.theme(for: .dark).glassDimming == 0.1, "손대지 않은 다크는 올리기 전 값으로")
        #expect(store.theme(for: .dark).textShadow == false)
        #expect(store.glassDimming == 0.45, "손댄 라이트는 그대로")
        #expect(store.textShadow == true)
    }

    @Test func restoringDefaultsTouchesOnlyTheChosenSlot() {
        let store = makeStore()
        store.separateDarkTheme = true
        store.selectGlassStyle(.clear, slot: .dark)
        store.selectGlassStyle(.clear, slot: .light)
        store.restoreDefaultAppearance(slot: .dark)
        #expect(store.theme(for: .dark) == .standard)
        #expect(store.glassStyle == .clear)
        store.restoreDefaultAppearance()
        #expect(store.lightTheme == .standard)
    }

    @Test func selectingGlassStyleIsAPureFunctionOfTheTheme() {
        let start = PanelTheme.standard.setting(\.glassDimming, to: 0.2)
        let clear = start.selectingGlassStyle(.clear, after: nil)
        #expect(clear.theme.glassStyle == .clear)
        #expect(clear.theme.glassDimming == PanelTheme.clearGlassDimming)
        #expect(clear.theme.textShadow)
        #expect(clear.adjustment == ClearGlassAdjustment(before: .init(dimming: 0.2, shadow: false), after: .init(dimming: 0.35, shadow: true)))
        #expect(start.glassStyle == .regular, "원래 값은 바뀌지 않는다")

        let back = clear.theme.selectingGlassStyle(.regular, after: clear.adjustment)
        #expect(back.theme == start)
        #expect(back.adjustment == nil)
    }

    // MARK: - 저장 형식

    @Test func themeRoundTripsThroughJSONWithRawValueStrings() throws {
        let theme = PanelTheme(glassStyle: .clear, glassTintHex: "#FFCC00", glassTintStrength: 0.7, glassDimming: 0.4, textContrast: .dark, textShadow: true)
        let data = try JSONEncoder().encode(theme)
        #expect(try JSONDecoder().decode(PanelTheme.self, from: data) == theme)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["glassStyle"] as? String == "clear")
        #expect(object["textContrast"] as? String == "dark")
    }

    @Test func decodingFillsUnknownValuesAndClamps() throws {
        let json = #"{"glassStyle":"frosted","glassTintHex":"zz","glassTintStrength":3,"glassDimming":-1,"textShadow":true}"#
        let theme = try JSONDecoder().decode(PanelTheme.self, from: Data(json.utf8))
        #expect(theme.glassStyle == .regular)
        #expect(theme.glassTintHex == PanelTheme.defaultGlassTintHex)
        #expect(theme.glassTintStrength == 1)
        #expect(theme.glassDimming == 0)
        #expect(theme.textContrast == .automatic)
        #expect(theme.textShadow == true)
    }

    @Test func clampedKeepsValuesInRange() {
        let wild = PanelTheme.standard.setting(\.glassTintStrength, to: .nan).setting(\.glassDimming, to: 0.9)
        #expect(wild.clamped.glassTintStrength == 0)
        #expect(wild.clamped.glassDimming == 0.5)
    }
}
