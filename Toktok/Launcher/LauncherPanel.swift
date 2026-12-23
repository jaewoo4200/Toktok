import AppKit
import SwiftUI

/// F-02 패널. borderless + nonactivating, 투명 배경 위에 SwiftUI Liquid Glass 콘텐츠.
///
/// - 다른 앱의 포커스를 뺏지 않고 키 입력만 받는다 (앱을 활성화하지 않는다).
/// - 전체 화면 앱 위, 모든 스페이스에 뜬다.
/// - 수정키+↩, ⌘1…⌘9, ⌘L, ⌘C(결과 복사), ⌘, ⌘O ⌘⎋, ⌥⌘/(마지막 탐색 폴더), ⌘⇧I(미리보기), 편집 단축키(⌘A/C/V/X/Z)와 Esc 를 잡아 `commandHandler` 로 넘긴다.
/// - ⌥↑ ⌥↓ ⌥← ⌥→ ⌥⌫ 는 필드 편집기보다 먼저 파일 버퍼 명령으로 넘긴다 (`bufferCommand(for:)`). 뷰 모델이 무시하면 필드의 기본 동작(단어 단위 이동·지우기)이 이어진다.
///   메뉴 막대 앱이라 편집 메뉴가 없으므로 편집 단축키는 여기서 첫 응답자에게 직접 보낸다.
/// - 수정키 상태 변화(flagsChanged)는 `.modifiersChanged` 로 넘긴다 (선택된 줄의 수정키 홀드 힌트용). ⌃(설정에 따라 fn) 단독 탭은 `.openActions`.
final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 키 명령 처리기. 처리했으면 true.
    var commandHandler: ((LauncherCommand) -> Bool)?
    /// 패널이 키 창에서 물러날 때 (다른 곳을 클릭, 다른 앱 활성화)
    var onResignKey: (() -> Void)?
    /// ⌃ 단독 탭이 액션 목록을 여는지 (설정 `controlTapShowsActions`, 기본 켬)
    var controlTapOpensActions: () -> Bool = { true }
    /// fn 키 단독 탭도 액션 목록을 여는지 (설정 `fnShowsActions`, 기본 꺼짐)
    var fnOpensActions: () -> Bool = { false }
    /// 시스템 전체에서 주어진 초 안에 키 눌림이 있었는지 (시스템이 가져가 앱에 오지 않은 ⌃Space 같은 키). 테스트가 바꿔 끼운다.
    var hidKeyDownWithin: (TimeInterval) -> Bool = { seconds in
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) < seconds
    }

    /// ↩, 숫자 키패드 Enter
    private static let returnKeyCodes: Set<UInt16> = [36, 76]
    /// ⌃(설정에 따라 fn)를 혼자 짧게 눌렀다 떼면 → 와 같이 액션 목록을 연다 (Alfred 의 Show Actions 키, `ModifierTapTracker`)
    private var modifierTap = ModifierTapTracker()

    convenience init(width: CGFloat) {
        self.init(
            contentRect: NSRect(x: 0, y: 0, width: width, height: Theme.searchBarHeight),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
    }

    /// SwiftUI 루트를 붙인다. 크기는 컨트롤러가 직접 정하므로 호스팅 뷰가 창 크기를 바꾸지 않게 한다.
    ///
    /// 호스팅 뷰 레이어를 유리 판과 같은 둥근 모서리로 잘라 둔다. 자르지 않으면 패널이 키 창일 때
    /// 테두리 없는 창 둘레에 네모난 외곽선과 그림자가 생긴다 (macOS 26 에서 확인).
    func setRootView(_ rootView: LauncherView) {
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        if let layer = hostingView.layer {
            layer.backgroundColor = NSColor.clear.cgColor
            layer.cornerRadius = Theme.panelCornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
        }
        contentView = hostingView
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    /// 수정키가 눌리거나 떼어질 때마다 눌려 있는 조합을 알린다. 이벤트 자체는 평소대로 응답자 체인으로 보낸다.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            _ = commandHandler?(.modifiersChanged(ActionTrigger(modifierFlags: event.modifierFlags)))
            trackModifierTap(event)
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            modifierTap.otherInput()
        default:
            break
        }
        OwnKeyInput.note(event)   // 도구 시트 키 가드: 검색창이 받은 키는 다른 앱으로 간 키가 아니다
        // 파일 버퍼: ⌥ 화살표·⌥⌫ 는 필드 편집기의 키 바인딩(여러 셀렉터로 나뉘어 온다)을 거치기 전에 본다. 조합 중인 글자가 있으면 입력기의 몫.
        if let command = Self.interceptedCommand(for: event, hasMarkedText: (firstResponder as? NSTextView)?.hasMarkedText() == true),
           commandHandler?(command) == true {
            return
        }
        super.sendEvent(event)
    }

    /// sendEvent 가 필드 편집기보다 먼저 넘길 명령: ⌥ 화살표·⌥⌫ 의 keyDown 이고 입력기 조합 중이 아닐 때 파일 버퍼 명령.
    /// 처리기가 false(뷰 모델이 무시)면 이벤트는 평소대로 필드로 간다.
    static func interceptedCommand(for event: NSEvent, hasMarkedText: Bool) -> LauncherCommand? {
        guard event.type == .keyDown, !hasMarkedText else { return nil }
        return bufferCommand(for: event)
    }

    /// ⌥ 만 누른 화살표·⌫ → 파일 버퍼 명령 (kVK_UpArrow 126, kVK_DownArrow 125, kVK_LeftArrow 123, kVK_RightArrow 124, kVK_Delete 51)
    static func bufferCommand(for event: NSEvent) -> LauncherCommand? {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .option else { return nil }
        switch event.keyCode {
        case 126: return .buffer(.toggle)
        case 125: return .buffer(.addAndAdvance)
        case 123: return .buffer(.removeLast)
        case 124: return .buffer(.showActions)
        case 51: return .buffer(.clear)
        default: return nil
        }
    }

    /// ⌃(설정에 따라 fn도) 단독 탭 → 액션 목록. 판정은 `ModifierTapTracker` (조합·끼어든 키·시스템이 가져간 키·오래 누름은 무효).
    private func trackModifierTap(_ event: NSEvent) {
        var tapKeys: [NSEvent.ModifierFlags] = []
        if controlTapOpensActions() { tapKeys.append(.control) }
        if fnOpensActions() { tapKeys.append(.function) }
        if modifierTap.flagsChanged(event.modifierFlags, at: event.timestamp, tapKeys: tapKeys, hidKeyDownWithin: hidKeyDownWithin) {
            _ = commandHandler?(.openActions)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if commandHandler?(.cancel) != true {
            super.cancelOperation(sender)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        OwnKeyInput.note(event)   // ⌘↩·⌘1… 은 sendEvent 를 거치지 않을 수 있다
        guard event.type == .keyDown, let commandHandler else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // ⌘↩ / ⌥↩ / ⌃↩: 수정키 액션
        if Self.returnKeyCodes.contains(event.keyCode), !flags.isDisjoint(with: [.command, .option, .control]) {
            return commandHandler(.submit(ActionTrigger(modifierFlags: event.modifierFlags)))
        }

        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // ⌘1…⌘9: 그 줄을 바로 실행
        if flags == .command, let digit = Int(key), (1...9).contains(digit) {
            return commandHandler(.activateShortcut(digit - 1))
        }

        // ⌘L: 큰 글자. 한글 자판에서도 되도록 키 코드(kVK_ANSI_L)로 본다
        if flags == .command, event.keyCode == 37 {
            return commandHandler(.largeType)
        }

        // ⌘C (kVK_ANSI_C): 검색창에 선택한 글자가 있으면 아래 편집 단축키로 그 글자를, 없으면 선택한 결과(카드에서는 항목)를 복사한다
        if flags == .command, event.keyCode == 8 || key == "c" {
            let hasTextSelection = ((firstResponder as? NSTextView)?.selectedRange().length ?? 0) > 0
            if !hasTextSelection, commandHandler(.copy) { return true }
        }

        // ⌘, 설정 창 / ⌘O 기본 앱으로 열기 / ⌘⎋ 바로 닫기 (한글 자판에서도 되도록 키 코드로 본다: kVK_ANSI_Comma, kVK_ANSI_O, kVK_Escape)
        if flags == .command, event.keyCode == 43 || key == "," {
            return commandHandler(.openSettings)
        }
        if flags == .command, event.keyCode == 31 || key == "o" {
            return commandHandler(.openSelected)
        }
        if flags == .command, event.keyCode == 53 {
            return commandHandler(.cancelAll)
        }
        // ⌘S (kVK_ANSI_S): 클립 텍스트를 스니펫으로 저장. 해당 없으면 무시돼 아래로 흘러간다
        if flags == .command, event.keyCode == 1, commandHandler(.saveAsSnippet) {
            return true
        }

        // ⌥⌘/ 마지막 탐색 폴더 / ⌘⇧I 미리보기 켜기·끄기
        if let command = Self.browseKeyEquivalent(keyCode: event.keyCode, flags: flags) {
            return commandHandler(command)
        }

        // 편집 단축키: 메뉴가 없으니 첫 응답자(필드 편집기)에 직접 보낸다
        if let action = Self.editingAction(key: key, flags: flags),
           NSApp.sendAction(action, to: nil, from: self) {
            return true
        }

        return super.performKeyEquivalent(with: event)
    }

    /// 파일 탐색·미리보기 단축키 (한글 자판에서도 되도록 키 코드로): ⌥⌘/ (kVK_ANSI_Slash 44) → 마지막 탐색 폴더, ⌘⇧I (kVK_ANSI_I 34) → 미리보기.
    /// `flags` 는 ⌘⌥⌃⇧ 만 남긴 값.
    static func browseKeyEquivalent(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> LauncherCommand? {
        switch (keyCode, flags) {
        case (44, [.command, .option]): return .browsePrevious
        case (34, [.command, .shift]): return .togglePreview
        default: return nil
        }
    }

    private static func editingAction(key: String, flags: NSEvent.ModifierFlags) -> Selector? {
        switch (key, flags) {
        case ("a", .command): return #selector(NSText.selectAll(_:))
        case ("c", .command): return #selector(NSText.copy(_:))
        case ("v", .command): return #selector(NSText.paste(_:))
        case ("x", .command): return #selector(NSText.cut(_:))
        case ("z", .command): return Selector(("undo:"))
        case ("z", [.command, .shift]): return Selector(("redo:"))
        default: return nil
        }
    }
}

extension ActionTrigger {
    /// 이벤트 수정키 → 액션 트리거 (기기 독립 수정키만 본다)
    init(modifierFlags: NSEvent.ModifierFlags) {
        let flags = modifierFlags.intersection(.deviceIndependentFlagsMask)
        self.init(
            command: flags.contains(.command),
            option: flags.contains(.option),
            control: flags.contains(.control),
            shift: flags.contains(.shift),
            // 이 트리거는 flagsChanged 와 ↩·엔터 눌림에서만 만든다. 노트북의 fn+↩ 는 키패드 엔터(.numericPad)로 오므로 fn 을 그대로 읽는다.
            function: flags.contains(.function)
        )
    }
}
