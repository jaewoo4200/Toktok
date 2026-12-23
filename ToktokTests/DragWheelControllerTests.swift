import AppKit
import Testing
import ToktokCore
@testable import Toktok

/// 드래그 휠 컨트롤러 (F-30) 의 상태 전이: 드래그 시작·끝, 탭, 드롭, 클릭 메뉴 모드. 드래그 없이 테스트 이음매로 부른다.
/// 휠 창은 실제로 (커서 자리에) 잠깐 뜬다. 각 테스트는 끝에 `stop()` 으로 닫는다.
/// 컨트롤러는 `installsEventMonitors: false` 로 만든다: 드래그 감시·수정키 감시가 실제 모니터를 걸지 않아, 테스트가 기다리는 동안
/// 사용자가 실제로 누른 ⇧·⌘·⌃ 나 마우스 드래그가 휠 상태를 바꾸지 않는다 (예전에는 `otherCategoryTapDuringGraceSurvives` 가 그렇게 깨졌다).
@Suite("DragWheelController", .serialized)
@MainActor
struct DragWheelControllerTests {
    @MainActor
    private struct Fixture {
        let controller: DragWheelController
        let registry: ActionRegistry
        let settings: DragWheelSettings
        let defaults: TestSupport.TestDefaults
        let directory: URL
        let a: URL
        let b: URL

