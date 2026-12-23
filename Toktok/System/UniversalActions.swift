import AppKit
import Observation
import ToktokCore

/// Universal Actions (alfred-8, results-nav-12, Alfred 의 File Selection 핫키에 대응): 전역 핫키를 누르면 Finder 에서 고른 파일(없으면 앞 앱에서
/// 고른 글자·URL)의 액션 목록이 런처에 바로 뜬다. 핫키는 `ToktokHotkeys.universalActions`, 선택 읽기는 `UniversalSelectionReader`,
/// 런처를 여는 쪽은 `UniversalActionsController` (GlobalHotkeyController 의 presenter).

/// 핫키 설정. 기본 ⌥⌘\ (Alfred 공개 도움말 cheatsheet 의 기본 조합). 키는 `universalActions.hotkey.keyCode` / `.modifiers` (-1 = 끔).
@MainActor
@Observable
final class UniversalActionsSettings {
    static let shared = UniversalActionsSettings()

    /// ⌥⌘\ (kVK_ANSI_Backslash 42)
    nonisolated static let defaultHotkey = HotkeyCombo(keyCode: 42, modifiers: [.option, .command])

    @ObservationIgnored private let defaults: UserDefaults

    var hotkey: HotkeyCombo? {
        didSet {
            defaults.set(hotkey?.keyCode ?? -1, forKey: Keys.keyCode)
            defaults.set(hotkey?.modifiers.rawValue ?? 0, forKey: Keys.modifiers)
        }
    }

    private enum Keys {
        static let keyCode = "universalActions.hotkey.keyCode"
        static let modifiers = "universalActions.hotkey.modifiers"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hotkey = HotkeySetting.stored(
            keyCode: defaults.object(forKey: Keys.keyCode) as? Int,
            modifiers: defaults.object(forKey: Keys.modifiers) as? Int,
            default: Self.defaultHotkey
        )
    }
}

/// 핫키를 누른 순간의 선택
enum UniversalSelection: Equatable {
    /// Finder 에서 고른 파일·폴더 (하나 이상)
    case files([URL])
    /// 앞 앱에서 고른 글자 (URL 일 수도 있다)
    case text(String)
    /// 고른 것이 없거나 읽지 못했다 (검색창에 보일 안내)
    case nothing(String)
}

/// 앞 앱의 선택을 읽는다. 앞 앱이 Finder 면 `FinderAutomation.selection()` (osascript, 메인 스레드 밖, 3초 제한, 자동화 권한은 처음 쓸 때
/// 시스템이 묻는다), 아니면 선택한 글자 (워크플로 핫키와 같은 `SelectedTextCapture`: 손쉬운 사용 API, 안 되면 ⌘C. 핫키가 ⌘C 조합이면
/// ⌘C 를 합성하지 않는다). 테스트는 세 이음매를 가짜로 넘긴다.
@MainActor
struct UniversalSelectionReader {
    var frontmostBundleID: () -> String?
    var finderSelection: () async -> FinderSelectionResult
    var selectedText: () async -> String?

    static let live = makeLive()

    /// 실제 읽기. 핫키는 누를 때마다 설정에서 읽는다 (설정 창에서 바꿀 수 있다).
    /// 테스트는 핫키와 선택 글자 캡처(⌘C 대체를 허락하는지 받는다)를 가짜로 넘기고 `selectedText` 만 부른다 (Finder·실제 선택에 닿지 않게).
    static func makeLive(
        hotkey: @escaping @MainActor () -> HotkeyCombo? = { UniversalActionsSettings.shared.hotkey },
        captureSelectedText: @escaping @MainActor (_ allowsCopyFallback: Bool) async -> String? = { allows in
            await SelectedTextCapture.capture(allowsCopyFallback: allows)
        }
    ) -> UniversalSelectionReader {
        UniversalSelectionReader(
            frontmostBundleID: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
            finderSelection: { await FinderAutomation.selection() },
            selectedText: {
                // 합성한 ⌘C 가 같은 핫키를 다시 누르지 않게 (워크플로 핫키와 같은 보호)
                let allows = UniversalSelectionReader.allowsCopyFallback(for: hotkey())
                return await captureSelectedText(allows)
            }
        )
    }

