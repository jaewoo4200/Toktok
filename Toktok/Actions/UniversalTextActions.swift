import AppKit
import ToktokCore

/// Universal Actions 의 선택한 글자 대상 (UniversalActions.swift): 복사, URL 이면 열기·주소 복사, 큰 글자, 웹 검색(Fallback 엔진들).
/// 글자 항목은 검색 결과가 아니라 이 목록에서만 쓴다 (`itemID`). 문서 전체를 골라도 멈추지 않게 제목은 앞부분만, 웹 검색·URL 감지는
/// 짧은 글자에만 쓴다. 복사·큰 글자는 고른 글자 전체.
@MainActor
enum UniversalTextActions {
    static let itemID = "universal:text"
    /// payload 키: 고른 글자 그대로
    static let textPayloadKey = "universalText"
    /// 제목에 쓰는 앞부분 글자 수
    nonisolated static let titleCharacterLimit = 200
    /// 웹 검색 줄과 URL 감지를 하는 글자 수 상한 (검색 주소에 넣을 만한 길이)
    nonisolated static let searchableCharacterLimit = 2_000

    static func isTextItem(_ item: SearchItem) -> Bool {
        item.id == itemID
    }

    /// 웹 검색 줄을 만들고 URL 인지 볼 만큼 짧은지 (`searchableCharacterLimit` 이하. 긴 글자를 끝까지 세지 않는다)
    nonisolated static func isSearchable(_ text: String) -> Bool {
        text.prefix(searchableCharacterLimit + 1).count <= searchableCharacterLimit
    }

    /// 고른 글자의 항목: 제목은 앞 `titleCharacterLimit` 자를 한 줄로, 짧고 URL 이면 웹 검색 payload 의 url (열기·주소 복사 액션이 받는다)
    static func item(for text: String) -> SearchItem {
        let oneLine = text.prefix(titleCharacterLimit).split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        var payload = [textPayloadKey: text, LargeTypePayload.text: text]
        if isSearchable(text), let url = URLDetector.url(from: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            payload[WebSearchPayload.url] = url.absoluteString
        }
        return SearchItem(id: itemID, title: oneLine, subtitle: "고른 글자", kind: .other, icon: .systemSymbol("text.quote"), payload: payload)
    }

    /// 목록: 복사 → 그 항목에 맞는 등록 액션(URL 열기·복사, 큰 글자 …) → 웹 검색 엔진들 (ID 가 겹치면 앞의 것).
    /// 글자가 길면(`isSearchable` 아님) 웹 검색 줄은 넣지 않는다.
    static func actions(for item: SearchItem, registry: ActionRegistry, webSearches: [SearchItem], pasteboard: NSPasteboard = .general) -> [any ItemAction] {
        var seen = Set<String>()
        let searches: [SearchItem] = isSearchable(item.payload[textPayloadKey] ?? "") ? webSearches : []
        let candidates: [any ItemAction] = [CopySelectedTextAction(pasteboard: pasteboard)]
            + registry.actions(for: item)
            + searches.map { WebSearchShortcutAction(search: $0, registry: registry) }
        return candidates.filter { seen.insert($0.id).inserted }
    }
}

/// 고른 글자 복사
@MainActor
final class CopySelectedTextAction: ItemAction {
    let id = "universal.copyText"
    let title = "복사"
    let symbol = "doc.on.doc"
    let shortcutHint: String? = nil
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func canHandle(_ item: SearchItem) -> Bool {
        UniversalTextActions.isTextItem(item) && item.payload[UniversalTextActions.textPayloadKey]?.isEmpty == false
    }

    func perform(_ item: SearchItem) async throws {
        guard let text = item.payload[UniversalTextActions.textPayloadKey] else { throw ActionError.failed("복사할 글자가 없습니다.") }
        Pasteboard.copy(text, to: pasteboard)
    }
}

/// 고른 글자로 웹 검색 (Fallback 엔진 하나: "네이버에서 “…” 검색"). 그 검색 항목의 기본 액션(웹 검색 열기)을 대신 실행한다.
@MainActor
final class WebSearchShortcutAction: ItemAction {
    let search: SearchItem
    private let registry: ActionRegistry

    init(search: SearchItem, registry: ActionRegistry) {
        self.search = search
        self.registry = registry
    }

    var id: String { "universal.web." + search.id }
    var title: String { search.title }
    let symbol = "magnifyingglass"
    let shortcutHint: String? = nil

    func canHandle(_ item: SearchItem) -> Bool {
        UniversalTextActions.isTextItem(item)
    }

    func perform(_ item: SearchItem) async throws {
        guard let action = registry.defaultAction(for: search) else { throw ActionError.failed("웹 검색을 열 수 없습니다.") }
        try await action.perform(search)
    }
}
