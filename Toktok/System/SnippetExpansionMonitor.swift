import AppKit
import Carbon.HIToolbox
import ToktokCore

/// 스니펫 전역 자동 확장 (Alfred 의 "Automatically expand snippets by keyword" 대응).
/// 아무 앱에서나 "접두 문자 + 키워드"(예: `;addr`)를 치면 친 글자를 지우고 스니펫 내용을 붙여넣는다.
///
/// 계약:
/// - 전역 keyDown 모니터로 **다른 앱**으로 가는 키 입력만 본다 (톡톡 자신의 창은 로컬 이벤트라 받지 않는다). 손쉬운 사용 권한이 있어야 이벤트가 온다.
/// - 보안 입력 중(`IsSecureEventInputEnabled`: 비밀번호 필드, 암호 입력 창)에는 기록하지 않고 버퍼를 비운다 (macOS 가 이때는 전역 모니터에 키를 주지도 않는다).
/// - 입력 소스가 ASCII 를 칠 수 없는 입력기(한글·일본어·중국어 IME 등, `kTISPropertyInputSourceIsASCIICapable` false)이면 기록하지 않고 버퍼를 비운다.
///   조합 중에는 전역 키 입력의 글자와 화면 글자가 1:1 이 아니어서 지울 글자 수가 어긋나 키워드 앞 글자를 지울 수 있기 때문이다.
///   같은 이유로 공백 없는 ASCII 키워드만 트리거로 쓴다 (`SnippetTriggerMatcher.isAutoExpandable`).
/// - 제외 앱이 앞에 있으면 기록하지 않는다. 앱이 바뀌거나, 클릭하거나, ⌘/⌃ 조합·화살표·↩·Tab·Esc 를 치면 버퍼를 비운다. ⌫ 는 버퍼의 마지막 글자를 지운다.
/// - 키워드가 완성되면: 내용(자리 표시자 치환, `SnippetRenderer`)을 클립보드에 먼저 넣고(서식 있는 스니펫은 .rtf + .string) → 친 글자 수만큼 ⌫ 와
///   ⌘V 를 합성(설정의 키 이벤트 지연이 0 이면 쉬지 않고 연달아) → `{cursor}` 가 있으면 ← 를 그만큼 → 설정한 시간 뒤 원래 클립보드 복원
///   (`ClipboardRestoreScheduler`). 합성한 키는 자기 표식(`CGEventSource.userData`)으로 알아보고 무시한다. 확장이 끝날 때까지 새 입력도 무시한다.
/// - 자동 확장 트리거: 자동 확장을 허용한(`Snippet.autoExpand`) 스니펫만, 모음 affix 가 있으면 전역 접두 문자 대신 그 affix
///   (`SnippetTrigger.autoExpansionTriggers`). 문장 중간 확장은 설정 `SnippetSettings.midStringMode`.
/// - 확장을 실제로 수행한 뒤(권한이 있어 키를 보냈을 때)에만 설정한 소리를 낸다 (`SnippetSettings.expansionSound`, 빈 문자열이면 끔).
/// - 다른 키워드의 앞부분인 키워드(`;sig` 와 `;sig2`)는 엔진이 보류한다. 다음 글자로 긴 쪽이 완성되면 그것을, 벗어나면 짧은 쪽을 확장하고
///   (보류 뒤 친 글자도 지우고 스니펫 뒤에 다시 붙인다), `pendingFlushDelay` 동안 아무 키도 없으면 짧은 쪽을 확장한다.
/// - 판정은 ToktokCore 의 `SnippetExpansionEngine` (순수). 버퍼는 메모리에만 있고 로그에 쓰지 않는다. 로그에는 스니펫 ID 와 앱 번들 ID 만 남긴다.
/// - 설정(켜기, 접두 문자, 제외 앱, 문장 중간 확장)과 스니펫·모음 목록은 Observation 으로 추적해 바뀌면 바로 반영한다.
@MainActor
final class SnippetExpansionMonitor {
    private let features: FeatureSettings
    private let settings: SnippetSettings
    private let store: SnippetStore
    private let performer: SnippetExpansionPerforming
    private let renderer: SnippetRenderer
    private let playSound: SnippetSound.Player
    private var engine = SnippetExpansionEngine(triggers: [], prefix: FeatureSettings.Defaults.snippetExpansionPrefix)
    private var excludedBundleIDs: Set<String> = []
    private var monitorTokens: [Any] = []
    private var workspaceObservers: [Any] = []
    private var permissionPoll: Task<Void, Never>?
    /// 보류한 일치를 시간 초과로 확정하는 대기 (새 키가 오면 취소)
    private var pendingFlush: Task<Void, Never>?
    private(set) var isRunning = false
    /// 전역 모니터가 설치돼 있는지 (start 됐고 설정이 켜져 있다)
    private(set) var isMonitoring = false
    /// 확장(키 합성) 처리 중. 그동안의 입력은 무시한다.
    private(set) var isExpanding = false
    private static let permissionPollInterval: Duration = .seconds(3)
    /// 더 긴 키워드를 기다리며 보류한 일치를 확정하기까지 기다리는 시간 (그동안 아무 키도 없으면 확장)
    nonisolated static let defaultPendingFlushDelay: Duration = .milliseconds(350)

