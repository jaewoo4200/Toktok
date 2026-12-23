import AppKit
import ToktokCore

// 스니펫을 붙여넣을 내용으로 바꾸는 앱 계층 (백로그 clipboard-snippets-ui-11·17). 자리 표시자 문법과 치환은 ToktokCore `SnippetPlaceholders`,
// 여기는 그 맥락(지금 시각·클립보드·클립보드 기록·다른 스니펫)을 모으고 서식 있는 텍스트(RTF)에 적용한다.
//
// `{clipboard:N}` 세는 법 (Alfred 공개 도움말: 0 이 가장 최근, 1·2… 가 그 아래 — https://www.alfredapp.com/help/workflows/advanced/placeholders/ ):
// - 0 (`{clipboard}`) = 지금 클립보드의 평문. 스니펫 붙여넣기 뒤 복원이 기다리는 중이면 되돌릴 원래 내용 (`ClipboardRestoreScheduler.currentUserString`).
// - N ≥ 1 = 클립보드 기록(최신순)의 텍스트 클립을 1, 2, … 로 센 N번째의 전체 글자.
//   기록의 맨 위 항목(entries[0])이 텍스트이고 지금 클립보드 평문과 같은 내용(지문)이면 그것이 0번이므로 세지 않고 그다음부터 센다.
//   맨 위가 이미지·파일이거나 다른 텍스트면(기록이 꺼져 있었거나 제외 앱에서 복사한 경우) 맨 위의 텍스트 클립이 1번이다.
//   이미지·파일 항목은 세지 않는다. 기록에 그만큼 없으면 빈 글자.
// - 기록은 템플릿이 N ≥ 1 을 쓸 때만 읽는다. `SnippetPlaceholderContext.clipboard` 가 @Sendable 이라 먼저 문법만 훑어
//   (`SnippetPlaceholders.highestClipboardIndex`: 끼워 넣을 `{snippet:}` 원문까지, 펼치거나 날짜를 만들지는 않는다)
//   필요한 최대 N 을 알아낸 뒤 그 값까지 미리 읽어 배열로 잡아 넘긴다.

/// 자리 표시자를 바꾼 붙여넣을 내용
struct RenderedSnippet: Equatable {
    /// 평문 (평문 스니펫의 결과, 서식 있는 스니펫이면 그 글자만)
    var text: String
    /// 서식 있는 내용 (RTF). 평문 스니펫이면 nil.
    var richText: Data?
    /// 붙여넣은 뒤 ← 를 보낼 횟수 (`{cursor}` 자리, 결과 끝에서부터 센 글자 수). 없으면 0.
    var cursorOffsetFromEnd: Int = 0
}

/// `{clipboard:N}` (N ≥ 1) 을 읽을 클립보드 기록. 테스트는 고정 기록이나 `.empty` 를 넣는다 (실제 기록 DB 를 열지 않게).
@MainActor
struct SnippetClipboardHistory {
    /// 최신순 기록 요약
    var entries: @MainActor () -> [ClipboardEntry]
    /// 항목 ID → 전체 평문 (텍스트 항목)
    var fullText: @MainActor (String) -> String?

    /// 톡톡의 클립보드 기록 (처음 읽을 때 저장소를 연다)
    static var live: SnippetClipboardHistory {
        SnippetClipboardHistory(
            entries: { ClipboardHistory.shared.entries },
            fullText: { ClipboardHistory.shared.store?.text(for: $0) }
        )
    }

    static var empty: SnippetClipboardHistory {
        SnippetClipboardHistory(entries: { [] }, fullText: { _ in nil })
    }

    /// 1번부터 `count`번까지의 이전 텍스트 클립 항목 (세는 법은 파일 머리 주석). 기록이 모자라면 짧다.
    nonisolated static func olderTextEntries(_ entries: [ClipboardEntry], currentText: String?, count: Int) -> [ClipboardEntry] {
        guard count > 0 else { return [] }
        var remaining = entries[...]
        if let first = remaining.first, first.kind == .text, let currentText,
           first.fingerprint == ClipboardFingerprint.text(currentText) {
            remaining = remaining.dropFirst()
        }
        return Array(remaining.lazy.filter { $0.kind == .text }.prefix(count))
    }

    /// 1번부터 `count`번까지의 이전 텍스트 클립 전체 글자 (못 읽으면 기록의 앞부분)
    func olderTexts(currentText: String?, count: Int) -> [String] {
        guard count > 0 else { return [] }
        return Self.olderTextEntries(entries(), currentText: currentText, count: count).map { entry in
            fullText(entry.id) ?? entry.textPreview
        }
    }
}

