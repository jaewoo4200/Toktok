import AppKit
import Observation
import ToktokCore

/// 런처를 여는 방식 (clipboard-snippets-ui-22, Alfred 의 General > Alfred Hotkey: 기본 ⌥Space, 수정키 더블 탭도 고를 수 있다)
enum TriggerMode: String, CaseIterable, Sendable {
    /// 수정키 더블 탭만 (톡톡의 지금까지 동작, 기본)
    case doubleTap
    /// 키 조합 핫키만
    case hotkey
    /// 둘 다
    case both

    var usesDoubleTap: Bool { self != .hotkey }
    var usesHotkey: Bool { self != .doubleTap }

    var title: String {
        switch self {
        case .doubleTap: return "더블 탭"
        case .hotkey: return "키 조합"
        case .both: return "둘 다"
        }
    }

    /// 메뉴 막대 "톡톡 열기" 옆에 보일 호출 키: "⌥⌥", "⌥Space", "⌥⌥ · ⌥Space" (핫키가 없으면 더블 탭만).
    /// 실제로 열리는 키를 보이려면 `mode` 에 `effective(...)` 값을 넘긴다.
    static func shortcutText(mode: TriggerMode, modifier: ModifierKey, hotkey: HotkeyCombo?) -> String {
        let tap = modifier.symbol + modifier.symbol
        guard mode.usesHotkey, let hotkey else { return tap }
        return mode.usesDoubleTap ? "\(tap) · \(hotkey.displayString())" : hotkey.displayString()
    }

    // MARK: - 실제로 여는 방식 (리뷰 D 12·29번: '키 조합만' 이어도 런처를 여는 키보드 길이 하나는 남게)

    /// 설정한 호출 방식과 런처 호출 핫키 상태로 본, 지금 실제로 런처를 여는 방식.
    /// 키 조합을 쓰는데 핫키로 열 수 없음이 확실하면(`hotkeyIsUnavailable`) 핫키를 빼고 더블 탭으로 되돌린다.
    /// 다른 앱(Alfred 등)이 같은 조합을 먼저 쥔 경우는 OS 가 알려 주지 않아 `.registered` 로 보이므로 되돌리지 못한다.
    static func effective(mode: TriggerMode, hotkey: HotkeyCombo?, hotkeyStatus: GlobalHotkeyController.Status) -> TriggerMode {
        guard mode.usesHotkey else { return .doubleTap }
        return hotkeyIsUnavailable(hotkey: hotkey, status: hotkeyStatus) ? .doubleTap : mode
    }

    /// 더블 탭으로 런처를 여는지 (`ModifierTapMonitor.feed` 의 가드)
    static func allowsDoubleTap(mode: TriggerMode, hotkey: HotkeyCombo?, hotkeyStatus: GlobalHotkeyController.Status) -> Bool {
        effective(mode: mode, hotkey: hotkey, hotkeyStatus: hotkeyStatus).usesDoubleTap
    }

    /// 호출 핫키로 런처를 열 수 없음이 확실한지: 핫키가 비었거나, 꺼짐·등록 실패(OS 거절·등록할 수 없는 조합)·워크플로 충돌.
    /// 시작 전(`.stopped`)과 녹화 중(`.suspended`)은 아니다. `.stopped` 는 전역 입력을 맡지 않은 인스턴스(와 테스트 host)인데,
    /// 그때는 맡은 인스턴스가 핫키를 쥐고 있으므로 여기서 더블 탭으로 되돌리면 '키 조합만' 을 고른 사용자의 더블 탭에 두 번째 인스턴스의 런처가 뜬다.
    /// `.suspended` 는 녹화 칸이 잠시 푼 것이라 곧 다시 등록된다.
    static func hotkeyIsUnavailable(hotkey: HotkeyCombo?, status: GlobalHotkeyController.Status) -> Bool {
        guard hotkey != nil else { return true }
        switch status {
        case .registered, .stopped, .suspended: return false
        case .off, .failed, .workflowConflict: return true
        }
    }

