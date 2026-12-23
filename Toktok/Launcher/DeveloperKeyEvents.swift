import AppKit

/// 개발·검증용 키 입력 훅 (Debug 빌드만, `DeveloperHooks`). `swift tools/toktokctl.swift key cmd+y down shift-tap esc` 처럼 보낸 키를 NSEvent 로 만들어
/// 앱 이벤트 큐에 넣는다 (손쉬운 사용 권한이 필요한 CGEvent 게시 대신). 로컬 이벤트 모니터·필드 편집기·패널을 실제 키와 같은 경로로 지난다.
/// 키 창(런처 패널)이 없으면 아무것도 하지 않는다.
///
/// `key` 알림은 이 훅 하나만 받는다. spec 을 순서대로 처리하고, 키 이벤트로 게시하지 않는 spec(pagedown, cmd …)은
/// AppDelegate 가 채운 `launcherCommandHandler` 로 넘겨 런처 명령으로 바로 넣는다. 그래서 spec 하나는 정확히 한 번 실행된다.
/// QuickLookController 가 처음 만들어질 때와 AppDelegate.installDeveloperHooks 에서 부르며, 두 번째부터는 아무것도 하지 않는다.
@MainActor
enum DeveloperKeyEvents {
    static let command = "key"
    /// 이름으로 게시하는 키. 이 밖에 `cmd+`/`shift+` 접두가 붙은 이름과 글자 하나도 키 이벤트로 게시한다 (`handles(_:)`).
    /// `shift-tap`/`ctrl-tap` 은 수정키를 혼자 눌렀다 떼는 flagsChanged 두 개 (Quick Look, 액션 목록 열기 확인용).
    static var namedSpecs: Set<String> { Set(namedKeys.keys).union(["shift-tap", "ctrl-tap"]) }
    /// 키 이벤트로 게시하지 않는 spec 을 받는 처리기 (AppDelegate 가 채운다). 처리했으면 true.
    static var launcherCommandHandler: (@MainActor (String) -> Bool)?
    private static var isInstalled = false

    static func installOnce() {
        guard !isInstalled else { return }
        isInstalled = true
        DeveloperHooks.observe(command) { note in
            guard let specs = (note.object as? String)?.split(separator: " ").map(String.init) else { return }
            Task { @MainActor in
                for spec in specs {
                    if spec.hasPrefix("wait:"), let ms = Int(spec.dropFirst(5)) {
                        try? await Task.sleep(for: .milliseconds(ms))
                        continue
                    }
                    if handles(spec) {
                        post(spec)
                    } else if launcherCommandHandler?(spec) != true {
                        DebugLog.log("devkey \(spec): unknown")
                        continue
                    }
                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
        }
    }

    /// 이 spec 을 키 이벤트로 게시하는지: cmd+y, shift+tab, down, up, esc, return, tab, shift-tap, 또는 글자 하나(ASCII 가 아니면 키 코드 0)
    static func handles(_ spec: String) -> Bool {
        spec == "shift-tap" || spec == "ctrl-tap" || keyEvent(for: spec) != nil
    }

    private static let namedKeys: [String: (UInt16, Int)] = [
        "down": (125, NSDownArrowFunctionKey), "up": (126, NSUpArrowFunctionKey),
        "esc": (53, 0x1B), "return": (36, 0x0D), "tab": (48, 0x09), "delete": (51, 0x7F), "fwddelete": (117, NSDeleteFunctionKey),
    ]

    /// spec → (키 코드, 글자, 수정키). 키 이벤트가 아니면 nil.
    private static func keyEvent(for spec: String) -> (keyCode: UInt16, characters: String, flags: NSEvent.ModifierFlags)? {
        var flags: NSEvent.ModifierFlags = []
        var key = spec
        if key.hasPrefix("cmd+") { flags.insert(.command); key.removeFirst(4) }
        if key.hasPrefix("shift+") { flags.insert(.shift); key.removeFirst(6) }
        if let (code, scalar) = namedKeys[key], let unicode = UnicodeScalar(scalar) {
            return (code, String(Character(unicode)), flags)
        }
        if key.count == 1 {
            return (asciiKeyCodes[key.lowercased()] ?? 0, key, flags)
        }
        return nil
    }

    private static func post(_ spec: String) {
        guard let window = NSApp.keyWindow else {
            DebugLog.log("devkey \(spec): no key window")
            return
        }
        if spec == "shift-tap" {
            postFlags(.shift, keyCode: 56, window: window)
            postFlags([], keyCode: 56, window: window)
            return
        }
        if spec == "ctrl-tap" {
            postFlags(.control, keyCode: 59, window: window)
            postFlags([], keyCode: 59, window: window)
            return
        }
        guard let key = keyEvent(for: spec) else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: key.flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.keyCode
            ) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }

    private static func postFlags(_ flags: NSEvent.ModifierFlags, keyCode: UInt16, window: NSWindow) {
        guard let event = NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
        ) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    private static let asciiKeyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38,
        "k": 40, "n": 45, "m": 46,
    ]
}