/// 스니펫 → 붙여넣을 내용. 런처 ↩·⌥↩(`SnippetText`)와 전역 자동 확장(`SnippetExpansionMonitor`)이 같이 쓴다.
@MainActor
struct SnippetRenderer {
    /// `{snippet:키워드}` 가 찾을 스니펫들
    var snippets: @MainActor () -> [Snippet]
    /// 지금 클립보드 평문 (`{clipboard}`)
    var currentClipboard: @MainActor () -> String?
    var history: SnippetClipboardHistory
    var now: @MainActor () -> Date = { Date() }
    var timeZone: TimeZone = .current
    var locale = Locale(identifier: "ko_KR")
    /// 테스트는 고정 난수·UUID 를 넣는다 (nil 이면 Core 기본값)
    var randomIndex: (@Sendable (Int) -> Int)?
    var uuid: (@Sendable () -> UUID)?

    init(
        store: SnippetStore,
        currentClipboard: @escaping @MainActor () -> String?,
        history: SnippetClipboardHistory
    ) {
        snippets = { store.snippets }
        self.currentClipboard = currentClipboard
        self.history = history
    }

    /// 스니펫을 바꾼다. `trailingText` 는 결과 뒤에 그대로 붙인다 (자동 확장에서 보류 뒤 친 글자, 서식은 마지막 글자 것).
    func render(_ snippet: Snippet, appending trailingText: String = "") -> RenderedSnippet {
        if let data = snippet.richText, let attributed = NSAttributedString(rtf: data, documentAttributes: nil) {
            return renderRich(attributed, fallbackText: snippet.text, trailingText: trailingText)
        }
        let result = expandPlain(snippet.text)
        return RenderedSnippet(
            text: result.text + trailingText,
            richText: nil,
            cursorOffsetFromEnd: result.cursorOffsetFromEnd.map { $0 + trailingText.count } ?? 0
        )
    }

    // MARK: - 맥락

    /// 템플릿에 필요한 값만 미리 읽어 만든 맥락 (클립보드는 쓰는 번호까지만, 기록은 1 이상을 쓸 때만).
    /// 필요한 번호는 문법 단계에서 모은다: 원문을 한 번 더 치환하지 않는다 (`{snippet:}` 펼침·날짜 계산이 두 번 돌지 않게).
    func context(for template: String) -> SnippetPlaceholderContext {
        var context = baseContext()
        guard template.contains("{"),
              let highest = SnippetPlaceholders.highestClipboardIndex(in: template, snippet: context.snippet) else { return context }
        let current = currentClipboard()
        let values: [String?] = [current] + history.olderTexts(currentText: current, count: highest).map { Optional($0) }
        context.clipboard = { index in values.indices.contains(index) ? values[index] : nil }
        return context
    }

    private func baseContext() -> SnippetPlaceholderContext {
        var table: [String: String] = [:]
        for snippet in snippets() where !snippet.normalizedKeyword.isEmpty && table[snippet.normalizedKeyword] == nil {
            table[snippet.normalizedKeyword] = snippet.text
        }
        let lookup = table
        var context = SnippetPlaceholderContext(
            date: now(),
            timeZone: timeZone,
            locale: locale,
            snippet: { keyword in lookup[keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] }
        )
        if let randomIndex { context.randomIndex = randomIndex }
        if let uuid { context.uuid = uuid }
        return context
    }

    // MARK: - 평문 · 서식

    private func expandPlain(_ template: String) -> SnippetPlaceholderResult {
        guard template.contains("{") else { return SnippetPlaceholderResult(text: template) }
        return SnippetPlaceholders.expand(template, context: context(for: template))
    }

    private func renderRich(_ attributed: NSAttributedString, fallbackText: String, trailingText: String) -> RenderedSnippet {
        let source = attributed.string
        let replacements = source.contains("{")
            ? SnippetPlaceholders.replacements(in: source, context: context(for: source))
            : []
        let applied = SnippetRichText.applying(replacements, to: attributed)
        let result = NSMutableAttributedString(attributedString: applied.text)
        SnippetRichText.append(trailingText, to: result)
        let cursor = applied.cursorOffsetFromEnd.map { $0 + trailingText.count } ?? 0
        guard let data = SnippetRichText.rtfData(result) else {
            // RTF 로 다시 쓰지 못하면 평문으로 붙여넣는다 (원문 스니펫은 그대로)
            DebugLog.log("snippet rich text: RTF encoding failed, pasting plain text")
            let plain = expandPlain(fallbackText)
            return RenderedSnippet(
                text: plain.text + trailingText,
                richText: nil,
                cursorOffsetFromEnd: plain.cursorOffsetFromEnd.map { $0 + trailingText.count } ?? 0
            )
        }
        return RenderedSnippet(text: result.string, richText: data, cursorOffsetFromEnd: cursor)
    }
}

