import Foundation
import Observation
import ToktokCore

/// Alfred 기본 기능(계산기, 시스템 명령, 큰 글자, 사전, 북마크, 스니펫, 터미널)의 켜기/끄기와 키워드.
/// SettingsStore 와 같은 UserDefaults 에 "features." 접두로 저장한다. 설정 창 "기능" 섹션(FeatureSettingsView)에서 편집한다.
///
/// 키워드 칸은 쉼표로 여러 개를 적을 수 있다 (예: "define, def"). `keywords(_:)` 가 소문자로 다듬고 공백 든 값은 버린다.
/// 프로바이더는 검색할 때마다 키워드를 다시 읽으므로 설정을 바꾸면 바로 반영된다.
@MainActor
@Observable
final class FeatureSettings {
    static let shared = FeatureSettings()

    private let defaults: UserDefaults

    // MARK: - 계산기 (F-12)

    var calculatorEnabled: Bool { didSet { defaults.set(calculatorEnabled, forKey: Keys.calculatorEnabled) } }
    var calculatorKeyword: String { didSet { defaults.set(calculatorKeyword, forKey: Keys.calculatorKeyword) } }
    var calculatorAngleUnit: AngleUnit { didSet { defaults.set(calculatorAngleUnit.rawValue, forKey: Keys.calculatorAngleUnit) } }

    // MARK: - 시스템 명령 (F-11)

    var systemCommandsEnabled: Bool { didSet { defaults.set(systemCommandsEnabled, forKey: Keys.systemCommandsEnabled) } }
    var quitKeyword: String { didSet { defaults.set(quitKeyword, forKey: Keys.quitKeyword) } }
    var ejectKeyword: String { didSet { defaults.set(ejectKeyword, forKey: Keys.ejectKeyword) } }
    var volumeKeyword: String { didSet { defaults.set(volumeKeyword, forKey: Keys.volumeKeyword) } }

    // MARK: - 큰 글자

    var largeTypeEnabled: Bool { didSet { defaults.set(largeTypeEnabled, forKey: Keys.largeTypeEnabled) } }

    // MARK: - 사전

    var dictionaryEnabled: Bool { didSet { defaults.set(dictionaryEnabled, forKey: Keys.dictionaryEnabled) } }
    var defineKeyword: String { didSet { defaults.set(defineKeyword, forKey: Keys.defineKeyword) } }
    var spellKeyword: String { didSet { defaults.set(spellKeyword, forKey: Keys.spellKeyword) } }
    /// `spell` ↩ 로 맞는 철자를 복사한 뒤 앞 앱에 바로 붙여넣는다 (⌘V 합성, 손쉬운 사용 권한 필요). 기본 꺼짐 (복사만).
    var spellPastes: Bool { didSet { defaults.set(spellPastes, forKey: Keys.spellPastes) } }

    // MARK: - 브라우저 북마크

    var safariBookmarksEnabled: Bool { didSet { defaults.set(safariBookmarksEnabled, forKey: Keys.safariBookmarksEnabled) } }
    var chromeBookmarksEnabled: Bool { didSet { defaults.set(chromeBookmarksEnabled, forKey: Keys.chromeBookmarksEnabled) } }
    var bookmarkKeyword: String { didSet { defaults.set(bookmarkKeyword, forKey: Keys.bookmarkKeyword) } }

    // MARK: - 스니펫

    var snippetsEnabled: Bool { didSet { defaults.set(snippetsEnabled, forKey: Keys.snippetsEnabled) } }
    var snippetKeyword: String { didSet { defaults.set(snippetKeyword, forKey: Keys.snippetKeyword) } }
    /// 붙여넣은 뒤 원래 클립보드 내용을 되돌린다
    var snippetRestoresClipboard: Bool { didSet { defaults.set(snippetRestoresClipboard, forKey: Keys.snippetRestoresClipboard) } }
    /// 아무 앱에서나 "접두 문자 + 키워드"를 치면 그 자리에 스니펫을 넣는다 (SnippetExpansionMonitor). 전역 키 입력을 보므로 기본은 꺼짐.
    var snippetAutoExpandEnabled: Bool { didSet { defaults.set(snippetAutoExpandEnabled, forKey: Keys.snippetAutoExpandEnabled) } }
    /// 자동 확장 접두 문자 (기본 ";"). 비우면 키워드만으로 확장하되 낱말 경계에서만.
    var snippetExpansionPrefix: String { didSet { defaults.set(snippetExpansionPrefix, forKey: Keys.snippetExpansionPrefix) } }
    /// 자동 확장하지 않을 앱 (번들 ID). 기본은 클립보드 기록과 같은 비밀번호 관리자 목록.
    var snippetExpansionExcludedApps: [String] { didSet { defaults.set(snippetExpansionExcludedApps, forKey: Keys.snippetExpansionExcludedApps) } }

    func restoreDefaultSnippetExpansionExcludedApps() {
        snippetExpansionExcludedApps = ClipboardPolicy.defaultExcludedBundleIDs
    }

    // MARK: - 터미널

    var terminalEnabled: Bool { didSet { defaults.set(terminalEnabled, forKey: Keys.terminalEnabled) } }
    var terminalPrefix: String { didSet { defaults.set(terminalPrefix, forKey: Keys.terminalPrefix) } }
    var terminalApp: TerminalApp { didSet { defaults.set(terminalApp.rawValue, forKey: Keys.terminalApp) } }
    /// 터미널 앱이 "사용자 스크립트"일 때 쓰는 AppleScript (`on alfred_script(q) … end alfred_script`)
    var terminalCustomScript: String { didSet { defaults.set(terminalCustomScript, forKey: Keys.terminalCustomScript) } }

