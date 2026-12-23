import AppKit
import Testing
import ToktokCore
@testable import Toktok

/// 런처 호출 키와 드래그 휠 키의 겹침 (WHEEL-6 / leftovers-3, tangerine-2), Tangerine 공존 안내 (tangerine-11).
/// 실제 이벤트 모니터는 걸지 않는다: 판정부에 사건을 직접 넣고, 휠 컨트롤러는 `installsEventMonitors: false` 로 만든다.
@Suite("휠 키 겹침")
@MainActor
struct WheelKeyConflictTests {
    // MARK: 드래그 중 런처 더블 탭 억제

    @Test func suppressesOnlyWhileDraggingWithASharedKey() {
        let wheel: Set<ModifierKey> = [.shift, .command, .control]
        #expect(WheelKeyConflicts.suppressesLauncherTap(isDragging: true, launcherKey: .command, wheelKeys: wheel))
        #expect(!WheelKeyConflicts.suppressesLauncherTap(isDragging: false, launcherKey: .command, wheelKeys: wheel), "드래그 중이 아니면 연다")
        #expect(!WheelKeyConflicts.suppressesLauncherTap(isDragging: true, launcherKey: .option, wheelKeys: wheel), "휠 키가 아니면 드래그 중에도 연다")
    }

    /// 억제 중에는 더블 탭으로 열지 않고, 판정은 계속 돌아 억제가 풀린 뒤의 더블 탭은 한 번에 연다
    @Test func tapMonitorSkipsTriggerWhileSuppressed() {
        let settings = TestSupport.makeSettings()
        settings.triggerMode = .doubleTap
        settings.triggerModifier = .command
        var triggers = 0
        let monitor = ModifierTapMonitor(settings: settings, launcherHotkeyStatus: { .off }, onTrigger: { triggers += 1 })
        var suppressed = true
        monitor.isSuppressed = { suppressed }
        func doubleTap(at start: TimeInterval) {
            monitor.feed(.modifierDown(.command, at: start))
            monitor.feed(.modifierUp(.command, at: start + 0.05))
            monitor.feed(.modifierDown(.command, at: start + 0.15))
            monitor.feed(.modifierUp(.command, at: start + 0.2))
        }
        doubleTap(at: 100)
        #expect(triggers == 0)
        suppressed = false
        doubleTap(at: 101)
        #expect(triggers == 1)
    }

    /// 휠 컨트롤러: 파일을 끄는 동안(드래그 시작 ~ 끝)만, 휠 키와 같은 런처 키를 막는다
    @Test func dragWheelSuppressesLauncherKeyOnlyDuringADrag() throws {
        let suite = TestSupport.makeDefaults("wheel-conflict")
        let directory = try TestSupport.makeTemporaryDirectory()
        let file = directory.appending(path: "a.txt")
        try Data("a".utf8).write(to: file)
        let controller = DragWheelController(
            registry: ActionRegistry(), settings: DragWheelSettings(defaults: suite.defaults), installsEventMonitors: false
        )
        defer {
            controller.stop()
            suite.cleanup()
            try? FileManager.default.removeItem(at: directory)
        }
        controller.start()
        #expect(!controller.isDragActive)
        #expect(!controller.suppressesLauncherTap(for: .command))

        controller.dragBegan(DragMonitor.Session(files: [file], changeCount: 1, startedAt: 0))
        #expect(controller.isDragActive)
        #expect(controller.suppressesLauncherTap(for: .command), "⌘ 는 기본 도구 휠 키")
        #expect(controller.suppressesLauncherTap(for: .shift))
        #expect(!controller.suppressesLauncherTap(for: .option), "⌥ 는 휠 키가 아니다")

        controller.dragEnded(at: NSPoint(x: -10_000, y: -10_000))
        #expect(!controller.isDragActive)
        #expect(!controller.suppressesLauncherTap(for: .command))
    }

