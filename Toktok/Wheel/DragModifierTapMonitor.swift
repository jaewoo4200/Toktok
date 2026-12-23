import AppKit
import ToktokCore

/// 드래그 중에만 켜는 수정키 **한 번 탭** 감시 (F-30). F-01 의 수집부와 같은 방식(flagsChanged 전역/로컬 모니터)이고,
/// 판정은 Core `SingleTapDetector` 다: SPEC F-01 의 탭(짧게 눌렀다 뗌, 사이에 다른 키 없음)이라 **뗌 시점**에 발동한다.
/// 눌림 뒤 `tapConfig.releaseGrace`(설정의 휠 탭 홀드 한도 `DragWheelSettings.tapHoldLimit`, 기본 0.3초) 안에 떼야 탭이다.
/// 쥐고 있는 동안(롱프레스, Finder 의 ⌘ 이동 강제)이나 ⌘Tab·⌃→ 같은 조합에서는 휠이 뜨지 않는다. Esc(keyDown 53)도 같이 본다 (드래그 취소 → 휠 닫기).
///
/// 드래그가 시작될 때 `arm()`, 끝나면 `disarm()`. 켤 때 이미 눌려 있던 수정키는 탭으로 치지 않는다 (⌥ 를 누른 채 드래그를 시작한 경우).
/// 두 수정키를 동시에 누르면 `ModifierTransition` 이 중단으로 바꿔 아무것도 발동하지 않는다.
/// ⌘Tab 의 Tab 처럼 시스템이 가로채 모니터에 오지 않는 키는 뗌 때 시스템 HID 상태(`hidKeyDownWithin`)로 한 번 더 확인해 버린다.
@MainActor
final class DragModifierTapMonitor {
    var onTap: ((ModifierKey) -> Void)?
    var onEscape: (() -> Void)?
    /// 주어진 초 안에 시스템 전체에서 일반 키 눌림(HID keyDown)이 있었는지. 테스트가 바꿔 끼운다.
    /// 드래그 중에는 왼쪽 버튼이 이미 눌려 있으므로 마우스 눌림 종류는 보지 않는다.
    var hidKeyDownWithin: (TimeInterval) -> Bool = { seconds in
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) < seconds
    }

    /// false 면 실제 입력을 보지 않는다 (테스트용): `arm()` 이 전역·로컬 모니터를 걸지 않고, 켤 때 눌려 있던 수정키도 시스템에서 읽지 않으며,
    /// `hidKeyDownWithin` 의 기본값은 "키 눌림 없음" 이다. 이벤트는 `feed` 로만 들어온다.
    let installsEventMonitors: Bool

    private(set) var isArmed = false
    private var detector: SingleTapDetector
    private var pressedModifiers: Set<ModifierKey> = []
    private var monitorTokens: [Any] = []

    /// 탭 판정 설정. 한 번 탭 판정은 `releaseGrace`(눌림 뒤 이 시간 안에 떼야 탭)만 쓴다. 값이 바뀌면 대기 중인 눌림을 버린다.
    var tapConfig: TapConfig {
        get { detector.config }
        set {
            guard newValue != detector.config else { return }
            detector.updateConfig(newValue)
        }
    }

    /// 지금 걸려 있는 이벤트 모니터 수 (전역 + 로컬)
    var monitorCount: Int { monitorTokens.count }

    private static let observedEvents: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
    private static let escapeKeyCode: UInt16 = 53
    /// HID 확인 구간의 여유(초). 눌림 직전·직후의 시각 차이를 흡수한다.
    private static let hidSlack: TimeInterval = 0.02

    init(tapConfig: TapConfig = TapConfig(), installsEventMonitors: Bool = true) {
        detector = SingleTapDetector(config: tapConfig)
        self.installsEventMonitors = installsEventMonitors
        if !installsEventMonitors {
            hidKeyDownWithin = { _ in false }
        }
    }

    func arm() {
        guard !isArmed else { return }
        isArmed = true
        detector.reset()
        guard installsEventMonitors else {
            pressedModifiers = []
            return
        }
        pressedModifiers = ModifierTapMonitor.modifierKeys(in: NSEvent.modifierFlags)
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

    func disarm() {
        guard isArmed else { return }
        isArmed = false
        monitorTokens.forEach(NSEvent.removeMonitor)
        monitorTokens.removeAll()
        detector.reset()
        pressedModifiers = []
    }

    /// 테스트용 진입점: 모니터가 받은 것처럼 이벤트 하나를 처리한다 (합성 flagsChanged·keyDown)
    func feed(_ event: NSEvent) {
        handle(event)
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            let current = ModifierTapMonitor.modifierKeys(in: event.modifierFlags)
            let transitions = ModifierTransition.events(from: pressedModifiers, to: current, at: event.timestamp)
            pressedModifiers = current
            for transition in transitions {
                let press = detector.pendingPress
                guard case .triggered(let key) = detector.handle(transition), let press else { continue }
                // 눌림부터 지금까지 HID keyDown 이 있었으면 (⌘Tab, ⌃→ 처럼 모니터에 오지 않은 키) 탭이 아니다.
                // 구간은 처리 시각까지 잡는다: 메인 스레드가 늦게 이 이벤트를 처리해도 눌림 뒤의 키를 놓치지 않는다.
                let now = max(event.timestamp, ProcessInfo.processInfo.systemUptime)
                if hidKeyDownWithin(max(0, now - press.at) + Self.hidSlack) {
                    DebugLog.log("drag tap \(key.symbol) ignored: key pressed while held")
                    continue
                }
                onTap?(key)
            }
        case .keyDown:
            // 쥐고 있는 수정키 사이의 일반 키(Esc 포함)는 탭을 무효로 한다 (SPEC F-01). Esc 는 그와 별개로 휠을 닫는다.
            _ = detector.handle(.interruption(at: event.timestamp))
            if event.keyCode == Self.escapeKeyCode {
                onEscape?()
            }
        default:
            break
        }
    }
}
