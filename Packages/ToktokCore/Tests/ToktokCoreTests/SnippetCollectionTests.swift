import Foundation
import Testing
@testable import ToktokCore

@Suite("SnippetCollection")
struct SnippetCollectionTests {
    private let birds = SnippetCollection(id: "birds", name: "새", icon: "🦉", prefix: " ! ")
    private let plain = SnippetCollection(id: "plain", name: "일반", icon: "folder")
    private let suffixed = SnippetCollection(id: "suffixed", name: "접미", prefix: "", suffix: ";;")

    // MARK: - 모델

    @Test func affixNormalizationTrimsWhitespace() {
        #expect(birds.normalizedPrefix == "!")
        #expect(birds.normalizedSuffix == "")
        #expect(birds.hasAffix)
        #expect(!plain.hasAffix)
        #expect(suffixed.hasAffix)
        #expect(!SnippetCollection(name: "공백", prefix: "  ", suffix: "\n").hasAffix, "공백뿐인 affix 는 없는 것")
    }

    @Test func affixAutoExpandability() {
        #expect(birds.isAffixAutoExpandable)
        #expect(plain.isAffixAutoExpandable, "affix 가 없으면 true")
        #expect(!SnippetCollection(name: "한글", prefix: "ㅋ").isAffixAutoExpandable)
        #expect(!SnippetCollection(name: "가운데 공백", prefix: "! !").isAffixAutoExpandable)
    }