    /// 설정 칸 경고: '키 조합만' 인데 더블 탭으로 되돌아갔을 때 그 사실 (아니면 nil)
    static func doubleTapFallbackNotice(
        mode: TriggerMode, modifier: ModifierKey, hotkey: HotkeyCombo?, hotkeyStatus: GlobalHotkeyController.Status
    ) -> String? {
        guard !mode.usesDoubleTap, effective(mode: mode, hotkey: hotkey, hotkeyStatus: hotkeyStatus) == .doubleTap else { return nil }
        let tap = modifier.symbol + modifier.symbol
        if hotkey == nil {
            return "호출 핫키가 없어 \(tap) 더블 탭으로 엽니다 — 핫키를 녹화하면 키 조합으로만 엽니다"
        }
        return "호출 핫키가 등록되지 않아 \(tap) 더블 탭으로도 엽니다 — 등록되면 다시 키 조합으로만 엽니다"
    }

    /// 시작 안내 머리말의 첫 문장: 런처를 여는 방법 (`mode` 에는 `effective(...)` 값을 넘긴다)
    static func openingSentence(mode: TriggerMode, modifier: ModifierKey, hotkey: HotkeyCombo?) -> String {
        let tap = "\(modifier.symbol) 키를 두 번 톡톡 누르"
        guard mode.usesHotkey, let hotkey else { return "\(tap)면 런처가 열립니다." }
        let key = "\(hotkey.displayString()) 를 누르면"
        return mode.usesDoubleTap ? "\(tap)거나 \(key) 런처가 열립니다." : "\(key) 런처가 열립니다."
    }
}

/// 핫키 설정을 UserDefaults 에 키 코드·수정키 rawValue 두 값으로 저장하는 규칙 (클립보드 뷰어 핫키와 같다)
enum HotkeySetting {
    /// 저장된 값 → 핫키. 저장한 적이 없으면(`keyCode` nil) `default`, 키 코드가 음수면 끔(nil).
    nonisolated static func stored(keyCode: Int?, modifiers: Int?, default fallback: HotkeyCombo?) -> HotkeyCombo? {
        guard let keyCode else { return fallback }
        guard keyCode >= 0 else { return nil }
        return HotkeyCombo(keyCode: keyCode, modifiers: AlfredModifiers(rawValue: modifiers ?? 0))
    }
}

/// 스니펫 뷰어 전용 전역 핫키 설정 (clipboard-snippets-ui-10, Alfred 의 Snippets Viewer 핫키). 기본은 없음 — Alfred 공개 도움말에 기본 조합이 없다.
/// 키는 `snippets.viewerHotkey.keyCode` / `.modifiers` (-1 = 끔).
@MainActor
@Observable
final class SnippetViewerHotkeySettings {
    static let shared = SnippetViewerHotkeySettings()

    @ObservationIgnored private let defaults: UserDefaults

    var hotkey: HotkeyCombo? {
        didSet {
            defaults.set(hotkey?.keyCode ?? -1, forKey: Keys.keyCode)
            defaults.set(hotkey?.modifiers.rawValue ?? 0, forKey: Keys.modifiers)
        }
    }

    private enum Keys {
        static let keyCode = "snippets.viewerHotkey.keyCode"
        static let modifiers = "snippets.viewerHotkey.modifiers"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hotkey = HotkeySetting.stored(
            keyCode: defaults.object(forKey: Keys.keyCode) as? Int,
            modifiers: defaults.object(forKey: Keys.modifiers) as? Int,
            default: nil
        )
    }
}

/// 스니펫 키워드 칸(쉼표로 여러 개)의 키워드를 적힌 순서대로 (첫 값이 뷰어 핫키·'모든 스니펫' 줄이 채울 키워드)
enum SnippetViewerKeywords {
    nonisolated static func ordered(_ raw: String) -> [String] {
        var seen = Set<String>()
        return raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && !$0.contains(where: \.isWhitespace) && seen.insert($0).inserted }
    }
}

