import Foundation
import Observation
import ToktokCore

/// 시스템 명령 하나의 사용자 설정 (SPEC F-11, Alfred 의 명령별 키워드·확인 설정 대응)
struct SystemCommandOptions: Codable, Equatable, Sendable {
    /// 끄면 이름으로 찾아지지 않는다
    var isEnabled = true
    /// 기본 이름 대신 이 명령을 찾을 말 (nil 이면 기본 이름). 예: 화면 잠금을 ["화면 잠금"] 으로, 화면 보호기를 ["화면 보호기", "lock"] 으로.
    var keywords: [String]?
    /// 실행 전 확인 창. nil 이면 명령의 기본값 (`SystemCommand.needsConfirmation`)
    var confirm: Bool?

    static let `default` = SystemCommandOptions()
}

/// 시스템 명령의 추가 설정: 앱 가리기·강제 종료 키워드, 추출 범위·제외 목록, 명령별 켜기·키워드 바꾸기·확인 창.
/// SettingsStore·FeatureSettings 와 같은 UserDefaults 에 "system." 접두로 저장한다. 설정 창 "기능 > 시스템 명령" 에서 편집한다
/// (`FeatureSettingsOptions.swift`). quit·eject·vol 키워드와 시스템 명령 전체 켜기는 FeatureSettings 에 있다.
@MainActor
@Observable
final class SystemCommandSettings {
    static let shared = SystemCommandSettings()

    private let defaults: UserDefaults

    /// `hide [앱]`: 실행 중인 앱 목록 → ↩ 가리기, ⌥↩ 다른 앱 모두 가리기
    var hideKeyword: String { didSet { defaults.set(hideKeyword, forKey: Keys.hideKeyword) } }
    /// `forcequit [앱]`: 실행 중인 앱 목록 → ↩ 강제 종료
    var forceQuitKeyword: String { didSet { defaults.set(forceQuitKeyword, forKey: Keys.forceQuitKeyword) } }
    /// `eject` 가 보여줄 볼륨 범위
    var ejectScope: EjectScope { didSet { defaults.set(ejectScope.rawValue, forKey: Keys.ejectScope) } }
    /// 추출 목록에서 뺄 볼륨 이름 패턴 (셸 와일드카드: `*`, `?`, `[Bb]ackup`)
    var ejectExclusions: [String] { didSet { defaults.set(ejectExclusions, forKey: Keys.ejectExclusions) } }
    /// 명령별 설정 (SystemCommand.rawValue → 설정). 기본값과 같은 명령은 넣지 않는다.
    private(set) var commandOptions: [String: SystemCommandOptions] {
        didSet {
            if let data = try? JSONEncoder().encode(commandOptions) { defaults.set(data, forKey: Keys.commandOptions) }
        }
    }

    enum Defaults {
        static let hideKeyword = "hide"
        static let forceQuitKeyword = "forcequit"
    }

    private enum Keys {
        static let hideKeyword = "system.hideKeyword"
        static let forceQuitKeyword = "system.forceQuitKeyword"
        static let ejectScope = "system.ejectScope"
        static let ejectExclusions = "system.ejectExclusions"
        static let commandOptions = "system.commands"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hideKeyword = defaults.string(forKey: Keys.hideKeyword) ?? Defaults.hideKeyword
        forceQuitKeyword = defaults.string(forKey: Keys.forceQuitKeyword) ?? Defaults.forceQuitKeyword
        ejectScope = EjectScope(rawValue: defaults.string(forKey: Keys.ejectScope) ?? "") ?? .ejectable
        ejectExclusions = defaults.stringArray(forKey: Keys.ejectExclusions) ?? []
        if let data = defaults.data(forKey: Keys.commandOptions),
           let options = try? JSONDecoder().decode([String: SystemCommandOptions].self, from: data) {
            commandOptions = options
        } else {
            commandOptions = [:]
        }
    }

    func options(for command: SystemCommand) -> SystemCommandOptions {
        commandOptions[command.rawValue] ?? .default
    }

    func setOptions(_ options: SystemCommandOptions, for command: SystemCommand) {
        commandOptions[command.rawValue] = options == .default ? nil : options
    }

    func isEnabled(_ command: SystemCommand) -> Bool {
        options(for: command).isEnabled
    }

    /// 확인 창을 띄울지: 사용자가 정했으면 그 값, 아니면 명령의 기본값
    func needsConfirmation(_ command: SystemCommand) -> Bool {
        options(for: command).confirm ?? command.needsConfirmation
    }

    /// 매칭 이름: 사용자가 바꾼 키워드(다듬어 소문자, 빈 값 제외)가 있으면 그것만, 없으면 기본 이름
    func names(for command: SystemCommand) -> [String] {
        guard let custom = customKeywords(for: command) else { return command.names }
        return custom
    }

    /// 사용자가 바꾼 키워드 (다듬은 것). 바꾸지 않았거나 모두 빈 칸이면 nil (기본 이름).
    func customKeywords(for command: SystemCommand) -> [String]? {
        let cleaned = (options(for: command).keywords ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : cleaned
    }

    func resetCommandOptions() {
        commandOptions = [:]
    }
}
