import AppKit
import ToktokCore

/// F-01 수집부. NSEvent 전역/로컬 모니터로 flagsChanged·keyDown·마우스 이벤트를 받아
/// Core 의 ModifierTransition + TapStateMachine 에 넘기고, 설정된 수정키의 더블 탭이 판정되면 `onTrigger` 를 메인 스레드에서 부른다.
///
/// 계약:
/// - `start()` 는 여러 번 불러도 안전. 권한이 없으면 모니터를 설치하되 `AccessibilityPermission.requestIfNeeded()` 로 프롬프트를 띄운다.
/// - 설정(triggerModifier, tapMaxInterval, tapReleaseGrace)이 바뀌면 상태 머신 설정을 갱신한다.
/// - 메인 스레드를 막지 않는다. 판정은 O(1).
/// - 더블 탭으로 열지는 `TriggerMode.allowsDoubleTap` 이 정한다: 호출 방식이 더블 탭을 쓰거나, '키 조합만' 인데 호출 핫키가 없거나 등록되지 않았을 때
///   (런처를 여는 키보드 길이 하나는 남게. 다른 앱이 같은 조합을 쥔 경우는 OS 가 알려 주지 않아 등록된 것으로 보여 되돌리지 못한다).
@MainActor
final class ModifierTapMonitor {
    private let settings: SettingsStore
    private let onTrigger: () -> Void
    /// 이 인스턴스의 런처 호출 핫키 상태 (앱은 `ToktokHotkeys.launcher.status`, 테스트는 고정값)
    private let launcherHotkeyStatus: @MainActor () -> GlobalHotkeyController.Status
    private(set) var isRunning = false
    /// 이벤트 모니터·시스템 알림 관찰·권한 요청을 설치하는지. 테스트는 false 로 만들고 `handle(_:)`·`interruptFromSystem()` 으로 사건을 넣는다.
    let installsEventMonitors: Bool
    /// 최근 `seconds` 안에 일반 키 입력이나 클릭이 있었는지 (기본: 시스템 HID 상태. 테스트는 고정값을 넣는다)
    var otherInputWithin: (TimeInterval) -> Bool = ModifierTapMonitor.hidInputWithin
    /// 참이면 더블 탭으로 열지 않는다 (드래그 휠이 같은 키를 쓰는 중: `DragWheelController.suppressesLauncherTap`, WHEEL-6)
    var isSuppressed: () -> Bool = { false }

    /// 판정부. 인스턴스는 하나만 두고 설정이 바뀌면 `updateConfig` 로 갱신한다.
    private var machine: TapStateMachine
    /// 직전 flagsChanged 시점에 눌려 있던 수정키 집합
    private var pressedModifiers: Set<ModifierKey> = []
    /// NSEvent 가 돌려준 모니터 토큰 (전역 + 로컬)
    private var monitorTokens: [Any] = []
    /// 권한 허용을 기다리는 폴링. 허용되면 모니터를 다시 설치한다.
    private var permissionPoll: Task<Void, Never>?

    /// 수정키 상태 변화와, 탭 시퀀스를 끊는 사건(키 입력·클릭). 스크롤은 포함하지 않는다: 트랙패드 관성 스크롤이 1~2초간 이벤트를 쏟아내 더블 탭을 전부 막는다.
    private static let observedEvents: NSEvent.EventTypeMask = [
        .flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]
    private static let permissionPollInterval: Duration = .seconds(3)
    /// 전역 모니터가 못 보는 시스템 단축키(⌘Tab 앱 전환, 입력 소스 전환 등)도 탭 시퀀스를 끊기 위해 관찰하는 알림 토큰
    private var systemObservers: [Any] = []

    /// 앱이 쓰는 init: 런처 호출 핫키 상태는 `ToktokHotkeys.launcher` 에서 읽는다
    convenience init(settings: SettingsStore, onTrigger: @escaping () -> Void) {
        self.init(settings: settings, launcherHotkeyStatus: { ToktokHotkeys.launcher.status }, onTrigger: onTrigger)
    }

    /// 테스트는 런처 호출 핫키 상태를 고정해 넘긴다
    init(
        settings: SettingsStore,
        launcherHotkeyStatus: @escaping @MainActor () -> GlobalHotkeyController.Status,
        installsEventMonitors: Bool = true,
        onTrigger: @escaping () -> Void
    ) {
        self.settings = settings
        self.launcherHotkeyStatus = launcherHotkeyStatus
        self.installsEventMonitors = installsEventMonitors
        self.onTrigger = onTrigger
        machine = TapStateMachine(config: settings.tapConfig)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        guard installsEventMonitors else { return }
        let trusted = AccessibilityPermission.requestIfNeeded()
        installMonitors()
        installSystemObservers()
        if !trusted { waitForPermission() }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        permissionPoll?.cancel()
        permissionPoll = nil
        removeMonitors()
        removeSystemObservers()
    }

