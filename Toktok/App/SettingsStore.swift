import Foundation
import Observation
import ToktokCore

/// 앱 설정. UserDefaults 에 저장하고 @Observable 로 UI 와 모듈에 변경을 알린다.
/// 모든 접근은 메인 액터에서.
@MainActor
@Observable
final class SettingsStore {
    static let shared = SettingsStore()

    private let defaults: UserDefaults

    // MARK: - F-01 트리거

    /// 런처 호출 수정키. 개발 중 기본값은 ⌥ (Alfred 의 ⌘ 더블 탭과 충돌 방지). 설정에서 변경.
    var triggerModifier: ModifierKey {
        didSet { defaults.set(triggerModifier.rawValue, forKey: Keys.triggerModifier) }
    }
    /// 눌림→눌림 최대 간격(초). RE-01: 0.26
    var tapMaxInterval: Double {
        didSet { defaults.set(tapMaxInterval, forKey: Keys.tapMaxInterval) }
    }
    /// 뗌 유예(초): 첫 탭을 이보다 오래 누르고 있으면 더블 탭이 아니다. RE-01: 0.3
    var tapReleaseGrace: Double {
        didSet { defaults.set(tapReleaseGrace, forKey: Keys.tapReleaseGrace) }
    }
    /// 호출 방식: 수정키 더블 탭(기본, 지금까지의 동작) / 키 조합 핫키 / 둘 다 (clipboard-snippets-ui-22)
    var triggerMode: TriggerMode {
        didSet { defaults.set(triggerMode.rawValue, forKey: Keys.triggerMode) }
    }
    /// 호출 핫키 (기본 ⌥Space = Alfred 기본). nil 이면 없음. 호출 방식이 핫키를 쓸 때만 등록한다 (`launcherHotkey`).
    var triggerHotkey: HotkeyCombo? {
        didSet {
            defaults.set(triggerHotkey?.keyCode ?? -1, forKey: Keys.triggerHotkeyKeyCode)
            defaults.set(triggerHotkey?.modifiers.rawValue ?? 0, forKey: Keys.triggerHotkeyModifiers)
        }
    }

    /// 지금 등록할 호출 핫키: 호출 방식이 핫키를 쓰고 조합이 있을 때만
    var launcherHotkey: HotkeyCombo? {
        triggerMode.usesHotkey ? triggerHotkey : nil
    }

    /// Alfred 의 기본 호출 키와 같은 ⌥Space (공개 도움말 general)
    nonisolated static let defaultTriggerHotkey = HotkeyCombo(keyCode: 49, modifiers: .option)

    var tapConfig: TapConfig {
        TapConfig(maxTapInterval: tapMaxInterval, minTapInterval: 0.002, releaseGrace: tapReleaseGrace, requiredTaps: 2)
    }

    // MARK: - F-03 앱 색인 범위

    /// .app / .prefPane 을 찾는 폴더들 (SPEC 3.4). `~` 는 홈으로 확장한다.
    var appScopes: [String] {
        didSet { defaults.set(appScopes, forKey: Keys.appScopes) }
    }

    // MARK: - F-04 파일 검색 범위

    /// 홈 폴더의 최상위 폴더들을 검색 범위에 넣는다 (~/Library 제외)
    var includeHomeFolders: Bool {
        didSet { defaults.set(includeHomeFolders, forKey: Keys.includeHomeFolders) }
    }
    /// 추가 파일 검색 범위 (SPEC 3.4 의 ~/Library 하위 경로 등)
    var extraFileScopes: [String] {
        didSet { defaults.set(extraFileScopes, forKey: Keys.extraFileScopes) }
    }
    /// 기본 모드에서 보여줄 파일 종류. SPEC 3.3(Alfred 설정)은 폴더·이미지·텍스트지만, 문서(pdf, 워드·한글·키노트·파워포인트·엑셀)를
    /// 가장 자주 찾으므로 기본으로 켠다 (docs/file-search-diagnosis.md: 문서를 빼면 "계획서" 결과가 수십 개 → 1개)
    var defaultFileKinds: Set<ItemKind> {
        didSet { defaults.set(defaultFileKinds.map(\.rawValue).sorted(), forKey: Keys.defaultFileKinds) }
    }
    /// 파일 시스템 탐색(`/`·`~`) 설정. 같은 UserDefaults 의 `fileBrowser.*` 키 (FileBrowserSettings.swift)
    @ObservationIgnored private(set) lazy var fileBrowser = FileBrowserSettings(defaults: defaults)

