import AppKit
import SwiftUI

/// 도구 입력 시트의 칸 하나 (트림 시작·끝, 쪽 범위, 비율 …)
struct ToolField: Identifiable {
    enum Kind {
        /// 한 줄 글자
        case text(placeholder: String)
        /// 숫자 (글자로 받고 검사는 호출자가 validate 에서)
        case number(placeholder: String)
        /// 시각·길이 ("1:23.5", "90", "1분 30초"). 해석은 Core 의 Timecode.parse.
        case time(placeholder: String)
        /// 여러 값 중 하나 (분할 버튼). 값은 `options` 의 value.
        case choice([(title: String, value: String)])
        /// 켜기/끄기 ("1" / "0")
        case toggle
    }

    let id: String
    let label: String
    let kind: Kind
    /// 처음 값 (toggle 은 "1"/"0", choice 는 고를 value)
    var value: String
    /// 칸 아래 작은 설명
    var help: String?

    init(id: String, label: String, kind: Kind, value: String = "", help: String? = nil) {
        self.id = id
        self.label = label
        self.kind = kind
        self.value = value
        self.help = help
    }
}

/// 도구가 실행 전에 값을 받는 작은 유리 시트 (SPEC F-32). 커서가 있는 화면 가운데 위쪽에 뜬다.
/// ↩ 실행, Esc 취소. 다른 앱의 포커스는 뺏지 않는다 (nonactivating 패널이 키 입력만 받는다).
/// 시트는 길이 측정 등을 마친 뒤 늦게 뜰 수 있어, 그 사이 다른 앱에 치던 키를 가로채지 않게 한다:
/// - 방금(`recentKeyDownWindow` 안) 친 키가 다른 앱으로 갔으면 키 입력을 가져가지 않고 앞에 보이기만 한다. 클릭하면 그때 입력을 받는다.
///   톡톡 자신이 받은 키(검색창에서 ↩ 로 도구를 실행, 앞 시트의 ↩)는 가로챌 것이 없으므로 가져간다 (F-runner-1, `OwnKeyInput`).
/// - 키 입력을 받기 시작한 직후(`confirmGuard` 안)의 ↩ 와 눌러 둔 ↩ 의 자동 반복은 실행하지 않는다.
@MainActor
enum ToolInputSheet {
    /// 이 시간(초) 안에 키를 쳤으면 시트가 키 입력을 가져가지 않는다
    static let recentKeyDownWindow: Double = 0.5
    /// 시트가 키 입력을 받기 시작한 뒤 이 시간(초) 안의 ↩ 는 무시한다
    static let confirmGuard: Double = 0.3
    /// 세션의 마지막 keyDown 과 톡톡이 받은 마지막 keyDown 을 같은 키로 보는 허용 오차(초). 톡톡은 키가 눌린 뒤에 처리하므로 보통 더 최근이다.
    static let ownKeyTolerance: Double = 0.05

    /// 시트가 뜰 때 키 입력을 가져갈지 (순수 판정).
    /// - `launcherIsKey`: 지금 키 창이 톡톡의 검색창이다. 키 입력은 이미 톡톡으로 오고 있으니 가져가도 다른 앱의 키를 가로채지 않는다.
    /// - 세션 전체의 마지막 keyDown(`secondsSinceLastKeyDown`)이 `recentKeyDownWindow` 보다 오래됐으면 가져간다. 값을 읽지 못했으면(NaN) 예전처럼 가져간다.
    /// - 최근 키라도 그것이 톡톡이 받은 마지막 키(`secondsSinceOwnKeyDown`)와 같으면(뒤에 다른 키가 없었으면) 가져간다.
    static func shouldTakeKey(secondsSinceLastKeyDown: Double, secondsSinceOwnKeyDown: Double? = nil, launcherIsKey: Bool = false) -> Bool {
        if launcherIsKey { return true }
        if !(secondsSinceLastKeyDown < recentKeyDownWindow) { return true }
        if let own = secondsSinceOwnKeyDown, own <= secondsSinceLastKeyDown + ownKeyTolerance { return true }
        return false
    }

    /// 지금 시트를 띄우면 키 입력을 가져갈지 (실제 값으로 `shouldTakeKey` 를 부른다)
    static func shouldTakeKeyNow() -> Bool {
        shouldTakeKey(
            secondsSinceLastKeyDown: scriptBox?.secondsSinceSessionKeyDown?() ?? secondsSinceLastKeyDown(),
            secondsSinceOwnKeyDown: OwnKeyInput.secondsSinceLastKeyDown(),
            launcherIsKey: NSApp.keyWindow is LauncherPanel
        )
    }