    /// 전역 NSEvent 모니터를 실제로 설치할지 (테스트는 false 로 두고 `process` 를 직접 부른다)
    private let installsEventMonitors: Bool
    private let inputSourceIsASCIICapable: @MainActor () -> Bool
    private let isSecureInputEnabled: @MainActor () -> Bool
    private let pendingFlushDelay: Duration

    /// 테스트는 임시 설정·저장소와 가짜 performer 를 넘긴다 (입력 소스·보안 입력·클립보드 읽기·클립보드 기록·소리 재생도 바꿀 수 있다).
    init(
        features: FeatureSettings = .shared,
        store: SnippetStore = .shared,
        performer: SnippetExpansionPerforming? = nil,
        installsEventMonitors: Bool = true,
        inputSourceIsASCIICapable: @escaping @MainActor () -> Bool = SnippetExpansionMonitor.currentInputSourceIsASCIICapable,
        isSecureInputEnabled: @escaping @MainActor () -> Bool = { IsSecureEventInputEnabled() },
        clipboardText: @escaping @MainActor () -> String? = { ClipboardRestoreScheduler.shared.currentUserString() },
        pendingFlushDelay: Duration = SnippetExpansionMonitor.defaultPendingFlushDelay,
        settings: SnippetSettings = .shared,
        clipboardHistory: SnippetClipboardHistory? = nil,
        playSound: @escaping SnippetSound.Player = { SnippetSound.play($0) }
    ) {
        self.features = features
        self.settings = settings
        self.store = store
        self.performer = performer ?? KeystrokeSnippetExpander()
        self.renderer = SnippetRenderer(store: store, currentClipboard: clipboardText, history: clipboardHistory ?? .live)
        self.playSound = playSound
        self.installsEventMonitors = installsEventMonitors
        self.inputSourceIsASCIICapable = inputSourceIsASCIICapable
        self.isSecureInputEnabled = isSecureInputEnabled
        self.pendingFlushDelay = pendingFlushDelay
    }

