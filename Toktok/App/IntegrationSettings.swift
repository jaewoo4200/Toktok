import Foundation
import Observation
import ToktokCore

/// 연동 기능(배터리, Music, 이메일·iMessage, 1Password, 사용자 정의 명령)과 연락처 표시·↩ 옵션의 설정.
/// SettingsStore 와 같은 UserDefaults 에 `integrations.*`, `contacts.*`, `customCommands.*` 키로 저장한다.
/// 설정 창 "기능 › 연동 기능"(IntegrationSettingsView)과 "검색 › 연락처"(ContactOptionsSettingsView)에서 편집한다.
///
/// 키워드 칸은 FeatureSettings 처럼 쉼표로 여러 개 (`FeatureSettings.keywords`). 프로바이더가 검색마다 다시 읽는다.
@MainActor
@Observable
final class IntegrationSettings {
    static let shared = IntegrationSettings()

    private let defaults: UserDefaults

    // MARK: - 배터리 (F-10)

    var batteryEnabled: Bool { didSet { defaults.set(batteryEnabled, forKey: Keys.batteryEnabled) } }
    var batteryKeyword: String { didSet { defaults.set(batteryKeyword, forKey: Keys.batteryKeyword) } }

    // MARK: - Music (F-15)

    var musicEnabled: Bool { didSet { defaults.set(musicEnabled, forKey: Keys.musicEnabled) } }
    var musicKeyword: String { didSet { defaults.set(musicKeyword, forKey: Keys.musicKeyword) } }
    /// play, pause, next, back, previous, random, volmax, volmid 를 기본 검색 키워드로도 쓴다
    var musicControlKeywordsEnabled: Bool { didSet { defaults.set(musicControlKeywordsEnabled, forKey: Keys.musicControlKeywords) } }
    /// ⌃⌘↓ 재생·일시정지, ⌃⌘→ 다음, ⌃⌘← 이전 전역 핫키 (기본 꺼짐)
    var musicHotkeysEnabled: Bool { didSet { defaults.set(musicHotkeysEnabled, forKey: Keys.musicHotkeys) } }
    /// 미니 플레이어(런처를 `music ` 으로 연다) 핫키. 기본 없음.
    var musicPlayerHotkey: HotkeyCombo? {
        didSet {
            defaults.set(musicPlayerHotkey?.keyCode ?? -1, forKey: Keys.musicPlayerHotkeyKeyCode)
            defaults.set(musicPlayerHotkey?.modifiers.rawValue ?? 0, forKey: Keys.musicPlayerHotkeyModifiers)
        }
    }

    // MARK: - 이메일·iMessage (F-07 확장)

    var emailEnabled: Bool { didSet { defaults.set(emailEnabled, forKey: Keys.emailEnabled) } }
    var emailKeyword: String { didSet { defaults.set(emailKeyword, forKey: Keys.emailKeyword) } }
    var emailComposer: EmailCompose.Composer { didSet { defaults.set(emailComposer.rawValue, forKey: Keys.emailComposer) } }
    var iMessageEnabled: Bool { didSet { defaults.set(iMessageEnabled, forKey: Keys.iMessageEnabled) } }
    var iMessageKeyword: String { didSet { defaults.set(iMessageKeyword, forKey: Keys.iMessageKeyword) } }

    // MARK: - 1Password

    var onePasswordEnabled: Bool { didSet { defaults.set(onePasswordEnabled, forKey: Keys.onePasswordEnabled) } }
    var onePasswordKeyword: String { didSet { defaults.set(onePasswordKeyword, forKey: Keys.onePasswordKeyword) } }
    /// `op` 경로 (비우면 Homebrew·/usr/local 에서 찾는다)
    var onePasswordCLIPath: String { didSet { defaults.set(onePasswordCLIPath, forKey: Keys.onePasswordCLIPath) } }

    // MARK: - 연락처 표시·↩

