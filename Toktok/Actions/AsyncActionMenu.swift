import Foundation
import ToktokCore

/// 하위 목록을 비동기로 만드는 액션 묶음 (앱의 '최근 문서': Spotlight 질의). 검색창 액션 목록은 들어갈 때 '불러오는 중…' 줄을 먼저 보이고,
/// 결과가 오면 그 목록으로 바꾼다 (그 사이 다른 목록으로 옮겼으면 버린다). 결과가 비면 `emptyChildrenMessage` 안내 줄 하나.
/// 동기 묶음(`ItemActionMenu`)과 달리 휠에는 나오지 않는다 (휠은 하위 항목을 바로 그려야 한다).
@MainActor
protocol AsyncItemActionMenu: ItemAction {
    func loadChildActions(for item: SearchItem) async -> [any ItemAction]
    /// 하위 목록이 비었을 때 보일 문구 (예: "최근에 연 문서가 없습니다")
    var emptyChildrenMessage: String { get }
}

/// 액션 목록 안의 안내 줄 ('불러오는 중…', '최근에 연 문서가 없습니다'). 어떤 항목도 처리하지 않고, ↩ 해도 아무 일이 없다
/// (LauncherViewModel 이 실행하지 않는다).
@MainActor
final class ActionListNotice: ItemAction {
    let id: String
    let title: String
    let symbol: String
    let shortcutHint: String? = nil

    init(id: String, title: String, symbol: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
    }

    func canHandle(_ item: SearchItem) -> Bool { false }
    func perform(_ item: SearchItem) async throws {}

    static func loading() -> ActionListNotice {
        ActionListNotice(id: "notice.loading", title: "불러오는 중…", symbol: "hourglass")
    }

    static func empty(_ message: String) -> ActionListNotice {
        ActionListNotice(id: "notice.empty", title: message, symbol: "tray")
    }
}

/// 액션 목록 줄에 마우스를 올렸을 때 보일 글자를 따로 정하는 액션 (최근 문서: 전체 경로). 없으면 제목.
@MainActor
protocol ActionHelpText {
    var helpText: String? { get }
}
