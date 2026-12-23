import AppKit
import SwiftUI

/// 스니펫 내용 편집기의 바깥 조작 (자리 표시자 삽입 메뉴, 글꼴·색 패널). 편집기가 만들어질 때 자기 NSTextView 를 건다.
@MainActor
final class SnippetTextEditorController {
    fileprivate weak var textView: NSTextView?

    /// 캐럿 자리(선택이 있으면 그 자리)에 글을 넣는다. 실행 취소·내용 동기화는 일반 입력과 같다.
    func insert(_ text: String) {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        textView.insertText(text, replacementRange: textView.selectedRange())
    }

    /// 글꼴 패널 (서식 있는 텍스트: 굵게·기울임·크기도 여기서 고른다)
    func showFontPanel() {
        focus()
        NSFontManager.shared.orderFrontFontPanel(nil)
    }

    /// 색 패널 (선택한 글자의 색)
    func showColorPanel() {
        focus()
        NSApp.orderFrontColorPanel(nil)
    }

    private func focus() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }
}

/// 스니펫 내용 편집기 (NSTextView 래퍼). 평문은 고정폭 글꼴·서식 없이, 서식 있는 텍스트는 RTF 로 읽고 쓴다 (백로그 clipboard-snippets-ui-17).
///
/// - 평문(`isRich` false): `text` 만 읽고 쓴다. 붙여넣은 서식은 버린다.
/// - 서식 있는 텍스트: `richText`(RTF)를 읽어 보이고, 고칠 때마다 `richText` 와 그 글자 `text` 를 함께 쓴다 (평문은 검색·미리보기·평문 붙여넣기용).
///   `richText` 가 비어 있으면 `text` 를 기본 글꼴로 보인다.
///   화면에서는 색 없는 글자를 `NSColor.textColor` 로 보이지만, 저장하는 RTF 에는 이 기본 글자색을 넣지 않는다
///   (`SnippetRichText.storable`: 동적 색이 RTF 에 흰색으로 굳지 않게, 붙여넣는 곳의 기본 글자색을 따르게).
/// - 다른 스니펫이나 다른 모드로 바뀌면 뷰를 새로 만든다 (부르는 쪽이 `.id` 를 준다). 그 밖에는 바깥 값이 바뀐 경우만 다시 읽는다.
struct SnippetTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var richText: Data?
    let isRich: Bool
    let controller: SnippetTextEditorController

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isRichText = isRich
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFontPanel = isRich
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 2, height: 4)
        // 스니펫은 적힌 그대로 붙여넣어야 하므로 자동 바꾸기는 모두 끈다
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        if !isRich {
            textView.font = Self.plainFont
            textView.textColor = .textColor
        }
        context.coordinator.load(into: textView)
        textView.delegate = context.coordinator
        context.coordinator.textView = textView
        controller.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = coordinator.textView else { return }
        controller.textView = textView
        coordinator.reloadIfChangedOutside(textView)
    }

    static let plainFont = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SnippetTextEditor
        weak var textView: NSTextView?
        /// 마지막으로 이 편집기가 쓴(또는 읽은) RTF. 같은 값이 돌아오면 다시 읽지 않는다 (캐럿·실행 취소 유지).
        private var lastRichText: Data?

        init(parent: SnippetTextEditor) {
            self.parent = parent
        }

        func load(into textView: NSTextView) {
            guard parent.isRich else {
                textView.string = parent.text
                return
            }
            let attributed = parent.richText.flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
                ?? NSAttributedString(string: parent.text, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
            // 색 없는 글자는 화면에만 textColor 로 보인다 (다크 모드). 저장하는 RTF 에는 textDidChange 의 rtfData 가 이 색을 뺀다.
            textView.textStorage?.setAttributedString(SnippetRichText.forDisplay(attributed))
            lastRichText = parent.richText
        }

        func reloadIfChangedOutside(_ textView: NSTextView) {
            // 한글 등 조합 중에는 건드리지 않는다 (조합 중인 글자는 아직 바인딩에 없어서 다르게 보인다)
            guard !textView.hasMarkedText() else { return }
            if parent.isRich {
                guard parent.richText != lastRichText else { return }
                load(into: textView)
            } else if textView.string != parent.text {
                textView.string = parent.text
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            if parent.isRich, let storage = textView.textStorage {
                let data = SnippetRichText.rtfData(storage)
                lastRichText = data
                parent.richText = data
            }
            parent.text = textView.string
        }
    }
}
