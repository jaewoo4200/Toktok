import Foundation
import ToktokCore

/// 파일 버퍼 (Alfred 의 File Buffer, results-nav-8): 결과 목록에서 파일을 여러 개 모아 한 번에 액션을 실행한다.
/// ⌥↑ 넣기·빼기, ⌥↓ 넣고 다음 줄, ⌥← 마지막 빼기, ⌥→ 버퍼 전체에 액션 목록, ⌥⌫ 비우기. 런처를 닫으면(액션을 실행한 뒤 포함) 비운다.
/// 값 타입이고 바꾸는 함수는 새 버퍼를 돌려준다. 경로가 있는 항목(파일·폴더·앱)만 들어간다. 같은 경로는 한 번만.
struct FileBuffer: Equatable {
    struct Entry: Equatable {
        var path: String
        var title: String
    }

    /// 넣은 순서대로
    let entries: [Entry]

    init(entries: [Entry] = []) {
        self.entries = entries
    }

    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }
    var urls: [URL] { entries.map { URL(fileURLWithPath: $0.path) } }

    func contains(path: String?) -> Bool {
        guard let path, !path.isEmpty else { return false }
        return entries.contains { $0.path == path }
    }

    /// 버퍼에 넣을 수 있는 항목 (경로가 있다)
    static func canBuffer(_ item: SearchItem) -> Bool {
        item.path?.isEmpty == false
    }

    /// 들어 있으면 빼고, 없으면 끝에 넣는다
    func toggling(_ item: SearchItem) -> FileBuffer {
        guard let path = item.path, !path.isEmpty else { return self }
        if contains(path: path) { return FileBuffer(entries: entries.filter { $0.path != path }) }
        return adding(item)
    }

    /// 없으면 끝에 넣는다 (있으면 그대로)
    func adding(_ item: SearchItem) -> FileBuffer {
        guard let path = item.path, !path.isEmpty, !contains(path: path) else { return self }
        return FileBuffer(entries: entries + [Entry(path: path, title: item.title)])
    }

    func removingLast() -> FileBuffer {
        FileBuffer(entries: Array(entries.dropLast()))
    }

    // MARK: - 액션 목록의 대상

    static let itemID = "buffer:files"

    static func isBufferItem(_ item: SearchItem) -> Bool {
        item.id == itemID
    }

    /// ⌥→ 액션 목록 머리에 보일 항목 ("버퍼의 항목 3개", 이름들). 경로가 없어 단일 파일 액션은 이 항목을 처리하지 않는다 (버퍼 액션만).
    var item: SearchItem {
        SearchItem(
            id: Self.itemID,
            title: "버퍼의 항목 \(count)개",
            subtitle: entries.map(\.title).joined(separator: ", "),
            kind: .other,
            icon: .systemSymbol("tray.full"),
            payload: [LargeTypePayload.text: entries.map(\.path).joined(separator: "\n")]
        )
    }
}

/// 버퍼의 모든 파일에 파일 액션 하나를 실행하는 액션 목록 줄 (FileAction 은 원래 여러 URL 을 받는다).
/// 항목은 버퍼 항목(`FileBuffer.item`)만 처리하고, 실행할 때는 묶어 둔 URL 들을 넘긴다. 하위 메뉴가 있는 액션은 `BufferedFileActionMenu`.
@MainActor
class BufferedFileAction: ItemAction {
    let base: any FileAction
    let urls: [URL]

    init(base: any FileAction, urls: [URL]) {
        self.base = base
        self.urls = urls
    }

    var id: String { base.id }
    var title: String { base.title }
    var symbol: String { base.symbol }
    var category: ActionCategory { base.category }
    /// 하위 메뉴 표시(›)는 그대로, 수정키 단축키(⌘↩ 등)는 버퍼 목록에서 쓰지 않으므로 뺀다
    var shortcutHint: String? { self is ItemActionMenu ? "›" : nil }

    func canHandle(_ item: SearchItem) -> Bool {
        FileBuffer.isBufferItem(item) && !urls.isEmpty
    }

    func perform(_ item: SearchItem) async throws {
        if let reason = base.unavailableReason(for: urls) { throw ActionError.failed(reason) }
        _ = try await base.perform(urls)
    }

    /// 하위 메뉴가 있는 파일 액션(변환 ▸ …)은 메뉴로, 나머지는 그대로 감싼다
    static func wrap(_ action: any FileAction, urls: [URL]) -> BufferedFileAction {
        if let menu = action as? any FileActionMenu { return BufferedFileActionMenu(menu: menu, urls: urls) }
        return BufferedFileAction(base: action, urls: urls)
    }
}

@MainActor
final class BufferedFileActionMenu: BufferedFileAction, ItemActionMenu {
    private let menu: any FileActionMenu

    init(menu: any FileActionMenu, urls: [URL]) {
        self.menu = menu
        super.init(base: menu, urls: urls)
    }

    func childActions(for item: SearchItem) -> [any ItemAction] {
        menu.children(for: urls).map { BufferedFileAction.wrap($0, urls: urls) }
    }
}

extension ActionRegistry {
    /// 버퍼 전체(여러 파일)에 적용할 수 있는 액션 목록 (드래그 휠과 같은 `fileActions(for:)` 규칙)
    func bufferActions(for urls: [URL]) -> [any ItemAction] {
        guard !urls.isEmpty else { return [] }
        return fileActions(for: urls).map { BufferedFileAction.wrap($0, urls: urls) }
    }
}