        func cleanup() {
            controller.stop()
            defaults.cleanup()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// 기본 매핑(⇧ 변환, ⌘ 도구, ⌃ 액션) 설정과, 변환 분류 가짜 액션 `convertActions` 개를 등록한 레지스트리
    private func makeFixture(convertActions: Int = 0, tapHoldLimit: Double? = nil, actions: [any ItemAction] = []) throws -> Fixture {
        let defaults = TestSupport.makeDefaults("wheel")
        let settings = DragWheelSettings(defaults: defaults.defaults)
        if let tapHoldLimit { settings.tapHoldLimit = tapHoldLimit }
        let registry = ActionRegistry()
        for index in 0..<convertActions {
            registry.register(ConvertStubAction(id: "test.convert.\(index)", title: "변환 \(index)"))
        }
        for action in actions {
            registry.register(action)
        }
        let directory = try TestSupport.makeTemporaryDirectory()
        let a = directory.appending(path: "a.png")
        let b = directory.appending(path: "b.png")
        try Data().write(to: a)
        try Data().write(to: b)
        let controller = DragWheelController(registry: registry, settings: settings, installsEventMonitors: false)
        controller.start()
        return Fixture(controller: controller, registry: registry, settings: settings, defaults: defaults, directory: directory, a: a, b: b)
    }

    private func session(_ files: [URL], _ changeCount: Int) -> DragMonitor.Session {
        DragMonitor.Session(files: files, changeCount: changeCount, startedAt: 0)
    }

    private func center(of controller: DragWheelController) -> NSPoint {
        let frame = controller.wheelWindow.frame
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    private func outsidePoint(of controller: DragWheelController) -> NSPoint {
        let c = center(of: controller)
        return NSPoint(x: c.x + controller.wheelModel.discRadius + 40, y: c.y)
    }

    // MARK: WHEEL-3 (1부) — 안/밖 판정은 뗀 자리의 좌표

    @Test func dragEndInsideFollowsGivenPointAndWaitsForDrop() async throws {
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = f.controller
        controller.dragBegan(session([f.a], 1))
        controller.tapped(.shift)
        controller.dragEnded(at: center(of: controller))
        #expect(controller.isWheelVisible)   // 드롭 콜백을 기다린다
        await TestSupport.waitUntil(timeout: .seconds(2), "드롭이 오지 않은 휠의 지연 닫기") { !controller.isWheelVisible }
        #expect(!controller.wheelWindow.isVisible)
    }

    @Test func dragEndOutsideClosesImmediatelyEvenIfCursorIsInside() throws {
        // 휠은 실제 커서 자리에 뜬다: 처리 시점의 커서로 재면 '안' 이지만, 넘긴 좌표(뗀 자리)가 밖이면 바로 닫는다
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = f.controller
        controller.dragBegan(session([f.a], 1))
        controller.tapped(.shift)
        controller.dragEnded(at: outsidePoint(of: controller))
        #expect(!controller.isWheelVisible)
        #expect(!controller.wheelWindow.isVisible)
    }

    @Test func screenLocationOfGlobalEventIsItsLocation() throws {
        // 전역 모니터 이벤트는 창이 없고 locationInWindow 가 곧 화면 좌표
        let point = NSPoint(x: 321, y: 654)
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        #expect(event.window == nil)
        #expect(DragMonitor.screenLocation(of: event) == point)
    }

    @Test func screenLocationOfLocalEventConvertsFromWindow() throws {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 80, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: NSPoint(x: 10, y: 20), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        #expect(event.window === window)
        #expect(DragMonitor.screenLocation(of: event) == NSPoint(x: 110, y: 220))
    }

    // MARK: WHEEL-4 — 드롭 유예 중에 시작한 새 드래그

    @Test func newDragDuringDropGraceKeepsNewFiles() async throws {
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = f.controller
        controller.dragBegan(session([f.a], 1))
        controller.tapped(.shift)
        #expect(controller.isWheelVisible)
        controller.dragEnded(at: center(of: controller))   // 휠 안(구멍)에 놓음 → 450 ms 지연 닫기
        #expect(controller.isWheelVisible)

        controller.dragBegan(session([f.b], 2))
        #expect(!controller.isWheelVisible)                // 옛 휠은 새 드래그가 시작될 때 닫힌다
        #expect(controller.inputMonitorCount == 0)         // 기다리는 동안 실제 입력이 들어올 길이 없다
        try await Task.sleep(for: .milliseconds(600))      // 옛 지연 닫기가 돌았을 시간
        controller.tapped(.shift)
        #expect(controller.isWheelVisible)
        #expect(controller.wheelModel.files == [f.b])
        #expect(controller.wheelModel.category == .convert)
    }

    @Test func otherCategoryTapDuringGraceSurvives() async throws {
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = f.controller
        controller.dragBegan(session([f.a], 1))
        controller.tapped(.shift)
        controller.dragEnded(at: center(of: controller))
        controller.dragBegan(session([f.b], 2))
        controller.tapped(.command)
        #expect(controller.isWheelVisible)
        #expect(controller.dragTapMonitor.isArmed)
        #expect(controller.inputMonitorCount == 0)   // 사용자가 실제로 ⇧·⌘ 를 눌러도 이 휠에 오지 않는다
        try await Task.sleep(for: .milliseconds(600))
        #expect(controller.isWheelVisible)
        #expect(controller.wheelModel.files == [f.b])
        #expect(controller.wheelModel.category == .tool)
    }

    // MARK: 테스트 격리 — 실제 입력 모니터를 걸지 않는다

    @Test func isolatedControllerInstallsNoInputMonitors() throws {
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = f.controller
        #expect(controller.isRunning)
        #expect(controller.isDragMonitorRunning)
        #expect(controller.inputMonitorCount == 0)
        controller.dragBegan(session([f.a], 1))
        #expect(controller.dragTapMonitor.isArmed)
        #expect(controller.inputMonitorCount == 0)   // 드래그 중 수정키 감시도 전역·로컬 모니터 없이 켜진다
        controller.dragEnded(at: .zero)
        #expect(!controller.dragTapMonitor.isArmed)
        #expect(controller.inputMonitorCount == 0)
    }

    @Test func fedTapsReachIsolatedControllerWithoutRealInput() async throws {
        // 격리된 수정키 감시에는 `feed` 로 넣은 합성 이벤트만 들어온다. 시스템 HID 상태도 보지 않는다.
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = f.controller
        let monitor = controller.dragTapMonitor
        controller.dragBegan(session([f.a], 1))
        let t0 = ProcessInfo.processInfo.systemUptime - 5
        monitor.feed(Self.flags(.shift, keyCode: 56, at: t0))
        monitor.feed(Self.flags([], keyCode: 56, at: t0 + 0.1))
        #expect(controller.isWheelVisible)
        #expect(controller.wheelModel.category == .convert)
        try await Task.sleep(for: .milliseconds(300))   // 기다려도 실제 입력은 섞이지 않는다
        #expect(controller.isWheelVisible)
        #expect(controller.wheelModel.category == .convert)
        monitor.feed(Self.flags(.command, keyCode: 55, at: t0 + 0.4))
        monitor.feed(Self.flags([], keyCode: 55, at: t0 + 0.5))
        #expect(controller.wheelModel.category == .tool)
    }

    // MARK: C-wheel-1 — 휠 탭 홀드 한도는 설정값

    @Test func holdLimitFromSettingsDecidesSlowTap() throws {
        // 한도 0.6 이면 0.5초 홀드 탭에 휠이 뜬다
        let f = try makeFixture(tapHoldLimit: 0.6)
        defer { f.cleanup() }
        let controller = f.controller
        controller.dragBegan(session([f.a], 1))
        #expect(controller.dragTapMonitor.tapConfig.releaseGrace == 0.6)
        let t0 = ProcessInfo.processInfo.systemUptime - 5
        controller.dragTapMonitor.feed(Self.flags(.shift, keyCode: 56, at: t0))
        controller.dragTapMonitor.feed(Self.flags([], keyCode: 56, at: t0 + 0.5))
        #expect(controller.isWheelVisible)
        #expect(controller.wheelModel.category == .convert)
    }

    @Test func defaultHoldLimitIgnoresSlowTapAndNextDragFollowsSettingChange() throws {
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = f.controller
        let t0 = ProcessInfo.processInfo.systemUptime - 5
        controller.dragBegan(session([f.a], 1))
        #expect(controller.dragTapMonitor.tapConfig.releaseGrace == 0.3)
        controller.dragTapMonitor.feed(Self.flags(.shift, keyCode: 56, at: t0))
        controller.dragTapMonitor.feed(Self.flags([], keyCode: 56, at: t0 + 0.5))
        #expect(!controller.isWheelVisible)   // 기본 0.3초를 넘긴 홀드는 탭이 아니다
        controller.dragEnded(at: .zero)

        // 설정을 바꾸면 다음 드래그부터 그 한도를 쓴다
        f.settings.tapHoldLimit = 0.6
        controller.dragBegan(session([f.b], 2))
        #expect(controller.dragTapMonitor.tapConfig.releaseGrace == 0.6)
        controller.dragTapMonitor.feed(Self.flags(.shift, keyCode: 56, at: t0 + 1))
        controller.dragTapMonitor.feed(Self.flags([], keyCode: 56, at: t0 + 1.5))
        #expect(controller.isWheelVisible)
        #expect(controller.wheelModel.files == [f.b])
    }

    /// 합성 flagsChanged (keyCode: ⌘ 55, ⇧ 56, ⌥ 58, ⌃ 59)
    static func flags(_ flags: NSEvent.ModifierFlags, keyCode: UInt16, at time: TimeInterval) -> NSEvent {
        NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: time,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: keyCode
        )!
    }

    // MARK: WHEEL-7 — 클릭 메뉴 모드의 로컬 모니터와 stop()

    private func escapeKey() -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        )!
    }

