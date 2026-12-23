import Foundation

// 스니펫 모음 (Alfred 의 Snippet Collections 대응): 이름·아이콘과, 모음 안 모든 스니펫 키워드 앞뒤에 붙는 affix(접두·접미 글자).
// 공개 도움말의 예: 모음 affix 가 "!" 이면 키워드 owl 인 스니펫은 "!owl" 로 확장된다.
// 내보내기/가져오기는 톡톡 자체 JSON (`SnippetCollectionArchive`). Alfred 의 내보내기 파일 형식은 공개 도움말에 없으므로 읽지 않는다.

/// 스니펫 모음 하나
///
/// - `icon`: SF Symbol 이름 또는 이모지. 빈 문자열이면 아이콘 없음 (앱이 기본 아이콘을 쓴다).
/// - `prefix`·`suffix`: 모음 affix 원문. 비교에는 앞뒤 공백을 뺀 `normalizedPrefix`·`normalizedSuffix` 를 쓴다.
///   하나라도 있으면(`hasAffix`) 이 모음 스니펫의 자동 확장 트리거는 전역 접두 문자 대신 모음 affix 를 쓴다 (`SnippetTrigger.make`).
public struct SnippetCollection: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var icon: String
    public var prefix: String
    public var suffix: String

    public init(id: String = UUID().uuidString, name: String, icon: String = "", prefix: String = "", suffix: String = "") {
        self.id = id
        self.name = name
        self.icon = icon
        self.prefix = prefix
        self.suffix = suffix
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, prefix, suffix
    }

    /// `id`·`name` 은 필수, 나머지는 없으면 빈 문자열 (손으로 쓴 파일도 읽히게)
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? ""
        prefix = try container.decodeIfPresent(String.self, forKey: .prefix) ?? ""
        suffix = try container.decodeIfPresent(String.self, forKey: .suffix) ?? ""
    }

    /// 비교에 쓰는 접두 글자 (앞뒤 공백·줄바꿈 제거)
    public var normalizedPrefix: String {
        prefix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 비교에 쓰는 접미 글자 (앞뒤 공백·줄바꿈 제거)
    public var normalizedSuffix: String {
        suffix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 접두·접미 글자가 하나라도 있는지
    public var hasAffix: Bool {
        !normalizedPrefix.isEmpty || !normalizedSuffix.isEmpty
    }

    /// 다듬은 affix 가 자동 확장에 쓸 수 있는 글자(공백·제어 문자가 아닌 ASCII)뿐인지. affix 가 없으면 true.
    /// false 면 이 모음 스니펫은 자동 확장되지 않는다 (설정 창 경고용).
    public var isAffixAutoExpandable: Bool {
        SnippetTriggerMatcher.isPrintableASCII(normalizedPrefix + normalizedSuffix)
    }
}

// MARK: - 트리거 만들기

extension SnippetTrigger {
    /// 스니펫 하나의 자동 확장 트리거. `collection` 은 그 스니펫이 든 모음 (없으면 nil).
    /// 모음에 affix 가 있으면 모음 접두(빈 문자열일 수 있다, nil 아님) + 키워드 + 모음 접미, 없으면 전역 접두 문자 + 키워드 (`prefix` nil).
    public static func make(snippet: Snippet, collection: SnippetCollection?) -> SnippetTrigger {
        guard let collection, collection.hasAffix else {
            return SnippetTrigger(snippetID: snippet.id, keyword: snippet.keyword)
        }
        return SnippetTrigger(
            snippetID: snippet.id,
            keyword: snippet.keyword,
            prefix: collection.normalizedPrefix,
            suffix: collection.normalizedSuffix
        )
    }

    /// 자동 확장 엔진에 넣을 트리거 목록 (스니펫 순서 유지).
    /// 자동 확장을 허용한(`autoExpand`) 스니펫 중 affix 를 포함해 `SnippetTriggerMatcher.isAutoExpandable(trigger:)` 인 것만 넣는다.
    /// 모음은 스니펫의 `collectionID` 로 찾는다 (없는 모음이면 모음 없이, 같은 ID 가 여럿이면 먼저 온 것).
    public static func autoExpansionTriggers(snippets: [Snippet], collections: [SnippetCollection]) -> [SnippetTrigger] {
        let collectionsByID = Dictionary(collections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return snippets
            .filter(\.autoExpand)
            .map { snippet in make(snippet: snippet, collection: snippet.collectionID.flatMap { collectionsByID[$0] }) }
            .filter(SnippetTriggerMatcher.isAutoExpandable(trigger:))
    }
}

// MARK: - 내보내기/가져오기

/// 스니펫 모음 내보내기 파일 (톡톡 자체 JSON): `{ "formatVersion": 1, "collection": {…}, "snippets": [ … ] }`
///
/// - `encoded()` 는 사람이 읽기 쉬운 JSON (들여쓰기, 키 정렬).
/// - `decode(_:)` 는 형식 버전과 필수 항목을 검사하고, 틀리면 어느 항목이 틀렸는지 담은 `SnippetCollectionArchiveError` 를 던진다.
/// - 가져올 때는 `imported(existingCollectionIDs:existingSnippetIDs:makeID:)` 로 ID 충돌을 풀어 저장소에 더한다.
public struct SnippetCollectionArchive: Codable, Sendable, Hashable {
    /// 지금 쓰는 형식 버전. 읽을 수 있는 버전도 이것 하나다.
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var collection: SnippetCollection
    public var snippets: [Snippet]

    /// 내보낼 모음과 그 모음의 스니펫으로 만든다 (형식 버전은 `currentFormatVersion`)
    public init(collection: SnippetCollection, snippets: [Snippet]) {
        formatVersion = Self.currentFormatVersion
        self.collection = collection
        self.snippets = snippets
    }

    /// 파일에 쓸 JSON (UTF-8, 들여쓰기, 키 정렬)
    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(self)
        } catch {
            // 문자열·불리언·정수·Data 만 있어 인코딩이 실패할 수 없다. 실패하면 모델이 바뀐 것이므로 개발 중에 바로 드러나게 한다.
            preconditionFailure("SnippetCollectionArchive 인코딩 실패: \(error)")
        }
    }

    /// 파일 내용 → 모음. 형식 버전(필수, `currentFormatVersion` 만)과 필수 항목(모음 id·name, 스니펫 id·keyword·name·text)을 검사한다.
    public static func decode(_ data: Data) throws(SnippetCollectionArchiveError) -> SnippetCollectionArchive {
        let decoder = JSONDecoder()
        let probe: VersionProbe
        do {
            probe = try decoder.decode(VersionProbe.self, from: data)
        } catch {
            throw SnippetCollectionArchiveError(decodingError: error)
        }
        guard let version = probe.formatVersion else { throw .missingFormatVersion }
        guard version == currentFormatVersion else { throw .unsupportedFormatVersion(version) }
        do {
            return try decoder.decode(SnippetCollectionArchive.self, from: data)
        } catch {
            throw SnippetCollectionArchiveError(decodingError: error)
        }
    }

    /// 형식 버전만 먼저 읽는다 (버전이 다르면 나머지 항목 오류보다 버전 오류를 먼저 알린다)
    private struct VersionProbe: Decodable {
        var formatVersion: Int?
    }

    /// 가져오기: 기존 ID 와 겹치거나 비어 있는 모음·스니펫 ID 를 새로 만들고, 스니펫의 `collectionID` 를 (새) 모음 ID 로 맞춘 결과.
    /// 파일 안에서 스니펫 ID 가 겹쳐도 뒤의 것에 새 ID 를 준다. `makeID` 는 테스트가 결정적인 ID 를 넣을 때 쓴다.
    public func imported(
        existingCollectionIDs: Set<String>,
        existingSnippetIDs: Set<String>,
        makeID: () -> String = { UUID().uuidString }
    ) -> SnippetCollectionArchive {
        var importedCollection = collection
        importedCollection.id = Self.availableID(collection.id, avoiding: existingCollectionIDs, makeID: makeID)

        var usedSnippetIDs = existingSnippetIDs
        var importedSnippets: [Snippet] = []
        importedSnippets.reserveCapacity(snippets.count)
        for snippet in snippets {
            var copy = snippet
            copy.id = Self.availableID(snippet.id, avoiding: usedSnippetIDs, makeID: makeID)
            copy.collectionID = importedCollection.id
            usedSnippetIDs.insert(copy.id)
            importedSnippets.append(copy)
        }
        return SnippetCollectionArchive(collection: importedCollection, snippets: importedSnippets)
    }

    /// 새 ID 를 이만큼 만들어도 계속 겹치면 UUID 로 넘어간다 (주입한 생성기가 같은 값만 돌려줘도 끝나게)
    private static let maxGeneratedIDAttempts = 100

    /// `id` 가 비어 있지 않고 `used` 에 없으면 그대로, 아니면 겹치지 않는 새 ID
    private static func availableID(_ id: String, avoiding used: Set<String>, makeID: () -> String) -> String {
        if !id.isEmpty, !used.contains(id) { return id }
        for _ in 0..<maxGeneratedIDAttempts {
            let candidate = makeID()
            if !candidate.isEmpty, !used.contains(candidate) { return candidate }
        }
        var fallback = UUID().uuidString
        while used.contains(fallback) { fallback = UUID().uuidString }
        return fallback
    }
}

