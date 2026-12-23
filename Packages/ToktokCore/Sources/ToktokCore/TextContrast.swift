import Foundation

/// 런처 패널 글자의 밝기. 톤이 정해지면 유리 위 글자는 그 톤의 고정색으로 그린다
/// (배경을 샘플링해 섞는 vibrancy 를 쓰지 않는다: 맑은 유리에서 회색으로 묻힌다).
/// 톤이 없으면(nil) 적응형: Liquid Glass 가 뒤 배경 밝기에 맞춰 글자를 밝게/어둡게 바꾼다 (vibrancy).
public enum TextTone: String, Sendable {
    /// 밝은 글자 (흰색). 그 아래 어둡기 층과 글자 그림자는 검정.
    case light
    /// 어두운 글자 (검정에 가까운 색). 그 아래 층과 그림자는 흰색.
    case dark
}

/// 설정 "모양" 의 글자 대비 선택
public enum TextContrastPreference: String, CaseIterable, Sendable {
    /// 유리 스타일·색조 밝기·시스템 다크/라이트로 정한다 (`TextContrast.resolve`)
    case automatic
    case light
    case dark
}

/// 패널 유리 조건에서 글자 톤을 정하는 규칙. 값 입력 → 값 출력.
public enum TextContrast {
    /// 색조 강도가 이 이상이면 판의 밝기를 색조가 정하므로 색조 밝기로 글자 톤을 고른다. 그보다 약하면 색조를 무시한다.
    public static let strongTintStrength = 0.45
    /// 진한 색조의 상대 휘도가 이보다 낮으면 밝은 글자. WCAG 대비 교차점(약 0.18)보다 높게 잡아
    /// 파랑·빨강·보라처럼 채도 높은 어두운 색조에는 흰 글자, 노랑·주황·초록·하늘색에는 어두운 글자가 되게 한다.
    public static let tintLuminanceCutoff = 0.3

    /// 글자 톤. nil 이면 적응형 (Liquid Glass 가 뒤 배경에 맞춰 고른다).
    /// - 직접 고른 톤이 있으면 그대로.
    /// - 자동: 진한 색조 → 색조 밝기, 맑은 유리 → 밝은 글자 (Apple Liquid Glass 지침: 맑은 유리 위 내용은 밝고 굵게,
    ///   아래에 어둡게 하는 층), 일반 유리 + 다크 모드 → 밝은 글자, 일반 유리 + 라이트 모드 → 적응형.
    ///   라이트 모드의 일반 유리는 어두운 배경 위에서 충분히 밝아지지 않아 어두운 고정 글자가 묻힌다 (실측).
    ///   다크 모드의 일반 유리는 흰 배경 위에서도 충분히 어두워 밝은 고정 글자가 읽힌다.
    /// - Parameters:
    ///   - tintLuminance: 색조의 상대 휘도. 색조가 없으면 nil.
    ///   - tintStrength: 색조 강도 0…1
    public static func resolve(
        preference: TextContrastPreference,
        isClearGlass: Bool,
        tintLuminance: Double?,
        tintStrength: Double,
        systemIsDark: Bool
    ) -> TextTone? {
        switch preference {
        case .light:
            return .light
        case .dark:
            return .dark
        case .automatic:
            if let tintLuminance, tintStrength >= strongTintStrength {
                return tintLuminance < tintLuminanceCutoff ? .light : .dark
            }
            if isClearGlass { return .light }
            return systemIsDark ? .light : nil
        }
    }

    /// sRGB 성분(0…1)의 상대 휘도 (WCAG 2: 감마 역변환 후 가중합, 0…1)
    public static func relativeLuminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// 두 상대 휘도의 대비비 (1…21, 순서 무관)
    public static func contrastRatio(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
