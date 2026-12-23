import Foundation
import Observation

/// 큰 글자(Large Type) 모양: 글꼴, 글자색, 배경(유리/단색)과 배경색, 정렬, 페이드 인 시간, 배경 방식(글자 감싸기/화면 채우기).
/// `largeType.*` 키로 UserDefaults 에 저장한다 (켜기/끄기는 `FeatureSettings.largeTypeEnabled`). 설정 창 모양 페이지의 "큰 글자" 섹션에서 편집한다.
/// 기본값은 예전 고정 모양 그대로: 둥근 시스템 글꼴, 가운데 정렬, 색조 없는 유리 판이 글자를 감싸고 화면은 옅게 어둡게, 페이드 인 0.12초.
/// ⌘L·액션 목록 "크게 보기", 워크플로 Large Type 출력, 알림 토스트(`LargeTypeController.show(_:autoDismiss:)`)가 모두 이 설정을 쓴다
/// (토스트는 배경 방식을 무시하고 늘 글자만 감싼다).
@MainActor
@Observable
final class LargeTypeSettings {
    static let shared = LargeTypeSettings()

    private let defaults: UserDefaults

    var font: LargeTypeFont {
        didSet { defaults.set(font.rawValue, forKey: Keys.font) }
    }
    /// 글꼴이 '사용자 지정' 일 때의 글꼴 가족(또는 PostScript) 이름. 없는 글꼴이면 둥근 시스템 글꼴로 보인다 (`LargeTypeStyle`).
    var customFontName: String {
        didSet { defaults.set(customFontName, forKey: Keys.customFontName) }
    }
    /// 글자색 "#RRGGBB". nil 이면 자동 (배경이 진하면 그 밝기에 맞춰, 아니면 유리 위 적응형 글자).
    var textColorHex: String? {
        didSet { store(textColorHex, forKey: Keys.textColor) }
    }
    var backgroundMaterial: LargeTypeBackgroundMaterial {
        didSet { defaults.set(backgroundMaterial.rawValue, forKey: Keys.backgroundMaterial) }
    }
    /// 배경색 "#RRGGBB" 또는 "#RRGGBBAA" (불투명도 포함). nil 이면 기본: 유리는 색조 없음, 단색은 `defaultSolidColorHex`.
    /// 유리에서는 색조가 되고 불투명도가 색조 강도다.
    var backgroundColorHex: String? {
        didSet { store(backgroundColorHex, forKey: Keys.backgroundColor) }
    }
    var alignment: LargeTypeAlignment {
        didSet { defaults.set(alignment.rawValue, forKey: Keys.alignment) }
    }
    /// 나타나는 시간(초). `fadeInRange` 밖의 값과 유한하지 않은 값은 범위 안으로 맞춰 저장한다.
    var fadeInDuration: Double {
        get { storedFadeInDuration }
        set {
            storedFadeInDuration = Self.clampedFadeIn(newValue)
            defaults.set(storedFadeInDuration, forKey: Keys.fadeInDuration)
        }
    }
    var backgroundStyle: LargeTypeBackgroundStyle {
        didSet { defaults.set(backgroundStyle.rawValue, forKey: Keys.backgroundStyle) }
    }

    private var storedFadeInDuration: Double

    nonisolated static let fadeInRange: ClosedRange<Double> = 0...0.5
    /// 예전 고정값
    nonisolated static let defaultFadeInDuration = 0.12
    /// 단색 배경의 기본색: 거의 검정, 불투명도 90%
    nonisolated static let defaultSolidColorHex = "#141414E6"

    private enum Keys {
        static let font = "largeType.font"
        static let customFontName = "largeType.customFontName"
        static let textColor = "largeType.textColor"
        static let backgroundMaterial = "largeType.backgroundMaterial"
        static let backgroundColor = "largeType.backgroundColor"
        static let alignment = "largeType.alignment"
        static let fadeInDuration = "largeType.fadeInDuration"
        static let backgroundStyle = "largeType.backgroundStyle"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        font = LargeTypeFont(rawValue: defaults.string(forKey: Keys.font) ?? "") ?? .rounded
        customFontName = defaults.string(forKey: Keys.customFontName) ?? ""
        textColorHex = defaults.string(forKey: Keys.textColor)
        backgroundMaterial = LargeTypeBackgroundMaterial(rawValue: defaults.string(forKey: Keys.backgroundMaterial) ?? "") ?? .glass
        backgroundColorHex = defaults.string(forKey: Keys.backgroundColor)
        alignment = LargeTypeAlignment(rawValue: defaults.string(forKey: Keys.alignment) ?? "") ?? .center
        storedFadeInDuration = Self.clampedFadeIn(defaults.object(forKey: Keys.fadeInDuration) as? Double ?? Self.defaultFadeInDuration)
        backgroundStyle = LargeTypeBackgroundStyle(rawValue: defaults.string(forKey: Keys.backgroundStyle) ?? "") ?? .wrap
    }

    /// 모든 값을 기본(예전 고정 모양)으로
    func restoreDefaults() {
        font = .rounded
        customFontName = ""
        textColorHex = nil
        backgroundMaterial = .glass
        backgroundColorHex = nil
        alignment = .center
        fadeInDuration = Self.defaultFadeInDuration
        backgroundStyle = .wrap
    }

    /// 페이드 인 시간을 범위 안으로. NaN·무한대는 기본값.
    nonisolated static func clampedFadeIn(_ value: Double) -> Double {
        guard value.isFinite else { return defaultFadeInDuration }
        return min(max(value, fadeInRange.lowerBound), fadeInRange.upperBound)
    }

    /// nil 이면 키를 지운다 (기본값으로 돌아간다)
    private func store(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// 큰 글자 글꼴. 시스템 글꼴의 네 가지 모양과 사용자 지정(설치된 글꼴 이름).
enum LargeTypeFont: String, CaseIterable, Sendable {
    case system
    case rounded
    case monospaced
    case serif
    case custom

    var title: String {
        switch self {
        case .system: return "시스템"
        case .rounded: return "둥근"
        case .monospaced: return "고정폭"
        case .serif: return "명조"
        case .custom: return "사용자 지정"
        }
    }
}

/// 여러 줄 글자의 정렬 (화면 채우기에서는 글자 묶음의 가로 자리도)
enum LargeTypeAlignment: String, CaseIterable, Sendable {
    case leading
    case center
    case trailing

    var title: String {
        switch self {
        case .leading: return "왼쪽"
        case .center: return "가운데"
        case .trailing: return "오른쪽"
        }
    }
}

/// 배경 재료: Liquid Glass 판(배경색은 색조) 또는 단색
enum LargeTypeBackgroundMaterial: String, CaseIterable, Sendable {
    case glass
    case solid

    var title: String { self == .glass ? "유리" : "단색" }
}

/// 배경 방식: 글자 둘레만 감싸는 판(기본, 화면은 옅게 어둡게) 또는 화면 전체를 배경으로 채우기
enum LargeTypeBackgroundStyle: String, CaseIterable, Sendable {
    case wrap
    case fill

    var title: String { self == .wrap ? "글자 감싸기" : "화면 채우기" }
}