/// 스니펫 모음 파일을 읽지 못한 이유. `errorDescription` 은 설정 창에 그대로 보여줄 한국어 문장.
public enum SnippetCollectionArchiveError: Error, Equatable, Sendable, LocalizedError {
    /// JSON 이 아니거나 최상위가 객체가 아니다
    case unreadable
    /// `formatVersion` 이 없다
    case missingFormatVersion
    /// 읽을 수 없는 형식 버전
    case unsupportedFormatVersion(Int)
    /// 필수 항목이 없다 (경로 예: "collection.name", "snippets[1].text")
    case missingField(String)
    /// 항목의 값 형식이 틀렸다 (경로 예: "formatVersion", "snippets[0].autoExpand")
    case invalidField(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable:
            "스니펫 모음 파일을 읽을 수 없습니다. 톡톡에서 내보낸 JSON 파일인지 확인하세요."
        case .missingFormatVersion:
            "형식 버전(formatVersion)이 없습니다. 톡톡에서 내보낸 스니펫 모음 파일이 아닙니다."
        case .unsupportedFormatVersion(let version) where version > SnippetCollectionArchive.currentFormatVersion:
            "더 새로운 형식(버전 \(version))의 파일입니다. 톡톡을 업데이트한 뒤 다시 가져오세요."
        case .unsupportedFormatVersion(let version):
            "알 수 없는 형식 버전(\(version))입니다. 지원하는 버전: \(SnippetCollectionArchive.currentFormatVersion)."
        case .missingField(let path):
            "필수 항목 \(path) 이(가) 없습니다."
        case .invalidField(let path):
            "항목 \(path) 의 값이 올바르지 않습니다."
        }
    }

    /// JSONDecoder 오류 → 어느 항목이 틀렸는지
    init(decodingError error: any Error) {
        guard let decodingError = error as? DecodingError else {
            self = .unreadable
            return
        }
        switch decodingError {
        case .keyNotFound(let key, let context):
            self = .missingField(Self.path(context.codingPath + [key]))
        case .valueNotFound(_, let context):
            self = context.codingPath.isEmpty ? .unreadable : .missingField(Self.path(context.codingPath))
        case .typeMismatch(_, let context), .dataCorrupted(let context):
            self = context.codingPath.isEmpty ? .unreadable : .invalidField(Self.path(context.codingPath))
        @unknown default:
            self = .unreadable
        }
    }

    /// 코딩 경로 → "snippets[1].text" 꼴
    private static func path(_ codingPath: [any CodingKey]) -> String {
        codingPath.reduce(into: "") { result, key in
            if let index = key.intValue {
                result += "[\(index)]"
            } else {
                result += (result.isEmpty ? "" : ".") + key.stringValue
            }
        }
    }
}