    private func mouseDown(windowNumber: Int) -> NSEvent {
        NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0, windowNumber: windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    /// 실제 이벤트를 다루는 컨트롤러는 클릭 메뉴 모드에서 모니터 셋을 걸고 닫을 때 모두 뗀다 (키 창은 되지 않게: 사용자의 키를 가져가지 않는다)
    @Test func realClickMenuInstallsThreeMonitorsAndClosingRemovesThem() throws {
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = DragWheelController(registry: ActionRegistry(), settings: f.settings, installsEventMonitors: true, takesKeyboard: false)
        defer { controller.stop() }
        controller.presentClickMenuForTesting(category: .convert, files: [f.a])
        #expect(controller.clickModeMonitorCount == 3)   // 전역 클릭 + 전역 Esc + 로컬 (클릭·키)
        #expect(!controller.wheelWindow.isKeyWindow)
        #expect(controller.handleClickModeLocalEvent(escapeKey()) == nil)
        #expect(controller.clickModeMonitorCount == 0)
        #expect(!controller.isInClickMode)
    }

    /// 테스트용 컨트롤러는 클릭 메뉴 모드에서도 실제 모니터를 걸지 않는다 (사용자의 클릭·Esc 가 테스트 중인 휠을 닫지 않게, 리뷰 H 19)
    @Test func clickMenuInstallsLocalMonitorAndStopRemovesAll() throws {
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = f.controller
        controller.presentClickMenuForTesting(category: .convert, files: [f.a])
        #expect(controller.isWheelVisible)
        #expect(controller.isInClickMode)
        #expect(controller.clickModeMonitorCount == 0)
        controller.stop()
        #expect(!controller.isInClickMode)
        #expect(controller.clickModeMonitorCount == 0)
        #expect(!controller.isWheelVisible)
        #expect(!controller.wheelWindow.isVisible)
    }

    @Test func localEscapeClosesClickMenuAndIsSwallowed() throws {
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = f.controller
        controller.presentClickMenuForTesting(category: .convert, files: [f.a])
        let other = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
        )!
        #expect(controller.handleClickModeLocalEvent(other) === other)   // 다른 키는 그대로 보낸다
        #expect(controller.isWheelVisible)
        #expect(controller.handleClickModeLocalEvent(escapeKey()) == nil)
        #expect(!controller.isWheelVisible)
        #expect(!controller.isInClickMode)
        #expect(controller.clickModeMonitorCount == 0)
        // 휠이 닫힌 뒤의 Esc 는 삼키지 않는다 (런처 등 아래 창으로 간다)
        let next = escapeKey()
        #expect(controller.handleClickModeLocalEvent(next) === next)
    }

