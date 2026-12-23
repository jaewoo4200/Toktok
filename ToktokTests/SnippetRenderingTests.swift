import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// SnippetRenderer·SnippetClipboardHistory·SnippetRichText: `{clipboard:N}` 세는 법, 다른 스니펫, `{cursor}`, 서식 있는 텍스트의 치환.
/// 클립보드 기록은 가짜(값 배열)만 쓰고 실제 기록 DB 는 열지 않는다.
@Suite("SnippetRendering")
@MainActor
final class SnippetRenderingTests {
    private let directory: URL
    private let store: SnippetStore
    private var historyReads = 0

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        store = SnippetStore(fileURL: directory.appending(path: "snippets.json", directoryHint: .notDirectory))
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func textEntry(_ id: String, _ text: String) -> ClipboardEntry {
        ClipboardEntry(id: id, kind: .text, copiedAt: Date(), fingerprint: ClipboardFingerprint.text(text), textPreview: text, characterCount: text.count)
    }

    private static func imageEntry(_ id: String) -> ClipboardEntry {
        ClipboardEntry(id: id, kind: .image, copiedAt: Date(), fingerprint: "i:1x1:\(id)")
    }

    /// 최신순 기록 (전체 글자는 "full:" 을 붙여 돌려준다: 앞부분이 아니라 전체를 읽는지 보려고)
    private func history(_ entries: [ClipboardEntry]) -> SnippetClipboardHistory {
        SnippetClipboardHistory(
            entries: { [weak self] in
                self?.historyReads += 1
                return entries
            },
            fullText: { id in entries.first { $0.id == id }.map { "full:" + $0.textPreview } }
        )
    }

    private func renderer(current: String?, entries: [ClipboardEntry] = []) -> SnippetRenderer {
        var renderer = SnippetRenderer(store: store, currentClipboard: { current }, history: history(entries))
        renderer.now = { Date(timeIntervalSince1970: 1_763_100_000) }
        renderer.timeZone = TimeZone(identifier: "Asia/Seoul")!
        renderer.randomIndex = { _ in 0 }
        return renderer
    }

    private func snippet(_ text: String, keyword: String = "k") -> Snippet {
        Snippet(keyword: keyword, name: "", text: text)
    }

    // MARK: - {clipboard:N} 세는 법

    @Test func newestHistoryItemEqualToCurrentClipboardIsClipZero() {
        let entries = [Self.textEntry("1", "지금"), Self.textEntry("2", "하나 전"), Self.textEntry("3", "둘 전")]
        let older = SnippetClipboardHistory.olderTextEntries(entries, currentText: "지금", count: 2)
        #expect(older.map(\.id) == ["2", "3"])
    }

    @Test func newestHistoryItemDifferentFromClipboardIsClipOne() {
        let entries = [Self.textEntry("1", "기록 맨 위"), Self.textEntry("2", "그 아래")]
        // 지금 보드는 기록되지 않은 내용 (기록을 껐거나 제외 앱에서 복사)
        #expect(SnippetClipboardHistory.olderTextEntries(entries, currentText: "다른 것", count: 1).map(\.id) == ["1"])
        #expect(SnippetClipboardHistory.olderTextEntries(entries, currentText: nil, count: 5).map(\.id) == ["1", "2"])
    }

    @Test func imagesAndFilesAreNotCounted() {
        let entries = [Self.imageEntry("img"), Self.textEntry("1", "텍스트"), Self.imageEntry("img2"), Self.textEntry("2", "또")]
        #expect(SnippetClipboardHistory.olderTextEntries(entries, currentText: nil, count: 2).map(\.id) == ["1", "2"])
        #expect(SnippetClipboardHistory.olderTextEntries(entries, currentText: nil, count: 0).isEmpty)
    }

    @Test func clipboardPlaceholdersReadCurrentAndOlderClipsFullText() {
        let entries = [Self.textEntry("1", "지금"), Self.textEntry("2", "하나 전"), Self.textEntry("3", "둘 전")]
        let rendered = renderer(current: "지금", entries: entries).render(snippet("{clipboard}|{clipboard:1}|{clipboard:2}|{clipboard:9}"))
        #expect(rendered.text == "지금|full:하나 전|full:둘 전|")
        #expect(rendered.richText == nil)
        #expect(rendered.cursorOffsetFromEnd == 0)
    }

    @Test func historyIsReadOnlyWhenOlderClipsAreUsed() {
        let entries = [Self.textEntry("1", "하나")]
        _ = renderer(current: "보드", entries: entries).render(snippet("> {clipboard} {date}"))
        #expect(historyReads == 0, "{clipboard} 만 쓰면 기록을 열지 않는다")
        _ = renderer(current: "보드", entries: entries).render(snippet("{clipboard:1.uppercase}"))
        #expect(historyReads == 1)
    }