    /// 이 핫키로 불렸을 때 선택 글자를 ⌘C 합성으로 받아도 되는지. 핫키가 ⌘C 면 false (합성한 ⌘C 가 그 핫키를 다시 누른다).
    /// 핫키가 꺼져 있으면(nil) true.
    nonisolated static func allowsCopyFallback(for hotkey: HotkeyCombo?) -> Bool {
        hotkey?.allowsSynthesizedCopy ?? true
    }

    nonisolated static let finderBundleID = "com.apple.finder"

    static let noSelectionMessage = "고른 파일이나 글자가 없습니다. Finder 에서 파일을, 다른 앱에서 글자를 고른 뒤 누르세요."
    static let finderEmptyMessage = "Finder 에서 고른 항목이 없습니다."

    func read() async -> UniversalSelection {
        if frontmostBundleID() == Self.finderBundleID {
            return Self.selection(from: await finderSelection())
        }
        guard let text = await selectedText(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .nothing(Self.noSelectionMessage)
        }
        return .text(text)
    }

    /// Finder 선택 결과 → 런처에 넘길 선택 (거부·시간 초과·실패는 검색창 안내 문구)
    static func selection(from result: FinderSelectionResult) -> UniversalSelection {
        switch result {
        case .paths(let paths):
            let urls = paths.map { URL(fileURLWithPath: $0) }
            return urls.isEmpty ? .nothing(finderEmptyMessage) : .files(urls)
        case .denied:
            return .nothing(FinderAutomation.permissionMessage)
        case .timedOut:
            return .nothing(FinderAutomation.timeoutMessage)
        case .failed(let message):
            return .nothing("Finder 선택을 읽지 못했습니다: \(message)")
        }
    }
}

/// 런처 쪽 계약 (LauncherController 가 따른다, 테스트는 가짜)
@MainActor
protocol UniversalActionsPresenting: AnyObject {
    var isVisible: Bool { get }
    var currentQuery: String { get }
    func hide()
    /// 선택으로 런처를 액션 목록 모드로 연다 (고른 것이 없으면 안내만)
    func showUniversalActions(_ selection: UniversalSelection)
}

/// Universal Actions 핫키의 presenter: 눌림이 '열기'면 선택을 읽어 런처에 넘긴다 (GlobalHotkeyController 는 presenter 를 약하게 잡으므로
/// 이 객체는 `shared` 로 산다). 이미 보이면 GlobalHotkeyController 가 닫는다 (`ToktokHotkeys.universalActionsPressAction`).
@MainActor
final class UniversalActionsController: ClipboardViewerPresenting {
    static let shared = UniversalActionsController()

    weak var launcher: UniversalActionsPresenting?
    var reader: UniversalSelectionReader
    /// 마지막으로 시작한 선택 읽기 (테스트가 기다린다)
    private(set) var pendingRead: Task<Void, Never>?

    init(launcher: UniversalActionsPresenting? = nil, reader: UniversalSelectionReader = .live) {
        self.launcher = launcher
        self.reader = reader
    }

    var isVisible: Bool { launcher?.isVisible ?? false }
    var currentQuery: String { launcher?.currentQuery ?? "" }

    /// 선택을 읽어 런처에 넘긴다. 읽기를 시작할 때 닫혀 있던 런처가 결과가 왔을 때 열려 있으면(그 사이 사용자가 더블 탭 등으로 엶)
    /// 결과를 버린다: 그 런처의 입력을 빈 검색창과 액션 목록으로 덮지 않게.
    func show(source: LauncherController.Invocation, query: String?) {
        pendingRead?.cancel()
        let reader = self.reader
        let wasVisible = isVisible
        pendingRead = Task { [weak self] in
            let selection = await reader.read()
            guard !Task.isCancelled, let self else { return }
            guard wasVisible || !self.isVisible else {
                DebugLog.log("universal actions: launcher opened while reading the selection, result dropped")
                return
            }
            self.launcher?.showUniversalActions(selection)
        }
    }

    func hide() {
        launcher?.hide()
    }
}