    /// 실행해도 되는지. 키(↩)로 누른 것이면 시트가 키 입력을 받은 뒤 `confirmGuard` 이상 지나야 하고, 눌러 둔 키의 자동 반복이 아니어야 한다
    /// (아직 받은 적 없으면 nil → 안 됨). 마우스로 누른 것은 늘 된다.
    static func confirmAllowed(elapsed: Double?, byKey: Bool = true, isRepeat: Bool = false) -> Bool {
        guard byKey else { return true }
        guard !isRepeat, let elapsed else { return false }
        return elapsed >= confirmGuard
    }

    /// 마지막 키 입력 뒤 지난 초 (공개 API, 권한 없이 읽는다)
    static func secondsSinceLastKeyDown() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    /// 값을 받는다. 확인하면 [칸 id: 값], 취소하면 CancellationError.
    /// `validate` 가 문구를 돌려주면 시트를 닫지 않고 그 문구를 아래에 보여 준다.
    static func present(
        title: String,
        message: String? = nil,
        fields: [ToolField],
        confirmTitle: String = "실행",
        validate: (([String: String]) -> String?)? = nil
    ) async throws -> [String: String] {
        let controller = ToolInputSheetController(
            title: title, message: message, fields: fields, confirmTitle: confirmTitle, validate: validate
        )
        return try await controller.run()
    }

    /// 테스트·자동화용: 값이 있으면 시트를 띄우지 않고 이 값을 바로 돌려준다 (칸 id → 값). nil 을 넣으면 취소로 본다.
    /// 작업(Task)에 `scriptBox` 가 묶여 있으면 그 상자에 읽고 쓴다: 동시에 도는 테스트끼리 답을 가로채지 않게.
    static var scriptedAnswers: [[String: String]?] {
        get { scriptBox?.queue ?? globalAnswers }
        set {
            if let scriptBox {
                scriptBox.queue = newValue
            } else {
                globalAnswers = newValue
            }
        }
    }

    /// 작업마다 따로 쓰는 답 상자 (테스트 트레잇이 묶는다)
    @TaskLocal static var scriptBox: ScriptedSheetAnswers?
    private static var globalAnswers: [[String: String]?] = []
}

/// 시트에 미리 넣어 둔 답들 (ToolInputSheet.scriptBox)
@MainActor
final class ScriptedSheetAnswers {
    var queue: [[String: String]?] = []
    /// 미리 넣은 답으로 건너뛴 시트마다, 실제로 띄웠다면 키 입력을 가져갔을지 (테스트가 실행 경로의 판정을 본다)
    var keyDecisions: [Bool] = []
    /// 있으면 세션 전체의 '마지막 keyDown 뒤 지난 초' 대신 쓴다 (테스트가 사용자 키 입력과 상관없이 '방금 ↩ 를 쳤다' 를 만든다)
    var secondsSinceSessionKeyDown: (() -> Double)?
    /// 참이면 다음 시트는 답 없이 떠 있는 것처럼 기다린다 (패널은 만들지 않는다). 실행이 취소되면 닫힌다:
    /// HUD 취소가 기다리던 시트를 닫는지 보는 테스트용 (leftovers-6). 한 번 쓰면 거짓으로 돌아간다.
    var holdsNextSheet = false
    /// 그렇게 기다리는 중인 시트 수 (닫히면 줄어든다)
    var heldSheets = 0
    nonisolated init() {}
}

/// 톡톡 자신의 창(검색창·도구 시트)이 받은 마지막 keyDown 시각 (시스템 가동 시간). LauncherPanel·ToolSheetPanel 이 기록한다.
/// 도구 시트의 키 가드가 '다른 앱으로 간 키' 에만 걸리게 한다: 세션의 마지막 keyDown 이 이것이면 톡톡이 받은 키다 (F-runner-1).
@MainActor
enum OwnKeyInput {
    private(set) static var lastKeyDownUptime: TimeInterval?

    /// keyDown 이면 지금 시각을 남긴다 (처리 시각: 키가 눌린 시각보다 늘 뒤다)
    static func note(_ event: NSEvent) {
        guard event.type == .keyDown else { return }
        lastKeyDownUptime = ProcessInfo.processInfo.systemUptime
    }