    // MARK: - 다른 스니펫 · 커서 · 날짜

    @Test func snippetPlaceholderUsesNormalizedKeyword() {
        store.snippets = [
            Snippet(keyword: " Sig ", name: "", text: "-- {clipboard}"),
            Snippet(keyword: "sig", name: "", text: "두 번째 sig 는 쓰지 않는다"),
        ]
        let rendered = renderer(current: "길동").render(snippet("감사합니다\n{snippet:SIG}"))
        #expect(rendered.text == "감사합니다\n-- 길동", "키워드는 대소문자·앞뒤 공백을 무시하고 첫 스니펫, 그 안의 자리 표시자도 바뀐다")
        #expect(renderer(current: nil).render(snippet("{snippet:없음}")).text == "{snippet:없음}", "없는 키워드는 그대로")
    }

    @Test func cursorOffsetCountsCharactersFromTheEndIncludingTrailingText() {
        let plain = renderer(current: nil).render(snippet("안녕 {cursor}하세요 😀"))
        #expect(plain.text == "안녕 하세요 😀")
        #expect(plain.cursorOffsetFromEnd == 5, "하세요 + 공백 + 이모지 = 5 글자")
        let trailing = renderer(current: nil).render(snippet("<{cursor}>"), appending: " ")
        #expect(trailing.text == "<> ")
        #expect(trailing.cursorOffsetFromEnd == 2, "보류 뒤 친 글자도 캐럿 뒤에 있다")
        #expect(renderer(current: nil).render(snippet("끝"), appending: " ").cursorOffsetFromEnd == 0, "{cursor} 가 없으면 ← 없음")
    }

    @Test func datesUseInjectedTimeAndKoreanLocale() {
        let rendered = renderer(current: nil).render(snippet("{date}·{isodate}·{date:yyyy.MM.dd (E)}"))
        // 1763100000 = 2025-11-14 15:00 KST (금요일)
        #expect(rendered.text == "2025-11-14·2025-11-14·2025.11.14 (금)")
    }

    // MARK: - 서식 있는 텍스트

    private func rich(_ parts: [(String, NSFont)]) throws -> Snippet {
        let attributed = NSMutableAttributedString()
        for (text, font) in parts {
            attributed.append(NSAttributedString(string: text, attributes: [.font: font]))
        }
        let data = try #require(SnippetRichText.rtfData(attributed))
        return Snippet(keyword: "r", name: "", text: attributed.string, richText: data)
    }

    @Test func richSnippetReplacesPlaceholdersKeepingTheirFormatting() throws {
        let regular = try #require(NSFont(name: "Helvetica", size: 12))
        let bold = try #require(NSFont(name: "Helvetica-Bold", size: 12))
        let source = try rich([("To: ", regular), ("{clipboard}", bold), (" end{cursor}!", regular)])
        let rendered = renderer(current: "Gildong").render(source, appending: " ")

        #expect(rendered.text == "To: Gildong end! ")
        #expect(rendered.cursorOffsetFromEnd == 2, "! 와 보류 뒤 공백")
        let data = try #require(rendered.richText)
        let result = try #require(NSAttributedString(rtf: data, documentAttributes: nil))
        #expect(result.string == rendered.text, "평문은 서식 있는 결과의 글자와 같다")
        let nameFont = try #require(result.attribute(.font, at: 4, effectiveRange: nil) as? NSFont)
        #expect(nameFont.fontDescriptor.symbolicTraits.contains(.bold), "바뀐 글자는 자리 표시자 자리의 서식")
        let tailFont = try #require(result.attribute(.font, at: result.length - 1, effectiveRange: nil) as? NSFont)
        #expect(!tailFont.fontDescriptor.symbolicTraits.contains(.bold), "뒤에 붙인 글자는 마지막 글자의 서식")
    }

    @Test func richTextReplacementsHandleUTF16Ranges() {
        let attributed = NSAttributedString(string: "😀{a}한{b}")
        let template = attributed.string
        let first = template.range(of: "{a}")!
        let second = template.range(of: "{b}")!
        let applied = SnippetRichText.applying([
            SnippetPlaceholderReplacement(range: first, replacement: "가나"),
            SnippetPlaceholderReplacement(range: second, replacement: "", isCursor: true),
        ], to: attributed)
        #expect(applied.text.string == "😀가나한")
        #expect(applied.cursorOffsetFromEnd == 0)
    }

    @Test func plainTextRoundTripsThroughRTF() throws {
        let data = try #require(SnippetRichText.rtfData(fromPlainText: "첫 줄\n둘째 줄"))
        #expect(SnippetRichText.plainText(fromRTF: data) == "첫 줄\n둘째 줄")
    }

    // MARK: - 기본 글자색 (RTF 에 동적 색을 굳히지 않는다)

