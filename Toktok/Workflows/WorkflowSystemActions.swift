import AppKit
import AVFoundation
import Carbon.HIToolbox
import ToktokCore

/// 워크플로 객체가 사용자 환경을 건드리는 동작 (workflows-19·20). 엔진은 이 프로토콜로만 부르고, 테스트는 기록하는 가짜를 넣는다.
@MainActor
protocol WorkflowSystemActions: AnyObject {
    /// 설정한 터미널 앱의 새 창에서 명령 실행 (Terminal Command)
    func runInTerminal(_ command: String) async throws
    /// 폴더를 터미널에서 연다 (Browse in Terminal)
    func openTerminal(at folder: URL) async throws
    /// macOS 시스템 명령 (System Command). 톡톡 내장 시스템 명령으로 실행해 그 확인 설정(명령별)을 따르고,
    /// `confirms`(워크플로의 confirm)면 설정이 묻지 않는 명령도 한 번 묻는다.
    func perform(_ command: AlfredSystemCommand, confirms: Bool) async throws
    /// 소리 (Play Sound): 시스템 소리 이름 또는 파일
    func playSound(named name: String, isSystemSound: Bool, in workflowFolder: URL) throws
    /// 말하기 (Speak)
    func speak(_ text: String)
    /// 키 조합을 앞 앱에 보낸다 (Dispatch Key Combo, 손쉬운 사용 권한 필요)
    func dispatchKey(keyCode: Int, modifiers: AlfredModifiers, count: Int) throws
    /// 버튼을 고르는 대화상자 (Dialog Conditional). 고른 버튼의 번호(0부터), 닫으면 nil.
    func chooseButton(title: String, message: String, buttons: [String]) async -> Int?
}

/// 실제 동작
@MainActor
final class LiveWorkflowSystemActions: WorkflowSystemActions {
    static let shared = LiveWorkflowSystemActions()

    /// 말하는 중에 해제되지 않게 잡아 둔다
    private let synthesizer = AVSpeechSynthesizer()

    /// 런처의 `>명령` 과 같은 경로 (`RunInTerminalAction`: 설정한 터미널 앱, 사용자 스크립트 터미널은 제한 시간을 두고)
    func runInTerminal(_ command: String) async throws {
        let item = SearchItem(id: "wf:terminal", title: command, kind: .other, payload: [TerminalPayload.command: command])
        try await RunInTerminalAction().perform(item)
    }

    func openTerminal(at folder: URL) async throws {
        try await runInTerminal("cd " + WorkflowShell.quoted(folder.path))
    }

    /// 확인 창 (취소하면 던진다). 테스트는 기록하는 가짜.
    private let confirm: @MainActor (String) throws -> Void
    /// 톡톡 시스템 명령 설정의 '확인' (명령별)
    private let settingsNeedConfirmation: @MainActor (SystemCommand) -> Bool
    /// 톡톡 내장 시스템 명령 실행 (SystemCommandAction: 설정이 확인한다고 하면 그쪽이 묻는다)
    private let runSystemCommand: @MainActor (SystemCommand) async throws -> Void

    init(
        confirm: (@MainActor (String) throws -> Void)? = nil,
        settingsNeedConfirmation: (@MainActor (SystemCommand) -> Bool)? = nil,
        runSystemCommand: (@MainActor (SystemCommand) async throws -> Void)? = nil
    ) {
        self.confirm = confirm ?? { title in
            try ConfirmationPrompt.confirm(title: "‘\(title)’ 를 실행할까요?", message: "워크플로가 시스템 명령을 실행하려 합니다.", confirmTitle: "실행", destructive: false)
        }
        self.settingsNeedConfirmation = settingsNeedConfirmation ?? { SystemCommandSettings.shared.needsConfirmation($0) }
        self.runSystemCommand = runSystemCommand ?? { command in
            let item = SearchItem(id: "wf:system:\(command.rawValue)", title: command.rawValue, kind: .other, payload: [SystemCommandPayload.command: command.rawValue])
            try await SystemCommandAction().perform(item)
        }
    }

