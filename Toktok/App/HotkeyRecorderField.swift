import AppKit
import Observation
import SwiftUI
import ToktokCore

/// 핫키 녹화 칸이 받은 키를 판정한다 (뷰와 분리한 순수 규칙. 등록 규칙은 워크플로 핫키·`CarbonHotkeyRegistrar` 와 같다).
///
/// - Esc(수정키 없이): 녹화 취소.
/// - fn 조합은 거부 (Carbon 비트가 없어 fn 없는 조합으로 등록돼 버린다). 단 F1–F20·Help·화살표·Home/End/Page Up/Down·⌦ 는
///   키 자체가 fn 표식을 달고 오므로 그 표식은 지우고 본다.
/// - ⌘·⌥·⌃ 가 하나도 없는 일반 키는 거부 (모든 앱의 입력을 가로챈다). F1–F20·Help 는 단독 허용 (`HotkeyCombo.standaloneKeyCodes`).
enum HotkeyRecorderRules {
    enum Outcome: Equatable {
        case accept(HotkeyCombo)
        case cancel
        /// 녹화는 계속하고 이 문구를 보인다
        case reject(String)
    }

    static let escapeKeyCode = 53

    /// 누르면 NSEvent 가 `.function` 을 저절로 붙이는 키: F1–F20, Help, Home, Page Up, ⌦, End, Page Down, 화살표
    static let intrinsicFunctionKeyCodes: Set<Int> = HotkeyCombo.standaloneKeyCodes.union([115, 116, 117, 119, 121, 123, 124, 125, 126])

    static let functionMessage = "fn(🌐) 키 조합은 전역 핫키로 쓸 수 없습니다"
    static let modifierMessage = "⌘·⌥·⌃ 가운데 하나 이상과 함께 누르세요 (F1–F20 은 단독으로도 됩니다)"

    static func evaluate(keyCode: Int, modifiers raw: AlfredModifiers) -> Outcome {
        var modifiers = raw.intersection([.command, .option, .control, .shift, .function])
        if intrinsicFunctionKeyCodes.contains(keyCode) { modifiers.remove(.function) }
        if keyCode == escapeKeyCode, modifiers.isEmpty { return .cancel }
        if modifiers.contains(.function) { return .reject(functionMessage) }
        let combo = HotkeyCombo(keyCode: keyCode, modifiers: modifiers)
        if combo.requiresModifierToRegister { return .reject(modifierMessage) }
        return .accept(combo)
    }

    /// 받아들인 조합에 붙일 경고 (막지는 않는다): 켜진 워크플로 핫키와 같음(그쪽이 이겨 이 핫키는 등록되지 않는다),
    /// 다른 톡톡 핫키와 같음(먼저 켜진 쪽만 등록된다), macOS·표준 앱 단축키와 같음.
    /// `hotkeyName`: 문구에 쓸 이 핫키의 이름. `otherHotkeys`: 다른 톡톡 핫키들의 (이름, 조합).
    static func warnings(
        for combo: HotkeyCombo,
        workflowPlan: HotkeyPlan,
        hotkeyName: String = "뷰어 핫키",
        otherHotkeys: [(name: String, combo: HotkeyCombo)] = []
    ) -> [String] {
        var result: [String] = []
        if let name = GlobalHotkeyController.conflictingWorkflowName(for: combo, in: workflowPlan) {
            result.append("워크플로 ‘\(name)’ 이 같은 조합을 쓰고 있어 \(hotkeyName)는 등록되지 않습니다")
        }
        for other in otherHotkeys where other.combo == combo {
            result.append("\(other.name)와 같은 조합입니다 (톡톡 안에서는 하나만 등록되고, 먼저 켜진 쪽이 받습니다)")
        }
        if let shortcut = SystemShortcuts.conflict(with: combo) {
            result.append(shortcut.kind == .system
                ? "macOS 단축키 ‘\(shortcut.name)’ 과 겹칩니다 (시스템이 먼저 가로채 이 핫키가 동작하지 않을 수 있습니다)"
                : "앱 단축키 ‘\(shortcut.name)’ 과 겹칩니다 (이 핫키가 그 앱의 단축키를 가로챕니다)")
        }
        return result
    }
}