    @Test func localClickOnWheelKeepsMenuButElsewhereCloses() throws {
        let f = try makeFixture()
        defer { f.cleanup() }
        let controller = f.controller
        controller.presentClickMenuForTesting(category: .convert, files: [f.a])
        let onWheel = mouseDown(windowNumber: controller.wheelWindow.windowNumber)
        #expect(onWheel.window === controller.wheelWindow)
        #expect(controller.handleClickModeLocalEvent(onWheel) === onWheel)
        #expect(controller.isWheelVisible)
        #expect(controller.isInClickMode)

        let elsewhere = mouseDown(windowNumber: 0)
        #expect(controller.handleClickModeLocalEvent(elsewhere) === elsewhere)   // 클릭 자체는 그대로 보낸다
        #expect(!controller.isWheelVisible)
        #expect(!controller.isInClickMode)
        #expect(!controller.wheelWindow.isVisible)
    }

    // MARK: WHEEL-3 추가 발견 — 이미 닫힌 휠에 온 "더 보기" 드롭

    @Test func lateDropOnMoreSlotAfterHideStaysClosed() throws {
        let f = try makeFixture(convertActions: 20)
        defer { f.cleanup() }
        let controller = f.controller
        controller.dragBegan(session([f.a], 1))
        controller.tapped(.shift)
        let moreSlot = try #require(controller.wheelModel.slotItems.lastIndex { $0.isMore })
        controller.dragEnded(at: outsidePoint(of: controller))   // 밖에서 뗐다고 판정 → 바로 닫힘
        #expect(!controller.isWheelVisible)

        controller.dropped(onSlot: moreSlot)                     // 그 뒤 늦게 온 드롭
        #expect(controller.isWheelVisible == controller.wheelWindow.isVisible)
        #expect(!controller.wheelWindow.isVisible)
        #expect(!controller.isInClickMode)
        #expect(controller.clickModeMonitorCount == 0)
    }

    @Test func dropOnMoreSlotLeavesClickMenuThatEscapeCloses() throws {
        let f = try makeFixture(convertActions: 20)
        defer { f.cleanup() }
        let controller = f.controller
        controller.dragBegan(session([f.a], 1))
        controller.tapped(.shift)
        let moreSlot = try #require(controller.wheelModel.slotItems.lastIndex { $0.isMore })
        controller.dragEnded(at: center(of: controller))
        controller.dropped(onSlot: moreSlot)
        #expect(controller.isWheelVisible)
        #expect(controller.wheelWindow.isVisible)
        #expect(controller.isInClickMode)
        #expect(controller.wheelModel.page == 1)

        let swallowed = controller.handleClickModeLocalEvent(escapeKey())
        #expect(swallowed == nil)
        #expect(!controller.isWheelVisible)
        #expect(!controller.wheelWindow.isVisible)
        #expect(!controller.isInClickMode)
    }

    // MARK: WHEEL-5 — 칸 위의 드래그 연산은 소스 마스크 안에서, Move 는 쓰지 않는다

    @Test func dropOperationStaysInsideSourceMask() {
        #expect(WheelDropView.dropOperation(for: .every) == .copy)
        #expect(WheelDropView.dropOperation(for: .copy) == .copy)        // ⌥ 를 쥔 경우
        #expect(WheelDropView.dropOperation(for: .link) == .link)        // ⌃ 를 쥔 경우
        #expect(WheelDropView.dropOperation(for: .generic) == .generic)  // ⌘ 를 쥔 경우
        #expect(WheelDropView.dropOperation(for: [.copy, .move]) == .copy)
        #expect(WheelDropView.dropOperation(for: [.generic, .move]) == .generic)
        #expect(WheelDropView.dropOperation(for: [.link, .move, .delete]) == .link)
        #expect(WheelDropView.dropOperation(for: .move) == [])
        #expect(WheelDropView.dropOperation(for: [.move, .delete]) == [])
        #expect(WheelDropView.dropOperation(for: []) == [])

        // 모든 조합: 결과는 비었거나 마스크 안의 연산 하나이고, Move·Delete 는 없다
        let bits: [NSDragOperation] = [.copy, .link, .generic, .private, .move, .delete]
        for combination in 0..<(1 << bits.count) {
            var mask: NSDragOperation = []
            for (index, bit) in bits.enumerated() where combination & (1 << index) != 0 { mask.insert(bit) }
            let result = WheelDropView.dropOperation(for: mask)
            #expect(result.isEmpty || mask.contains(result), "mask=\(mask.rawValue)")
            #expect(!result.contains(.move) && !result.contains(.delete), "mask=\(mask.rawValue)")
            #expect(result.isEmpty || [NSDragOperation.copy, .generic, .link].contains(result), "mask=\(mask.rawValue)")
        }
    }