    // MARK: - F-07 연락처

    /// 연락처 검색 켜기/끄기 (권한과 별개로 기능 자체를 끌 수 있다)
    var contactsEnabled: Bool {
        didSet { defaults.set(contactsEnabled, forKey: Keys.contactsEnabled) }
    }
    /// 연락처 카드에서 전화번호 항목의 ↩: 복사(기본) 또는 전화 걸기 (`tel:`)
    var contactPhoneAction: ContactCard.PhonePreference {
        didSet { defaults.set(contactPhoneAction.rawValue, forKey: Keys.contactPhoneAction) }
    }

    // MARK: - F-08 Caffeinate

    /// 켜져 있으면 디스플레이 잠자기까지 막는다 (시스템 잠자기도 함께). 꺼져 있으면 시스템 잠자기만 막는다.
    var caffeinateKeepsDisplayOn: Bool {
        didSet { defaults.set(caffeinateKeepsDisplayOn, forKey: Keys.caffeinateKeepsDisplayOn) }
    }
    /// 켜질 때와 정한 시간이 다 돼 꺼질 때 사용자 알림을 보낸다 (알림 권한은 처음 보낼 때 요청, 거부되면 조용히 건너뜀)
    var caffeinateNotifies: Bool {
        didSet { defaults.set(caffeinateNotifies, forKey: Keys.caffeinateNotifies) }
    }

    // MARK: - F-09 웹 검색

    /// 웹 검색 키워드 정의. JSON 으로 저장. 비어 있으면 Fallback 도 없다.
    var webSearchEngines: [WebSearchEngine] {
        didSet {
            if let data = try? JSONEncoder().encode(webSearchEngines) {
                defaults.set(data, forKey: Keys.webSearchEngines)
            }
        }
    }

    func restoreDefaultWebSearchEngines() {
        webSearchEngines = WebSearchEngine.defaults
        fallbackOrder = nil
    }

    /// Fallback 목록의 순서 (엔진 id). nil 이면 저장한 적 없음: `isFallback` 엔진을 표 순서대로 쓴다 (`FallbackList`).
    var fallbackOrder: [String]? {
        didSet {
            if let fallbackOrder { defaults.set(fallbackOrder, forKey: Keys.fallbackOrder) } else { defaults.removeObject(forKey: Keys.fallbackOrder) }
        }
    }

    /// 결과가 없을 때 보여줄 웹 검색 엔진 (순서대로, 꺼진 엔진 제외)
    var fallbackEngines: [WebSearchEngine] {
        FallbackList.engines(order: fallbackOrder, engines: webSearchEngines)
    }

    // MARK: - URL 기록 (F-09)

    /// 검색창에 쳐서 연 URL 을 기록해 다음에 결과로 보여준다. 설정 창에서 끄면 쌓인 기록도 지운다 (`URLHistoryStore.removeAll`).
    var urlHistoryEnabled: Bool {
        didSet { defaults.set(urlHistoryEnabled, forKey: Keys.urlHistoryEnabled) }
    }
    /// URL 기록 보관 기간
    var urlHistoryRetention: URLHistoryRetention {
        didSet { defaults.set(urlHistoryRetention.rawValue, forKey: Keys.urlHistoryRetention) }
    }

    // MARK: - 모양

