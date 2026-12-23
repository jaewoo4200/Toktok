import AppKit
import SwiftUI

/// 검색어 입력 필드. 테두리·배경 없이 유리 판 위에 글자만 보인다.
/// 컨트롤러가 하나를 만들어 들고 있다가 패널을 띄울 때 첫 응답자로 지정한다.
final class LauncherTextField: NSTextField {
    convenience init() {
        self.init(frame: .zero)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        font = Theme.searchNSFont
        textColor = .labelColor
        usesSingleLineMode = true
        maximumNumberOfLines = 1
        lineBreakMode = .byClipping
        cell?.wraps = false
        cell?.isScrollable = true
        allowsEditingTextAttributes = false
        importsGraphics = false
        isAutomaticTextCompletionEnabled = false
        placeholderAttributedString = NSAttributedString(
            string: "톡톡",
            attributes: [
                .font: Theme.searchNSFont,
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    /// 런처의 글자 모양(톤·그림자)을 입력 글자와 자리표시에 적용한다. 자리표시 글자는 모드에 따라 다르다 ("톡톡", 카드의 "글자를 쳐서 항목 고르기").
    func apply(_ palette: LauncherTextPalette, placeholder: String) {
        let placeholderChanged = placeholderAttributedString?.string != placeholder
        textColor = palette.nsPrimary
        placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: Theme.searchNSFont,
                .foregroundColor: palette.nsPlaceholder,
            ]
        )
        shadow = palette.nsShadow
        // 편집 중에는 필드 편집기가 편집을 시작할 때 받은 자리표시를 그리므로 셀의 자리표시를 바꿔도 그대로 보인다 (카드 모드 전환 실측).
        // 셀이 편집기를 다시 꾸미게 해 새 자리표시를 넘긴다. (첫 응답자를 비웠다 되돌리는 방법은 비활성 패널의 키 상태를 잃게 해 패널이 닫힌다.)
        if placeholderChanged, let editor = currentEditor() {
            _ = cell?.setUpFieldEditorAttributes(editor)
            editor.needsDisplay = true
        }
        needsDisplay = true
    }
}

/// `LauncherTextField` 를 SwiftUI 에 붙이는 래퍼. 글자 변화와 편집 명령(↑↓↩→←Esc Tab, PageUp/PageDown, Home/End, ⌘↑/⌘↓)을 런처 명령으로 바꾼다.
/// Home/End 는 맨 위·아래 줄, ⌘↑/⌘↓ 는 파일 탐색의 상위 폴더·들어가기(해당 없으면 맨 위·아래 줄). ⌥ 화살표·⌥⌫(파일 버퍼)는 패널이 먼저 받는다.
struct SearchFieldView: NSViewRepresentable {
    let field: LauncherTextField
    /// 뷰 모델의 검색어 (연락처 카드에서는 걸러내기 글자). 프로그램이 글자를 바꿨을 때(초기화, 카드 열고 닫기)만 필드에 반영된다.
    let text: String
    /// 자리표시 글자 (모드에 따라 바뀐다)
    let placeholder: String
    /// 글자색·자리표시색·그림자. 톤이 정해지면 labelColor 대신 고정색 (유리 위에서 회색으로 섞이지 않게), 적응형이면 시스템 글자색.
    let palette: LauncherTextPalette
    let onTextChange: (String) -> Void
    /// 명령을 처리했으면 true. false 면 필드의 기본 동작(캐럿 이동 등)이 이어진다.
    let onCommand: (LauncherCommand) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> LauncherTextField {
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ nsView: LauncherTextField, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.appliedPalette != palette || context.coordinator.appliedPlaceholder != placeholder {
            context.coordinator.appliedPalette = palette
            context.coordinator.appliedPlaceholder = placeholder
            nsView.apply(palette, placeholder: placeholder)
        }
        // 한글 조합 중에는 필드를 건드리지 않는다 (조합이 깨진다).
        let isComposing = (nsView.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if !isComposing, nsView.stringValue != text {
            nsView.stringValue = text
            // 프로그램이 채운 글자(자동완성) 뒤에 이어서 칠 수 있게 캐럿을 끝으로
            if !text.isEmpty, let editor = nsView.currentEditor() {
                editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LauncherTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: nsView.intrinsicContentSize.height)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchFieldView
        /// 필드에 마지막으로 적용한 글자 모양과 자리표시 (같으면 다시 적용하지 않는다)
        var appliedPalette: LauncherTextPalette?
        var appliedPlaceholder: String?
        /// 지금 처리 중인 키가 앞으로 지우기 키(fn⌫·⌦, kVK_ForwardDelete)인지. ⌃D 도 deleteForward: 로 오므로 구분한다. 테스트가 바꿔 끼운다.
        var isForwardDeleteKey: () -> Bool = { NSApp.currentEvent?.keyCode == 117 }

        init(parent: SearchFieldView) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.onTextChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
                return parent.onCommand(.moveUp)
            case #selector(NSResponder.moveDown(_:)):
                return parent.onCommand(.moveDown)
            case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
                return parent.onCommand(.pageUp)
            case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)):
                return parent.onCommand(.pageDown)
            case #selector(NSResponder.scrollToBeginningOfDocument(_:)):
                // Home: 결과가 있으면 맨 위 줄. 없으면 필드의 기본 동작(캐럿 이동).
                return parent.onCommand(.moveToFirst)
            case #selector(NSResponder.moveToBeginningOfDocument(_:)):
                // ⌘↑: 탐색 중이면 상위 폴더, 아니면 Home 과 같다
                return parent.onCommand(.browseParent)
            case #selector(NSResponder.scrollToEndOfDocument(_:)):
                // End: 맨 아래 줄
                return parent.onCommand(.moveToLast)
            case #selector(NSResponder.moveToEndOfDocument(_:)):
                // ⌘↓: 선택한 폴더 탐색 시작, 해당 없으면 End 와 같다
                return parent.onCommand(.browseInto)
            case #selector(NSResponder.insertTab(_:)):
                // Tab: 자동완성이 있으면 채우고, 없으면 ↓ (뷰 모델이 정한다)
                return parent.onCommand(.autocomplete)
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                 #selector(NSResponder.insertLineBreak(_:)):
                // ⌥↩ 는 insertNewlineIgnoringFieldEditor: 로 온다. 수정키는 지금 처리 중인 이벤트에서 읽는다.
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                return parent.onCommand(.submit(ActionTrigger(modifierFlags: flags)))
            case #selector(NSResponder.cancelOperation(_:)):
                return parent.onCommand(.cancel)
            case #selector(NSResponder.moveRight(_:)):
                // 캐럿이 입력 끝에 있을 때만 액션 목록을 연다. 아니면 평소처럼 캐럿을 옮긴다.
                guard Self.isCaretAtEnd(of: textView) else { return false }
                return parent.onCommand(.openActions)
            case #selector(NSResponder.moveLeft(_:)):
                return parent.onCommand(.closeActions)
            case #selector(NSResponder.deleteBackward(_:)):
                // 캐럿이 입력 끝일 때만: 연락처 카드에서 걸러내기 글자가 비어 있으면 카드를 닫고, 파일 탐색에서 입력이 `/` 로 끝나면 상위 폴더로.
                // 그 밖에는(글 가운데의 캐럿, 글자 선택, 조합 중) 필드가 평소처럼 지운다.
                guard Self.isCaretAtEnd(of: textView) else { return false }
                return parent.onCommand(.deleteBackward)
            case #selector(NSResponder.deleteForward(_:)):
                // fn⌫(앞으로 지우기 키)이고 캐럿이 입력 끝(지울 글자가 없을 때)일 때만 클립보드 기록 항목 삭제.
                // ⌃D, 글 가운데의 캐럿, 글자 선택 중에는 필드가 평소처럼 지운다 (되돌릴 수 없는 기록 삭제가 편집 키에 섞이지 않게).
                guard isForwardDeleteKey(), Self.isCaretAtEnd(of: textView) else { return false }
                return parent.onCommand(.deleteSelected)
            default:
                return false
            }
        }

        private static func isCaretAtEnd(of textView: NSTextView) -> Bool {
            let selection = textView.selectedRange()
            return selection.length == 0
                && selection.location == (textView.string as NSString).length
                && !textView.hasMarkedText()
        }
    }
}