/// 녹화 중 이벤트를 어떻게 다룰지 (뷰와 분리한 순수 규칙)
enum HotkeyRecorderRouting {
    enum KeyAction: Equatable {
        /// 녹화와 상관없는 창의 키: 그대로 보낸다
        case passThrough
        /// 녹화 창의 반복 키: 삼키기만 한다
        case swallow
        /// 녹화 창의 키: 삼키고 판정한다
        case record
    }

    /// 녹화를 시작한 창(번호)의 키만 받는다. 시작할 때 key 창이 없었으면 앱의 모든 키를 받는다 (앱이 비활성화되면 녹화가 끝난다).
    static func keyAction(eventWindowNumber: Int?, recordingWindowNumber: Int?, isRepeat: Bool) -> KeyAction {
        if let recordingWindowNumber, eventWindowNumber != recordingWindowNumber { return .passThrough }
        return isRepeat ? .swallow : .record
    }
}

/// 녹화 상태와 로컬 이벤트 모니터. 녹화 중 녹화 창의 키는 모두 삼킨다 (⌘W·⌘Q 같은 메뉴 단축키 포함).
///
/// 녹화가 끝나는 때: 조합을 받았을 때, Esc, `stop()`, 그리고 다음 가운데 하나 —
/// 녹화 칸 줄(녹화 버튼·취소 버튼, `anchorView`) 밖에서 마우스를 눌렀을 때(다른 칸을 눌러 거기서 친 ⌘V 가 핫키로 저장되지 않게.
/// 녹화 칸 줄 안의 클릭은 버튼의 동작에 맡긴다: 녹화 버튼을 다시 누르면 끄고, 취소는 취소),
/// 녹화 창이 key 를 잃거나(⌥⌥ 로 런처가 뜬 경우 포함) 닫힐 때, 앱이 비활성화될 때.
/// 끝날 때 항상 모니터·관찰을 풀고 `onRecordingChange(false)` 를 부른다 (뷰어·워크플로 핫키 등록이 다시 켜진다).
@MainActor
@Observable
final class HotkeyRecorder {
    private(set) var isRecording = false
    /// 거부한 이유 (다음 키를 누르면 지운다)
    private(set) var message: String?

    /// 받아들인 조합
    @ObservationIgnored var onRecord: ((HotkeyCombo) -> Void)?
    /// 녹화를 시작·끝낼 때 (뷰어·워크플로 핫키 등록을 잠시 풀고 다시 하는 데 쓴다)
    @ObservationIgnored var onRecordingChange: ((Bool) -> Void)?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private let notificationCenter: NotificationCenter
    /// 녹화 칸 줄을 덮는 뷰 (`RecorderAnchor`). 이 안의 마우스 누름은 녹화를 끝내지 않는다.
    @ObservationIgnored weak var anchorView: NSView?