    /// AppDelegate 와 같은 연결 함수로 실제 휠과 더블 탭 감시를 잇는다: 드래그 중에는 열지 않고,
    /// 드래그가 휠 밖에서 끝나도·휠 안에서 끝나 드롭을 기다려도·휠을 멈춰도 다음 더블 탭은 연다 (리뷰 H 20)
    @Test func connectedMonitorIsSuppressedOnlyWhileDragging() throws {
        let suite = TestSupport.makeDefaults("wheel-connect")
        let directory = try TestSupport.makeTemporaryDirectory()
        let file = directory.appending(path: "a.png")
        try Data().write(to: file)
        let registry = ActionRegistry()
        let controller = DragWheelController(
            registry: registry, settings: DragWheelSettings(defaults: suite.defaults), installsEventMonitors: false
        )
        let launcher = TestSupport.makeSettings()
        launcher.triggerMode = .doubleTap
        launcher.triggerModifier = .command
        var triggers = 0
        let monitor = ModifierTapMonitor(settings: launcher, launcherHotkeyStatus: { .off }, onTrigger: { triggers += 1 })
        defer {
            controller.stop()
            suite.cleanup()
            try? FileManager.default.removeItem(at: directory)
        }
        controller.connectLauncherSuppression(to: monitor, launcher: launcher)
        controller.start()
        var clock: TimeInterval = 100
        func doubleTap() {
            monitor.feed(.modifierDown(.command, at: clock))
            monitor.feed(.modifierUp(.command, at: clock + 0.05))
            monitor.feed(.modifierDown(.command, at: clock + 0.15))
            monitor.feed(.modifierUp(.command, at: clock + 0.2))
            clock += 1
        }
        let session = DragMonitor.Session(files: [file], changeCount: 1, startedAt: 0)
        let farAway = NSPoint(x: -10_000, y: -10_000)

        controller.dragBegan(session)
        doubleTap()
        #expect(triggers == 0, "드래그 중 ⌘ 더블 탭은 휠 몫")
        controller.dragEnded(at: farAway)
        doubleTap()
        #expect(triggers == 1, "휠 밖에서 끝난 뒤")

        controller.dragBegan(session)
        controller.tapped(.command)                 // 도구 휠이 뜬다 (칸이 없어도 원판은 뜬다)
        let frame = controller.wheelWindow.frame
        controller.dragEnded(at: NSPoint(x: frame.midX, y: frame.midY))   // 휠 안: 드롭을 기다리는 중
        doubleTap()
        #expect(triggers == 2, "휠 안에서 끝나 드롭을 기다리는 동안에도")

        controller.dragBegan(session)
        controller.stop()
        doubleTap()
        #expect(triggers == 3, "드래그 중 휠을 멈춘 뒤")
        launcher.triggerModifier = .option
        controller.start()
        controller.dragBegan(DragMonitor.Session(files: [file], changeCount: 2, startedAt: 0))
        monitor.feed(.modifierDown(.option, at: clock))
        monitor.feed(.modifierUp(.option, at: clock + 0.05))
        monitor.feed(.modifierDown(.option, at: clock + 0.15))
        monitor.feed(.modifierUp(.option, at: clock + 0.2))
        #expect(triggers == 4, "휠 키가 아닌 런처 키는 드래그 중에도 연다 (연결이 지금의 호출 키를 읽는다)")
    }

    // MARK: 설정 창 경고

    @Test func launcherSectionWarnsAboutWheelAndQuickLookOverlap() {
        let wheel: Set<ModifierKey> = [.shift, .command, .control]
        #expect(WheelKeyConflicts.launcherWarnings(launcherKey: .option, mode: .doubleTap, wheelEnabled: true, wheelKeys: wheel).isEmpty)
        let command = WheelKeyConflicts.launcherWarnings(launcherKey: .command, mode: .both, wheelEnabled: true, wheelKeys: wheel)
        #expect(command == ["⌘ 는 드래그 휠 키이기도 합니다. 파일을 끄는 중에는 더블 탭으로 런처를 열지 않습니다."])
        let shift = WheelKeyConflicts.launcherWarnings(launcherKey: .shift, mode: .doubleTap, wheelEnabled: true, wheelKeys: wheel)
        #expect(shift.count == 2)
        #expect(shift.last == "⇧ 는 검색창에서 Quick Look 을 여는 탭과 겹칩니다.")
        // 휠이 꺼져 있으면 휠 겹침은 말하지 않는다 (Quick Look 겹침은 남는다)
        #expect(WheelKeyConflicts.launcherWarnings(launcherKey: .shift, mode: .doubleTap, wheelEnabled: false, wheelKeys: wheel).count == 1)
        // 키 조합만 쓰면 더블 탭 겹침은 없다
        #expect(WheelKeyConflicts.launcherWarnings(launcherKey: .command, mode: .hotkey, wheelEnabled: true, wheelKeys: wheel).isEmpty)
    }