    // MARK: tests-4 — 칸을 고르면 그 액션이 실행된다 (activate → ConversionRunner.run)

    /// 휠 창(`window`)으로 가는 keyDown. 다른 창으로 가는 키는 `window: nil` (창 번호 0)
    private func keyDown(_ keyCode: UInt16, to window: NSWindow?, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
        )!
    }

    private func slot(of id: String, in controller: DragWheelController) throws -> Int {
        try #require(controller.wheelModel.slotItems.firstIndex { $0.id == id })
    }

    /// 휠 안 칸에 드롭하면 그 칸의 액션이 드래그한 파일 순서대로 한 번 실행되고, 휠과 파일 목록이 비워진다
    @Test func dropOnActionSlotRunsItOnceWithDraggedFilesInOrder() async throws {
        let action = RecordingWheelAction(id: "test.record", title: "기록")
        let f = try makeFixture(actions: [action])
        defer { f.cleanup() }
        let controller = f.controller
        controller.dragBegan(session([f.b, f.a], 1))
        controller.tapped(.shift)
        let target = try slot(of: "test.record", in: controller)
        controller.dragEnded(at: center(of: controller))
        let log = PresenterLog()
        log.run { controller.dropped(onSlot: target) }
        #expect(!controller.isWheelVisible)
        #expect(!controller.wheelWindow.isVisible)
        await TestSupport.waitUntil("실행이 끝남") { log.presenters.first?.isDone == true }
        #expect(action.calls == [[f.b, f.a]])
        #expect(log.presenters.map(\.title) == ["기록"])
        #expect(log.presenters.first?.events == [.success("완료 · 2개", [])])

        // 파일 목록이 비었으므로 늦게 온 같은 드롭은 아무것도 실행하지 않는다
        log.run { controller.dropped(onSlot: target) }
        #expect(action.calls.count == 1)
        #expect(log.presenters.count == 1)
    }

    /// 지금 실행할 수 없는 칸(외부 도구 없음 등)은 실행하지 않고 그 이유를 실패로 보인다
    @Test func unavailableSlotShowsFailureWithoutRunning() async throws {
        let blocked = RecordingWheelAction(id: "test.blocked", title: "막힘", reason: "ffmpeg 필요 · brew install ffmpeg")
        let f = try makeFixture(actions: [blocked])
        defer { f.cleanup() }
        let controller = f.controller
        controller.dragBegan(session([f.a], 1))
        controller.tapped(.shift)
        let target = try slot(of: "test.blocked", in: controller)
        #expect(controller.wheelModel.slotItems[target].unavailableReason == "ffmpeg 필요 · brew install ffmpeg")
        controller.dragEnded(at: center(of: controller))
        let log = PresenterLog()
        log.run { controller.dropped(onSlot: target) }
        #expect(!controller.isWheelVisible)
        #expect(blocked.calls.isEmpty)
        #expect(log.presenters.map(\.events) == [[.failure("ffmpeg 필요 · brew install ffmpeg", [])]])
        #expect(log.presenters.first?.title == "막힘")
    }

    /// 클릭 메뉴로 남은 휠의 칸 클릭도 같은 경로로 실행한다
    @Test func clickMenuSlotClickRunsTheSameWay() async throws {
        let action = RecordingWheelAction(id: "test.record", title: "기록")
        let f = try makeFixture(convertActions: 2, actions: [action])
        defer { f.cleanup() }
        let controller = f.controller
        controller.presentClickMenuForTesting(category: .convert, files: [f.a])
        let target = try slot(of: "test.record", in: controller)
        let log = PresenterLog()
        log.run { controller.clicked(onSlot: target) }
        #expect(!controller.isWheelVisible)
        #expect(!controller.isInClickMode)
        #expect(controller.clickModeMonitorCount == 0)
        await TestSupport.waitUntil("실행이 끝남") { log.presenters.first?.isDone == true }
        #expect(action.calls == [[f.a]])
        #expect(log.presenters.first?.events == [.success("완료 · a.png", [])])
    }

    // MARK: tangerine-7 — 클릭 메뉴의 키보드 조작

    @Test func keyboardSlotSteppingWrapsAround() {
        #expect(WheelModel.slot(after: nil, step: 1, count: 3) == 0)
        #expect(WheelModel.slot(after: nil, step: -1, count: 3) == 2)
        #expect(WheelModel.slot(after: 0, step: 1, count: 3) == 1)
        #expect(WheelModel.slot(after: 2, step: 1, count: 3) == 0)
        #expect(WheelModel.slot(after: 0, step: -1, count: 3) == 2)
        #expect(WheelModel.slot(after: 7, step: 1, count: 3) == 0, "지난 쪽의 칸 번호")
        #expect(WheelModel.slot(after: nil, step: 1, count: 0) == nil)
        #expect(WheelKeyCommand(keyCode: 123) == .previous)
        #expect(WheelKeyCommand(keyCode: 126) == .previous)
        #expect(WheelKeyCommand(keyCode: 124) == .next)
        #expect(WheelKeyCommand(keyCode: 125) == .next)
        #expect(WheelKeyCommand(keyCode: 48) == .next)
        #expect(WheelKeyCommand(keyCode: 36) == .choose)
        #expect(WheelKeyCommand(keyCode: 76) == .choose)
        #expect(WheelKeyCommand(keyCode: 49) == .choose)
        #expect(WheelKeyCommand(keyCode: 53) == .close)
        #expect(WheelKeyCommand(keyCode: 0) == nil)
    }

    /// 화살표로 칸을 옮기고 ↩ 로 실행한다. 다른 키는 삼키지 않는다. 고른 칸이 없을 때 ↩ 는 아무것도 하지 않는다.
    @Test func arrowsMoveSelectionAndReturnRuns() async throws {
        let action = RecordingWheelAction(id: "test.record", title: "기록")
        let f = try makeFixture(convertActions: 2, actions: [action])
        defer { f.cleanup() }
        let controller = f.controller
        controller.presentClickMenuForTesting(category: .convert, files: [f.a])
        let wheel = controller.wheelWindow
        let count = controller.wheelModel.slotItems.count
        let target = try slot(of: "test.record", in: controller)
        #expect(controller.wheelModel.hoveredSlot == nil)
        let log = PresenterLog()
        #expect(log.run { controller.handleClickModeLocalEvent(keyDown(36, to: wheel)) } == nil, "고른 칸이 없으면 ↩ 는 삼키기만")
        #expect(controller.isWheelVisible)
        #expect(log.presenters.isEmpty)

        #expect(controller.handleClickModeLocalEvent(keyDown(124, to: wheel)) == nil)
        #expect(controller.wheelModel.hoveredSlot == 0)
        #expect(controller.handleClickModeLocalEvent(keyDown(123, to: wheel)) == nil)
        #expect(controller.wheelModel.hoveredSlot == count - 1)
        let letter = keyDown(0, to: wheel)
        #expect(controller.handleClickModeLocalEvent(letter) === letter)
        while controller.wheelModel.hoveredSlot != target {
            _ = controller.handleClickModeLocalEvent(keyDown(125, to: wheel))
        }
        #expect(log.run { controller.handleClickModeLocalEvent(keyDown(36, to: wheel)) } == nil)
        #expect(!controller.isWheelVisible)
        #expect(!controller.isInClickMode)
        await TestSupport.waitUntil("실행이 끝남") { log.presenters.first?.isDone == true }
        #expect(action.calls == [[f.a]])
    }

    /// 키보드로 '더 보기' 칸을 골라 두어도 머무르기 자동 넘김은 하지 않는다. ↩ 로 넘긴다.
    @Test func keyboardSelectionOnMoreSlotDoesNotAutoAdvance() async throws {
        let f = try makeFixture(convertActions: 20)
        defer { f.cleanup() }
        let controller = f.controller
        controller.moreDwellDuration = .milliseconds(40)   // 기다림을 짧게 (테스트의 휠은 커서·클릭을 보지 않는다)
        controller.presentClickMenuForTesting(category: .convert, files: [f.a])
        let wheel = controller.wheelWindow
        let moreSlot = try #require(controller.wheelModel.slotItems.lastIndex { $0.isMore })
        #expect(moreSlot == controller.wheelModel.slotItems.count - 1)
        _ = controller.handleClickModeLocalEvent(keyDown(123, to: wheel))   // 고른 칸이 없을 때 ← 는 마지막 칸 = 더 보기
        #expect(controller.wheelModel.hoveredSlot == moreSlot)
        try await Task.sleep(for: .milliseconds(250))
        #expect(controller.wheelModel.page == 0, "머무르기로 넘어가지 않는다")
        #expect(controller.handleClickModeLocalEvent(keyDown(36, to: wheel)) == nil)
        #expect(controller.wheelModel.page == 1)
        #expect(controller.isInClickMode, "쪽만 넘기고 메뉴는 남는다")
    }

    // MARK: 리뷰 H 1·8·9 — 메뉴로 남은 휠은 다른 창으로 가는 키를 가로채지 않는다

    /// 런처·설정 창 등 다른 창으로 가는 Space·↩·화살표·Tab 은 그대로 보내고, 휠 칸도 액션도 건드리지 않는다.
    /// 휠 창으로 와도 ⌘⌥⌃ 가 눌린 키는 보낸다. ⇧Tab 은 앞 칸.
    @Test func keysForOtherWindowsPassThroughUntouched() async throws {
        let action = RecordingWheelAction(id: "test.record", title: "기록")
        let f = try makeFixture(convertActions: 2, actions: [action])
        defer { f.cleanup() }
        let controller = f.controller
        controller.presentClickMenuForTesting(category: .convert, files: [f.a])
        let wheel = controller.wheelWindow
        let log = PresenterLog()
        for code: UInt16 in [49, 36, 76, 123, 124, 125, 126, 48] {
            let other = keyDown(code, to: nil)
            #expect(log.run { controller.handleClickModeLocalEvent(other) } === other, "다른 창의 키 \(code)")
        }
        #expect(controller.wheelModel.hoveredSlot == nil)
        _ = controller.handleClickModeLocalEvent(keyDown(124, to: wheel))
        #expect(controller.wheelModel.hoveredSlot == 0)
        for modifier: NSEvent.ModifierFlags in [.command, .option, .control] {
            let chord = keyDown(36, to: wheel, modifiers: modifier)
            #expect(log.run { controller.handleClickModeLocalEvent(chord) } === chord, "수정키 조합 \(modifier.rawValue)")
        }
        #expect(controller.handleClickModeLocalEvent(keyDown(48, to: wheel, modifiers: .shift)) == nil)
        #expect(controller.wheelModel.hoveredSlot == controller.wheelModel.slotItems.count - 1, "⇧Tab 은 앞 칸 (첫 칸에서 마지막 칸으로)")
        #expect(controller.isWheelVisible)
        #expect(controller.isInClickMode)
        #expect(log.presenters.isEmpty)
        #expect(action.calls.isEmpty, "다른 창의 ↩ 는 휠 액션을 실행하지 않는다")
    }

    /// 휠 패널이 키 창을 잃으면(런처·설정 창이 키를 가져가면) 메뉴를 닫는다. 그 뒤 칸 클릭은 아무것도 실행하지 않는다.
    @Test func losingKeyStatusClosesTheClickMenu() throws {
        let action = RecordingWheelAction(id: "test.record", title: "기록")
        let f = try makeFixture(actions: [action])
        defer { f.cleanup() }
        let controller = f.controller
        controller.presentClickMenuForTesting(category: .convert, files: [f.a])
        let target = try slot(of: "test.record", in: controller)
        controller.wheelResignedKey()
        #expect(!controller.isWheelVisible)
        #expect(!controller.isInClickMode)
        #expect(!controller.wheelWindow.isVisible)
        let log = PresenterLog()
        log.run { controller.clicked(onSlot: target) }
        #expect(action.calls.isEmpty)
        #expect(log.presenters.isEmpty)
        controller.wheelResignedKey()   // 메뉴가 없으면 아무 일도 없다
        #expect(!controller.isInClickMode)
    }

    // MARK: 리뷰 H 4·7 — 휠 ↩ 로 고른 값 입력 도구의 시트가 키 입력을 가져간다

    @Test(.isolatedToolSheets) func wheelReturnLetsTheToolSheetTakeKeys() async throws {
        let f = try makeFixture()
        defer { f.cleanup() }
        f.registry.register(ImageResizeTool(longEdge: nil, settings: f.settings))
        let controller = f.controller
        let png = try SampleFiles.makePNG(in: f.directory)
        let box = try #require(ToolInputSheet.scriptBox)
        // 세션의 마지막 키 = 휠에 친 ↩ (그 뒤로 흐르는 값: 시트 판정까지 걸린 시간과 상관없이 '방금 친 키' 와 '톡톡이 받은 키' 가 같은 키다)
        var pressedAt = ProcessInfo.processInfo.systemUptime
        box.secondsSinceSessionKeyDown = { ProcessInfo.processInfo.systemUptime - pressedAt }
        box.queue = [["size": "100"]]
        controller.presentClickMenuForTesting(category: .tool, files: [png])
        let wheel = controller.wheelWindow
        let target = try slot(of: "tool.image.resize.custom", in: controller)
        while controller.wheelModel.hoveredSlot != target {
            _ = controller.handleClickModeLocalEvent(keyDown(124, to: wheel))
        }
        let log = PresenterLog()
        pressedAt = ProcessInfo.processInfo.systemUptime
        #expect(log.run { controller.handleClickModeLocalEvent(keyDown(36, to: wheel)) } == nil)
        await TestSupport.waitUntil("시트를 지나 실행이 끝남") { log.presenters.first?.isDone == true }
        #expect(box.keyDecisions == [true], "휠이 받은 ↩ 뒤의 시트는 키 입력을 가져간다")
    }

    // MARK: 리뷰 H 15·16 — 키보드로 고른 칸도 마우스로 돌아와 머무르면 평소대로 넘어간다

    @Test func mouseHoverAfterKeyboardSelectionDwellsAsUsual() async throws {
        let f = try makeFixture(convertActions: 20)
        defer { f.cleanup() }
        let controller = f.controller
        controller.moreDwellDuration = .milliseconds(40)
        controller.presentClickMenuForTesting(category: .convert, files: [f.a])
        let wheel = controller.wheelWindow
        let moreSlot = try #require(controller.wheelModel.slotItems.lastIndex { $0.isMore })
        _ = controller.handleClickModeLocalEvent(keyDown(123, to: wheel))   // 키보드로 더 보기
        try await Task.sleep(for: .milliseconds(150))
        #expect(controller.wheelModel.page == 0)
        // 마우스가 다른 칸을 지나 더 보기로 돌아온다 (테스트의 휠은 커서를 보지 않으므로 호버를 직접 바꾼다)
        controller.wheelModel.hoveredSlot = 0
        try await Task.sleep(for: .milliseconds(100))
        controller.wheelModel.hoveredSlot = moreSlot
        await TestSupport.waitUntil(timeout: .seconds(2), "마우스 머무르기로 다음 쪽") { controller.wheelModel.page == 1 }
    }

    // MARK: G-10·13 — 밖에서 start() 를 부른 컨트롤러만 설정을 따라 다시 시작한다

    @Test func settingsToggleRestartsOnlyAfterAnExternalStart() async throws {
        let defaults = TestSupport.makeDefaults("wheel-start")
        defer { defaults.cleanup() }
        let settings = DragWheelSettings(defaults: defaults.defaults)
        let idle = DragWheelController(registry: ActionRegistry(), settings: settings, installsEventMonitors: false)
        settings.isEnabled = false
        try await Task.sleep(for: .milliseconds(50))
        settings.isEnabled = true
        try await Task.sleep(for: .milliseconds(150))
        #expect(!idle.isRunning, "밖에서 start() 를 부르지 않았으면 설정을 켜도 시작하지 않는다")

        let started = DragWheelController(registry: ActionRegistry(), settings: settings, installsEventMonitors: false)
        started.start()
        #expect(started.isRunning)
        settings.isEnabled = false
        await TestSupport.waitUntil("설정을 끄면 멈춤") { !started.isRunning }
        settings.isEnabled = true
        await TestSupport.waitUntil("다시 켜면 시작") { started.isRunning }
        started.stop()
        settings.isEnabled = false
        try await Task.sleep(for: .milliseconds(50))
        settings.isEnabled = true
        try await Task.sleep(for: .milliseconds(150))
        #expect(!started.isRunning, "밖에서 stop() 한 뒤에는 설정만으로 다시 시작하지 않는다")
        #expect(!idle.isRunning)
    }
}