    /// 지금 키보드 입력 소스가 ASCII 를 칠 수 있는지 (영문 자판 true, 한글·일본어·중국어 입력기 false). 값을 읽지 못하면 true.
    static func currentInputSourceIsASCIICapable() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else { return true }
        let value = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
        guard CFGetTypeID(value) == CFBooleanGetTypeID() else { return true }
        return CFBooleanGetValue(unsafeBitCast(value, to: CFBoolean.self))
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        refresh()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        permissionPoll?.cancel()
        permissionPoll = nil
        removeMonitors()
    }

    /// 설정·스니펫 목록을 읽어 엔진을 맞추고, 켜져 있으면 모니터를 설치한다. 읽은 값이 바뀌면 Observation 이 다시 부른다.
    func refresh() {
        guard isRunning else { return }
        withObservationTracking {
            applySettings()
        } onChange: {
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    /// 지금 엔진이 아는 트리거 수 (테스트·진단용)
    var triggerCount: Int { engine.triggers.count }
    /// 지금 엔진의 전역 접두 문자와 문장 중간 확장 모드 (테스트·진단용)
    var expansionPrefix: String { engine.prefix }
    var midStringMode: SnippetMidStringMode { engine.midStringMode }

    private func applySettings() {
        let enabled = features.snippetsEnabled && features.snippetAutoExpandEnabled
        engine.prefix = SnippetTriggerMatcher.normalizedPrefix(features.snippetExpansionPrefix)
        engine.midStringMode = settings.midStringMode
        // 자동 확장을 허용한 스니펫만, 모음 affix 적용. 한글 등 입력기로 치는 키워드·affix 는 자동 확장에 쓰지 않는다 (런처 검색 키워드로는 그대로 쓴다)
        engine.triggers = SnippetTrigger.autoExpansionTriggers(snippets: store.snippets, collections: store.collections)
        excludedBundleIDs = Set(features.snippetExpansionExcludedApps)
        if enabled { installMonitors() } else { removeMonitors() }
    }

    // MARK: - 모니터

    private static let observedEvents: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]

    private func installMonitors() {
        guard !isMonitoring else { return }
        isMonitoring = true
        resetEngine()
        guard installsEventMonitors else { return }
        if let token = NSEvent.addGlobalMonitorForEvents(matching: Self.observedEvents, handler: { [weak self] event in
            self?.handle(event)
        }) {
            monitorTokens.append(token)
        }
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetEngine() }
        })
        if !AccessibilityPermission.isTrusted {
            DebugLog.log("snippet expansion: accessibility permission missing, waiting")
            waitForPermission()
        }
    }

    private func removeMonitors() {
        guard isMonitoring else { return }
        isMonitoring = false
        monitorTokens.forEach(NSEvent.removeMonitor)
        monitorTokens.removeAll()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        permissionPoll?.cancel()
        permissionPoll = nil
        resetEngine()
    }

    /// 버퍼와 보류한 일치를 버린다 (보류 확정 대기도 취소)
    private func resetEngine() {
        engine.reset()
        cancelPendingFlush()
    }

    /// 권한이 허용되기 전에 설치한 전역 모니터는 이후에도 이벤트를 받지 못하므로, 허용을 확인하면 다시 설치한다 (ModifierTapMonitor 와 같다).
    private func waitForPermission() {
        permissionPoll?.cancel()
        permissionPoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.permissionPollInterval)
                guard !Task.isCancelled, AccessibilityPermission.isTrusted else { continue }
                guard let self, self.isMonitoring else { return }
                self.permissionPoll = nil
                self.removeMonitors()
                self.installMonitors()
                return
            }
        }
    }

    // MARK: - 이벤트

    private func handle(_ event: NSEvent) {
        guard event.type == .keyDown else {
            resetEngine()
            return
        }
        let synthesized = (event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0) == KeystrokeSnippetExpander.eventMarker
        // 합성 키(자기 ⌫·⌘V)와 확장 중 입력은 입력 소스를 읽을 필요도 없다
        guard !synthesized, !isExpanding else { return }
        _ = process(
            characters: event.characters,
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            isSecureInput: isSecureInputEnabled(),
            frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            isSynthesized: false,
            isASCIIInputSource: inputSourceIsASCIICapable()
        )
    }

    /// 키 입력 한 번을 판정하고, 확장할 스니펫이 있으면 확장을 시작한 뒤 그 일치를 돌려준다 (테스트는 이 메서드를 직접 부른다).
    /// `isASCIIInputSource` 가 false(한글 등 입력기)면 판정하지 않고 버퍼를 비운다.
    func process(
        characters: String?,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isSecureInput: Bool,
        frontmostBundleID: String?,
        isSynthesized: Bool,
        isASCIIInputSource: Bool = true
    ) -> SnippetTriggerMatch? {
        guard !isSynthesized, !isExpanding else { return nil }
        // 새 키가 왔으니 보류 확정 대기는 다시 센다 (아래에서 여전히 보류 중이면 다시 건다)
        cancelPendingFlush()
        if isSecureInput || !isASCIIInputSource {
            engine.reset()
            return nil
        }
        if let frontmostBundleID, excludedBundleIDs.contains(frontmostBundleID) {
            engine.reset()
            return nil
        }
        guard let keystroke = Self.keystroke(characters: characters, keyCode: keyCode, modifiers: modifiers) else {
            if engine.pendingMatch != nil { schedulePendingFlush() }
            return nil
        }
        let match = engine.feed(keystroke)
        // 확장은 여기서 시작한다. 전역 모니터(handle)와 테스트(process 직접 호출)가 같은 경로를 타게 하기 위함.
        if let match {
            expand(match)
        } else if engine.pendingMatch != nil {
            schedulePendingFlush()
        }
        return match
    }

    /// 더 긴 키워드를 기다리며 보류한 일치가 있는지 (테스트·진단용)
    var hasPendingMatch: Bool { engine.pendingMatch != nil }

    private func schedulePendingFlush() {
        pendingFlush?.cancel()
        let delay = pendingFlushDelay
        pendingFlush = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.pendingFlush = nil
            _ = self.flushPendingMatch()
        }
    }

    private func cancelPendingFlush() {
        pendingFlush?.cancel()
        pendingFlush = nil
    }

    /// 보류한 일치를 지금 확정해 확장한다 (키 입력이 멈췄을 때). 확장했으면 그 일치.
    @discardableResult
    func flushPendingMatch() -> SnippetTriggerMatch? {
        cancelPendingFlush()
        guard isMonitoring, !isExpanding else { return nil }
        if isSecureInputEnabled() {
            engine.reset()
            return nil
        }
        guard let match = engine.flushPending() else { return nil }
        expand(match)
        return match
    }

    /// NSEvent 의 키 입력 → 엔진이 알아듣는 키 입력. ⌘/⌃ 조합, 화살표·↩·Tab·Esc·Home/End/Page 와 기능키는 끊김, ⌫ 는 뒤로 지우기,
    /// 글자가 있는 키는 글자. 수정키만 누른 것(글자 없음)은 무시(nil).
    static func keystroke(characters: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> TypingKeystroke? {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) { return .interruption }
        switch Int(keyCode) {
        case kVK_Delete:
            return .deleteBackward
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Escape, kVK_ForwardDelete,
             kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown:
            return .interruption
        default:
            break
        }
        guard let characters, !characters.isEmpty else { return nil }
        // 기능키(AppKit 은 U+F700… 로 준다)와 제어 문자는 글자가 아니다
        let isControl = characters.unicodeScalars.contains { scalar in
            (0xF700...0xF8FF).contains(scalar.value) || scalar.value < 0x20 || scalar.value == 0x7F
        }
        return isControl ? .interruption : .characters(characters)
    }

    private func expand(_ match: SnippetTriggerMatch) {
        guard let snippet = store.snippet(id: match.snippetID) else {
            resetEngine()
            return
        }
        // 보류 뒤 친 글자(trailingText)는 typedLength 에 들어 있어 함께 지워지므로 스니펫 뒤에 다시 붙인다
        let rendered = renderer.render(snippet, appending: match.trailingText)
        let request = SnippetExpansionRequest(
            text: rendered.text,
            richText: rendered.richText,
            deleting: match.typedLength,
            leftArrows: rendered.cursorOffsetFromEnd,
            restoresClipboard: features.snippetRestoresClipboard,
            keyEventDelay: settings.keyEventDelay
        )
        let sound = settings.expansionSoundName
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        isExpanding = true
        resetEngine()
        DebugLog.log("snippet expansion: \(snippet.id.prefix(8)) in \(bundleID), \(match.typedLength) chars replaced")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let done = await self.performer.expand(request)
            if done {
                if let sound { self.playSound(sound) }
            } else {
                DebugLog.log("snippet expansion: not performed (accessibility permission?)")
            }
            self.isExpanding = false
            self.resetEngine()
        }
    }
}