    // MARK: - 기본값

    enum Defaults {
        static let calculatorKeyword = "="
        /// 삼각함수 각도의 기본 단위: 도 (`sin 45` = 0.7071). π 를 곱한 각도(`sin(pi/2)`)는 계산기가 도 모드에서도 라디안으로 읽는다.
        static let calculatorAngleUnit = AngleUnit.degrees
        static let quitKeyword = "quit"
        static let ejectKeyword = "eject"
        static let volumeKeyword = "vol"
        static let defineKeyword = "define"
        static let spellKeyword = "spell"
        static let bookmarkKeyword = "bm"
        static let snippetKeyword = "snip"
        static let snippetExpansionPrefix = ";"
        static let terminalPrefix = ">"
        /// 사용자 스크립트의 처음 값: 터미널 앱에서 실행하는 예. 앱 이름과 명령을 바꿔 Warp·Ghostty 등에 쓴다.
        static let terminalCustomScript = """
        on alfred_script(q)
        	tell application "Terminal"
        		activate
        		do script q
        	end tell
        end alfred_script
        """
    }

    private enum Keys {
        static let calculatorEnabled = "features.calculator.enabled"
        static let calculatorKeyword = "features.calculator.keyword"
        static let calculatorAngleUnit = "features.calculator.angleUnit"
        static let systemCommandsEnabled = "features.system.enabled"
        static let quitKeyword = "features.system.quitKeyword"
        static let ejectKeyword = "features.system.ejectKeyword"
        static let volumeKeyword = "features.system.volumeKeyword"
        static let largeTypeEnabled = "features.largeType.enabled"
        static let dictionaryEnabled = "features.dictionary.enabled"
        static let defineKeyword = "features.dictionary.defineKeyword"
        static let spellKeyword = "features.dictionary.spellKeyword"
        static let spellPastes = "features.dictionary.spellPastes"
        static let safariBookmarksEnabled = "features.bookmarks.safari"
        static let chromeBookmarksEnabled = "features.bookmarks.chrome"
        static let bookmarkKeyword = "features.bookmarks.keyword"
        static let snippetsEnabled = "features.snippets.enabled"
        static let snippetKeyword = "features.snippets.keyword"
        static let snippetRestoresClipboard = "features.snippets.restoresClipboard"
        static let snippetAutoExpandEnabled = "features.snippets.autoExpand"
        static let snippetExpansionPrefix = "features.snippets.expansionPrefix"
        static let snippetExpansionExcludedApps = "features.snippets.excludedApps"
        static let terminalEnabled = "features.terminal.enabled"
        static let terminalPrefix = "features.terminal.prefix"
        static let terminalApp = "features.terminal.app"
        static let terminalCustomScript = "features.terminal.customScript"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        func string(_ key: String, _ fallback: String) -> String { defaults.string(forKey: key) ?? fallback }
        calculatorEnabled = bool(Keys.calculatorEnabled, true)
        calculatorKeyword = string(Keys.calculatorKeyword, Defaults.calculatorKeyword)
        calculatorAngleUnit = AngleUnit(rawValue: defaults.string(forKey: Keys.calculatorAngleUnit) ?? "") ?? Defaults.calculatorAngleUnit
        systemCommandsEnabled = bool(Keys.systemCommandsEnabled, true)
        quitKeyword = string(Keys.quitKeyword, Defaults.quitKeyword)
        ejectKeyword = string(Keys.ejectKeyword, Defaults.ejectKeyword)
        volumeKeyword = string(Keys.volumeKeyword, Defaults.volumeKeyword)
        largeTypeEnabled = bool(Keys.largeTypeEnabled, true)
        dictionaryEnabled = bool(Keys.dictionaryEnabled, true)
        defineKeyword = string(Keys.defineKeyword, Defaults.defineKeyword)
        spellKeyword = string(Keys.spellKeyword, Defaults.spellKeyword)
        spellPastes = bool(Keys.spellPastes, false)
        safariBookmarksEnabled = bool(Keys.safariBookmarksEnabled, true)
        chromeBookmarksEnabled = bool(Keys.chromeBookmarksEnabled, true)
        bookmarkKeyword = string(Keys.bookmarkKeyword, Defaults.bookmarkKeyword)
        snippetsEnabled = bool(Keys.snippetsEnabled, true)
        snippetKeyword = string(Keys.snippetKeyword, Defaults.snippetKeyword)
        snippetRestoresClipboard = bool(Keys.snippetRestoresClipboard, true)
        snippetAutoExpandEnabled = bool(Keys.snippetAutoExpandEnabled, false)
        snippetExpansionPrefix = string(Keys.snippetExpansionPrefix, Defaults.snippetExpansionPrefix)
        snippetExpansionExcludedApps = defaults.stringArray(forKey: Keys.snippetExpansionExcludedApps) ?? ClipboardPolicy.defaultExcludedBundleIDs
        terminalEnabled = bool(Keys.terminalEnabled, true)
        terminalPrefix = string(Keys.terminalPrefix, Defaults.terminalPrefix)
        terminalApp = TerminalApp(rawValue: defaults.string(forKey: Keys.terminalApp) ?? "") ?? .terminal
        terminalCustomScript = string(Keys.terminalCustomScript, Defaults.terminalCustomScript)
    }

    /// 키워드 칸의 원문 → 키워드 집합 (쉼표 구분, 앞뒤 공백 제거, 소문자, 공백 든 값과 빈 값 제외)
    nonisolated static func keywords(_ raw: String) -> Set<String> {
        Set(raw.split(separator: ",").compactMap { part in
            let keyword = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !keyword.isEmpty, !keyword.contains(where: \.isWhitespace) else { return nil }
            return keyword
        })
    }
}