    /// 결과 목록에 한 번에 보이는 줄 수. 패널 높이는 이만큼까지만 커지고 그 아래는 목록 안에서 스크롤한다.
    var maxResults: Int {
        didSet { defaults.set(maxResults, forKey: Keys.maxResults) }
    }
    /// 랭킹해서 발행하는 결과의 최대 수 (스크롤로 볼 수 있는 전체). 프로바이더에 넘기는 limit 도 이 값이다.
    var maxRankedResults: Int {
        didSet { defaults.set(maxRankedResults, forKey: Keys.maxRankedResults) }
    }
    var panelWidth: Double {
        didSet { defaults.set(panelWidth, forKey: Keys.panelWidth) }
    }
    /// 패널 유리 스타일 (Liquid Glass 의 .regular / .clear)
    var glassStyle: PanelGlassStyle {
        didSet { defaults.set(glassStyle.rawValue, forKey: Keys.glassStyle) }
    }
    /// 유리 색조 (sRGB "#RRGGBB"). 강도가 0 이면 쓰이지 않는다.
    var glassTintHex: String {
        didSet { defaults.set(glassTintHex, forKey: Keys.glassTintHex) }
    }
    /// 색조 강도 0(없음)…1(진하게)
    var glassTintStrength: Double {
        didSet { defaults.set(glassTintStrength, forKey: Keys.glassTintStrength) }
    }
    /// 배경 어둡기 0…0.5. 글자 반대색(밝은 글자 → 검정, 어두운 글자 → 흰색)을 유리 위에 깔아 글자 대비를 높인다.
    /// 저장된 값이 없으면 맑음 유리는 `clearGlassDimming`, 일반 유리는 0.
    var glassDimming: Double {
        didSet { defaults.set(glassDimming, forKey: Keys.glassDimming) }
    }
    /// 글자 대비: 자동(유리 스타일·색조 밝기·시스템 모양) / 밝은 글자 / 어두운 글자
    var textContrast: TextContrastPreference {
        didSet { defaults.set(textContrast.rawValue, forKey: Keys.textContrast) }
    }
    /// 글자 둘레에 반대색 그림자를 깐다. 저장된 값이 없으면 맑음 유리에서만 켠다.
    var textShadow: Bool {
        didSet { defaults.set(textShadow, forKey: Keys.textShadow) }
    }
    /// 다크 모드에는 다른 테마 (기본 끔). 켜면 시스템이 다크 모드일 때 다크 슬롯(`storedDarkTheme`)으로 패널을 그린다.
    /// 처음 켤 때 다크 슬롯이 비어 있으면 지금 모양(라이트 슬롯)을 복사한다. 껐다 다시 켜면 전에 고친 다크 슬롯을 그대로 쓴다.
    var separateDarkTheme: Bool {
        didSet {
            defaults.set(separateDarkTheme, forKey: Keys.separateDarkTheme)
            if separateDarkTheme, storedDarkTheme == nil { storedDarkTheme = lightTheme }
        }
    }
    /// 다크 모드 테마 슬롯 (`appearance.darkTheme`, JSON). 다른 테마를 한 번도 켜지 않았으면 nil.
    private(set) var storedDarkTheme: PanelTheme? {
        didSet { saveDarkTheme() }
    }
    /// 결과 오른쪽의 ⌘1…⌘9 표시 (기본 켬). 숨겨도 단축키는 그대로 동작한다. 선택 줄의 ↩·수정키 힌트는 늘 보인다.
    var showsRowShortcuts: Bool {
        didSet { defaults.set(showsRowShortcuts, forKey: Keys.showsRowShortcuts) }
    }
    /// 메뉴 막대 아이콘 (기본 켬). 숨겨도 런처의 설정 검색·⌘, 와 앱 다시 열기(Finder·Spotlight)로 설정 창에 닿는다.
    var showsMenuBarIcon: Bool {
        didSet { defaults.set(showsMenuBarIcon, forKey: Keys.showsMenuBarIcon) }
    }
    /// 메뉴 막대 아이콘을 처음 숨길 때 한 번 보이는 안내를 이미 보였다 (`MenuBarIconNotice`)
    var menuBarIconNoticeShown: Bool {
        didSet { defaults.set(menuBarIconNoticeShown, forKey: Keys.menuBarIconNoticeShown) }
    }

    /// 라이트(공용) 슬롯: 예전부터 쓰던 `ui.*` 키 여섯 개
    var lightTheme: PanelTheme {
        PanelTheme(
            glassStyle: glassStyle,
            glassTintHex: glassTintHex,
            glassTintStrength: glassTintStrength,
            glassDimming: glassDimming,
            textContrast: textContrast,
            textShadow: textShadow
        )
    }

    /// 슬롯의 모양. 다크 슬롯이 아직 없으면 라이트 값.
    func theme(for slot: PanelThemeSlot) -> PanelTheme {
        switch slot {
        case .light: return lightTheme
        case .dark: return storedDarkTheme ?? lightTheme
        }
    }