/// 자동 확장 한 번에 할 일
struct SnippetExpansionRequest: Equatable {
    /// 붙여넣을 평문
    var text: String
    /// 붙여넣을 서식 있는 내용 (RTF). 있으면 보드에 .rtf 와 .string 을 함께 쓴다.
    var richText: Data? = nil
    /// ⌫ 로 지울 글자 수 (친 키워드)
    var deleting: Int
    /// 붙여넣은 뒤 보낼 ← 수 (`{cursor}`)
    var leftArrows: Int = 0
    var restoresClipboard: Bool
    /// ⌫ 묶음과 ⌘V 사이(그리고 ← 앞)에 쉴 시간. 0 이면 쉬지 않는다.
    var keyEventDelay: Duration = .zero
}

/// 자동 확장을 실제로 수행하는 쪽 (키 합성·클립보드). 테스트는 가짜를 넣는다.
@MainActor
protocol SnippetExpansionPerforming: AnyObject {
    /// `request.deleting` 글자를 ⌫ 로 지우고 내용을 붙여넣은 뒤 ← 를 `request.leftArrows` 번 보낸다. 수행했으면 true (권한이 없으면 false).
    func expand(_ request: SnippetExpansionRequest) async -> Bool
}

/// 스니펫 키 합성의 공용 부분 (자동 확장·런처 ↩ 붙여넣기). 합성 이벤트에는 `marker` 를 붙여 자동 확장 모니터가 자기 키를 알아보게 한다.
enum SnippetKeyEvents {
    /// 합성 이벤트의 표식 (CGEventSource.userData → CGEvent 의 eventSourceUserData). "TOK_SNIP"
    static let marker: Int64 = 0x544F_4B5F_534E_4950

