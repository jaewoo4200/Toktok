import AppKit
import CoreServices
import ToktokCore

/// 사전 (Alfred Dictionary 대응). `define 단어` 는 뜻 미리보기, `spell 단어` 는 철자 제안.
///
/// 계약:
/// - `define 단어`: DCSCopyTextDefinition (사전 앱에서 켠 사전들, 한국어·영어 모두) 의 정의를 첫 줄(표제어 + 발음·품사)과 뜻 번호별 줄(최대 5개)로 보여준다.
///   ↩ 사전 앱에서 열기(dict://), ⌥↩ 정의 복사, ⌘L 큰 글자. 정의가 없으면 철자 제안(뜻 미리보기 포함)을 대신 보여준다.
/// - `spell 단어`: NSSpellChecker 의 제안 (한글이 든 단어는 한국어, 아니면 언어 자동 판별). 맞는 철자면 첫 줄이 입력한 단어,
///   틀린 철자면 첫 제안이 맨 위이고 입력한 단어(사전에 없는 철자 표시)는 그 아래. ↩ 그 철자 복사 (설정 `spellPastes` 면 앞 앱에 붙여넣기), ⌘↩ 사전에서 보기.
/// - 인자가 없으면 사용법 줄.
@MainActor
final class DictionaryProvider: KeywordSearchProvider {
    let id = "dictionary"
    private let features: FeatureSettings
    /// 철자 검사 (맞는 철자인지, 제안). 테스트는 가짜를 넘겨 시스템 사전 상태와 무관하게 순서를 확인한다.
    private let spellCheck: @MainActor (String) -> SpellCheck

    struct SpellCheck {
        var isCorrect: Bool
        var suggestions: [String]
    }

    /// 뜻 번호 줄 최대 수
    private static let maxSenseRows = 5
    private static let maxSuggestions = 6

    init(features: FeatureSettings, spellCheck: @escaping @MainActor (String) -> SpellCheck = DictionaryProvider.liveSpellCheck) {
        self.features = features
        self.spellCheck = spellCheck
    }

    static func liveSpellCheck(_ word: String) -> SpellCheck {
        SpellCheck(isCorrect: isCorrectlySpelled(word), suggestions: suggestions(for: word))
    }

    private var defineKeywords: Set<String> { FeatureSettings.keywords(features.defineKeyword) }
    private var spellKeywords: Set<String> { FeatureSettings.keywords(features.spellKeyword) }

    var keywords: Set<String> {
        features.dictionaryEnabled ? defineKeywords.union(spellKeywords) : []
    }

