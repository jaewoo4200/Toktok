import AppKit
import Testing
import ToktokCore
@testable import Toktok

/// 드래그 중 수정키 한 번 탭 감시 (F-30). 합성 flagsChanged·keyDown 을 `feed` 로 넣는다.
/// 감시기는 `installsEventMonitors: false` 로 만들어 `arm()` 을 불러도 전역·로컬 모니터를 걸지 않는다 (테스트 중 사용자의 실제 키 입력이 섞이지 않게).
@Suite("DragModifierTapMonitor")
@MainActor
struct DragModifierTapMonitorTests {
    /// 업타임 기준의 그럴듯한 시각 (NSEvent.timestamp 와 같은 기준)
    private let t0 = ProcessInfo.processInfo.systemUptime - 5

    private final class Recorder {
        var taps: [ModifierKey] = []
        var escapes = 0
        var hidQueries: [TimeInterval] = []
    }

    private func makeMonitor(hidKeyDown: Bool, tapConfig: TapConfig = TapConfig()) -> (DragModifierTapMonitor, Recorder) {
        let monitor = DragModifierTapMonitor(tapConfig: tapConfig, installsEventMonitors: false)
        let recorder = Recorder()
        monitor.onTap = { recorder.taps.append($0) }
        monitor.onEscape = { recorder.escapes += 1 }
        monitor.hidKeyDownWithin = { seconds in
            recorder.hidQueries.append(seconds)
            return hidKeyDown
        }
        return (monitor, recorder)
    }

    private static let keyCodes: [ModifierKey: UInt16] = [.command: 55, .shift: 56, .option: 58, .control: 59]

