import Foundation
import Observation
import ToktokCore

/// 스니펫 확장 세부 설정 (백로그 clipboard-snippets-ui-14·15·16). FeatureSettings 의 스니펫 키(켜기·키워드·접두 문자·제외 앱·복원 켜기)와 같은
/// UserDefaults 에 "snippets." 접두로 따로 저장한다. 설정 창 스니펫 페이지(SnippetSettingsView)에서 편집한다.
///
/// - `midStringMode`: 문장 중간 확장 (Alfred 고급 설정 "expand regardless of position" 대응). 기본 `.automatic`.
/// - `keyEventDelayMilliseconds`: 자동 확장의 ⌫ 묶음과 ⌘V 사이에 쉬는 시간 (느린 앱용). 기본 0 = 쉬지 않음.
///   쉬는 동안 사용자가 친 키는 그대로 앞 앱에 들어가므로 지운 자리와 붙여넣는 자리 사이에 끼어들 수 있다 (설정 도움말에 적는다).
/// - `clipboardRestoreDelay`: 스니펫을 붙여넣은 뒤 원래 클립보드를 되돌리기까지의 초 (자동 확장·런처 ↩ 공통). 기본 1.
/// - `expansionSound`: 자동 확장 뒤 낼 macOS 시스템 소리 이름 (`SnippetSound.systemNames`). 빈 문자열이면 끔 (기본).
///
/// 저장된 값이 고를 수 있는 값이 아니면(손으로 고친 defaults 등) 기본값으로 읽는다.
@MainActor
@Observable
final class SnippetSettings {
    static let shared = SnippetSettings()

    private let defaults: UserDefaults

    var midStringMode: SnippetMidStringMode {
        didSet { defaults.set(midStringMode.rawValue, forKey: Keys.midStringExpansion) }
    }
    var keyEventDelayMilliseconds: Int {
        didSet { defaults.set(keyEventDelayMilliseconds, forKey: Keys.keyEventDelayMilliseconds) }
    }
    var clipboardRestoreDelay: Double {
        didSet { defaults.set(clipboardRestoreDelay, forKey: Keys.clipboardRestoreDelay) }
    }
    var expansionSound: String {
        didSet { defaults.set(expansionSound, forKey: Keys.expansionSound) }
    }

    enum Defaults {
        static let midStringMode: SnippetMidStringMode = .automatic
        static let keyEventDelayMilliseconds = 0
        static let clipboardRestoreDelay: Double = 1
        static let expansionSound = ""
    }

    /// 설정 창에서 고를 수 있는 값
    static let keyEventDelayChoices = [0, 50, 100, 200]
    static let clipboardRestoreDelayChoices: [Double] = [0.5, 1, 2]

    enum Keys {
        static let midStringExpansion = "snippets.midStringExpansion"
        static let keyEventDelayMilliseconds = "snippets.keyEventDelayMilliseconds"
        static let clipboardRestoreDelay = "snippets.clipboardRestoreDelay"
        static let expansionSound = "snippets.expansionSound"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        midStringMode = defaults.string(forKey: Keys.midStringExpansion).flatMap(SnippetMidStringMode.init(rawValue:)) ?? Defaults.midStringMode
        keyEventDelayMilliseconds = Self.choice(
            (defaults.object(forKey: Keys.keyEventDelayMilliseconds) as? NSNumber)?.intValue,
            in: Self.keyEventDelayChoices, fallback: Defaults.keyEventDelayMilliseconds
        )
        clipboardRestoreDelay = Self.choice(
            (defaults.object(forKey: Keys.clipboardRestoreDelay) as? NSNumber)?.doubleValue,
            in: Self.clipboardRestoreDelayChoices, fallback: Defaults.clipboardRestoreDelay
        )
        let sound = defaults.string(forKey: Keys.expansionSound) ?? Defaults.expansionSound
        expansionSound = sound.isEmpty || SnippetSound.systemNames.contains(sound) ? sound : Defaults.expansionSound
    }

    /// ⌫ 묶음과 ⌘V 사이에 쉴 시간 (0 이면 쉬지 않는다)
    var keyEventDelay: Duration { .milliseconds(max(0, keyEventDelayMilliseconds)) }

    /// 붙여넣은 뒤 원래 클립보드를 되돌리기까지의 시간
    var clipboardRestoreDuration: Duration { .milliseconds(Int((clipboardRestoreDelay * 1000).rounded())) }

    /// 자동 확장 뒤 낼 소리 이름 (끔이면 nil)
    var expansionSoundName: String? { expansionSound.isEmpty ? nil : expansionSound }

    private static func choice<Value: Equatable>(_ stored: Value?, in choices: [Value], fallback: Value) -> Value {
        guard let stored, choices.contains(stored) else { return fallback }
        return stored
    }
}