    /// define·spell 뒤에 글자가 붙어도("spell check.app") 원문 전체로 보통 검색을 함께 돌린다
    func sharesQueryWithPlainSearch(keyword: String) -> Bool {
        WordKeyword.matches(keyword)
    }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard features.dictionaryEnabled, let keyword = query.keyword else { return [] }
        let word = query.text
        if defineKeywords.contains(keyword) {
            guard !word.isEmpty else { return [usageItem(keyword: keyword, define: true)] }
            return defineItems(for: word)
        }
        if spellKeywords.contains(keyword) {
            guard !word.isEmpty else { return [usageItem(keyword: keyword, define: false)] }
            return spellItems(for: word)
        }
        return []
    }

    // MARK: - define

    private func defineItems(for word: String) -> [SearchItem] {
        guard let definition = Self.definition(of: word) else {
            var items = [SearchItem(
                id: "dictionary:none",
                title: "‘\(word)’ 의 뜻을 찾지 못했습니다",
                subtitle: "↩ 사전 앱에서 찾기 · 아래는 비슷한 철자",
                kind: .other,
                icon: .systemSymbol("character.book.closed"),
                payload: Self.payload(word: word, definition: nil),
                kindPriority: 50
            )]
            items += Self.suggestions(for: word).prefix(Self.maxSuggestions).map { suggestion in
                Self.suggestionItem(suggestion, defaultAction: OpenDictionaryAction.actionID, returnHint: "↩ 사전에서 보기")
            }
            return items
        }
        let summary = DefinitionText.summarize(definition)
        let flattened = DefinitionText.collapseWhitespace(definition)
        let headSubtitle = summary.senses.isEmpty ? summary.head : summary.head + " · " + summary.senses[0]
        var items = [SearchItem(
            id: "dictionary:define",
            title: word,
            subtitle: headSubtitle,
            kind: .other,
            icon: .systemSymbol("character.book.closed.fill"),
            payload: Self.payload(word: word, definition: flattened),
            kindPriority: 50
        )]
        for (index, sense) in summary.senses.prefix(Self.maxSenseRows).enumerated() {
            items.append(SearchItem(
                id: "dictionary:define:\(index + 1)",
                title: "\(index + 1). \(sense)",
                subtitle: "\(word) · ↩ 사전에서 보기 · ⌘L 크게",
                kind: .other,
                icon: .systemSymbol("text.book.closed"),
                payload: Self.payload(word: word, definition: sense),
                kindPriority: 50
            ))
        }
        return items
    }

    /// DictionaryServices 정의문 (사전 앱에서 켠 사전 순서대로 처음 찾은 것). 없으면 nil.
    static func definition(of word: String) -> String? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let range = CFRange(location: 0, length: (trimmed as NSString).length)
        guard let unmanaged = DCSCopyTextDefinition(nil, trimmed as CFString, range) else { return nil }
        let text = unmanaged.takeRetainedValue() as String
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    // MARK: - spell

    private func spellItems(for word: String) -> [SearchItem] {
        let check = spellCheck(word)
        let action = features.spellPastes ? PasteWordAction.actionID : CopyWordAction.actionID
        let verb = features.spellPastes ? "붙여넣기" : "복사"
        let typed = SearchItem(
            id: "dictionary:spell",
            title: word,
            subtitle: (check.isCorrect ? "맞는 철자입니다" : "사전에 없는 철자입니다") + " · ↩ \(verb) · ⌘↩ 사전에서 보기",
            kind: .other,
            icon: .systemSymbol(check.isCorrect ? "checkmark.circle" : "questionmark.circle"),
            payload: Self.payload(word: word, definition: nil, defaultAction: action),
            kindPriority: 50
        )
        let suggestions = check.suggestions
            .filter { $0.caseInsensitiveCompare(word) != .orderedSame }
            .prefix(Self.maxSuggestions)
            .map { Self.suggestionItem($0, defaultAction: action, returnHint: "↩ \(verb) · ⌘↩ 사전에서 보기") }
        // 틀린 철자면 ↩ 가 바로 고친 철자를 쓰도록 첫 제안을 맨 위에 둔다 (Alfred spell 과 같게)
        guard !check.isCorrect, let best = suggestions.first else { return [typed] + suggestions }
        return [best, typed] + suggestions.dropFirst()
    }

    private static func language(for word: String) -> String? {
        word.contains(where: Hangul.isSyllable) ? "ko" : nil
    }

    static func isCorrectlySpelled(_ word: String) -> Bool {
        let checker = NSSpellChecker.shared
        let range = checker.checkSpelling(of: word, startingAt: 0, language: language(for: word), wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        return range.location == NSNotFound
    }

    /// 철자 제안 + 자동 완성 (중복 제거, 순서 유지)
    static func suggestions(for word: String) -> [String] {
        let checker = NSSpellChecker.shared
        let range = NSRange(location: 0, length: (word as NSString).length)
        let language = language(for: word)
        let guesses = checker.guesses(forWordRange: range, in: word, language: language, inSpellDocumentWithTag: 0) ?? []
        let completions = word.contains(" ") ? [] : (checker.completions(forPartialWordRange: range, in: word, language: language, inSpellDocumentWithTag: 0) ?? [])
        var seen = Set<String>()
        return (guesses + completions).filter { seen.insert($0.lowercased()).inserted }
    }

    /// - Parameter returnHint: 뜻 미리보기가 없을 때 부제로 보일 ↩ 안내 (그 줄의 실제 ↩ 동작과 같게)
    private static func suggestionItem(_ suggestion: String, defaultAction: String, returnHint: String) -> SearchItem {
        let definition = Self.definition(of: suggestion)
        let preview = definition.map { summary in
            let parts = DefinitionText.summarize(summary)
            return parts.senses.first ?? parts.head
        }
        return SearchItem(
            id: "dictionary:suggestion:\(suggestion.lowercased())",
            title: suggestion,
            subtitle: preview ?? returnHint,
            kind: .other,
            icon: .systemSymbol("textformat.abc"),
            payload: payload(word: suggestion, definition: definition.map(DefinitionText.collapseWhitespace), defaultAction: defaultAction),
            kindPriority: 50
        )
    }

    // MARK: -

    private func usageItem(keyword: String, define: Bool) -> SearchItem {
        let message = define
            ? "\(keyword) 뒤에 단어를 적으세요 · 예: \(keyword) serendipity, \(keyword) 사과"
            : "\(keyword) 뒤에 단어를 적으세요 · 예: \(keyword) recieve"
        return SearchItem(
            id: define ? "dictionary:usage:define" : "dictionary:usage:spell",
            title: define ? "사전에서 뜻 찾기" : "철자 확인",
            subtitle: message,
            kind: .other,
            icon: .systemSymbol("character.book.closed"),
            payload: HintPayload.payload(message),
            kindPriority: 50
        )
    }

    private static func payload(word: String, definition: String?, defaultAction: String = OpenDictionaryAction.actionID) -> [String: String] {
        var payload = [
            DictionaryPayload.word: word,
            ActionRegistry.defaultActionPayloadKey: defaultAction,
        ]
        if let definition {
            payload[DictionaryPayload.definition] = definition
            payload[LargeTypePayload.text] = definition.count > 600 ? String(definition.prefix(599)) + "…" : definition
        }
        return payload
    }
}

/// 사전 항목의 payload 키
enum DictionaryPayload {
    static let word = "dictionary.word"
    static let definition = "dictionary.definition"
}