    /// 톡톡이 마지막 keyDown 을 받은 뒤 지난 초 (받은 적 없으면 nil)
    static func secondsSinceLastKeyDown(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double? {
        lastKeyDownUptime.map { now - $0 }
    }
}

@MainActor
@Observable
final class ToolInputSheetModel {
    let title: String
    let message: String?
    let fields: [ToolField]
    let confirmTitle: String
    var values: [String: String]
    var error: String?
    /// 키 입력을 가져가지 않고 떴다: "클릭하면 입력합니다" 를 보인다
    var awaitingClick = false
    /// 키 입력을 받기 시작할 때마다 오른다 (첫 칸에 포커스)
    var focusRequest = 0

    init(title: String, message: String?, fields: [ToolField], confirmTitle: String) {
        self.title = title
        self.message = message
        self.fields = fields
        self.confirmTitle = confirmTitle
        values = Dictionary(fields.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    func binding(_ id: String) -> Binding<String> {
        Binding(get: { self.values[id] ?? "" }, set: { self.values[id] = $0; self.error = nil })
    }
}

@MainActor
private final class ToolInputSheetController {
    private let model: ToolInputSheetModel
    private let validate: (([String: String]) -> String?)?
    private var panel: ToolSheetPanel?
    private var controller: NSHostingController<ToolInputSheetView>?
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var retained: ToolInputSheetController?
    /// 패널이 키 입력을 받기 시작한 때 (systemUptime)
    private var keyAt: TimeInterval?
    /// 테스트의 답 상자가 '떠 있는 것처럼 기다리기' 를 고른 시트 (패널 없음)
    private var heldBox: ScriptedSheetAnswers?

    init(title: String, message: String?, fields: [ToolField], confirmTitle: String, validate: (([String: String]) -> String?)?) {
        model = ToolInputSheetModel(title: title, message: message, fields: fields, confirmTitle: confirmTitle)
        self.validate = validate
    }

    func run() async throws -> [String: String] {
        // 방금 친 키가 다른 앱으로 갔으면 다른 앱에 입력하던 중일 수 있다: 키 입력은 가져가지 않고 보이기만 한다 (클릭하면 받는다).
        // 검색창의 ↩ 처럼 톡톡이 받은 키였으면 가져간다.
        let takeKey = ToolInputSheet.shouldTakeKeyNow()
        let holdBox = ToolInputSheet.scriptBox.flatMap { $0.holdsNextSheet ? $0 : nil }
        holdBox?.holdsNextSheet = false
        if holdBox == nil, !ToolInputSheet.scriptedAnswers.isEmpty {
            ToolInputSheet.scriptBox?.keyDecisions.append(takeKey)
            let answer = ToolInputSheet.scriptedAnswers.removeFirst()
            guard var values = answer else { throw CancellationError() }
            for (id, value) in model.values where values[id] == nil { values[id] = value }
            if let message = validate?(values) { throw ActionError.failed(message) }
            return values
        }
        // 시트를 기다리는 동안 실행이 취소되면(HUD 클릭, 앱 종료) 시트도 닫는다 (F-runner, leftovers-6)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                retained = self
                if let holdBox {
                    heldBox = holdBox
                    holdBox.heldSheets += 1
                } else {
                    show(takeKey: takeKey)
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    private func show(takeKey: Bool) {
        model.awaitingClick = !takeKey
        let view = ToolInputSheetView(model: model, onConfirm: { [weak self] in self?.confirm() }, onCancel: { [weak self] in self?.cancel() })
        // 창 크기는 SwiftUI 에 물어 직접 정한다 (NSHostingView 의 .preferredContentSize 는 테두리 없는 패널에서 0×0, fittingSize 도 0 이었다: 실측)
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        self.controller = controller
        let hosting = controller.view
        let panel = ToolSheetPanel(
            contentRect: NSRect(origin: .zero, size: fittingSize()),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.onCancel = { [weak self] in self?.cancel() }
        panel.onBecomeKey = { [weak self] in self?.didBecomeKey() }
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 22
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        panel.contentView = hosting
        // 커서가 있는 화면의 가운데보다 조금 위
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let frame = panel.frame
            panel.setFrameOrigin(NSPoint(x: visible.midX - frame.width / 2, y: visible.midY + visible.height * 0.12))
        }
        self.panel = panel
        if takeKey {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// 키 입력을 받기 시작했다: 그때부터 ↩ 시간을 재고, 첫 칸에 포커스를 준다
    private func didBecomeKey() {
        keyAt = ProcessInfo.processInfo.systemUptime
        model.focusRequest += 1
        if model.awaitingClick {
            model.awaitingClick = false
            DispatchQueue.main.async { [weak self] in self?.resizeToFit() }
        }
    }

    /// SwiftUI 내용에 맞는 크기 (너비 340 고정, 최소 높이 120)
    private func fittingSize() -> NSSize {
        let size = controller?.sizeThatFits(in: NSSize(width: 340, height: 4000)) ?? .zero
        return NSSize(width: max(size.width, 340), height: max(size.height.rounded(.up), 120))
    }

    /// 오류 문구가 생겨 내용이 길어지면 위쪽 가장자리를 그대로 두고 창을 늘린다
    private func resizeToFit() {
        guard let panel else { return }
        let size = fittingSize()
        let frame = panel.frame
        panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    private func confirm() {
        // 키 입력을 받은 직후의 ↩ 는 다른 앱(또는 검색창)에 치던 것일 수 있다: 실행하지 않는다.
        // 검색창에서 도구를 실행한 ↩ 를 눌러 둔 채면 자동 반복이 시트로 온다: 소리 없이 무시한다.
        let event = NSApp.currentEvent
        let byKey = event?.type == .keyDown
        let isRepeat = byKey && event?.isARepeat == true
        let elapsed = keyAt.map { ProcessInfo.processInfo.systemUptime - $0 }
        guard ToolInputSheet.confirmAllowed(elapsed: elapsed, byKey: byKey, isRepeat: isRepeat) else {
            if !isRepeat { NSSound.beep() }
            return
        }
        let values = model.values
        if let message = validate?(values) {
            model.error = message
            NSSound.beep()
            DispatchQueue.main.async { [weak self] in self?.resizeToFit() }
            return
        }
        finish(.success(values))
    }

    private func cancel() {
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<[String: String], Error>) {
        panel?.orderOut(nil)
        panel = nil
        heldBox?.heldSheets -= 1
        heldBox = nil
        controller = nil
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(with: result)
        retained = nil
    }
}

/// 키 입력을 받는 테두리 없는 패널. Esc 는 취소.
private final class ToolSheetPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onBecomeKey: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func becomeKey() {
        super.becomeKey()
        onBecomeKey?()
    }

    /// 키 입력을 가져가지 않고 떴으면 첫 클릭에서 키 창이 된다 (nonactivating: 앱을 앞으로 가져오지는 않는다)
    override func sendEvent(_ event: NSEvent) {
        if !isKeyWindow, [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
            makeKey()
        }
        OwnKeyInput.note(event)
        super.sendEvent(event)
    }

    /// ↩(기본 버튼)처럼 키 단축으로 처리되는 keyDown 도 톡톡이 받은 키로 남긴다 (다음 시트가 이어서 뜰 때)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        OwnKeyInput.note(event)
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

private struct ToolInputSheetView: View {
    @Bindable var model: ToolInputSheetModel
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @FocusState private var focused: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title)
                .font(.system(size: 15, weight: .semibold))
            if let message = model.message {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.awaitingClick {
                Label("클릭하면 입력합니다", systemImage: "cursorarrow.click")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            ForEach(model.fields) { field in
                fieldRow(field)
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("취소", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
                Button(model.confirmTitle, action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(18)
        .frame(width: 340, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        // 키 입력을 가져가지 않고 떴으면 포커스도 클릭(키 창이 될 때)까지 미룬다
        .onAppear { if !model.awaitingClick { focused = firstTextualField } }
        .onChange(of: model.focusRequest) {
            if focused == nil { focused = firstTextualField }
        }
    }

    private var firstTextualField: String? {
        model.fields.first { $0.isTextual }?.id
    }

    @ViewBuilder
    private func fieldRow(_ field: ToolField) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            switch field.kind {
            case .text(let placeholder), .number(let placeholder), .time(let placeholder):
                Text(field.label)
                    .font(.system(size: 12, weight: .medium))
                TextField(placeholder, text: model.binding(field.id))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13).monospacedDigit())
                    .focused($focused, equals: field.id)
                    .onSubmit(onConfirm)
            case .choice(let options):
                Text(field.label)
                    .font(.system(size: 12, weight: .medium))
                Picker(field.label, selection: model.binding(field.id)) {
                    ForEach(options, id: \.value) { option in
                        Text(option.title).tag(option.value)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            case .toggle:
                Toggle(field.label, isOn: Binding(
                    get: { model.values[field.id] == "1" },
                    set: { model.values[field.id] = $0 ? "1" : "0" }
                ))
                .font(.system(size: 12, weight: .medium))
            }
            if let help = field.help {
                Text(help)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private extension ToolField {
    var isTextual: Bool {
        switch kind {
        case .text, .number, .time: return true
        case .choice, .toggle: return false
        }
    }
}
