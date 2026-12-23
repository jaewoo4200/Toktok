import AppKit
import ToktokCore

/// URL 기록 항목의 payload 키 (기록에서 지울 주소)
enum URLHistoryPayload {
    static let url = "urlHistory.url"
}

/// 주소 열기·URL 기록 액션 등록 (`FeatureActions.register` 가 한 줄로 부른다)
@MainActor
enum URLActions {
    static func register(in registry: ActionRegistry) {
        registry.register(OpenTypedURLAction())
        registry.register(URLHistoryDeleteAction())
        registry.register(URLHistoryClearAllAction())
    }
}

/// ↩ (친 주소, URL 기록): 기본 브라우저에서 열고 URL 기록에 남긴다
@MainActor
final class OpenTypedURLAction: ItemAction {
    static let actionID = "openTypedURL"
    let id = OpenTypedURLAction.actionID
    let title = "브라우저에서 열기"
    let symbol = "safari"
    let shortcutHint: String? = "↩"

    private let store: URLHistoryStore
    private let open: @MainActor (URL) -> Bool

    /// 테스트는 임시 폴더 저장소와 가짜 열기를 넘긴다 (브라우저를 띄우지 않게)
    init(store: URLHistoryStore = .shared, open: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.store = store
        self.open = open
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[ActionRegistry.defaultActionPayloadKey] == id && OpenURLAction.url(of: item) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let url = OpenURLAction.url(of: item) else { throw ActionError.failed("URL 이 없습니다") }
        guard open(url) else { throw ActionError.failed("열 수 없습니다: \(url.absoluteString)") }
        store.record(url)
    }
}

/// fn⌫ · 액션 목록 (URL 기록 항목): 이 주소를 기록에서 지운다 (패널은 닫지 않는다)
@MainActor
final class URLHistoryDeleteAction: ItemAction {
    static let actionID = "urlHistoryDelete"
    let id = URLHistoryDeleteAction.actionID
    let title = "기록에서 삭제"
    let symbol = "trash"
    let shortcutHint: String? = "fn⌫"
    /// 지운 주소를 학습에 다시 남기지 않는다
    let recordsUsage = false

    private let store: URLHistoryStore

    init(store: URLHistoryStore = .shared) {
        self.store = store
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[URLHistoryPayload.url] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let url = item.payload[URLHistoryPayload.url] else { throw ActionError.failed("기록이 없습니다") }
        store.remove(url)
    }
}

/// 액션 목록 (URL 기록 항목): 기록 전체 삭제 (확인 창, 취소하면 아무것도 지우지 않는다)
@MainActor
final class URLHistoryClearAllAction: ItemAction {
    let id = "urlHistoryClearAll"
    let title = "URL 기록 모두 지우기"
    let symbol = "trash.slash"
    let shortcutHint: String? = nil
    let recordsUsage = false

    private let store: URLHistoryStore
    private let confirm: @MainActor () throws -> Void

    init(
        store: URLHistoryStore = .shared,
        confirm: @escaping @MainActor () throws -> Void = {
            try ConfirmationPrompt.confirm(title: "URL 기록을 모두 지울까요?", message: "검색창에서 연 주소 기록이 모두 지워집니다. 되돌릴 수 없습니다.", confirmTitle: "모두 지우기")
        }
    ) {
        self.store = store
        self.confirm = confirm
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[URLHistoryPayload.url] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try confirm()
        store.removeAll()
    }
}
