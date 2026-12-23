import AppKit
import ToktokCore

/// 스니펫 (Alfred Snippets 대응). 런처에서 찾아 ↩ 로 앞 앱에 붙여넣는다 (전역 자동 확장은 SnippetExpansionMonitor).
///
/// 계약:
/// - `snip [검색어]`: 모든 스니펫 (검색어가 있으면 키워드·이름·모음 이름·내용에 퍼지 매칭, 점수순). 하나도 없으면 설정 안내 줄.
/// - 기본 모드: 스니펫 키워드가 질의와 접두 이상으로 맞거나 이름이 단어 시작 이상으로 맞는 스니펫 (예: "addr" → 주소 스니펫).
/// - 항목: id "snippet:<id>", kind .other, kindPriority 60. ↩ 붙여넣기(⌘V 합성), ⌥↩ 복사만. 내용의 `{date}` 등은 실행 순간 치환.
///   부제는 "모음 이름 · 키워드 · 미리보기" (없는 것은 뺀다). 아이콘은 모음 아이콘이 SF Symbol 이름이면 그것, 아니면(이모지·없음) text.quote.
@MainActor
final class SnippetProvider: KeywordSearchProvider {
    let id = "snippets"
    private let features: FeatureSettings
    private let store: SnippetStore

    init(features: FeatureSettings, store: SnippetStore) {
        self.features = features
        self.store = store
    }

    var keywords: Set<String> {
        features.snippetsEnabled ? FeatureSettings.keywords(features.snippetKeyword) : []
    }

    var respondsOutsideKeywordMode: Bool { true }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int {
        if case .keyword = mode { return 0 }
        return 1
    }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard features.snippetsEnabled else { return [] }
        let snippets = store.snippets
        switch query.mode {
        case .keyword(let keyword) where keywords.contains(keyword):
            guard !snippets.isEmpty else {
                return [SystemCommandProvider.hintItem(id: "snippets:empty", title: "스니펫이 없습니다", subtitle: "설정 창(⌘, 또는 런처에서 settings) > 스니펫 에서 추가하세요", symbol: "text.quote")]
            }
            guard !query.text.isEmpty else { return snippets.prefix(limit).map { searchItem($0) } }
            let variants = QueryVariants.expand(query.text).all
            var hits: [(item: SearchItem, score: Double)] = []
            for snippet in snippets {
                let collectionName = store.collection(for: snippet)?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let keys = Self.matchKeys(for: snippet) + (collectionName.isEmpty ? [] : [collectionName]) + [Snippet.preview(of: snippet.text, limit: 200)]
                var best: Double?
                for variant in variants {
                    if let match = FuzzyMatcher.bestMatch(variant, keys: keys), match.score > (best ?? -1) { best = match.score }
                }
                if let best { hits.append((searchItem(snippet), best)) }
            }
            return hits.sorted { $0.score > $1.score }.prefix(limit).map(\.item)
        case .default:
            // 앱·파일 사이에 섞이므로 한영 오타 변형은 쓰지 않는다 ("ad" 가 초성 ㅁㅇ 스니펫까지 끌어오지 않게)
            let variants = QueryVariants.expand(query.text).primary
            return snippets.filter { snippet in
                variants.contains { variant in
                    if !snippet.normalizedKeyword.isEmpty,
                       let match = FuzzyMatcher.match(variant, in: snippet.normalizedKeyword), match.kind >= .prefix { return true }
                    let nameKeys = [snippet.name] + QueryVariants.hangulAuxiliaryKeys(for: snippet.name)
                    if let match = FuzzyMatcher.bestMatch(variant, keys: nameKeys), match.kind >= .wordStart { return true }
                    return false
                }
            }.prefix(limit).map { searchItem($0) }
        default:
            return []
        }
    }

    static func matchKeys(for snippet: Snippet) -> [String] {
        var keys: [String] = []
        if !snippet.normalizedKeyword.isEmpty { keys.append(snippet.normalizedKeyword) }
        let name = snippet.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { keys.append(name) }
        keys += QueryVariants.hangulAuxiliaryKeys(for: name)
        return keys.isEmpty ? [snippet.displayTitle] : keys
    }

    /// 이 저장소의 모음 이름·아이콘을 붙인 항목
    private func searchItem(_ snippet: Snippet) -> SearchItem {
        Self.item(snippet, collection: store.collection(for: snippet))
    }

    /// 모음 아이콘이 없거나 SF Symbol 이름이 아닐 때(이모지 등) 쓰는 아이콘
    static let defaultSymbol = "text.quote"

    /// 모음 아이콘 → 런처 아이콘 (SF Symbol 이름이면 그 기호, 아니면 기본)
    static func icon(for collection: SnippetCollection?) -> IconHint {
        let name = collection?.icon.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard SnippetCollectionIcon.isSymbolName(name) else { return .systemSymbol(defaultSymbol) }
        return .systemSymbol(name)
    }

    static func item(_ snippet: Snippet, collection: SnippetCollection? = nil) -> SearchItem {
        let keyword = snippet.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = Snippet.preview(of: snippet.text)
        let collectionName = collection?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subtitle = [collectionName, keyword, preview].filter { !$0.isEmpty }.joined(separator: " · ")
        return SearchItem(
            id: "snippet:\(snippet.id)",
            title: snippet.displayTitle,
            subtitle: subtitle,
            kind: .other,
            matchKeys: matchKeys(for: snippet),
            icon: icon(for: collection),
            payload: [
                SnippetPayload.id: snippet.id,
                ActionRegistry.defaultActionPayloadKey: PasteSnippetAction.actionID,
                LargeTypePayload.text: snippet.text,
            ],
            kindPriority: 60
        )
    }
}

/// 스니펫 항목의 payload 키
enum SnippetPayload {
    static let id = "snippet.id"
}

/// 모음 아이콘 칸(SF Symbol 이름 또는 이모지) 해석
@MainActor
enum SnippetCollectionIcon {
    /// 비어 있지 않고 이 Mac 의 SF Symbol 이름인지 (이모지·오타는 false)
    static func isSymbolName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.allSatisfy(\.isASCII) else { return false }
        if let known = cache[trimmed] { return known }
        let isSymbol = NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil
        cache[trimmed] = isSymbol
        return isSymbol
    }

    private static var cache: [String: Bool] = [:]
}