/// 변환 분류의 가짜 파일 액션 (실행 내용 없음)
@MainActor
private final class ConvertStubAction: FileAction, ItemAction {
    let id: String
    let title: String
    let symbol = "circle"
    let category: ActionCategory = .convert
    let shortcutHint: String? = nil

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    func canHandle(_ urls: [URL]) -> Bool { !urls.isEmpty }
    func perform(_ urls: [URL]) async throws -> [URL] { [] }
}

/// 변환 분류의 가짜 파일 액션. 실행할 때마다 받은 파일을 기록한다. `reason` 이 있으면 지금 실행할 수 없는 칸이다.
@MainActor
private final class RecordingWheelAction: FileAction, ItemAction {
    let id: String
    let title: String
    let symbol = "record.circle"
    let category: ActionCategory = .convert
    let shortcutHint: String? = nil
    let reason: String?
    private(set) var calls: [[URL]] = []

    init(id: String, title: String, reason: String? = nil) {
        self.id = id
        self.title = title
        self.reason = reason
    }

    func canHandle(_ urls: [URL]) -> Bool { !urls.isEmpty }
    func unavailableReason(for urls: [URL]) -> String? { reason }

    func perform(_ urls: [URL]) async throws -> [URL] {
        calls.append(urls)
        return []
    }
}
