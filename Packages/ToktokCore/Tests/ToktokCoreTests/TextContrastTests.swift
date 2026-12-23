import Foundation
import Testing
@testable import ToktokCore

@Suite("TextContrast")
struct TextContrastTests {
    private func resolve(
        _ preference: TextContrastPreference = .automatic,
        clear: Bool = false,
        tint: (luminance: Double, strength: Double)? = nil,
        dark: Bool = false
    ) -> TextTone? {
        TextContrast.resolve(
            preference: preference,
            isClearGlass: clear,
            tintLuminance: tint?.luminance,
            tintStrength: tint?.strength ?? 0,
            systemIsDark: dark
        )
    }

    // MARK: 직접 고름

    @Test(arguments: [false, true])
    func explicitPreferenceWinsOverEverything(clear: Bool) {
        // 진한 노랑 색조·다크 모드여도 고른 톤 그대로
        #expect(resolve(.light, clear: clear, tint: (0.8, 1), dark: false) == .light)
        #expect(resolve(.dark, clear: clear, tint: (0.05, 1), dark: true) == .dark)
    }

    // MARK: 자동

    @Test func regularGlassIsLightInDarkModeAndAdaptiveInLightMode() {
        #expect(resolve(dark: true) == .light)
        #expect(resolve(dark: false) == nil)
    }

    @Test(arguments: [false, true])
    func clearGlassUsesLightTextInBothAppearances(dark: Bool) {
        #expect(resolve(clear: true, dark: dark) == .light)
    }

    @Test func explicitDarkTextIsFixedEvenOnRegularGlassInLightMode() {
        #expect(resolve(.dark, dark: false) == .dark)
    }

    @Test func strongDarkTintGivesLightTextEvenInLightMode() {
        #expect(resolve(tint: (0.1, 0.6), dark: false) == .light)
    }

    @Test func strongLightTintGivesDarkTextEvenOnClearGlassInDarkMode() {
        #expect(resolve(clear: true, tint: (0.8, 0.6), dark: true) == .dark)
    }

    @Test func weakTintIsIgnored() {
        // 강도가 기준보다 약하면 색조 밝기와 상관없이 유리 스타일·시스템 모양
        #expect(resolve(tint: (0.9, TextContrast.strongTintStrength - 0.01), dark: true) == .light)
        #expect(resolve(clear: true, tint: (0.9, 0.2), dark: false) == .light)
        #expect(resolve(tint: (0.9, TextContrast.strongTintStrength), dark: true) == .dark)
    }

    /// 대표 색조가 어느 쪽 글자가 되는지 (기준 0.3)
    @Test(arguments: [
        ("#0A84FF", TextTone.light),  // 파랑
        ("#FF3B30", .light),  // 빨강
        ("#AF52DE", .light),  // 보라
        ("#1C1C1E", .light),  // 거의 검정
        ("#FF9500", .dark),  // 주황
        ("#34C759", .dark),  // 초록
        ("#5AC8FA", .dark),  // 하늘
        ("#FFCC00", .dark),  // 노랑
        ("#F2F2F7", .dark),  // 거의 흰색
    ])
    func representativeTints(hex: String, expected: TextTone) {
        let value = UInt32(hex.dropFirst(), radix: 16)!
        let luminance = TextContrast.relativeLuminance(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
        #expect(resolve(tint: (luminance, 1), dark: false) == expected)
    }

    // MARK: 휘도·대비비

    @Test func luminanceOfPrimaries() {
        #expect(TextContrast.relativeLuminance(red: 1, green: 1, blue: 1) == 1)
        #expect(TextContrast.relativeLuminance(red: 0, green: 0, blue: 0) == 0)
        #expect(abs(TextContrast.relativeLuminance(red: 0, green: 1, blue: 0) - 0.7152) < 1e-9)
        // sRGB 50% 회색 ≈ 0.214
        #expect(abs(TextContrast.relativeLuminance(red: 0.5, green: 0.5, blue: 0.5) - 0.214) < 0.001)
    }

    @Test func contrastRatioBounds() {
        #expect(TextContrast.contrastRatio(1, 0) == 21)
        #expect(TextContrast.contrastRatio(0, 1) == 21)
        #expect(TextContrast.contrastRatio(0.3, 0.3) == 1)
    }
}
