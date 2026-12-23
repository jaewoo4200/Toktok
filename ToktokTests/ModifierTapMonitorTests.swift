import AppKit
import Testing
import ToktokCore
@testable import Toktok

/// flagsChanged 의 수정키 플래그 → ModifierKey 집합 매핑, 그리고 호출 방식에 따른 더블 탭 가드 (리뷰 D 19번)
@Suite("ModifierTapMonitor")
@MainActor
struct ModifierTapMonitorTests {
    @Test(arguments: [
        (NSEvent.ModifierFlags(), Set<ModifierKey>()),
        (.command, [.command]),
        (.option, [.option]),
        (.control, [.control]),
        (.shift, [.shift]),
        ([.command, .option, .control, .shift], [.command, .option, .control, .shift]),
        ([.command, .shift], [.command, .shift]),
    ] as [(NSEvent.ModifierFlags, Set<ModifierKey>)])
    func mapsTheFourModifiers(flags: NSEvent.ModifierFlags, expected: Set<ModifierKey>) {
        #expect(ModifierTapMonitor.modifierKeys(in: flags) == expected)
    }

    @Test func ignoresCapsLockFunctionNumericPadAndHelp() {
        #expect(ModifierTapMonitor.modifierKeys(in: [.capsLock, .function, .numericPad, .help]).isEmpty)
        #expect(ModifierTapMonitor.modifierKeys(in: [.option, .capsLock, .function]) == [.option])
    }