    @Test func wheelSectionWarnsWhenALauncherKeyIsAWheelKey() {
        let wheel: Set<ModifierKey> = [.shift, .command, .control]
        #expect(WheelKeyConflicts.wheelWarning(launcherKey: .option, mode: .doubleTap, wheelEnabled: true, wheelKeys: wheel) == nil)
        #expect(WheelKeyConflicts.wheelWarning(launcherKey: .command, mode: .doubleTap, wheelEnabled: true, wheelKeys: wheel)?.contains("⌘ 더블 탭") == true)
        #expect(WheelKeyConflicts.wheelWarning(launcherKey: .command, mode: .hotkey, wheelEnabled: true, wheelKeys: wheel) == nil)
        #expect(WheelKeyConflicts.wheelWarning(launcherKey: .command, mode: .doubleTap, wheelEnabled: false, wheelKeys: wheel) == nil)
    }

    // MARK: Tangerine 공존

    @Test func tangerineNoticeDependsOnPresenceAndSharedKeys() {
        let defaults: Set<ModifierKey> = [.shift, .command, .control]
        let absent = TangerinePresence.Status(isInstalled: false, isRunning: false)
        let installed = TangerinePresence.Status(isInstalled: true, isRunning: false)
        let running = TangerinePresence.Status(isInstalled: true, isRunning: true)
        #expect(TangerinePresence.bundleIdentifier == "com.th.Tangerine")
        #expect(TangerinePresence.notice(absent, wheelEnabled: true, wheelKeys: defaults) == nil)
        #expect(TangerinePresence.notice(running, wheelEnabled: false, wheelKeys: defaults) == nil, "휠이 꺼져 있으면 겹치지 않는다")
        #expect(TangerinePresence.notice(running, wheelEnabled: true, wheelKeys: [.option]) == nil, "겹치는 키가 없다")
        let whenRunning = TangerinePresence.notice(running, wheelEnabled: true, wheelKeys: defaults)
        #expect(whenRunning?.hasPrefix("Tangerine 이 실행 중입니다.") == true)
        #expect(whenRunning?.contains("⇧") == true)
        let whenInstalled = TangerinePresence.notice(installed, wheelEnabled: true, wheelKeys: [.option, .control, .command])
        #expect(whenInstalled?.hasPrefix("Tangerine 이 설치되어 있습니다.") == true)
        #expect(whenInstalled?.contains("⇧") == false, "겹치는 키만 적는다")
    }

    /// 설치·실행 판정은 Tangerine 번들 ID 로 묻는다 (실제 시스템 상태는 읽지 않는다, 리뷰 H 22)
    @Test func tangerineLookupAsksByBundleIDForEachState() {
        var asked: [String] = []
        func lookup(running: Bool, installed: Bool) -> TangerinePresence.Status {
            TangerinePresence.current(
                isRunning: { asked.append($0); return running },
                isInstalled: { asked.append($0); return installed }
            )
        }
        #expect(lookup(running: false, installed: false) == TangerinePresence.Status(isInstalled: false, isRunning: false))
        #expect(lookup(running: false, installed: true) == TangerinePresence.Status(isInstalled: true, isRunning: false))
        #expect(lookup(running: true, installed: false) == TangerinePresence.Status(isInstalled: true, isRunning: true), "실행 중이면 설치된 것")
        #expect(!asked.isEmpty)
        #expect(asked.allSatisfy { $0 == "com.th.Tangerine" })
    }
}