/// 서식 있는 텍스트에 자리 표시자 치환을 적용하는 순수 도우미 (AppKit 의 NSAttributedString, 파일·보드는 건드리지 않는다)
enum SnippetRichText {
    /// `replacements`(원문 `attributed.string` 기준, 앞에서 뒤 순서)를 뒤에서부터 적용한다. 바뀐 글자는 그 자리 첫 글자(`{`)의 속성을 받는다.
    /// cursorOffsetFromEnd: 첫 isCursor 자리가 결과 끝에서부터 몇 글자(Character) 앞인지.
    static func applying(
        _ replacements: [SnippetPlaceholderReplacement],
        to attributed: NSAttributedString
    ) -> (text: NSAttributedString, cursorOffsetFromEnd: Int?) {
        guard !replacements.isEmpty else { return (attributed, nil) }
        let source = attributed.string
        let result = NSMutableAttributedString(attributedString: attributed)
        var cursorOffset: Int?
        for replacement in replacements.reversed() {
            let range = NSRange(replacement.range, in: source)
            let attributes = range.location < result.length ? result.attributes(at: range.location, effectiveRange: nil) : [:]
            result.replaceCharacters(in: range, with: NSAttributedString(string: replacement.replacement, attributes: attributes))
            if replacement.isCursor {
                // 뒤에서부터 적용하므로 지금 이 자리 뒤의 글자가 곧 최종 결과의 뒷부분이다 (앞의 치환은 뒷부분을 바꾸지 않는다)
                cursorOffset = (result.string as NSString).substring(from: range.location).count
            }
        }
        return (result, cursorOffset)
    }

    /// 끝에 평문을 붙인다 (서식은 마지막 글자 것, 비어 있으면 서식 없이)
    static func append(_ text: String, to attributed: NSMutableAttributedString) {
        guard !text.isEmpty else { return }
        let attributes = attributed.length > 0 ? attributed.attributes(at: attributed.length - 1, effectiveRange: nil) : [:]
        attributed.append(NSAttributedString(string: text, attributes: attributes))
    }

    /// 서식 있는 텍스트 → 저장·붙여넣기할 RTF 바이트. 쓰기 전에 화면 모양을 따라가는 기본 글자색을 뺀다 (`storable`).
    static func rtfData(_ attributed: NSAttributedString) -> Data? {
        let cleaned = storable(attributed)
        return cleaned.rtf(from: NSRange(location: 0, length: cleaned.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    /// 평문 → 기본 글꼴의 RTF (편집기에서 '서식 있는 텍스트' 를 켤 때). 글자색은 넣지 않는다: 붙여넣는 곳의 기본 글자색을 따른다.
    static func rtfData(fromPlainText text: String) -> Data? {
        rtfData(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]))
    }

    /// 저장할 서식: 사용자가 고르지 않은 기본 글자색(시스템의 textColor·labelColor·controlTextColor)을 뺀다.
    /// RTF 는 동적 색을 쓰는 순간의 RGB 로 굳히므로(설정 창이 다크 모드면 흰색) 그대로 두면 흰 바탕 앱에 붙여넣은 글자가 보이지 않는다.
    /// 편집기의 입력 속성과 화면용 색(`forDisplay`)이 이 색이다. 사용자가 고른 색(RGB 색, `.systemRed` 같은 다른 시스템 색)은 그대로 둔다.
    static func storable(_ attributed: NSAttributedString) -> NSAttributedString {
        var defaultColorRanges: [NSRange] = []
        attributed.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: attributed.length), options: []) { value, range, _ in
            if let color = value as? NSColor, isDefaultTextColor(color) { defaultColorRanges.append(range) }
        }
        guard !defaultColorRanges.isEmpty else { return attributed }
        let result = NSMutableAttributedString(attributedString: attributed)
        for range in defaultColorRanges {
            result.removeAttribute(.foregroundColor, range: range)
        }
        return result
    }

    /// 편집기 화면용: 글자색이 없는 글자에 `NSColor.textColor` 를 입힌다 (색 없는 글자는 검게 그려져 다크 모드에서 보이지 않는다).
    /// 저장할 때는 `rtfData` 가 `storable` 로 이 색을 다시 뺀다.
    static func forDisplay(_ attributed: NSAttributedString) -> NSAttributedString {
        var uncoloredRanges: [NSRange] = []
        attributed.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: attributed.length), options: []) { value, range, _ in
            if value == nil { uncoloredRanges.append(range) }
        }
        guard !uncoloredRanges.isEmpty else { return attributed }
        let result = NSMutableAttributedString(attributedString: attributed)
        for range in uncoloredRanges {
            result.addAttribute(.foregroundColor, value: NSColor.textColor, range: range)
        }
        return result
    }

    /// 화면 모양(밝게·어둡게)을 따라가는 기본 글자색인지
    static func isDefaultTextColor(_ color: NSColor) -> Bool {
        // catalogNameComponent 는 카탈로그 색이 아니면 예외를 던지므로 종류부터 본다
        guard color.type == .catalog, color.catalogNameComponent == "System" else { return false }
        return defaultTextColorNames.contains(color.colorNameComponent)
    }

    private static let defaultTextColorNames: Set<String> = ["textColor", "labelColor", "controlTextColor"]

    /// RTF 바이트의 글자 (읽지 못하면 nil)
    static func plainText(fromRTF data: Data) -> String? {
        NSAttributedString(rtf: data, documentAttributes: nil)?.string
    }
}