extension CarbonHotkeyRegistrar {
    /// 런처 호출 핫키의 서명 ('TOKL')
    static let launcherSignature: OSType = 0x544F_4B4C
    /// 스니펫 뷰어 핫키의 서명 ('TOKS')
    static let snippetViewerSignature: OSType = 0x544F_4B53
    /// Universal Actions 핫키의 서명 ('TOKU')
    static let universalActionsSignature: OSType = 0x544F_4B55
}

/// 톡톡 전역 핫키의 종류 (설정 칸 경고에서 자기 자신을 빼는 데 쓴다)
enum ToktokHotkeyKind: CaseIterable {
    case clipboardViewer
    case launcher
    case snippetViewer
    case universalActions

    var name: String {
        switch self {
        case .clipboardViewer: return "클립보드 뷰어 핫키"
        case .launcher: return "런처 호출 핫키"
        case .snippetViewer: return "스니펫 뷰어 핫키"
        case .universalActions: return "선택 항목 액션 핫키"
        }
    }
}

/// 톡톡의 전역 핫키 묶음: 클립보드 뷰어(`ClipboardHotkeyController.shared`), 런처 호출(`launcher`), 스니펫 뷰어(`snippetViewer`).
/// 모두 `GlobalHotkeyController` 이고, 시작은 전역 입력을 맡은 인스턴스만 (AppDelegate → OwnedFeatures).
@MainActor
enum ToktokHotkeys {
    /// 런처 호출 핫키: 호출 방식이 키 조합을 쓸 때 `SettingsStore.triggerHotkey`. 누르면 런처를 열고 닫는다 (더블 탭과 같다).
    static let launcher = GlobalHotkeyController(
        name: ToktokHotkeyKind.launcher.name,
        source: .launcherHotkey,
        registrar: CarbonHotkeyRegistrar(signature: CarbonHotkeyRegistrar.launcherSignature),
        hotkey: { SettingsStore.shared.launcherHotkey },
        pressAction: launcherPressAction,
        otherHotkeys: { activeCombos(excluding: .launcher) }
    )

    /// 스니펫 뷰어 핫키: 스니펫 기능이 켜져 있을 때 `SnippetViewerHotkeySettings.hotkey`. 누르면 런처를 `snip ` 으로 연다 (열린 뷰어면 닫는다).
    static let snippetViewer = GlobalHotkeyController(
        name: ToktokHotkeyKind.snippetViewer.name,
        source: .snippetHotkey,
        registrar: CarbonHotkeyRegistrar(signature: CarbonHotkeyRegistrar.snippetViewerSignature),
        hotkey: { snippetViewerHotkey(settings: .shared, features: .shared) },
        pressAction: { isVisible, query in
            snippetViewerPressAction(isVisible: isVisible, query: query, keywordField: FeatureSettings.shared.snippetKeyword)
        },
        otherHotkeys: { activeCombos(excluding: .snippetViewer) }
    )

    /// Universal Actions 핫키 (alfred-8, 기본 ⌥⌘\): `UniversalActionsSettings.hotkey`. 누르면 Finder 선택(또는 앞 앱의 선택 글자)의 액션 목록을
    /// 런처에 연다. presenter 는 `UniversalActionsController.shared` (선택을 읽어 `LauncherController.showUniversalActions` 로 넘긴다).
    static let universalActions = GlobalHotkeyController(
        name: ToktokHotkeyKind.universalActions.name,
        source: .universalActionsHotkey,
        registrar: CarbonHotkeyRegistrar(signature: CarbonHotkeyRegistrar.universalActionsSignature),
        hotkey: { UniversalActionsSettings.shared.hotkey },
        pressAction: universalActionsPressAction,
        otherHotkeys: { activeCombos(excluding: .universalActions) }
    )

    /// Universal Actions 핫키의 눌림: 런처가 보이면 닫고, 아니면 연다 (질의 없이 — presenter 가 선택의 액션 목록을 띄운다)
    nonisolated static func universalActionsPressAction(isVisible: Bool, query: String) -> GlobalHotkeyController.PressAction {
        isVisible ? .hide : .open(query: nil)
    }

