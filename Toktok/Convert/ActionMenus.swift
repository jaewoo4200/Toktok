import Foundation
import ToktokCore

/// 하위 항목이 있는 파일 액션 (2단 메뉴의 첫 단: "이미지로 ▸ JPG PNG …", "회전 ▸ 왼쪽 90° …").
/// 휠은 이 칸에 머무르면(또는 드롭하면) 하위 항목으로 바꿔 보여 주고, 검색창의 액션 목록은 ↩ 로 하위 목록에 들어간다.
@MainActor
protocol FileActionMenu: FileAction {
    /// 이 입력에 적용되는 하위 항목 (표시 순서)
    func children(for urls: [URL]) -> [any FileAction]
}

/// 검색창 액션 목록용: 항목 하나에 대한 하위 액션
@MainActor
protocol ItemActionMenu: ItemAction {
    func childActions(for item: SearchItem) -> [any ItemAction]
}

/// 레지스트리가 목록을 만들 때 입력에 따라 여러 칸으로 펼쳐지는 액션 (변환 메뉴: 대상이 적으면 한 단, 많으면 묶음).
@MainActor
protocol ExpandingFileAction: FileAction {
    func expanded(for urls: [URL]) -> [any FileAction]
}

extension ActionRegistry {
    /// 등록된 액션을 입력에 맞게 펼친다 (ExpandingFileAction 만 바뀐다). `fileActions(for:)`·`actions(for:)` 가 부른다.
    static func expand(_ actions: [ItemAction], for urls: [URL]) -> [ItemAction] {
        actions.flatMap { action -> [ItemAction] in
            guard let expanding = action as? ExpandingFileAction else { return [action] }
            return expanding.expanded(for: urls).compactMap { $0 as? ItemAction }
        }
    }
}

/// 고정된 하위 액션들을 묶는 메뉴 (도구의 "회전", "자르기", "크기 줄이기" 등). 하위 항목 중 하나라도 적용되면 보인다.
/// 적용되는 하위 항목이 하나뿐이면 그 항목이 그대로 대신 보인다 (`expanded`).
@MainActor
final class FileActionGroup: FileActionMenu, ItemActionMenu, ExpandingFileAction, ItemAction {
    let id: String
    let title: String
    let symbol: String
    let category: ActionCategory
    let shortcutHint: String? = "›"
    let members: [any FileAction]

    init(id: String, title: String, symbol: String, category: ActionCategory, members: [any FileAction]) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.category = category
        self.members = members
    }

    func children(for urls: [URL]) -> [any FileAction] {
        members.filter { $0.canHandle(urls) }
    }

    func canHandle(_ urls: [URL]) -> Bool {
        members.contains { $0.canHandle(urls) }
    }

    /// 하위 항목이 모두 실행할 수 없으면 첫 이유
    func unavailableReason(for urls: [URL]) -> String? {
        let reasons = children(for: urls).map { $0.unavailableReason(for: urls) }
        guard !reasons.isEmpty, reasons.allSatisfy({ $0 != nil }) else { return nil }
        return reasons.first ?? nil
    }

    func expanded(for urls: [URL]) -> [any FileAction] {
        let children = children(for: urls)
        return children.count == 1 ? children : [self]
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        throw ActionError.failed("\(title): 하위 항목을 고르세요")
    }

    func childActions(for item: SearchItem) -> [any ItemAction] {
        guard let url = item.url else { return [] }
        return children(for: [url]).compactMap { $0 as? ItemAction }
    }
}