    private static func foregroundColors(inRTF data: Data) throws -> [NSColor?] {
        let attributed = try #require(NSAttributedString(rtf: data, documentAttributes: nil))
        return (0..<attributed.length).map { attributed.attribute(.foregroundColor, at: $0, effectiveRange: nil) as? NSColor }
    }

    @Test func plainTextBecomesRTFWithoutForegroundColor() throws {
        let data = try #require(SnippetRichText.rtfData(fromPlainText: "검은 글자도 흰 글자도 아님"))
        #expect(try Self.foregroundColors(inRTF: data).allSatisfy { $0 == nil }, "붙여넣는 곳의 기본 글자색을 따른다")
    }

    @Test func dynamicTextColorsAreDroppedButChosenColorsStay() throws {
        let font = NSFont.systemFont(ofSize: 13)
        let attributed = NSMutableAttributedString()
        attributed.append(NSAttributedString(string: "기본", attributes: [.font: font, .foregroundColor: NSColor.textColor]))
        attributed.append(NSAttributedString(string: "빨강", attributes: [.font: font, .foregroundColor: NSColor.systemRed]))
        attributed.append(NSAttributedString(string: "라벨", attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        let chosen = NSColor(srgbRed: 0.1, green: 0.3, blue: 0.8, alpha: 1)
        attributed.append(NSAttributedString(string: "파랑", attributes: [.font: font, .foregroundColor: chosen]))

        let colors = try Self.foregroundColors(inRTF: try #require(SnippetRichText.rtfData(attributed)))
        #expect(colors.count == 8)
        #expect(colors[0..<2].allSatisfy { $0 == nil }, "textColor 는 저장하지 않는다")
        #expect(colors[2..<4].allSatisfy { $0.map(SnippetRichText.isDefaultTextColor) == false && $0 != nil }, ".systemRed 는 남는다")
        let red = try #require(colors[2]?.usingColorSpace(.sRGB))
        #expect(red.redComponent > 0.8 && red.greenComponent < 0.4)
        #expect(colors[4..<6].allSatisfy { $0 == nil }, "labelColor 도 화면 모양을 따라가는 기본 글자색")
        let blue = try #require(colors[6]?.usingColorSpace(.sRGB))
        #expect(abs(blue.blueComponent - 0.8) < 0.02, "사용자가 고른 RGB 색은 남는다")
    }

    @Test func editorDisplayColorIsNotStored() throws {
        let plain = NSAttributedString(string: "보이는 글자", attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let shown = SnippetRichText.forDisplay(plain)
        let shownColor = try #require(shown.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(SnippetRichText.isDefaultTextColor(shownColor), "편집기 화면은 textColor 로 그린다 (다크 모드에서도 보이게)")
        #expect(try Self.foregroundColors(inRTF: try #require(SnippetRichText.rtfData(shown))).allSatisfy { $0 == nil },
                "화면용 색은 저장하는 RTF 에 들어가지 않는다")

        let red = NSAttributedString(string: "빨강", attributes: [.foregroundColor: NSColor.systemRed])
        #expect(SnippetRichText.forDisplay(red).attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor.systemRed,
                "고른 색은 화면에서도 그대로")
        #expect(!SnippetRichText.isDefaultTextColor(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)), "RGB 검정은 사용자가 고른 색")
    }

    // MARK: - 확인용 훑기 (`{clipboard:N}` 번호는 문법 단계에서)

    @Test func clipboardIndexInsideIncludedSnippetIsPrefetched() {
        store.snippets = [Snippet(keyword: "prev", name: "", text: "[{clipboard:2}]")]
        let entries = [Self.textEntry("1", "지금"), Self.textEntry("2", "하나 전"), Self.textEntry("3", "둘 전")]
        let rendered = renderer(current: "지금", entries: entries).render(snippet("{snippet:prev}"))
        #expect(rendered.text == "[full:둘 전]", "끼워 넣은 스니펫이 쓰는 번호까지 기록을 미리 읽는다")
        #expect(historyReads == 1)
    }

    @Test func branchingSnippetsRenderWithinTheExpansionLimit() {
        store.snippets = [
            Snippet(keyword: "a", name: "", text: String(repeating: "{snippet:b}", count: 40)),
            Snippet(keyword: "b", name: "", text: String(repeating: "{snippet:c}", count: 40)),
            Snippet(keyword: "c", name: "", text: "C"),
        ]
        let rendered = renderer(current: nil).render(snippet("{snippet:a}"))
        #expect(rendered.text.filter { $0 == "C" }.count < SnippetPlaceholders.maxSnippetExpansions, "a·b 펼침도 횟수에 든다")
        #expect(rendered.text.contains("{snippet:"), "넘은 자리는 원문 그대로")
    }
}
