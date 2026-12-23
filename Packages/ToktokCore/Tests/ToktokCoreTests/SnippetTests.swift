import Foundation
import Testing
@testable import ToktokCore

@Suite("Snippet")
struct SnippetTests {
    /// 2026-10-21 14:05:09 KST (수요일)
    private let date = Date(timeIntervalSince1970: 1_792_559_109)
    private let seoul = TimeZone(identifier: "Asia/Seoul")!

    private func expand(_ template: String, clipboard: String? = "복사한 글") -> String {
        SnippetExpander.expand(template, date: date, clipboard: clipboard, timeZone: seoul)
    }

    @Test func plainTextIsUnchanged() {
        #expect(expand("안녕하세요") == "안녕하세요")
        #expect(expand("") == "")
    }

    @Test func dateTimePlaceholders() {
        #expect(expand("{date}") == "2026-10-21")
        #expect(expand("{time}") == "14:05")
        #expect(expand("{datetime}") == "2026-10-21 14:05")
        #expect(expand("작성: {date} {time}") == "작성: 2026-10-21 14:05")
    }

    @Test func clipboardPlaceholder() {
        #expect(expand("인용: {clipboard}") == "인용: 복사한 글")
        #expect(expand("[{clipboard}]", clipboard: nil) == "[]")
    }

    @Test func customFormatsUseKoreanLocale() {
        #expect(expand("{date:yyyy.MM.dd}") == "2026.10.21")
        #expect(expand("{date:yyyy.MM.dd (E)}") == "2026.10.21 (수)")
        #expect(expand("{time:HH시 mm분}") == "14시 05분")
    }

    @Test func placeholderNamesAreCaseInsensitive() {
        #expect(expand("{Date}") == "2026-10-21")
        #expect(expand("{CLIPBOARD}") == "복사한 글")
    }

    @Test func unknownOrUnclosedPlaceholdersStay() {
        #expect(expand("{name} 님") == "{name} 님")
        #expect(expand("{date") == "{date")
        #expect(expand("func f() { return {date} }") == "func f() { return 2026-10-21 }")
        #expect(expand("{date:}") == "{date:}")
        #expect(expand("{{date}}") == "{2026-10-21}")
    }

    @Test func repeatedPlaceholders() {
        #expect(expand("{date}/{date}") == "2026-10-21/2026-10-21")
    }

    @Test func displayTitleFallsBack() {
        #expect(Snippet(keyword: "sig", name: "서명", text: "x").displayTitle == "서명")
        #expect(Snippet(keyword: " sig ", name: "  ", text: "x").displayTitle == "sig")
        #expect(Snippet(keyword: "", name: "", text: "첫 줄\n둘째 줄").displayTitle == "첫 줄 ⏎ 둘째 줄")
    }

    @Test func normalizedKeyword() {
        #expect(Snippet(keyword: "  Addr ", name: "", text: "").normalizedKeyword == "addr")
    }

    @Test func previewTruncates() {
        let long = String(repeating: "가", count: 100)
        let preview = Snippet.preview(of: long, limit: 10)
        #expect(preview.count == 10)
        #expect(preview.hasSuffix("…"))
        #expect(Snippet.preview(of: "a\n\n  b  \n") == "a ⏎ b")
    }

    @Test func codableRoundTrip() throws {
        let snippets = [Snippet(id: "1", keyword: "addr", name: "주소", text: "서울시 {date}")]
        let data = try JSONEncoder().encode(snippets)
        #expect(try JSONDecoder().decode([Snippet].self, from: data) == snippets)
    }

    // MARK: - 자동 확장 허용 (clipboard-snippets-ui-12)

    @Test func autoExpandDefaultsToTrue() {
        #expect(Snippet(keyword: "sig", name: "서명", text: "x").autoExpand)
        #expect(!Snippet(keyword: "sig", name: "서명", text: "x", autoExpand: false).autoExpand)
    }

