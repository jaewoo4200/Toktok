import AppKit
import Carbon.HIToolbox
import Observation
import ToktokCore

/// ⌘C⌘C 클립 이어 붙이기 (clipboard-snippets-ui-8, Alfred 의 클립보드 Merging 대응): 아무 앱에서나 ⌘ 를 누른 채 C 를 빠르게 두 번 누르면
/// 지금 선택한 텍스트를 직전 텍스트 클립 뒤에 줄바꿈으로 이어 붙여 보드와 기록에 넣고 짧은 소리(macOS 'Purr')를 낸다.
///
/// 계약:
/// - 설정 `ClipboardSettings.mergeEnabled`(기본 끔)를 Observation 으로 따라 전역 모니터를 설치·해제한다. 기록이 꺼져 있으면 하지 않는다.
/// - 전역 keyDown·flagsChanged·마우스 모니터로 **다른 앱**으로 가는 입력만 본다 (톡톡 자신의 창은 로컬 이벤트라 오지 않는다). 손쉬운 사용 권한이 있어야 온다.
/// - 판정은 ToktokCore `CopyMergeDetector` (⌘ 만 누른 채 C 두 번, 0.5초 안, 사이에 ⌘ 뗌·다른 입력 없음).
/// - 두 번째 ⌘C 뒤 앞 앱이 복사를 마치도록 `settleDelay` 기다린 다음 `ClipboardHistory.mergeCurrentCopy` 를 부른다.
///   보안 입력 중이거나 제외 앱이 앞에 있으면 하지 않는다. 키 입력 내용은 로그에 쓰지 않는다.
/// - 시작은 전역 입력을 맡은 인스턴스만 (`OwnedFeatures.startClipboardMerge`). 테스트는 `installsEventMonitors: false` 로 두고 `process…` 를 직접 부른다.
@MainActor
final class ClipboardMergeMonitor {
    static let shared = ClipboardMergeMonitor(history: .shared)