    /// 키 하나를 눌렀다 떼는 쪽. 테스트는 기록만 하는 가짜를 넣는다.
    typealias Post = @MainActor (CGKeyCode, CGEventFlags) -> Void

    /// 표식을 붙인 실제 키 합성 (이벤트 소스를 만들지 못하면 nil)
    @MainActor
    static func markedSender() -> Post? {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return nil }
        source.userData = marker
        return { keyCode, flags in tap(keyCode, flags: flags, source: source) }
    }

    private static func tap(_ keyCode: CGKeyCode, flags: CGEventFlags, source: CGEventSource) {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    /// `{cursor}` 자리로 캐럿을 옮기는 ← 들
    @MainActor
    static func postLeftArrows(_ count: Int, with send: Post) {
        for _ in 0..<max(0, count) {
            send(CGKeyCode(kVK_LeftArrow), [])
        }
    }

    /// 실제로 쉰다 (테스트는 기록만 하는 가짜를 넣는다)
    static let realSleep: @MainActor (Duration) async -> Void = { duration in
        try? await Task.sleep(for: duration)
    }
}

/// ⌫·⌘V(·←) 를 CGEvent 로 합성해 앞 앱에 넣는다. 합성 이벤트에는 `eventMarker` 를 붙여 모니터가 자기 키를 알아보게 한다.
///
/// 순서: (원래 클립보드 스냅샷 →) 클립보드에 내용 쓰기 → ⌫ `deleting` 개 → (키 이벤트 지연) → ⌘V → (`{cursor}` 면 지연 뒤 ← `leftArrows` 개)
/// → (설정한 시간 뒤 복원, `ClipboardRestoreScheduler`).
/// 키 이벤트 지연이 0(기본)이면 ⌫·⌘V·← 를 기다리지 않고 연달아 게시한다: 보드를 ⌫ 보다 먼저 쓰므로 키워드를 지운 뒤 붙여넣기까지 틈이 없고,
/// 사용자가 친 키가 ⌫ 와 ⌘V 사이에 끼어들지 않는다 (앞 앱은 이벤트를 차례로 처리하므로 ⌫ 가 먼저, ⌘V 는 이미 쓴 내용을 읽는다).
/// 지연을 주면(느린 앱용 설정) 그동안 메인 액터를 넘기므로 그 사이 사용자가 친 키가 앞 앱에 먼저 들어갈 수 있다 (설정 도움말에 적는다).
/// 대신 스냅샷이 ⌫ 앞에 있으므로 빨라야 한다: 표준 텍스트·URL 형식만 읽는다 (`PasteboardSnapshot.Scope.standardOnly`). 서식·이미지·
/// 앱 사설 형식은 주인 앱이 늦게 만들어 줄 수 있어(지연 제공, 읽기 전에는 알 수 없다) 읽는 동안 사용자가 이어 친 글자가 앞 앱에 들어가고
/// 뒤이은 ⌫ 가 키워드 대신 그 글자를 지우기 때문이다. 그 형식들은 되돌리지 않는다 (런처 ↩ 붙여넣기는 되돌린다).
/// 메인 밖에서 읽고 시간 제한과 경주시키지 않는 이유: NSPasteboard 는 스레드 안전이 문서화돼 있지 않고(Sendable 도 아니다) 이름마다
/// 인스턴스가 하나라, 시간을 넘겨 메인이 보드를 쓰는 동안 다른 스레드가 같은 객체를 읽게 된다.
/// 임시 쓰기와 복원 직후에는 `onSelfWrite` 로 클립보드 기록에 자기 쓰기임을 알린다.
@MainActor
final class KeystrokeSnippetExpander: SnippetExpansionPerforming {
    /// 합성 이벤트의 표식 (`SnippetKeyEvents.marker`)
    static let eventMarker: Int64 = SnippetKeyEvents.marker