    /// 결과 줄 부제에 직함을 소속 앞에 보인다
    var contactShowsJobTitle: Bool { didSet { defaults.set(contactShowsJobTitle, forKey: Keys.contactShowsJobTitle) } }
    var contactFamilyNameFirst: Bool { didSet { defaults.set(contactFamilyNameFirst, forKey: Keys.contactFamilyNameFirst) } }
    var contactShowsNamePrefix: Bool { didSet { defaults.set(contactShowsNamePrefix, forKey: Keys.contactShowsNamePrefix) } }
    /// "연락처 앱에서 보기" 를 열 앱 (번들 ID, 비우면 시스템 기본 = 연락처)
    var contactOpenerBundleID: String { didSet { defaults.set(contactOpenerBundleID, forKey: Keys.contactOpenerBundleID) } }
    /// 카드 전화번호 항목의 ↩ (복사·전화·문자·iMessage). 처음에는 예전 설정 `contacts.phoneAction`(복사/전화)에서 가져온다.
    var contactPhoneFieldAction: ContactFieldChoice { didSet { defaults.set(contactPhoneFieldAction.rawValue, forKey: Keys.contactPhoneFieldAction) } }
    /// 결과 줄(전화번호마다 한 줄)의 ↩
    var contactResultAction: ContactResultAction { didSet { defaults.set(contactResultAction.rawValue, forKey: Keys.contactResultAction) } }
    /// 카드 이메일 항목의 ↩
    var contactEmailAction: ContactFieldChoice { didSet { defaults.set(contactEmailAction.rawValue, forKey: Keys.contactEmailAction) } }
    /// 카드 주소 항목의 ↩
    var contactAddressAction: ContactFieldChoice { didSet { defaults.set(contactAddressAction.rawValue, forKey: Keys.contactAddressAction) } }
    /// 주소를 여는 지도
    var mapsProvider: MapsProvider { didSet { defaults.set(mapsProvider.rawValue, forKey: Keys.mapsProvider) } }

    // MARK: - 사용자 정의 명령 (F-55)

    var customCommands: [CustomCommand] {
        didSet {
            if let data = try? JSONEncoder().encode(customCommands) { defaults.set(data, forKey: Keys.customCommands) }
        }
    }

    // MARK: - 파생 값

    var batteryKeywords: Set<String> { batteryEnabled ? FeatureSettings.keywords(batteryKeyword) : [] }
    var musicKeywords: Set<String> { musicEnabled ? FeatureSettings.keywords(musicKeyword) : [] }
    var emailKeywords: Set<String> { emailEnabled ? FeatureSettings.keywords(emailKeyword) : [] }
    var iMessageKeywords: Set<String> { iMessageEnabled ? FeatureSettings.keywords(iMessageKeyword) : [] }
    var onePasswordKeywords: Set<String> { onePasswordEnabled ? FeatureSettings.keywords(onePasswordKeyword) : [] }

    /// 연락처 결과의 이름 표시
    var contactNameStyle: ContactNameStyle {
        ContactNameStyle(familyNameFirst: contactFamilyNameFirst, showsPrefix: contactShowsNamePrefix)
    }

    /// 카드 항목의 ↩ (전화·이메일·주소)
    var contactFieldPreferences: ContactFieldPreferences {
        ContactFieldPreferences(phone: contactPhoneFieldAction, email: contactEmailAction, address: contactAddressAction)
    }

    // MARK: - 기본값

    enum Defaults {
        static let batteryKeyword = "battery, bat"
        static let musicKeyword = "music"
        static let emailKeyword = "email"
        static let iMessageKeyword = "im"
        static let onePasswordKeyword = "1p"
    }