    /// 두 번째 ⌘C 뒤 앞 앱이 보드에 쓰기를 기다리는 시간
    nonisolated static let defaultSettleDelay: Duration = .milliseconds(250)
    private static let permissionPollInterval: Duration = .seconds(3)
    private static let observedEvents: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]

    private let history: ClipboardHistory
    private let installsEventMonitors: Bool
    private let settleDelay: Duration
    private let uptime: @MainActor () -> TimeInterval
    private let now: @MainActor () -> Date
    private let isSecureInputEnabled: @MainActor () -> Bool
    private let frontmostBundleID: @MainActor () -> String?
    private let playSound: @MainActor () -> Void

    private var detector = CopyMergeDetector()
    /// 지금 시퀀스의 첫 ⌘C 때 보드 변경 번호
    private var firstPressChangeCount = 0
    private var monitorTokens: [Any] = []
    private var workspaceObservers: [Any] = []
    private var permissionPoll: Task<Void, Never>?
    private(set) var isRunning = false
    /// 전역 모니터가 켜져 있는지 (설정이 켜져 있고 시작됐다)
    private(set) var isMonitoring = false
    /// 기다리는 이어 붙이기 (테스트가 기다린다)
    private(set) var pendingMerge: Task<ClipboardEntry?, Never>?
    /// 이어 붙인 횟수 (테스트·진단용)
    private(set) var mergeCount = 0

    /// 테스트는 임시 기록, 고정 시계, 가짜 소리를 넘기고 모니터를 설치하지 않는다.
    init(
        history: ClipboardHistory,
        installsEventMonitors: Bool = true,
        settleDelay: Duration = ClipboardMergeMonitor.defaultSettleDelay,
        uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        now: @escaping @MainActor () -> Date = { Date() },
        isSecureInputEnabled: @escaping @MainActor () -> Bool = { IsSecureEventInputEnabled() },
        frontmostBundleID: @escaping @MainActor () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        playSound: @escaping @MainActor () -> Void = { NSSound(named: "Purr")?.play() }
    ) {
        self.history = history
        self.installsEventMonitors = installsEventMonitors
        self.settleDelay = settleDelay
        self.uptime = uptime
        self.now = now
        self.isSecureInputEnabled = isSecureInputEnabled
        self.frontmostBundleID = frontmostBundleID
        self.playSound = playSound
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        refresh()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        removeMonitors()
    }

    /// 설정을 읽어 모니터를 맞춘다. 읽은 값이 바뀌면 Observation 이 다시 부른다.
    func refresh() {
        guard isRunning else { return }
        withObservationTracking {
            let settings = history.settings
            if settings.mergeEnabled, settings.isEnabled { installMonitors() } else { removeMonitors() }
        } onChange: {
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    // MARK: - 판정 (테스트는 이 메서드들을 직접 부른다)

    /// keyDown 하나. 두 번째 ⌘C 이면 이어 붙이기를 예약하고 그 판정을 돌려준다.
    @discardableResult
    func processKeyDown(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isRepeat: Bool) -> CopyMergeTrigger? {
        let flags = modifiers.intersection([.command, .option, .control, .shift])
        let event: CopyMergeEvent = (Int(keyCode) == kVK_ANSI_C && flags == .command && !isRepeat)
            ? .commandC(at: uptime()) : .interruption
        let trigger = detector.feed(event)
        // 이 ⌘C 가 새 시퀀스를 열었으면 그때의 보드 변경 번호를 기억한다: 합칠 때 그 뒤로 보드가 그대로면(선택 없음·느린 앱) 합치지 않는다
        if trigger == nil, case .commandC(let time) = event, detector.firstPressAt == time {
            firstPressChangeCount = history.pasteboardChangeCount
        }
        guard let trigger, isMonitoring, shouldMerge() else { return nil }
        scheduleMerge(trigger, changeCount: firstPressChangeCount)
        return trigger
    }

    /// flagsChanged 하나: ⌘ 를 떼면 시퀀스를 버린다
    func processFlagsChanged(modifiers: NSEvent.ModifierFlags) {
        if !modifiers.contains(.command) { _ = detector.feed(.commandReleased) }
    }

    /// 클릭·앱 전환
    func processInterruption() {
        _ = detector.feed(.interruption)
    }

    /// 지금 이어 붙여도 되는지: 기록·병합이 켜져 있고, 보안 입력 중이 아니고, 앞 앱이 제외 앱이 아니다
    private func shouldMerge() -> Bool {
        let settings = history.settings
        guard settings.mergeEnabled, settings.isEnabled, settings.recordsText, !isSecureInputEnabled() else { return false }
        if let bundleID = frontmostBundleID(), settings.excludedBundleIDs.contains(bundleID) { return false }
        return true
    }

    private func scheduleMerge(_ trigger: CopyMergeTrigger, changeCount: Int) {
        // 첫 ⌘C 의 시각(단조 시계) → 기록의 시각(Date)
        let firstPressDate = now().addingTimeInterval(trigger.firstPressAt - uptime())
        let delay = settleDelay
        pendingMerge?.cancel()
        pendingMerge = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled else { return nil }
            let entry = self.history.mergeCurrentCopy(intoClipCopiedBefore: firstPressDate, changedSince: changeCount, now: self.now())
            if entry != nil {
                self.mergeCount += 1
                self.playSound()
                DebugLog.log("clipboard merge: appended the current copy to the previous clip")
            } else {
                DebugLog.log("clipboard merge: nothing to merge")
            }
            return entry
        }
    }

    // MARK: - 모니터

    private func installMonitors() {
        guard !isMonitoring else { return }
        isMonitoring = true
        detector = CopyMergeDetector()
        guard installsEventMonitors else { return }
        if let token = NSEvent.addGlobalMonitorForEvents(matching: Self.observedEvents, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) {
            monitorTokens.append(token)
        }
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.processInterruption() }
        })
        if !AccessibilityPermission.isTrusted {
            DebugLog.log("clipboard merge: accessibility permission missing, waiting")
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
        pendingMerge?.cancel()
        pendingMerge = nil
    }

    /// 권한이 허용되기 전에 설치한 전역 모니터는 이벤트를 받지 못하므로, 허용을 확인하면 다시 설치한다 (SnippetExpansionMonitor 와 같다)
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

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            processKeyDown(keyCode: event.keyCode, modifiers: event.modifierFlags, isRepeat: event.isARepeat)
        case .flagsChanged:
            processFlagsChanged(modifiers: event.modifierFlags)
        default:
            processInterruption()
        }
    }
}