    /// ⌘Tab 의 Tab, ⌃Space 의 Space 처럼 시스템이 가로채는 키는 전역 모니터에 오지 않아 ⌘ 만 두 번 누른 것처럼 보일 수 있다.
    /// 앱 전환과 입력 소스 전환을 시퀀스 중단으로 취급해 그런 오작동을 막는다.
    private func installSystemObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        systemObservers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.interruptFromSystem() }
        })
        let inputSourceChanged = Notification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged")
        systemObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: inputSourceChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.interruptFromSystem() }
        })
    }

    /// 앱 전환·입력 소스 전환: 지금 시각의 중단으로 넣는다 (테스트는 알림 대신 직접 부른다)
    func interruptFromSystem() {
        feed(.interruption(at: ProcessInfo.processInfo.systemUptime))
    }

    private func removeSystemObservers() {
        for token in systemObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            DistributedNotificationCenter.default().removeObserver(token)
        }
        systemObservers.removeAll()
    }

    // MARK: - 모니터 설치

    /// 전역 모니터는 다른 앱으로 가는 이벤트만, 로컬 모니터는 우리 앱(런처 패널 등)으로 오는 이벤트만 본다. 둘 다 있어야 빈틈이 없다.
    private func installMonitors() {
        if let global = NSEvent.addGlobalMonitorForEvents(matching: Self.observedEvents, handler: { [weak self] event in
            self?.handle(event)
        }) {
            monitorTokens.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: Self.observedEvents, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) {
            monitorTokens.append(local)
        }
    }

    private func removeMonitors() {
        monitorTokens.forEach(NSEvent.removeMonitor)
        monitorTokens.removeAll()
        pressedModifiers = []
        machine.reset()
    }

    /// 권한이 허용되기 전에 설치한 전역 키 모니터는 이후에도 이벤트를 받지 못하므로, 허용을 확인하면 다시 설치한다.
    private func waitForPermission() {
        permissionPoll?.cancel()
        // 허용은 몇 시간 뒤에 해 줄 수도 있으므로 기한 없이 기다린다 (3초마다 확인, 비용은 무시할 수준).
        permissionPoll = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: Self.permissionPollInterval)
                } catch {
                    return
                }
                guard AccessibilityPermission.isTrusted else { continue }
                self?.permissionGranted()
                return
            }
        }
    }

    private func permissionGranted() {
        permissionPoll = nil
        guard isRunning else { return }
        removeMonitors()
        installMonitors()
    }

    // MARK: - 이벤트 처리 (이벤트당 O(1))

    /// 모니터가 받은 이벤트 하나 (테스트는 합성 NSEvent 를 직접 넣는다)
    func handle(_ event: NSEvent) {
        if event.type == .flagsChanged {
            handleFlagsChanged(event)
        } else {
            feed(.interruption(at: event.timestamp))
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let config = settings.tapConfig
        if machine.config != config {
            machine.updateConfig(config)
        }
        let current = Self.modifierKeys(in: event.modifierFlags)
        let transitions = ModifierTransition.events(from: pressedModifiers, to: current, at: event.timestamp)
        pressedModifiers = current
        for transition in transitions {
            switch transition {
            case .modifierDown:
                // 판정이 눌림 기준이므로 검사도 눌림에서 한다: 직전 눌림 이후 일반 키·클릭이 있었으면(⌘Tab 의 Tab 처럼
                // 시스템이 가로채 모니터에 안 오는 키도 HID 수준에는 남는다) 이번 눌림은 두 번째 탭이 될 수 없다 (SPEC F-01).
                if let previous = lastPressUptime, otherInputWithin(max(0, event.timestamp - previous) + Self.hidSlack) {
                    feed(.interruption(at: event.timestamp))
                }
                lastPressUptime = event.timestamp
            case .modifierUp:
                break
            case .interruption:
                lastPressUptime = nil
            }
            feed(transition)
        }
    }

    /// 가장 최근 수정키 눌림의 시각 (NSEvent.timestamp 기준)
    private var lastPressUptime: TimeInterval?

    /// 직전 눌림부터 지금까지의 간격에 더하는 여유 (HID 시각과 NSEvent 시각의 차이)
    static let hidSlack: TimeInterval = 0.02

    /// 최근 `seconds` 안에 키 입력이나 마우스 클릭이 있었는지, 시스템 전체 HID 상태로 확인한다.
    static func hidInputWithin(_ seconds: TimeInterval) -> Bool {
        for type in [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown] {
            if CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: type) < seconds { return true }
        }
        return false
    }

    /// 판정부에 사건 하나를 넣고, 설정한 수정키의 더블 탭이면서 지금 더블 탭으로 여는 때면 `onTrigger`.
    /// 모니터 콜백이 부르고, 테스트는 모니터를 설치하지 않고 직접 넣는다 (그래서 private 이 아니다).
    func feed(_ event: TapEvent) {
        guard case .triggered(let key) = machine.handle(event), key == settings.triggerModifier, !isSuppressed() else { return }
        // 호출 방식이 키 조합만이고 핫키가 살아 있으면 더블 탭으로는 열지 않는다 (판정은 계속 돌려 상태 기계가 어긋나지 않게)
        guard doubleTapOpensLauncher else { return }
        onTrigger()
    }

    /// 지금 더블 탭으로 런처를 여는지 (호출 방식 + 호출 핫키 + 그 등록 상태, `TriggerMode.allowsDoubleTap`)
    var doubleTapOpensLauncher: Bool {
        TriggerMode.allowsDoubleTap(mode: settings.triggerMode, hotkey: settings.triggerHotkey, hotkeyStatus: launcherHotkeyStatus())
    }

    /// 좌/우 구분 없이 ⌘⌥⌃⇧ 만 본다. capsLock·fn·numericPad·help 는 무시한다.
    static func modifierKeys(in flags: NSEvent.ModifierFlags) -> Set<ModifierKey> {
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        var keys: Set<ModifierKey> = []
        if flags.contains(.command) { keys.insert(.command) }
        if flags.contains(.option) { keys.insert(.option) }
        if flags.contains(.control) { keys.insert(.control) }
        if flags.contains(.shift) { keys.insert(.shift) }
        return keys
    }
}