    private enum Keys {
        static let batteryEnabled = "integrations.battery.enabled"
        static let batteryKeyword = "integrations.battery.keyword"
        static let musicEnabled = "integrations.music.enabled"
        static let musicKeyword = "integrations.music.keyword"
        static let musicControlKeywords = "integrations.music.controlKeywords"
        static let musicHotkeys = "integrations.music.hotkeys"
        static let musicPlayerHotkeyKeyCode = "integrations.music.playerHotkey.keyCode"
        static let musicPlayerHotkeyModifiers = "integrations.music.playerHotkey.modifiers"
        static let emailEnabled = "integrations.email.enabled"
        static let emailKeyword = "integrations.email.keyword"
        static let emailComposer = "integrations.email.composer"
        static let iMessageEnabled = "integrations.imessage.enabled"
        static let iMessageKeyword = "integrations.imessage.keyword"
        static let onePasswordEnabled = "integrations.onePassword.enabled"
        static let onePasswordKeyword = "integrations.onePassword.keyword"
        static let onePasswordCLIPath = "integrations.onePassword.cliPath"
        static let contactShowsJobTitle = "contacts.showsJobTitle"
        static let contactFamilyNameFirst = "contacts.familyNameFirst"
        static let contactShowsNamePrefix = "contacts.showsNamePrefix"
        static let contactOpenerBundleID = "contacts.openerBundleID"
        static let contactResultAction = "contacts.resultAction"
        static let contactPhoneFieldAction = "contacts.phoneFieldAction"
        /// 예전 설정 (SettingsStore.contactPhoneAction: "copy"/"call") — 새 칸의 처음 값으로만 읽는다
        static let legacyContactPhoneAction = "contacts.phoneAction"
        static let contactEmailAction = "contacts.emailAction"
        static let contactAddressAction = "contacts.addressAction"
        static let mapsProvider = "contacts.mapsProvider"
        static let customCommands = "customCommands.list"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        func string(_ key: String, _ fallback: String) -> String { defaults.string(forKey: key) ?? fallback }
        batteryEnabled = bool(Keys.batteryEnabled, true)
        batteryKeyword = string(Keys.batteryKeyword, Defaults.batteryKeyword)
        musicEnabled = bool(Keys.musicEnabled, true)
        musicKeyword = string(Keys.musicKeyword, Defaults.musicKeyword)
        musicControlKeywordsEnabled = bool(Keys.musicControlKeywords, true)
        musicHotkeysEnabled = bool(Keys.musicHotkeys, false)
        let keyCode = defaults.object(forKey: Keys.musicPlayerHotkeyKeyCode) as? Int ?? -1
        let modifiers = defaults.object(forKey: Keys.musicPlayerHotkeyModifiers) as? Int ?? 0
        musicPlayerHotkey = keyCode >= 0 ? HotkeyCombo(keyCode: keyCode, modifiers: AlfredModifiers(rawValue: modifiers)) : nil
        emailEnabled = bool(Keys.emailEnabled, true)
        emailKeyword = string(Keys.emailKeyword, Defaults.emailKeyword)
        emailComposer = EmailCompose.Composer(rawValue: string(Keys.emailComposer, "")) ?? .mailApp
        iMessageEnabled = bool(Keys.iMessageEnabled, true)
        iMessageKeyword = string(Keys.iMessageKeyword, Defaults.iMessageKeyword)
        onePasswordEnabled = bool(Keys.onePasswordEnabled, true)
        onePasswordKeyword = string(Keys.onePasswordKeyword, Defaults.onePasswordKeyword)
        onePasswordCLIPath = string(Keys.onePasswordCLIPath, "")
        contactShowsJobTitle = bool(Keys.contactShowsJobTitle, false)
        contactFamilyNameFirst = bool(Keys.contactFamilyNameFirst, false)
        contactShowsNamePrefix = bool(Keys.contactShowsNamePrefix, false)
        contactOpenerBundleID = string(Keys.contactOpenerBundleID, "")
        contactResultAction = ContactResultAction(rawValue: string(Keys.contactResultAction, "")) ?? .card
        let legacyPhone: ContactFieldChoice = defaults.string(forKey: Keys.legacyContactPhoneAction) == "call" ? .call : .copy
        let storedPhone = ContactFieldChoice(rawValue: string(Keys.contactPhoneFieldAction, ""))
        contactPhoneFieldAction = storedPhone.flatMap { ContactFieldPreferences.choices(for: .phone).contains($0) ? $0 : nil } ?? legacyPhone
        contactEmailAction = ContactFieldChoice(rawValue: string(Keys.contactEmailAction, "")) ?? .composeEmail
        contactAddressAction = ContactFieldChoice(rawValue: string(Keys.contactAddressAction, "")) ?? .openInMaps
        mapsProvider = MapsProvider(rawValue: string(Keys.mapsProvider, "")) ?? .apple
        if let data = defaults.data(forKey: Keys.customCommands), let decoded = try? JSONDecoder().decode([CustomCommand].self, from: data) {
            customCommands = decoded
        } else {
            customCommands = []
        }
    }
}