    /// 런처 호출 핫키의 눌림: 보이면 닫고 아니면 연다 (질의는 평소처럼 — 마지막 입력 되살리기 포함)
    nonisolated static func launcherPressAction(isVisible: Bool, query: String) -> GlobalHotkeyController.PressAction {
        isVisible ? .hide : .open(query: nil)
    }

    /// 스니펫 뷰어 핫키의 눌림: 열린 런처가 스니펫 키워드 모드면 닫고, 아니면 첫 스니펫 키워드 + 공백으로 연다
    nonisolated static func snippetViewerPressAction(isVisible: Bool, query: String, keywordField: String) -> GlobalHotkeyController.PressAction {
        let keywords = SnippetViewerKeywords.ordered(keywordField)
        return GlobalHotkeyController.viewerPressAction(
            isVisible: isVisible, query: query, keywords: keywords.isEmpty ? [FeatureSettings.Defaults.snippetKeyword] : keywords
        )
    }

    /// 등록할 스니펫 뷰어 핫키: 스니펫 기능이 꺼져 있으면 없음
    static func snippetViewerHotkey(settings: SnippetViewerHotkeySettings, features: FeatureSettings) -> HotkeyCombo? {
        features.snippetsEnabled ? settings.hotkey : nil
    }

    /// 지금 실제로 런처를 여는 호출 방식 (설정 + 이 인스턴스의 런처 호출 핫키 상태, `TriggerMode.effective`). 메뉴 막대 제목·시작 안내가 쓴다.
    static func effectiveTriggerMode(settings: SettingsStore) -> TriggerMode {
        TriggerMode.effective(mode: settings.triggerMode, hotkey: settings.triggerHotkey, hotkeyStatus: launcher.status)
    }

    /// 녹화 칸이 녹화를 시작·끝낼 때: 톡톡의 모든 전역 핫키(세 개 + 워크플로)를 잠시 풀고 다시 맞춘다
    static func setRecording(_ recording: Bool) {
        ClipboardHotkeyController.shared.isSuspended = recording
        launcher.isSuspended = recording
        snippetViewer.isSuspended = recording
        universalActions.isSuspended = recording
        WorkflowHotkeyController.shared.isSuspended = recording
        MusicHotkeyController.shared.isSuspended = recording
    }

    /// 지금 켜진 톡톡 핫키들의 (이름, 조합). 설정 칸에서 겹침을 경고하는 데 쓴다 (`excluding` 은 그 칸 자신).
    static func activeCombos(excluding kind: ToktokHotkeyKind) -> [(name: String, combo: HotkeyCombo)] {
        let combos: [(ToktokHotkeyKind, HotkeyCombo?)] = [
            (.clipboardViewer, ClipboardHistory.shared.settings.viewerHotkey),
            (.launcher, SettingsStore.shared.launcherHotkey),
            (.snippetViewer, snippetViewerHotkey(settings: .shared, features: .shared)),
            (.universalActions, UniversalActionsSettings.shared.hotkey),
        ]
        let own: [(name: String, combo: HotkeyCombo)] = combos.compactMap { entry in
            guard entry.0 != kind, let combo = entry.1 else { return nil }
            return (entry.0.name, combo)
        }
        return own + musicCombos(settings: .shared)
    }

    /// 켜져 있는 Music 핫키 (미니 플레이어 핫키, ⌃⌘ 화살표 재생 제어). 다른 핫키 칸의 겹침 경고에 함께 넣는다.
    static func musicCombos(settings: IntegrationSettings) -> [(name: String, combo: HotkeyCombo)] {
        guard settings.musicEnabled else { return [] }
        var result: [(name: String, combo: HotkeyCombo)] = []
        if let player = settings.musicPlayerHotkey { result.append(("Music 미니 플레이어 핫키", player)) }
        if settings.musicHotkeysEnabled {
            result += MusicHotkeyController.mediaHotkeys.map { ("Music 재생 제어 핫키", $0.combo) }
        }
        return result
    }

    /// 종료 때 등록을 푼다 (클립보드 뷰어 핫키는 `AppDelegate.releaseClipboardResources`)
    static func stopLauncherAndSnippetViewer() {
        launcher.stop()
        snippetViewer.stop()
        universalActions.stop()
    }
}