    /// 테스트는 별도 알림 센터를 넘겨 key 상실·창 닫힘·앱 비활성화를 흉내 낸다.
    init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
    }

    /// 녹화 창 (테스트·진단용)
    var recordingWindow: NSWindow? { window }

    /// `window` 를 주지 않으면 지금 key 창 (녹화 칸을 누른 설정 창)
    func start(in window: NSWindow? = NSApp.keyWindow) {
        guard !isRecording else { return }
        isRecording = true
        message = nil
        self.window = window
        installMonitors()
        observeEndConditions(of: window)
        onRecordingChange?(true)
    }

    func stop() {
        guard isRecording else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(notificationCenter.removeObserver)
        observers = []
        window = nil
        isRecording = false
        onRecordingChange?(false)
    }

    /// 키 하나 (테스트도 이 경로로 부른다)
    func handle(keyCode: Int, modifiers: AlfredModifiers) {
        switch HotkeyRecorderRules.evaluate(keyCode: keyCode, modifiers: modifiers) {
        case .cancel:
            message = nil
            stop()
        case .reject(let text):
            message = text
        case .accept(let combo):
            message = nil
            stop()
            onRecord?(combo)
        }
    }

    private func installMonitors() {
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.isRecording else { return event }
                switch HotkeyRecorderRouting.keyAction(
                    eventWindowNumber: event.window?.windowNumber,
                    recordingWindowNumber: self.window?.windowNumber,
                    isRepeat: event.isARepeat
                ) {
                case .passThrough:
                    return event
                case .swallow:
                    return nil
                case .record:
                    self.handle(keyCode: Int(event.keyCode), modifiers: AlfredModifiers(rawValue: Int(event.modifierFlags.rawValue)))
                    return nil
                }
            }
        }
        // 클릭은 막지 않고 녹화만 끝낸다 (눌린 칸·버튼은 평소처럼 동작한다)
        let clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handleMouseDown(in: event.window, at: event.locationInWindow) }
            return event
        }
        monitors = [keys, clicks].compactMap { $0 }
    }

    /// 마우스 누름 하나 (테스트도 이 경로로 부른다): 녹화 칸 줄 밖이면 녹화를 끝낸다.
    /// 줄 안이면 그대로 둔다 — 녹화 버튼의 동작(뗄 때)이 끄고, 취소 버튼이 취소한다. 여기서 끝내 버리면 녹화 버튼의 동작이
    /// 늘 "새로 녹화" 가 되고, 취소 버튼이 누르는 사이 '지우기' 로 바뀐다.
    func handleMouseDown(in eventWindow: NSWindow?, at locationInWindow: NSPoint) {
        guard isRecording else { return }
        if let anchor = anchorView, let eventWindow, anchor.window === eventWindow,
           anchor.bounds.contains(anchor.convert(locationInWindow, from: nil)) {
            return
        }
        stop()
    }

    private func observeEndConditions(of window: NSWindow?) {
        let end: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        if let window {
            observers.append(notificationCenter.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main, using: end))
            observers.append(notificationCenter.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main, using: end))
        }
        observers.append(notificationCenter.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: end))
    }
}

/// 핫키 녹화 칸: 누르면 "키를 누르세요…", 조합을 누르면 저장, Esc 취소. 지우기(끔)·기본값 버튼.
struct HotkeyRecorderField: View {
    @Binding var hotkey: HotkeyCombo?
    var defaultHotkey: HotkeyCombo?
    /// 녹화를 시작·끝낼 때
    var onRecordingChange: (Bool) -> Void = { _ in }

    @State private var recorder = HotkeyRecorder()

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) {
                // 녹화 중 이 칸을 다시 누르면 끈다 (이 줄 안의 클릭은 녹화기의 클릭 모니터가 무시한다: `RecorderAnchor`)
                Button {
                    recorder.isRecording ? recorder.stop() : recorder.start()
                } label: {
                    Text(label)
                        .monospacedDigit()
                        .frame(minWidth: 96)
                }
                .buttonStyle(.glass)
                .help(recorder.isRecording ? "조합을 누르세요. Esc 로 취소합니다" : "눌러서 새 조합을 녹화합니다")
                if recorder.isRecording {
                    Button("취소") { recorder.stop() }
                } else {
                    Button("지우기") { hotkey = nil }
                        .disabled(hotkey == nil)
                        .help("핫키를 끕니다")
                    if let defaultHotkey, hotkey != defaultHotkey {
                        Button("기본값") { hotkey = defaultHotkey }
                            .help("\(defaultHotkey.displayString()) 로 되돌립니다")
                    }
                }
            }
            .controlSize(.small)
            .background(RecorderAnchor(recorder: recorder))
            if let message = recorder.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .onAppear {
            recorder.onRecord = { combo in hotkey = combo }
            recorder.onRecordingChange = onRecordingChange
        }
        .onDisappear { recorder.stop() }
    }

    private var label: String {
        if recorder.isRecording { return "키를 누르세요…" }
        return hotkey?.displayString() ?? "없음"
    }
}

/// 녹화 칸 줄(녹화·취소 버튼)과 같은 자리의 빈 AppKit 뷰. 녹화기가 마우스 누름이 이 줄 안인지 판단하는 데 쓴다.
private struct RecorderAnchor: NSViewRepresentable {
    let recorder: HotkeyRecorder

    func makeNSView(context: Context) -> NSView {
        let view = HitTransparentView()
        recorder.anchorView = view
        return view
    }

    /// 자리만 차지하고 클릭은 받지 않는다 (위의 버튼이 받는다)
    final class HitTransparentView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func updateNSView(_ view: NSView, context: Context) {
        recorder.anchorView = view
    }
}