    typealias Post = SnippetKeyEvents.Post

    private let restoreScheduler: ClipboardRestoreScheduler
    private let isTrusted: @MainActor () -> Bool
    private let post: Post?
    private let sleep: @MainActor (Duration) async -> Void
    private let onSelfWrite: @MainActor () -> Void

    /// 테스트는 이름 붙은 보드의 scheduler, 권한 가짜, 게시 기록(`post`), 쉬기 기록(`sleep`)을 넘긴다
    /// (`post` 가 있으면 실제 키 이벤트를 만들지 않는다).
    init(
        restoreScheduler: ClipboardRestoreScheduler? = nil,
        isTrusted: @escaping @MainActor () -> Bool = { AccessibilityPermission.isTrusted },
        post: Post? = nil,
        sleep: @escaping @MainActor (Duration) async -> Void = SnippetKeyEvents.realSleep,
        onSelfWrite: @escaping @MainActor () -> Void = { ClipboardHistory.shared.noteSelfWrite() }
    ) {
        self.restoreScheduler = restoreScheduler ?? .shared
        self.isTrusted = isTrusted
        self.post = post
        self.sleep = sleep
        self.onSelfWrite = onSelfWrite
    }

    /// 평문만 붙여넣는 짧은 형태 (← 없음, 지연 없음)
    func expand(text: String, deleting count: Int, restoresClipboard: Bool) async -> Bool {
        await expand(SnippetExpansionRequest(text: text, deleting: count, restoresClipboard: restoresClipboard))
    }

    func expand(_ request: SnippetExpansionRequest) async -> Bool {
        guard isTrusted() else { return false }
        guard let send = post ?? SnippetKeyEvents.markedSender() else { return false }
        let scheduler = restoreScheduler
        // 1) 보드를 먼저 쓴다 (스냅샷 읽기도 ⌫ 앞에서 끝낸다. 지연 제공일 수 있는 형식은 읽지 않는다)
        let saved: PasteboardSnapshot?
        if request.restoresClipboard {
            saved = scheduler.beginTemporaryWrite(scope: .standardOnly)
        } else {
            scheduler.cancelPending()
            saved = nil
        }
        let changeCount = SnippetText.writeTemporary(request.text, richText: request.richText, to: scheduler.pasteboard)
        onSelfWrite()
        // 2) ⌫ 와 ⌘V. 지연이 0 이면 await 없이 연달아 게시한다 (그 사이 메인 액터를 넘기지 않는다)
        for _ in 0..<max(0, request.deleting) {
            send(CGKeyCode(kVK_Delete), [])
        }
        if request.keyEventDelay > .zero { await sleep(request.keyEventDelay) }
        send(CGKeyCode(kVK_ANSI_V), .maskCommand)
        // 3) `{cursor}` 자리로 캐럿을 옮긴다
        if request.leftArrows > 0 {
            if request.keyEventDelay > .zero { await sleep(request.keyEventDelay) }
            SnippetKeyEvents.postLeftArrows(request.leftArrows, with: send)
        }
        // 4) 나중에 원래 내용으로 되돌린다
        if request.restoresClipboard {
            scheduler.scheduleRestore(saved, changeCount: changeCount, afterRestore: onSelfWrite)
        }
        return true
    }
}
