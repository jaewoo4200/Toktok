import Foundation
import ToktokCore

/// 톡톡 설정 검색. "설정", "환경설정", "preferences" 에는 설정 창 항목을, "호출", "단축키", "모양", "검색 범위" 같은 말에는 해당 섹션 항목을 낸다.
/// Alfred 가 "Alfred Preferences" 를 결과로 띄우는 것과 같은 경험. ↩ 로 설정 창의 그 섹션이 열린다 (`OpenSettingsAction`).
///
/// 계약:
/// - `.default` 모드에서만 응답. 항목은 메모리에 미리 만들어 두고 FuzzyMatcher 로 거른다 (코디네이터가 다시 랭킹한다).
/// - SearchItem.id = "settings:" (설정 창 전체) / "settings:<섹션>". kind .command, 아이콘 SF Symbol "gearshape", kindPriority 70 (앱 100 보다 아래, 파일 40 보다 위).
/// - payload[SettingsProvider.payloadKey] = 섹션 rawValue (전체는 빈 문자열).
/// - 섹션 항목의 matchKeys 에는 "설정" 이 들어가지 않는다. "설정" 한 단어로는 설정 창 항목 하나만 나오게 하기 위함 (`SettingsSection` 의 섹션 14개가 쏟아지지 않도록).
@MainActor
final class SettingsProvider: SearchProvider {
    let id = "settings"
    static let payloadKey = "settingsSection"

    private let items: [SearchItem]

    init() {
        items = Self.makeItems()
    }

    func warmUp() async {}

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard query.mode == .default, !query.isEmpty, limit > 0 else { return [] }
        return Array(Self.matches(query.text, in: items).prefix(limit))
    }

    /// 질의(한영 오타·초성 변형 포함)에 맞는 항목을 점수 순으로. 설정 창 사이드바 검색(SettingsSearch)도 같은 매칭을 쓴다.
    static func matches(_ text: String, in items: [SearchItem]) -> [SearchItem] {
        let variants = QueryVariants.expand(text).all
        var hits: [(item: SearchItem, score: Double)] = []
        for item in items {
            var best: Double?
            for variant in variants {
                if let match = FuzzyMatcher.bestMatch(variant, keys: item.matchKeys), match.score > (best ?? -1) {
                    best = match.score
                }
            }
            if let best { hits.append((item, best)) }
        }
        hits.sort { $0.score != $1.score ? $0.score > $1.score : $0.item.title < $1.item.title }
        return hits.map(\.item)
    }

    /// 설정 창 전체 항목 + 섹션별 항목
    static func makeItems() -> [SearchItem] {
        var items = [SearchItem(
            id: "settings:",
            title: "톡톡 설정",
            subtitle: "호출 단축키, 검색 범위, 모양, 시스템 등 톡톡의 모든 설정",
            kind: .command,
            matchKeys: matchKeys(["톡톡 설정", "설정", "환경설정", "preferences", "settings", "toktok", "톡톡"]),
            icon: .systemSymbol("gearshape"),
            payload: [payloadKey: ""],
            kindPriority: 70
        )]
        for section in SettingsSection.allCases {
            items.append(SearchItem(
                id: section.itemID,
                title: "톡톡 설정 › \(section.title)",
                subtitle: section.summary,
                kind: .command,
                matchKeys: matchKeys([section.title] + section.keywords),
                icon: .systemSymbol("gearshape"),
                payload: [payloadKey: section.rawValue],
                kindPriority: 70
            ))
        }
        return items
    }

    /// 대소문자 무시 중복 제거 + 한글 키에 초성·자모 분해형 보조 키
    static func matchKeys(_ names: [String]) -> [String] {
        var seen = Set<String>()
        var keys: [String] = []
        for name in names {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            guard !key.isEmpty, seen.insert(key.lowercased()).inserted else { continue }
            keys.append(key)
        }
        let auxiliary = keys.flatMap(QueryVariants.hangulAuxiliaryKeys(for:)).filter { seen.insert($0.lowercased()).inserted }
        return keys + auxiliary
    }
}