    @Test func collectionDecodesWithOnlyRequiredFields() throws {
        let data = Data(#"{"id":"c","name":"모음"}"#.utf8)
        let collection = try JSONDecoder().decode(SnippetCollection.self, from: data)
        #expect(collection == SnippetCollection(id: "c", name: "모음"))
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(SnippetCollection.self, from: Data(#"{"id":"c"}"#.utf8)) }
    }

    @Test func collectionRoundTrips() throws {
        let data = try JSONEncoder().encode([birds, plain, suffixed])
        #expect(try JSONDecoder().decode([SnippetCollection].self, from: data) == [birds, plain, suffixed])
    }

    @Test func snippetCollectionIDIsOptionalAndRoundTrips() throws {
        let legacy = Data(#"[{"id":"a","keyword":"k","name":"n","text":"t"}]"#.utf8)
        #expect(try JSONDecoder().decode([Snippet].self, from: legacy).first?.collectionID == nil)

        let snippets = [Snippet(id: "a", keyword: "owl", name: "올빼미", text: "🦉", collectionID: "birds")]
        let data = try JSONEncoder().encode(snippets)
        #expect(try JSONDecoder().decode([Snippet].self, from: data) == snippets)

        let withoutCollection = try JSONEncoder().encode([Snippet(id: "b", keyword: "k", name: "n", text: "t")])
        let object = try #require(try JSONSerialization.jsonObject(with: withoutCollection) as? [[String: Any]])
        #expect(object.first?["collectionID"] == nil, "nil 은 쓰지 않는다")
    }

    // MARK: - 트리거 만들기

    @Test func makeUsesGlobalPrefixWithoutCollectionAffix() {
        let snippet = Snippet(id: "addr", keyword: "addr", name: "", text: "", collectionID: "plain")
        #expect(SnippetTrigger.make(snippet: snippet, collection: nil) == SnippetTrigger(snippetID: "addr", keyword: "addr"))
        #expect(SnippetTrigger.make(snippet: snippet, collection: plain) == SnippetTrigger(snippetID: "addr", keyword: "addr"))
    }

    @Test func makeUsesCollectionAffix() {
        let owl = Snippet(id: "owl", keyword: "owl", name: "", text: "", collectionID: "birds")
        let trigger = SnippetTrigger.make(snippet: owl, collection: birds)
        #expect(trigger == SnippetTrigger(snippetID: "owl", keyword: "owl", prefix: "!", suffix: ""))
        #expect(trigger.comparisonText(globalPrefix: ";") == "!owl")

        let sig = SnippetTrigger.make(snippet: Snippet(id: "sig", keyword: "sig", name: "", text: ""), collection: suffixed)
        #expect(sig.prefix == "", "접미만 있으면 접두는 nil 이 아니라 빈 문자열")
        #expect(sig.comparisonText(globalPrefix: ";") == "sig;;")
    }

    @Test func autoExpansionTriggersMixGlobalAndCollectionAffixes() {
        // Arrange
        let snippets = [
            Snippet(id: "addr", keyword: "addr", name: "", text: ""),
            Snippet(id: "o", keyword: "o", name: "", text: "", collectionID: "birds"),
            Snippet(id: "owl", keyword: "owl", name: "", text: "", collectionID: "birds"),
            Snippet(id: "sig", keyword: "sig", name: "", text: "", collectionID: "suffixed"),
            Snippet(id: "off", keyword: "off", name: "", text: "", autoExpand: false),
            Snippet(id: "hangul", keyword: "주소", name: "", text: ""),
            Snippet(id: "orphan", keyword: "lost", name: "", text: "", collectionID: "deleted"),
            Snippet(id: "korean-affix", keyword: "kk", name: "", text: "", collectionID: "korean"),
        ]
        let collections = [birds, plain, suffixed, SnippetCollection(id: "korean", name: "한글 접두", prefix: "ㅋ")]

        // Act
        let triggers = SnippetTrigger.autoExpansionTriggers(snippets: snippets, collections: collections)

        // Assert
        #expect(triggers == [
            SnippetTrigger(snippetID: "addr", keyword: "addr"),
            SnippetTrigger(snippetID: "o", keyword: "o", prefix: "!"),
            SnippetTrigger(snippetID: "owl", keyword: "owl", prefix: "!"),
            SnippetTrigger(snippetID: "sig", keyword: "sig", prefix: "", suffix: ";;"),
            SnippetTrigger(snippetID: "orphan", keyword: "lost"),
        ])

        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        let typed = " ;addr !o !owl sig;; ;lost !lost".compactMap { engine.feed(.characters(String($0))) }
        #expect(typed.map(\.snippetID) == ["addr", "o", "owl", "sig", "orphan"])
        #expect(typed[1].trailingText == " ", "!o 는 !owl 때문에 보류됐다가 공백에서 확정")
    }

    // MARK: - 내보내기/가져오기

    private var archive: SnippetCollectionArchive {
        SnippetCollectionArchive(collection: birds, snippets: [
            Snippet(id: "owl", keyword: "owl", name: "올빼미", text: "🦉 {date}", collectionID: "birds"),
            Snippet(id: "o", keyword: "o", name: "", text: "줄1\n줄2", autoExpand: false, collectionID: "birds"),
        ])
    }

    @Test func archiveRoundTrips() throws {
        let data = archive.encoded()
        let decoded = try SnippetCollectionArchive.decode(data)
        #expect(decoded == archive)
        #expect(decoded.formatVersion == 1)
    }

    @Test func archiveIsPrettyAndSorted() throws {
        let text = try #require(String(data: archive.encoded(), encoding: .utf8))
        #expect(text.contains("\n"))
        let collection = try #require(text.range(of: "\"collection\""))
        let version = try #require(text.range(of: "\"formatVersion\""))
        let snippets = try #require(text.range(of: "\"snippets\""))
        #expect(collection.lowerBound < version.lowerBound && version.lowerBound < snippets.lowerBound, "키 정렬")
    }

    @Test func archiveAcceptsMinimalHandWrittenFile() throws {
        let data = Data("""
        {"formatVersion": 1,
         "collection": {"id": "c", "name": "손으로"},
         "snippets": [{"id": "s", "keyword": "k", "name": "", "text": "t"}]}
        """.utf8)
        let decoded = try SnippetCollectionArchive.decode(data)
        #expect(decoded.collection == SnippetCollection(id: "c", name: "손으로"))
        #expect(decoded.snippets == [Snippet(id: "s", keyword: "k", name: "", text: "t")])
    }

    @Test(arguments: [
        ("not json", SnippetCollectionArchiveError.unreadable),
        ("", .unreadable),
        ("[1, 2]", .unreadable),
        (#"{"collection": {"id": "c", "name": "n"}, "snippets": []}"#, .missingFormatVersion),
        (#"{"formatVersion": 2, "collection": {"id": "c", "name": "n"}, "snippets": []}"#, .unsupportedFormatVersion(2)),
        (#"{"formatVersion": 0}"#, .unsupportedFormatVersion(0)),
        (#"{"formatVersion": "1"}"#, .invalidField("formatVersion")),
        (#"{"formatVersion": 1, "snippets": []}"#, .missingField("collection")),
        (#"{"formatVersion": 1, "collection": {"id": "c"}, "snippets": []}"#, .missingField("collection.name")),
        (#"{"formatVersion": 1, "collection": {"id": "c", "name": "n"}}"#, .missingField("snippets")),
        (#"{"formatVersion": 1, "collection": {"id": "c", "name": "n"}, "snippets": [{"id": "a", "keyword": "", "name": "", "text": ""}, {"id": "b", "keyword": "", "name": ""}]}"#, .missingField("snippets[1].text")),
        (#"{"formatVersion": 1, "collection": {"id": "c", "name": "n"}, "snippets": [{"id": "a", "keyword": "", "name": "", "text": "", "autoExpand": "yes"}]}"#, .invalidField("snippets[0].autoExpand")),
        (#"{"formatVersion": 1, "collection": {"id": "c", "name": null}, "snippets": []}"#, .missingField("collection.name")),
    ])
    func archiveDecodeReportsReadableErrors(json: String, expected: SnippetCollectionArchiveError) {
        #expect(throws: expected) { try SnippetCollectionArchive.decode(Data(json.utf8)) }
    }

    @Test func archiveErrorsHaveKoreanDescriptions() {
        let errors: [SnippetCollectionArchiveError] = [
            .unreadable, .missingFormatVersion, .unsupportedFormatVersion(2), .unsupportedFormatVersion(0),
            .missingField("snippets[1].text"), .invalidField("formatVersion"),
        ]
        for error in errors {
            #expect(error.errorDescription?.isEmpty == false)
        }
        #expect(SnippetCollectionArchiveError.missingField("snippets[1].text").errorDescription?.contains("snippets[1].text") == true)
        #expect(SnippetCollectionArchiveError.unsupportedFormatVersion(2).errorDescription?.contains("업데이트") == true)
        #expect(SnippetCollectionArchiveError.unsupportedFormatVersion(0).errorDescription?.contains("업데이트") == false)
    }

    // MARK: - 가져오기 ID 충돌

    /// "new-1", "new-2", … 를 차례로 돌려주는 결정적 ID 생성기
    private final class SequentialIDs {
        private var next = 0
        func make() -> String {
            next += 1
            return "new-\(next)"
        }
    }

    @Test func importWithoutConflictsKeepsIDsAndLinksSnippets() {
        let ids = SequentialIDs()
        let result = archive.imported(existingCollectionIDs: ["other"], existingSnippetIDs: ["x"], makeID: ids.make)
        #expect(result.collection.id == "birds")
        #expect(result.snippets.map(\.id) == ["owl", "o"])
        #expect(result.snippets.allSatisfy { $0.collectionID == "birds" })
        #expect(result.snippets.map(\.text) == archive.snippets.map(\.text))
    }

    @Test func importRenamesConflictingCollectionAndSnippets() {
        let ids = SequentialIDs()
        let result = archive.imported(existingCollectionIDs: ["birds"], existingSnippetIDs: ["owl"], makeID: ids.make)
        #expect(result.collection.id == "new-1")
        #expect(result.collection.name == "새")
        #expect(result.snippets.map(\.id) == ["new-2", "o"])
        #expect(result.snippets.allSatisfy { $0.collectionID == "new-1" }, "스니펫은 새 모음 ID 를 가리킨다")
        #expect(result.formatVersion == SnippetCollectionArchive.currentFormatVersion)
    }

    @Test func importFixesDuplicateAndEmptyIDsInsideFile() {
        // Arrange: 파일 안에서 같은 ID 둘, 빈 ID 하나. 다른 모음을 가리키던 collectionID 도 고친다.
        let messy = SnippetCollectionArchive(collection: SnippetCollection(id: "", name: "빈 ID"), snippets: [
            Snippet(id: "dup", keyword: "a", name: "", text: ""),
            Snippet(id: "dup", keyword: "b", name: "", text: "", collectionID: "elsewhere"),
            Snippet(id: "", keyword: "c", name: "", text: ""),
        ])
        let ids = SequentialIDs()

        // Act
        let result = messy.imported(existingCollectionIDs: [], existingSnippetIDs: [], makeID: ids.make)

        // Assert
        #expect(result.collection.id == "new-1")
        #expect(result.snippets.map(\.id) == ["dup", "new-2", "new-3"])
        #expect(result.snippets.allSatisfy { $0.collectionID == "new-1" })
    }

    @Test func importSkipsGeneratedIDsThatStillCollide() {
        let ids = SequentialIDs()
        let result = archive.imported(existingCollectionIDs: ["birds", "new-1", "new-2"], existingSnippetIDs: [], makeID: ids.make)
        #expect(result.collection.id == "new-3")
    }

    @Test func importFallsBackWhenGeneratorKeepsColliding() {
        let result = archive.imported(existingCollectionIDs: ["birds", "same"], existingSnippetIDs: [], makeID: { "same" })
        #expect(!["birds", "same", ""].contains(result.collection.id))
        #expect(result.snippets.allSatisfy { $0.collectionID == result.collection.id })
    }
}