    @Test func decodesLegacySnippetsJSONWithoutNewFields() throws {
        // Arrange: 예전 앱이 쓴 snippets.json (id·keyword·name·text 만 있는 배열)
        let legacy = Data("""
        [{"id":"a","keyword":"addr","name":"주소","text":"서울시"},
         {"id":"b","keyword":"","name":"메모","text":"줄1\\n줄2"}]
        """.utf8)

        // Act
        let snippets = try JSONDecoder().decode([Snippet].self, from: legacy)

        // Assert
        #expect(snippets == [
            Snippet(id: "a", keyword: "addr", name: "주소", text: "서울시"),
            Snippet(id: "b", keyword: "", name: "메모", text: "줄1\n줄2"),
        ])
        #expect(snippets.allSatisfy { $0.autoExpand }, "없는 필드는 기본값 (자동 확장 허용)")
    }

    @Test func legacyRequiredFieldsAreStillRequired() {
        let missingText = Data(#"[{"id":"a","keyword":"addr","name":"주소"}]"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([Snippet].self, from: missingText) }
    }

    @Test func autoExpandRoundTripsAndIsWritten() throws {
        let snippets = [
            Snippet(id: "1", keyword: "addr", name: "주소", text: "서울시", autoExpand: false),
            Snippet(id: "2", keyword: "sig", name: "서명", text: "--"),
        ]
        let data = try JSONEncoder().encode(snippets)
        #expect(try JSONDecoder().decode([Snippet].self, from: data) == snippets)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(object.first?["autoExpand"] as? Bool == false)
        #expect(object.last?["autoExpand"] as? Bool == true)
    }

    @Test func newJSONStaysReadableAsLegacyShape() throws {
        // 예전 앱은 새 키를 모른다: 배열 + 예전 네 필드가 그대로 있어야 한다
        struct LegacySnippet: Decodable, Equatable { var id, keyword, name, text: String }
        let data = try JSONEncoder().encode([Snippet(id: "1", keyword: "k", name: "n", text: "t", autoExpand: false)])
        #expect(try JSONDecoder().decode([LegacySnippet].self, from: data) == [LegacySnippet(id: "1", keyword: "k", name: "n", text: "t")])
    }

    // MARK: - 서식 있는 텍스트 (clipboard-snippets-ui-17)

    /// Core 는 해석하지 않는 RTF 바이트 (내용은 그대로 보존만 한다)
    private let rtf = Data(#"{\rtf1\ansi {\b 굵게} 보통}"#.utf8)

    @Test func richTextDefaultsToNilAndLegacyJSONHasNone() throws {
        #expect(Snippet(keyword: "k", name: "n", text: "t").richText == nil)
        let legacy = Data(#"[{"id":"a","keyword":"k","name":"n","text":"t"}]"#.utf8)
        #expect(try JSONDecoder().decode([Snippet].self, from: legacy).first?.richText == nil)
    }

    @Test func richTextRoundTripsAsBytes() throws {
        let snippets = [
            Snippet(id: "rich", keyword: "b", name: "굵게", text: "굵게 보통", richText: rtf),
            Snippet(id: "plain", keyword: "p", name: "평문", text: "평문"),
        ]
        let data = try JSONEncoder().encode(snippets)
        let decoded = try JSONDecoder().decode([Snippet].self, from: data)
        #expect(decoded == snippets)
        #expect(decoded.first?.richText == rtf, "바이트가 그대로다")

        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(object.first?["richText"] as? String == rtf.base64EncodedString())
        #expect(object.last?["richText"] == nil, "평문 스니펫은 키를 쓰지 않는다")
    }

    @Test func invalidRichTextIsADecodingError() {
        let broken = Data(#"[{"id":"a","keyword":"k","name":"n","text":"t","richText":"@@ not base64 @@"}]"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([Snippet].self, from: broken) }
    }

    @Test func richTextSurvivesCollectionArchive() throws {
        let archive = SnippetCollectionArchive(
            collection: SnippetCollection(id: "c", name: "서식"),
            snippets: [Snippet(id: "rich", keyword: "b", name: "", text: "굵게 보통", collectionID: "c", richText: rtf)]
        )
        #expect(try SnippetCollectionArchive.decode(archive.encoded()) == archive)
    }
}
