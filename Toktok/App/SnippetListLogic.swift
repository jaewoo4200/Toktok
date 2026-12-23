import Foundation
import ToktokCore

/// 설정 창 스니펫 목록이 보일 범위 ('전체', '모음 없음', 모음 하나)
enum SnippetListFilter: Hashable {
    case all
    /// 모음 없음 (collectionID 가 nil 이거나 없는 모음을 가리키는 스니펫)
    case unfiled
    case collection(String)
}

/// 설정 창 스니펫 목록의 순수 판단 (보이는 목록, 거른 목록에서의 순서 바꾸기, 바깥 선택 요청). 뷰는 결과만 그린다.
enum SnippetListLogic {
    /// `filter` 에 드는 스니펫 (저장 순서 그대로)
    static func visible(_ snippets: [Snippet], filter: SnippetListFilter, collectionIDs: Set<String>) -> [Snippet] {
        switch filter {
        case .all:
            return snippets
        case .unfiled:
            return snippets.filter { !isFiled($0, collectionIDs: collectionIDs) }
        case .collection(let id):
            return snippets.filter { $0.collectionID == id }
        }
    }

    /// 스니펫이 있는 모음을 가리키는지
    static func isFiled(_ snippet: Snippet, collectionIDs: Set<String>) -> Bool {
        guard let id = snippet.collectionID else { return false }
        return collectionIDs.contains(id)
    }

    /// 그 스니펫이 보이는 모음 보기 (모음이 없으면 '모음 없음')
    static func filter(containing snippet: Snippet, collectionIDs: Set<String>) -> SnippetListFilter {
        guard isFiled(snippet, collectionIDs: collectionIDs), let id = snippet.collectionID else { return .unfiled }
        return .collection(id)
    }

    /// 거른 목록(`visibleIDs`, 화면 순서)에서 끌어 옮긴 결과를 전체 목록에 반영한다.
    /// 보이는 스니펫들이 차지하던 전체 목록의 자리에 새 순서대로 다시 놓으므로 보이지 않는 스니펫의 자리는 그대로다.
    static func moving(_ snippets: [Snippet], visibleIDs: [String], from source: IndexSet, to destination: Int) -> [Snippet] {
        let reordered = movedOffsets(visibleIDs, from: source, to: destination)
        let visibleSet = Set(visibleIDs)
        let byID = Dictionary(snippets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var queue = reordered.compactMap { byID[$0] }[...]
        return snippets.map { snippet in
            guard visibleSet.contains(snippet.id), let next = queue.popFirst() else { return snippet }
            return next
        }
    }

    /// List `.onMove` 와 같은 뜻의 옮기기: `source` 자리의 원소들을 순서를 지켜 `destination`(옮기기 전 기준 자리) 앞으로
    static func movedOffsets<Element>(_ elements: [Element], from source: IndexSet, to destination: Int) -> [Element] {
        let offsets = source.filter { elements.indices.contains($0) }
        guard !offsets.isEmpty else { return elements }
        let moved = offsets.map { elements[$0] }
        var remaining = elements.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        let clamped = min(max(0, destination), elements.count)
        let insertAt = clamped - offsets.filter { $0 < clamped }.count
        remaining.insert(contentsOf: moved, at: insertAt)
        return remaining
    }

    /// 바깥에서 고르라고 한 스니펫(`SnippetStore.requestedSelectionID`)을 보일 선택과 보기.
    /// 지금 보기에 그 스니펫이 들어 있으면 보기를 그대로 두고, 아니면 그 스니펫의 모음(없으면 '모음 없음')으로 바꾼다. 없는 스니펫이면 nil.
    static func resolveRequest(
        _ requestedID: String?,
        snippets: [Snippet],
        collectionIDs: Set<String>,
        currentFilter: SnippetListFilter
    ) -> (selection: Set<String>, filter: SnippetListFilter)? {
        guard let requestedID, let snippet = snippets.first(where: { $0.id == requestedID }) else { return nil }
        let shown = visible(snippets, filter: currentFilter, collectionIDs: collectionIDs).contains { $0.id == requestedID }
        let filter = shown ? currentFilter : filter(containing: snippet, collectionIDs: collectionIDs)
        return ([requestedID], filter)
    }

    /// 보기가 바뀐 뒤 화면에 없는 선택을 뺀다
    static func prunedSelection(_ selection: Set<String>, visible: [Snippet]) -> Set<String> {
        selection.intersection(visible.map(\.id))
    }

    /// 지운 모음을 보고 있었으면 '전체'로 (모음이 그대로 있으면 그대로)
    static func validFilter(_ filter: SnippetListFilter, collectionIDs: Set<String>) -> SnippetListFilter {
        guard case .collection(let id) = filter, !collectionIDs.contains(id) else { return filter }
        return .all
    }

    /// 새 스니펫을 넣을 모음 (모음 보기면 그 모음, 아니면 모음 없음)
    static func collectionIDForNewSnippet(in filter: SnippetListFilter) -> String? {
        guard case .collection(let id) = filter else { return nil }
        return id
    }
}
