import AppKit
import ToktokCore

/// 연동 기능(배터리, Music, 1Password, 사용자 정의 명령)과 연락처 추가 액션(이메일, iMessage, 워크플로로 보내기)의 등록.
/// `ActionRegistry.makeDefault()` 가 한 줄로 부른다. 각 항목의 ↩ 는 payload["defaultAction"] 으로 정해지고,
/// ⌘↩ 는 앞서 등록된 파일·연락처 액션이 처리할 수 없는 항목(1Password)에서만 여기 것이 실행된다.
@MainActor
enum IntegrationActions {
    static func register(in registry: ActionRegistry) {
        // 배터리 (F-10)
        registry.register(OpenBatterySettingsAction())
        // Music (F-15)
        registry.register(MusicCommandAction())
        registry.register(MusicUtilityAction())
        // 연락처 확장 (F-07): 이메일·iMessage 는 액션 목록과 `email`/`im` 키워드의 ↩, 워크플로 Contact Action 은 액션 목록
        registry.register(ComposeEmailAction())
        registry.register(IMessageAction())
        registry.register(ContactWorkflowMenuAction())
        // 1Password: 웹사이트 항목 ↩ 브라우저, ⌘↩ 1Password 앱
        registry.register(OpenOnePasswordWebsiteAction())
        registry.register(OpenInOnePasswordAction(), trigger: .command_)
        registry.register(RefreshOnePasswordAction())
        // 사용자 정의 명령 (F-55)
        registry.register(RunCustomCommandAction())
    }
}

/// URL 을 여는 곳 (테스트는 가짜). `bundleID` 를 주면 그 앱으로 연다.
@MainActor
protocol URLOpening: AnyObject {
    func open(_ url: URL, bundleID: String?) -> Bool
}

/// NSWorkspace 로 연다. 앱을 지정했는데 그 앱이 없거나 그 주소를 처리한다고 등록하지 않았으면 시스템 기본 처리기로 연다.
/// 지정한 앱으로 여는 데 실패하면(앱이 뜨지 못함) 기본 처리기로 다시 연다.
@MainActor
final class WorkspaceURLOpener: URLOpening {
    static let shared = WorkspaceURLOpener()

    func open(_ url: URL, bundleID: String?) -> Bool {
        if let bundleID, !bundleID.isEmpty, Self.canOpen(url, withBundleID: bundleID),
           let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else { return }
                DebugLog.log("open with \(bundleID) failed: \(error.localizedDescription) — falling back to the default handler")
                Task { @MainActor in NSWorkspace.shared.open(url) }
            }
            return true
        }
        return NSWorkspace.shared.open(url)
    }

    /// 그 앱이 이 주소(스킴)를 처리한다고 등록했는지
    static func canOpen(_ url: URL, withBundleID bundleID: String) -> Bool {
        NSWorkspace.shared.urlsForApplications(toOpen: url).contains { Bundle(url: $0)?.bundleIdentifier == bundleID }
    }
}

extension URLOpening {
    /// 문자열 주소를 열고, 못 열면 `failure` 문구로 던진다
    func open(_ string: String?, bundleID: String? = nil, failure: String) throws {
        guard let string, let url = URL(string: string), open(url, bundleID: bundleID) else {
            throw ActionError.failed(failure)
        }
    }
}

/// ↩ (배터리 줄): 시스템 설정 › 배터리
@MainActor
final class OpenBatterySettingsAction: ItemAction {
    static let actionID = "batterySettings"
    static let settingsURL = "x-apple.systempreferences:com.apple.Battery-Settings.extension"
    let id = OpenBatterySettingsAction.actionID
    let title = "배터리 설정 열기"
    let symbol = "gearshape"
    let shortcutHint: String? = "↩"
    private let opener: URLOpening

    init(opener: URLOpening = WorkspaceURLOpener.shared) {
        self.opener = opener
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[BatteryPayload.row] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try opener.open(Self.settingsURL, failure: "시스템 설정을 열 수 없습니다")
    }
}