    /// 슬롯의 모양을 바꾼다. 라이트 슬롯은 바뀐 `ui.*` 값만 쓴다.
    func setTheme(_ theme: PanelTheme, for slot: PanelThemeSlot) {
        switch slot {
        case .light:
            applyLightTheme(theme)
        case .dark:
            if storedDarkTheme != theme { storedDarkTheme = theme }
        }
    }

    /// 슬롯의 지금 모양으로 새 모양을 만들어 넣는다 (설정 창 바인딩)
    func updateTheme(for slot: PanelThemeSlot, _ change: (PanelTheme) -> PanelTheme) {
        setTheme(change(theme(for: slot)), for: slot)
    }

    /// 설정 창에서 유리 스타일을 바꾼다 (`PanelTheme.selectingGlassStyle`: 맑음은 배경 어둡기·글자 그림자를 올리고,
    /// 두 값을 손대지 않고 일반으로 돌아오면 올리기 전 값으로 되돌린다). 되돌릴 기록은 슬롯마다 따로 둔다.
    func selectGlassStyle(_ style: PanelGlassStyle, slot: PanelThemeSlot = .light) {
        let current = theme(for: slot)
        guard style != current.glassStyle else { return }
        let result = current.selectingGlassStyle(style, after: clearAdjustments[slot])
        clearAdjustments[slot] = result.adjustment
        setTheme(result.theme, for: slot)
    }

    /// 맑음으로 바꾸며 올린 값과 그 전 값, 슬롯마다 (저장하지 않는다)
    @ObservationIgnored
    private var clearAdjustments: [PanelThemeSlot: ClearGlassAdjustment] = [:]

    /// 슬롯의 유리 모양(스타일·색조·어둡기·글자 대비·그림자)을 기본값(`PanelTheme.standard`)으로
    func restoreDefaultAppearance(slot: PanelThemeSlot = .light) {
        setTheme(.standard, for: slot)
        clearAdjustments[slot] = nil
    }

    private func applyLightTheme(_ theme: PanelTheme) {
        if glassStyle != theme.glassStyle { glassStyle = theme.glassStyle }
        if glassTintHex != theme.glassTintHex { glassTintHex = theme.glassTintHex }
        if glassTintStrength != theme.glassTintStrength { glassTintStrength = theme.glassTintStrength }
        if glassDimming != theme.glassDimming { glassDimming = theme.glassDimming }
        if textContrast != theme.textContrast { textContrast = theme.textContrast }
        if textShadow != theme.textShadow { textShadow = theme.textShadow }
    }

    private func saveDarkTheme() {
        guard let storedDarkTheme else {
            defaults.removeObject(forKey: Keys.darkTheme)
            return
        }
        do {
            let data = try JSONEncoder().encode(storedDarkTheme)
            defaults.set(data, forKey: Keys.darkTheme)
        } catch {
            DebugLog.log("settings: dark theme not saved: \(error)")
        }
    }

    /// 저장된 다크 슬롯. 읽을 수 없으면 nil (라이트 값을 쓴다) 과 로그 한 줄.
    private static func loadDarkTheme(_ data: Data?) -> PanelTheme? {
        guard let data else { return nil }
        do {
            return try JSONDecoder().decode(PanelTheme.self, from: data)
        } catch {
            DebugLog.log("settings: dark theme unreadable, using the light theme: \(error)")
            return nil
        }
    }

    static let defaultGlassTintHex = PanelTheme.defaultGlassTintHex
    /// 맑음 유리의 기본(최소) 배경 어둡기 (`PanelTheme.clearGlassDimming`)
    static let clearGlassDimming = PanelTheme.clearGlassDimming

    // MARK: - 런처 키 (SPEC F-06, Alfred 기본 키)