    func perform(_ command: AlfredSystemCommand, confirms: Bool) async throws {
        guard let mapped = Self.toktokCommand(command) else { throw ActionError.failed("지원하지 않는 시스템 명령입니다: \(command.title)") }
        // 확인 창은 한 번만: 톡톡 시스템 명령 설정(명령별)이 확인한다고 하면 SystemCommandAction 이 묻고,
        // 아니면서 워크플로가 confirm 을 켰으면 여기서 묻는다
        if confirms, !settingsNeedConfirmation(mapped) {
            try confirm(command.title)
        }
        // 톡톡 내장 시스템 명령과 같은 경로 (휴지통 보기 포함)
        try await runSystemCommand(mapped)
    }

    /// Alfred 시스템 명령 → 톡톡 내장 명령
    static func toktokCommand(_ command: AlfredSystemCommand) -> SystemCommand? {
        // 모든 Alfred 명령이 톡톡 내장 명령으로 이어진다 (모르는 값은 파서가 kind nil 로 남긴다)
        switch command {
        case .screenSaver: .screenSaver
        case .showTrash: .showTrash
        case .emptyTrash: .emptyTrash
        case .logOut: .logOut
        case .sleep: .sleep
        case .lock: .lockScreen
        case .restart: .restart
        case .shutDown: .shutDown
        case .quitAllApps: .quitAll
        case .ejectAll: .ejectAll
        case .sleepDisplays: .sleepDisplays
        }
    }

    func playSound(named name: String, isSystemSound: Bool, in workflowFolder: URL) throws {
        let sound: NSSound?
        if isSystemSound {
            sound = NSSound(named: NSSound.Name(name))
        } else {
            let path = name.hasPrefix("/") || name.hasPrefix("~") ? (name as NSString).expandingTildeInPath : workflowFolder.appendingPathComponent(name).path
            sound = NSSound(contentsOfFile: path, byReference: true)
        }
        guard let sound else { throw ActionError.failed("소리를 찾을 수 없습니다: \(name)") }
        sound.play()
    }

    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        synthesizer.speak(AVSpeechUtterance(string: trimmed))
    }

    func dispatchKey(keyCode: Int, modifiers: AlfredModifiers, count: Int) throws {
        guard AccessibilityPermission.isTrusted else { throw ActionError.failed("키를 보내려면 손쉬운 사용 권한이 필요합니다") }
        guard let source = CGEventSource(stateID: .combinedSessionState) else { throw ActionError.failed("키 이벤트를 만들 수 없습니다") }
        var flags = CGEventFlags()
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
        guard let virtualKey = CGKeyCode(exactly: keyCode) else { throw ActionError.failed("키 코드가 범위 밖입니다: \(keyCode)") }
        for _ in 0..<max(1, count) {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: false) else { continue }
            down.flags = flags
            up.flags = flags
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    func chooseButton(title: String, message: String, buttons: [String]) async -> Int? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        for label in buttons { alert.addButton(withTitle: label) }
        NSApp.activate()
        let response = alert.runModal()
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return buttons.indices.contains(index) ? index : nil
    }
}

/// 셸 명령에 끼울 값의 인용 (작은따옴표: 안의 `$`·백틱·큰따옴표·공백이 풀리지 않는다. 작은따옴표는 '\'' 로 끊어 잇는다)
enum WorkflowShell {
    static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Dispatch Key Combo 의 `keychar`(글자·이름) → 가상 키 코드 (미국 배열 기준). 모르는 이름이면 nil.
enum WorkflowKeyCodes {
    private static let named: [String: Int] = [
        "space": kVK_Space, "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "escape": kVK_Escape, "esc": kVK_Escape,
        "delete": kVK_Delete, "backspace": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]
    private static let characters: [Character: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
        "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
        "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
        "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
        ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
        "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
    ]

    static func keyCode(for keyChar: String) -> Int? {
        let trimmed = keyChar.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty, keyChar == " " { return kVK_Space }
        if let code = named[trimmed.lowercased()] { return code }
        guard trimmed.count == 1, let character = trimmed.lowercased().first else { return nil }
        return characters[character]
    }
}