    private func flags(_ flags: NSEvent.ModifierFlags, key: ModifierKey, at time: TimeInterval) -> NSEvent {
        NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: time,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: Self.keyCodes[key] ?? 0
        )!
    }

    private func keyDown(keyCode: UInt16, characters: String, at time: TimeInterval) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: time,
            windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode
        )!
    }

    private func flag(for key: ModifierKey) -> NSEvent.ModifierFlags {
        switch key {
        case .command: return .command
        case .option: return .option
        case .control: return .control
        case .shift: return .shift
        }
    }

    /// key 를 down 에 눌렀다가 up 에 뗀다
    private func tap(_ monitor: DragModifierTapMonitor, _ key: ModifierKey, down: TimeInterval, up: TimeInterval) {
        monitor.feed(flags(flag(for: key), key: key, at: down))
        monitor.feed(flags([], key: key, at: up))
    }

    @Test func quickTapCallsOnTapOnceOnRelease() {
        let (monitor, recorder) = makeMonitor(hidKeyDown: false)
        monitor.feed(flags(.command, key: .command, at: t0))
        #expect(recorder.taps.isEmpty)   // 눌림만으로는 뜨지 않는다
        monitor.feed(flags([], key: .command, at: t0 + 0.1))
        #expect(recorder.taps == [.command])
        // HID 확인 구간은 적어도 눌림~뗌 간격을 덮는다
        #expect(recorder.hidQueries.count == 1)
        #expect((recorder.hidQueries.first ?? 0) >= 0.1)
    }

    @Test func keyDownSeenOnlyByHIDStateDiscardsTap() {
        // ⌘Tab 의 Tab 처럼 모니터에 오지 않은 키가 눌림 구간 안에 있었다
        let (monitor, recorder) = makeMonitor(hidKeyDown: true)
        tap(monitor, .command, down: t0, up: t0 + 0.1)
        #expect(recorder.taps.isEmpty)
    }

    @Test func pressAloneAndLongPressDoNotTap() {
        let (monitor, recorder) = makeMonitor(hidKeyDown: false)
        monitor.feed(flags(.command, key: .command, at: t0))
        #expect(recorder.taps.isEmpty)
        monitor.feed(flags([], key: .command, at: t0 + 0.8))   // Finder 의 ⌘ 이동 강제처럼 쥐고 있다가 뗌
        #expect(recorder.taps.isEmpty)
        #expect(recorder.hidQueries.isEmpty)
    }

    @Test func ordinaryKeyBetweenPressAndReleaseCancels() {
        let (monitor, recorder) = makeMonitor(hidKeyDown: false)
        monitor.feed(flags(.control, key: .control, at: t0))
        monitor.feed(keyDown(keyCode: 0, characters: "a", at: t0 + 0.05))
        monitor.feed(flags([], key: .control, at: t0 + 0.1))
        #expect(recorder.taps.isEmpty)
        #expect(recorder.escapes == 0)
    }

    @Test func escapeClosesAndCancelsPendingTap() {
        let (monitor, recorder) = makeMonitor(hidKeyDown: false)
        monitor.feed(flags(.shift, key: .shift, at: t0))
        monitor.feed(keyDown(keyCode: 53, characters: "\u{1b}", at: t0 + 0.05))
        #expect(recorder.escapes == 1)
        monitor.feed(flags([], key: .shift, at: t0 + 0.1))
        #expect(recorder.taps.isEmpty)
    }

    @Test func comboModifiersDoNotTap() {
        let (monitor, recorder) = makeMonitor(hidKeyDown: false)
        monitor.feed(flags(.command, key: .command, at: t0))
        monitor.feed(flags([.command, .option], key: .option, at: t0 + 0.05))
        monitor.feed(flags(.command, key: .option, at: t0 + 0.08))
        monitor.feed(flags([], key: .command, at: t0 + 0.1))
        #expect(recorder.taps.isEmpty)
    }

    // MARK: 홀드 한도 (C-wheel-1: 설정의 휠 탭 홀드 한도를 releaseGrace 로 쓴다)

    @Test func defaultHoldLimitIsPointThreeSeconds() {
        let (monitor, recorder) = makeMonitor(hidKeyDown: false)
        #expect(monitor.tapConfig.releaseGrace == 0.3)
        tap(monitor, .shift, down: t0, up: t0 + 0.3)        // 경계: 0.3초 뗌은 탭
        tap(monitor, .shift, down: t0 + 1, up: t0 + 1.31)   // 넘으면 아님
        tap(monitor, .shift, down: t0 + 2, up: t0 + 2.5)
        #expect(recorder.taps == [.shift])
    }

    @Test func longerHoldLimitAcceptsSlowerTap() {
        let (monitor, recorder) = makeMonitor(hidKeyDown: false, tapConfig: TapConfig(releaseGrace: 0.6))
        tap(monitor, .shift, down: t0, up: t0 + 0.5)        // 기본(0.3)이면 버려질 0.5초 홀드
        #expect(recorder.taps == [.shift])
        #expect((recorder.hidQueries.first ?? 0) >= 0.5)    // HID 확인 구간도 눌림~뗌 전체를 덮는다
        tap(monitor, .shift, down: t0 + 1, up: t0 + 1.7)    // 한도 0.6 을 넘으면 여전히 아님
        #expect(recorder.taps == [.shift])
    }

    @Test func changingTapConfigAppliesToNextPressAndDropsPending() {
        let (monitor, recorder) = makeMonitor(hidKeyDown: false)
        monitor.feed(flags(.command, key: .command, at: t0))
        monitor.tapConfig = TapConfig(releaseGrace: 0.6)      // 대기 중인 눌림은 버린다
        monitor.feed(flags([], key: .command, at: t0 + 0.1))
        #expect(recorder.taps.isEmpty)
        tap(monitor, .command, down: t0 + 1, up: t0 + 1.5)
        #expect(recorder.taps == [.command])
        monitor.tapConfig = TapConfig(releaseGrace: 0.15)
        tap(monitor, .command, down: t0 + 2, up: t0 + 2.2)
        #expect(recorder.taps == [.command])
    }

    // MARK: 테스트 격리

    @Test func isolatedArmInstallsNoMonitorsAndStillTaps() {
        let (monitor, recorder) = makeMonitor(hidKeyDown: false)
        monitor.arm()
        #expect(monitor.isArmed)
        #expect(monitor.monitorCount == 0)
        tap(monitor, .control, down: t0, up: t0 + 0.1)
        #expect(recorder.taps == [.control])
        monitor.disarm()
        #expect(!monitor.isArmed)
        #expect(monitor.monitorCount == 0)
    }

    @Test func isolatedMonitorDoesNotReadSystemHIDState() {
        // 격리된 감시기의 기본 HID 확인은 "키 눌림 없음": 테스트 직전에 사용자가 친 키가 탭을 지우지 않는다
        let monitor = DragModifierTapMonitor(installsEventMonitors: false)
        #expect(!monitor.hidKeyDownWithin(.greatestFiniteMagnitude))
        var taps: [ModifierKey] = []
        monitor.onTap = { taps.append($0) }
        tap(monitor, .shift, down: t0, up: t0 + 0.1)
        #expect(taps == [.shift])
    }

    @Test func defaultMonitorInstallsMonitorsOnArmAndRemovesThemOnDisarm() {
        // 앱이 쓰는 기본값은 실제로 모니터를 건다. 동기 테스트라 그 사이 실제 이벤트는 처리되지 않는다.
        let monitor = DragModifierTapMonitor()
        #expect(monitor.installsEventMonitors)
        monitor.arm()
        #expect(monitor.monitorCount >= 1)   // 로컬은 언제나, 전역은 권한에 따라
        monitor.disarm()
        #expect(monitor.monitorCount == 0)
    }

    @Test func quickRepeatedTapsEachFire() {
        // 같은 키 빠른 재탭(닫기)과, 곧바로 다른 키 탭(분류 바꾸기)
        let (monitor, recorder) = makeMonitor(hidKeyDown: false)
        tap(monitor, .shift, down: t0, up: t0 + 0.05)
        tap(monitor, .shift, down: t0 + 0.15, up: t0 + 0.2)
        tap(monitor, .command, down: t0 + 0.25, up: t0 + 0.3)
        #expect(recorder.taps == [.shift, .shift, .command])
    }
}