    /// ⌃↩ 로 어떤 결과가 선택돼 있든 입력한 글자를 첫 번째 Fallback 웹 검색으로 연다 (Alfred 방식). 끄면 파일의 '터미널에서 열기'.
    var controlReturnWebSearch: Bool {
        didSet { defaults.set(controlReturnWebSearch, forKey: Keys.controlReturnWebSearch) }
    }
    /// ⌃ 키를 혼자 눌렀다 떼면 액션 목록을 연다 (기본 켬). ⌃Space 한/영 전환 등과 겹치면 끌 수 있다.
    var controlTapShowsActions: Bool {
        didSet { defaults.set(controlTapShowsActions, forKey: Keys.controlTapShowsActions) }
    }
    /// fn 키를 혼자 눌렀다 떼면 액션 목록을 연다. macOS 의 fn 동작(이모지·받아쓰기)과 겹칠 수 있어 기본은 꺼짐.
    var fnShowsActions: Bool {
        didSet { defaults.set(fnShowsActions, forKey: Keys.fnShowsActions) }
    }
    /// 입력 기록 저장 (최근 20개). 빈 검색창에서 ↑ 로 꺼낸다. 끄면 쌓인 기록도 지운다 (평문 plist 에 남지 않게).
    var storeQueryHistory: Bool {
        didSet {
            defaults.set(storeQueryHistory, forKey: Keys.storeQueryHistory)
            if !storeQueryHistory, !queryHistory.isEmpty { queryHistory.clear() }
        }
    }
    /// 마지막 입력 뒤 5분 안에 다시 열면 그 입력을 전체 선택 상태로 보인다
    var restoreLastQuery: Bool {
        didSet { defaults.set(restoreLastQuery, forKey: Keys.restoreLastQuery) }
    }
    /// → 액션 목록 머리에 파일(문서·이미지·텍스트) 미리보기 썸네일을 보인다 (Alfred 의 Previews)
    var actionListPreviews: Bool {
        didSet { defaults.set(actionListPreviews, forKey: Keys.actionListPreviews) }
    }
    /// 입력 기록 (런처가 닫힐 때 기록한다)
    var queryHistory: QueryHistory {
        didSet {
            defaults.set(queryHistory.entries, forKey: Keys.queryHistory)
            defaults.set(queryHistory.lastRecordedAt, forKey: Keys.lastQueryAt)
        }
    }

    // MARK: - 시스템

    var launchAtLogin: Bool {
        didSet { defaults.set(launchAtLogin, forKey: Keys.launchAtLogin) }
    }

    // MARK: - 초기화

    private enum Keys {
        static let triggerModifier = "trigger.modifier"
        // 판정 의미가 바뀌어(눌림→눌림 간격, 뗌 유예) 예전 키(trigger.maxHold / trigger.maxInterval)의 값은 쓰지 않는다
        static let tapMaxInterval = "trigger.pressInterval"
        static let tapReleaseGrace = "trigger.releaseGrace"
        static let triggerMode = "trigger.mode"
        static let triggerHotkeyKeyCode = "trigger.hotkey.keyCode"
        static let triggerHotkeyModifiers = "trigger.hotkey.modifiers"
        static let appScopes = "search.appScopes"
        static let includeHomeFolders = "search.includeHomeFolders"
        static let extraFileScopes = "search.extraFileScopes"
        static let defaultFileKinds = "search.defaultFileKinds"
        static let maxResults = "ui.maxResults"
        static let maxRankedResults = "ui.maxRankedResults"
        static let panelWidth = "ui.panelWidth"
        static let glassStyle = "ui.glassStyle"
        static let glassTintHex = "ui.glassTintHex"
        static let glassTintStrength = "ui.glassTintStrength"
        static let glassDimming = "ui.glassDimming"
        static let textContrast = "ui.textContrast"
        static let textShadow = "ui.textShadow"
        static let separateDarkTheme = "appearance.separateDarkTheme"
        static let darkTheme = "appearance.darkTheme"
        static let showsRowShortcuts = "appearance.showsRowShortcuts"
        static let showsMenuBarIcon = "appearance.showsMenuBarIcon"
        static let menuBarIconNoticeShown = "appearance.menuBarIconNoticeShown"
        static let launchAtLogin = "system.launchAtLogin"
        static let contactsEnabled = "contacts.enabled"
        static let contactPhoneAction = "contacts.phoneAction"
        static let controlReturnWebSearch = "launcher.controlReturnWebSearch"
        static let controlTapShowsActions = "launcher.controlTapShowsActions"
        static let fnShowsActions = "launcher.fnShowsActions"
        static let storeQueryHistory = "launcher.storeQueryHistory"
        static let restoreLastQuery = "launcher.restoreLastQuery"
        static let queryHistory = "launcher.queryHistory"
        static let lastQueryAt = "launcher.lastQueryAt"
        static let actionListPreviews = "launcher.actionListPreviews"
        static let caffeinateKeepsDisplayOn = "caffeinate.keepsDisplayOn"
        static let caffeinateNotifies = "caffeinate.notifies"
        static let webSearchEngines = "web.engines"
        static let knownDefaultEngineIDs = "web.knownDefaultEngineIDs"
        static let fallbackOrder = "web.fallbackOrder"
        static let urlHistoryEnabled = "urlHistory.enabled"
        static let urlHistoryRetention = "urlHistory.retention"
    }