    @Test func ignoresLeftRightDeviceBits() {
        // 왼쪽 ⌘ (NX_DEVICELCMDKEYMASK 0x08), 오른쪽 ⌥ (NX_DEVICERALTKEYMASK 0x40) 같은 장치별 비트가 섞여 와도 같은 키로 본다
        let leftCommand = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x08)
        let rightOption = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x40)
        #expect(ModifierTapMonitor.modifierKeys(in: leftCommand) == [.command])
        #expect(ModifierTapMonitor.modifierKeys(in: rightOption) == [.option])
        #expect(ModifierTapMonitor.modifierKeys(in: NSEvent.ModifierFlags(rawValue: 0x08 | 0x40)).isEmpty)
    }

    // MARK: - 호출 방식 가드 (모니터를 설치하지 않고 판정부에 사건을 직접 넣는다)

    let optionSpace = HotkeyCombo(keyCode: 49, modifiers: .option)

    /// 사건을 넣을 모니터와 onTrigger 횟수. 등록 상태는 바꿀 수 있다 (모니터는 누를 때마다 다시 읽는다).
    @MainActor
    private final class Probe {
        var triggers = 0
        var status: GlobalHotkeyController.Status
        let settings: SettingsStore
        private(set) var monitor: ModifierTapMonitor!

        init(mode: TriggerMode, hotkey: HotkeyCombo?, status: GlobalHotkeyController.Status) {
            settings = TestSupport.makeSettings()
            settings.triggerMode = mode
            settings.triggerHotkey = hotkey
            self.status = status
            monitor = ModifierTapMonitor(
                settings: settings,
                launcherHotkeyStatus: { [unowned self] in self.status },
                onTrigger: { [unowned self] in self.triggers += 1 }
            )
        }

        /// 설정한 수정키(기본 ⌥)를 `start` 초부터 두 번 톡톡 (눌림→눌림 0.15초, 판정은 두 번째 눌림에서)
        func doubleTap(at start: TimeInterval) {
            let key = settings.triggerModifier
            monitor.feed(.modifierDown(key, at: start))
            monitor.feed(.modifierUp(key, at: start + 0.05))
            monitor.feed(.modifierDown(key, at: start + 0.15))
            monitor.feed(.modifierUp(key, at: start + 0.2))
        }
    }

    @Test func doubleTapOpensOnlyWhenTheModeOrAHotkeyFallbackAllowsIt() {
        let failed = GlobalHotkeyController.Status.failed(optionSpace, message: "거절")
        // (호출 방식, 핫키, 런처 호출 핫키 상태, 더블 탭으로 열리는가)
        let table: [(TriggerMode, HotkeyCombo?, GlobalHotkeyController.Status, Bool)] = [
            (.doubleTap, optionSpace, .off, true),
            (.both, optionSpace, .registered(optionSpace), true),
            (.both, optionSpace, failed, true),
            (.hotkey, optionSpace, .registered(optionSpace), false),
            (.hotkey, nil, .off, true),
            (.hotkey, optionSpace, failed, true),
            (.hotkey, optionSpace, .workflowConflict(optionSpace, workflowName: "번역"), true),
            // 전역 입력을 맡지 않은 인스턴스(시작 전: 맡은 쪽이 핫키를 쥐고 있다)·녹화 중(곧 다시 등록)은 되돌리지 않는다
            (.hotkey, optionSpace, .stopped, false),
            (.hotkey, optionSpace, .suspended, false),
            (.hotkey, nil, .stopped, true),
        ]
        for (index, (mode, hotkey, status, opens)) in table.enumerated() {
            let probe = Probe(mode: mode, hotkey: hotkey, status: status)
            probe.doubleTap(at: 100)
            #expect(probe.triggers == (opens ? 1 : 0), "\(index): \(mode) \(String(describing: hotkey)) \(status)")
            #expect(probe.monitor.doubleTapOpensLauncher == opens, "\(index)")
            #expect(probe.monitor.doubleTapOpensLauncher == TriggerMode.allowsDoubleTap(mode: mode, hotkey: hotkey, hotkeyStatus: status),
                    "모니터의 가드는 TriggerMode.allowsDoubleTap 그대로 (\(index))")
        }
    }

    @Test func switchingModeKeepsTheTapMachineInStep() {
        let probe = Probe(mode: .hotkey, hotkey: optionSpace, status: .registered(optionSpace))
        probe.doubleTap(at: 100)
        #expect(probe.triggers == 0, "키 조합만 + 등록됨: 더블 탭으로 안 열림")

        probe.settings.triggerMode = .both
        probe.doubleTap(at: 101)
        #expect(probe.triggers == 1, "막힌 더블 탭 뒤에도 판정이 어긋나지 않아 다음 더블 탭이 한 번에 열린다")

        probe.settings.triggerMode = .hotkey
        probe.status = .failed(optionSpace, message: "거절")
        probe.doubleTap(at: 102)
        #expect(probe.triggers == 2, "등록 상태는 누를 때마다 다시 읽는다: 실패로 바뀌면 더블 탭으로 연다")

        probe.status = .registered(optionSpace)
        probe.doubleTap(at: 103)
        #expect(probe.triggers == 2, "다시 등록되면 키 조합으로만")

        probe.settings.triggerHotkey = nil
        probe.doubleTap(at: 104)
        #expect(probe.triggers == 3, "핫키를 지우면 더블 탭으로 연다")
    }

    // MARK: - 합성 이벤트로 수집부 전체 (tests-3: 모니터를 설치하지 않고 handle(_:) 에 NSEvent 를 넣는다)

    /// 수집부 한 벌: 모니터 없이 만든 ModifierTapMonitor 와 트리거 수, HID 질의 기록
    @MainActor
    private final class EventProbe {
        var triggers = 0
        var otherInput = false
        var hidQueries: [TimeInterval] = []
        let settings: SettingsStore
        private(set) var monitor: ModifierTapMonitor!

        init() {
            settings = TestSupport.makeSettings()
            settings.triggerMode = .doubleTap
            settings.triggerModifier = .option
            monitor = ModifierTapMonitor(
                settings: settings,
                launcherHotkeyStatus: { .off },
                installsEventMonitors: false,
                onTrigger: { [unowned self] in self.triggers += 1 }
            )
            monitor.otherInputWithin = { [unowned self] seconds in
                self.hidQueries.append(seconds)
                return self.otherInput
            }
        }

        private static let keyCodes: [ModifierKey: UInt16] = [.command: 55, .shift: 56, .option: 58, .control: 59]
        private static let flags: [ModifierKey: NSEvent.ModifierFlags] = [.command: .command, .shift: .shift, .option: .option, .control: .control]

        func flagsChanged(_ key: ModifierKey, down: Bool, at time: TimeInterval) {
            let event = NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: down ? Self.flags[key]! : [], timestamp: time,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: Self.keyCodes[key] ?? 0
            )!
            monitor.handle(event)
        }

        func keyDown(at time: TimeInterval) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: time,
                windowNumber: 0, context: nil, characters: "a", charactersIgnoringModifiers: "a",
                isARepeat: false, keyCode: 0
            )!
            monitor.handle(event)
        }

        /// `key` 를 `start` 초부터 두 번 톡톡 (눌림→눌림 0.15초). `between` 은 첫 뗌과 두 번째 눌림 사이에 넣을 것.
        func doubleTap(_ key: ModifierKey, at start: TimeInterval, between: (() -> Void)? = nil) {
            flagsChanged(key, down: true, at: start)
            flagsChanged(key, down: false, at: start + 0.05)
            between?()
            flagsChanged(key, down: true, at: start + 0.15)
            flagsChanged(key, down: false, at: start + 0.2)
        }
    }

    @Test func syntheticDoubleTapOfTheTriggerModifierOpens() {
        let probe = EventProbe()
        probe.doubleTap(.option, at: 100)
        #expect(probe.triggers == 1)
        #expect(probe.hidQueries.count == 1, "두 번째 눌림에서 직전 눌림 이후의 HID 입력을 한 번 본다")
        #expect(abs((probe.hidQueries.first ?? 0) - (0.15 + ModifierTapMonitor.hidSlack)) < 0.0001)
    }

    @Test func otherModifiersDoNotTrigger() {
        let probe = EventProbe()
        for (index, key) in [ModifierKey.command, .control, .shift].enumerated() {
            probe.doubleTap(key, at: 100 + Double(index))
        }
        #expect(probe.triggers == 0)
    }

    /// ⌘Tab 의 Tab 처럼 모니터에 오지 않는 키도 HID 상태에 남으면 두 번째 탭이 되지 못한다
    @Test func hidInputBetweenPressesBreaksTheSequence() {
        let probe = EventProbe()
        probe.otherInput = true
        probe.doubleTap(.option, at: 100)
        #expect(probe.triggers == 0)
        probe.otherInput = false
        probe.doubleTap(.option, at: 101)
        #expect(probe.triggers == 1, "끊긴 뒤 다음 더블 탭은 그대로 열린다")
    }

    @Test func keyDownBetweenTapsBreaksTheSequence() {
        let probe = EventProbe()
        probe.doubleTap(.option, at: 100, between: { probe.keyDown(at: 100.1) })
        #expect(probe.triggers == 0)
    }

    /// 앱 전환·입력 소스 전환 알림은 시퀀스 중단으로 들어간다 (알림 대신 같은 처리기를 직접 부른다)
    @Test func systemInterruptionBetweenTapsBreaksTheSequence() {
        let probe = EventProbe()
        // 시스템 중단은 지금 시각(systemUptime)으로 들어가므로 첫 뗌과 두 번째 눌림 사이에 지금이 오게 맞춘다
        let now = ProcessInfo.processInfo.systemUptime
        probe.doubleTap(.option, at: now - 0.1, between: { probe.monitor.interruptFromSystem() })
        #expect(probe.triggers == 0)
    }

    /// 설정을 바꾸면 다음 이벤트부터 바로 반영된다: 수정키, 눌림 간격
    @Test func settingChangesApplyToTheNextEvent() {
        let probe = EventProbe()
        probe.settings.triggerModifier = .command
        probe.doubleTap(.option, at: 100)
        #expect(probe.triggers == 0, "⌥ 는 더 이상 트리거가 아니다")
        probe.doubleTap(.command, at: 101)
        #expect(probe.triggers == 1)

        probe.settings.tapMaxInterval = 0.1
        probe.doubleTap(.command, at: 102)
        #expect(probe.triggers == 1, "눌림 간격 0.15초는 새 최대 간격 0.1초를 넘는다")
    }

    /// 테스트용 모니터는 시작해도 전역 모니터·알림·권한 요청을 설치하지 않는다
    @Test func monitorWithoutEventMonitorsStartsAndStopsQuietly() {
        let probe = EventProbe()
        probe.monitor.start()
        #expect(probe.monitor.isRunning)
        probe.monitor.stop()
        #expect(!probe.monitor.isRunning)
    }
}
