import AppKit
import ToktokCore

/// ↩ (1Password 웹사이트 항목): 기본 브라우저로 사이트 열기
@MainActor
final class OpenOnePasswordWebsiteAction: ItemAction {
    static let actionID = "onePasswordWebsite"
    let id = OpenOnePasswordWebsiteAction.actionID
    let title = "웹사이트 열기"
    let symbol = "safari"
    let shortcutHint: String? = "↩"
    private let opener: URLOpening

    init(opener: URLOpening = WorkspaceURLOpener.shared) {
        self.opener = opener
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[OnePasswordPayload.website] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try opener.open(item.payload[OnePasswordPayload.website], failure: "웹사이트를 열 수 없습니다")
    }
}

/// ⌘↩ (1Password 항목, 웹사이트가 없으면 ↩): 1Password 앱에서 항목 보기
@MainActor
final class OpenInOnePasswordAction: ItemAction {
    static let actionID = "onePasswordApp"
    let id = OpenInOnePasswordAction.actionID
    let title = "1Password 에서 보기"
    let symbol = "lock.rectangle"
    let shortcutHint: String? = "⌘↩"
    private let opener: URLOpening

    init(opener: URLOpening = WorkspaceURLOpener.shared) {
        self.opener = opener
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[OnePasswordPayload.appURL] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try opener.open(item.payload[OnePasswordPayload.appURL], failure: "1Password 앱을 열 수 없습니다")
    }
}

/// ↩ ("1Password 목록 다시 읽기")
@MainActor
final class RefreshOnePasswordAction: ItemAction {
    static let actionID = "onePasswordRefresh"
    let id = RefreshOnePasswordAction.actionID
    let title = "다시 읽기"
    let symbol = "arrow.clockwise"
    let shortcutHint: String? = "↩"
    private let store: OnePasswordStore

    init(store: OnePasswordStore = .shared) {
        self.store = store
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[OnePasswordPayload.refresh] != nil
    }

    func perform(_ item: SearchItem) async throws {
        await store.load(force: true)
        if case .failed(let error) = store.state { throw error }
        LargeTypeController.shared.show("1Password 항목 \(store.items.count)개", autoDismiss: .seconds(2))
    }
}