    static let defaultAppScopes: [String] = [
        "/Applications",
        "/System/Applications",
        "/System/Applications/Utilities",
        "~/Applications",
        "/Applications/Xcode.app/Contents/Applications",
        "/Developer/Applications",
        "/System/Library/CoreServices/Applications",
        "/System/Library/PreferencePanes",
        "/Library/PreferencePanes",
        "~/Library/PreferencePanes",
        "/opt/homebrew/Cellar",
        "/usr/local/Cellar",
    ]

    static let defaultExtraFileScopes: [String] = [
        "~/Library/CloudStorage",
        "~/Library/Mobile Documents",
        "~/Library/Caches/Metadata",
    ]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        triggerModifier = ModifierKey(rawValue: defaults.string(forKey: Keys.triggerModifier) ?? "") ?? .option
        tapMaxInterval = defaults.object(forKey: Keys.tapMaxInterval) as? Double ?? 0.26
        tapReleaseGrace = defaults.object(forKey: Keys.tapReleaseGrace) as? Double ?? 0.3
        triggerMode = TriggerMode(rawValue: defaults.string(forKey: Keys.triggerMode) ?? "") ?? .doubleTap
        triggerHotkey = HotkeySetting.stored(
            keyCode: defaults.object(forKey: Keys.triggerHotkeyKeyCode) as? Int,
            modifiers: defaults.object(forKey: Keys.triggerHotkeyModifiers) as? Int,
            default: Self.defaultTriggerHotkey
        )
        appScopes = defaults.stringArray(forKey: Keys.appScopes) ?? Self.defaultAppScopes
        includeHomeFolders = defaults.object(forKey: Keys.includeHomeFolders) as? Bool ?? true
        extraFileScopes = defaults.stringArray(forKey: Keys.extraFileScopes) ?? Self.defaultExtraFileScopes
        if let raw = defaults.stringArray(forKey: Keys.defaultFileKinds) {
            defaultFileKinds = Set(raw.compactMap(ItemKind.init(rawValue:)))
        } else {
            defaultFileKinds = [.folder, .image, .textFile, .document]
        }
        maxResults = defaults.object(forKey: Keys.maxResults) as? Int ?? 9
        maxRankedResults = defaults.object(forKey: Keys.maxRankedResults) as? Int ?? 100
        panelWidth = defaults.object(forKey: Keys.panelWidth) as? Double ?? 680
        let style = PanelGlassStyle(rawValue: defaults.string(forKey: Keys.glassStyle) ?? "") ?? .regular
        glassStyle = style
        glassTintHex = defaults.string(forKey: Keys.glassTintHex) ?? Self.defaultGlassTintHex
        glassTintStrength = min(max(defaults.object(forKey: Keys.glassTintStrength) as? Double ?? 0, 0), 1)
        let isClear = style == .clear
        glassDimming = min(max(defaults.object(forKey: Keys.glassDimming) as? Double ?? (isClear ? Self.clearGlassDimming : 0), 0), 0.5)
        textContrast = TextContrastPreference(rawValue: defaults.string(forKey: Keys.textContrast) ?? "") ?? .automatic
        textShadow = defaults.object(forKey: Keys.textShadow) as? Bool ?? isClear
        separateDarkTheme = defaults.object(forKey: Keys.separateDarkTheme) as? Bool ?? false
        storedDarkTheme = Self.loadDarkTheme(defaults.data(forKey: Keys.darkTheme))
        showsRowShortcuts = defaults.object(forKey: Keys.showsRowShortcuts) as? Bool ?? true
        showsMenuBarIcon = defaults.object(forKey: Keys.showsMenuBarIcon) as? Bool ?? true
        menuBarIconNoticeShown = defaults.object(forKey: Keys.menuBarIconNoticeShown) as? Bool ?? false
        launchAtLogin = defaults.object(forKey: Keys.launchAtLogin) as? Bool ?? false
        contactsEnabled = defaults.object(forKey: Keys.contactsEnabled) as? Bool ?? true
        contactPhoneAction = ContactCard.PhonePreference(rawValue: defaults.string(forKey: Keys.contactPhoneAction) ?? "") ?? .copy
        controlReturnWebSearch = defaults.object(forKey: Keys.controlReturnWebSearch) as? Bool ?? true
        controlTapShowsActions = defaults.object(forKey: Keys.controlTapShowsActions) as? Bool ?? true
        fnShowsActions = defaults.object(forKey: Keys.fnShowsActions) as? Bool ?? false
        storeQueryHistory = defaults.object(forKey: Keys.storeQueryHistory) as? Bool ?? true
        restoreLastQuery = defaults.object(forKey: Keys.restoreLastQuery) as? Bool ?? true
        actionListPreviews = defaults.object(forKey: Keys.actionListPreviews) as? Bool ?? true
        queryHistory = QueryHistory(
            entries: defaults.stringArray(forKey: Keys.queryHistory) ?? [],
            lastRecordedAt: defaults.object(forKey: Keys.lastQueryAt) as? Date
        )
        caffeinateKeepsDisplayOn = defaults.object(forKey: Keys.caffeinateKeepsDisplayOn) as? Bool ?? true
        caffeinateNotifies = defaults.object(forKey: Keys.caffeinateNotifies) as? Bool ?? true
        if let data = defaults.data(forKey: Keys.webSearchEngines),
           let engines = try? JSONDecoder().decode([WebSearchEngine].self, from: data) {
            // 이전 버전 설정에 이번 버전의 새 기본 엔진을 합친다 (지운 기본 엔진은 되살리지 않는다)
            let known = defaults.stringArray(forKey: Keys.knownDefaultEngineIDs).map(Set.init)
            let merged = WebSearchEngine.merged(stored: engines, knownDefaultIDs: known)
            webSearchEngines = merged
            if merged != engines, let data = try? JSONEncoder().encode(merged) {
                defaults.set(data, forKey: Keys.webSearchEngines)
            }
        } else {
            webSearchEngines = WebSearchEngine.defaults
        }
        defaults.set(WebSearchEngine.defaults.map(\.id), forKey: Keys.knownDefaultEngineIDs)
        fallbackOrder = defaults.stringArray(forKey: Keys.fallbackOrder)
        urlHistoryEnabled = defaults.object(forKey: Keys.urlHistoryEnabled) as? Bool ?? true
        urlHistoryRetention = URLHistoryRetention(rawValue: defaults.string(forKey: Keys.urlHistoryRetention) ?? "") ?? .month
    }

    /// `~` 를 홈 디렉터리로 확장한 절대 경로
    static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    /// 파일 검색에 쓸 최종 범위 (존재하는 경로만)
    var resolvedFileScopes: [String] {
        var scopes: [String] = []
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if includeHomeFolders,
           let entries = try? FileManager.default.contentsOfDirectory(atPath: home) {
            for name in entries where !name.hasPrefix(".") && name != "Library" {
                let full = (home as NSString).appendingPathComponent(name)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                    scopes.append(full)
                }
            }
        }
        for raw in extraFileScopes {
            let full = Self.expand(raw)
            if FileManager.default.fileExists(atPath: full) { scopes.append(full) }
        }
        return scopes
    }

    var resolvedAppScopes: [String] {
        appScopes.map(Self.expand).filter { FileManager.default.fileExists(atPath: $0) }
    }
}

/// 패널 유리 스타일. SwiftUI 의 `Glass.regular` / `Glass.clear` 에 대응한다 (매핑은 Theme).
enum PanelGlassStyle: String, CaseIterable, Sendable {
    /// 일반: 뒤가 흐릿하게 비치는 기본 유리
    case regular
    /// 맑음: 더 투명한 유리. 배경이 복잡하면 어둡기·색조로 대비를 보강한다.
    case clear

    var title: String {
        switch self {
        case .regular: return "일반"
        case .clear: return "맑음"
        }
    }
}
