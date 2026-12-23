import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 검색창(→ 액션)에서 실행한 변환·도구의 피드백 (SEC-B-9).
/// 실행 전 시트·폴더 고르기가 key 를 가져가면 검색창이 닫힌다. 그 뒤의 결과·오류는 HUD(여기서는 기록용 표시 수단)에 한 번만 보여야 한다.
/// 패널은 띄우지 않는다 (show 는 키 입력을 가져가므로): 검색창이 이미 닫힌 상태에서 실행하는 것이 바로 그 상황이다.
@Suite("검색창 변환 피드백", .serialized)
@MainActor
struct LauncherConversionFeedbackTests {
    private struct Fixture {
        let directory: URL
        let usage: UsageStore
        let controller: LauncherController
        let settings: DragWheelSettings
        let cleanup: () -> Void

        func item(for url: URL) -> SearchItem {
            SearchItem(id: "file:\(url.path)", title: url.lastPathComponent, kind: .file, path: url.path, kindPriority: 40)
        }
    }

    private func makeFixture() throws -> Fixture {
        let directory = try TestSupport.makeTemporaryDirectory()
        let store = TestSupport.makeSettings()
        let usage = TestSupport.makeUsageStore(in: directory)
        let coordinator = SearchCoordinator(providers: [], usageStore: usage, settings: store)
        let controller = LauncherController(coordinator: coordinator, actions: ActionRegistry(), usageStore: usage, settings: store)
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        return Fixture(directory: directory, usage: usage, controller: controller, settings: settings) {
            cleanup()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// 실행하고 표시 수단이 끝 상태가 될 때까지 기다린다
    private func perform(_ tool: ConversionAction, on item: SearchItem, in fixture: Fixture, log: PresenterLog) async {
        log.run { fixture.controller.perform(tool, on: item) }
        await TestSupport.waitUntil("실행 끝") {
            (log.presenters.first?.isDone ?? false) && ConversionRunner.runningTasks.isEmpty
        }
    }

    @Test func failureAfterSheetClosedLauncherIsShownOnceInHUD() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let file = try RunnerTestSupport.touch("clip.txt", in: fixture.directory)
        let tool = ScriptedTool(outcome: .fail("ffmpeg 실패"), settings: fixture.settings)
        var prepared = false
        tool.onPrepare = {
            prepared = true
            fixture.controller.hide()   // 시트가 key 를 가져가 검색창이 닫힌 상황
        }
        let log = PresenterLog()
        let item = fixture.item(for: file)
        await perform(tool, on: item, in: fixture, log: log)
        #expect(prepared)
        #expect(log.presenters.count == 1)
        #expect(log.presenters.first?.failureMessages == ["ffmpeg 실패"])
        // 검색창에 같은 오류를 다시 보이지 않고, 실패는 학습하지 않는다
        #expect(fixture.controller.shownErrorMessage == nil)
        #expect(fixture.usage.stats(for: item.id) == nil)
    }

    @Test func successIsShownWithOutputsAndLearned() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let file = try RunnerTestSupport.touch("memo.txt", in: fixture.directory)
        let tool = ScriptedTool(outcome: .succeed, settings: fixture.settings)
        tool.onPrepare = { fixture.controller.hide() }
        let log = PresenterLog()
        let item = fixture.item(for: file)
        await perform(tool, on: item, in: fixture, log: log)
        let output = fixture.directory.appending(path: "memo 결과.txt")
        #expect(log.presenters.first?.events == [.success("완료 · memo 결과.txt", [output])])
        #expect(fixture.controller.shownErrorMessage == nil)
        #expect(fixture.usage.stats(for: item.id) != nil)
    }

    @Test func cancelledSheetShowsNothing() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let file = try RunnerTestSupport.touch("memo.txt", in: fixture.directory)
        let tool = ScriptedTool(outcome: .cancelInPrepare, settings: fixture.settings)
        tool.onPrepare = { fixture.controller.hide() }
        let log = PresenterLog()
        await perform(tool, on: fixture.item(for: file), in: fixture, log: log)
        #expect(log.presenters.first?.events == [.dismissed])
        #expect(fixture.controller.shownErrorMessage == nil)
    }

    /// HUD 로 취소했는데 진행 중이던 항목이 끝까지 처리됐으면 검색창 경로에서도 '완료' 가 아니라 "취소됨 · 1개는 이미 처리됨" 으로 보인다 (F-runner-2)
    @Test func cancelAfterItemFinishedShowsProcessedResult() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let file = try RunnerTestSupport.touch("memo.txt", in: fixture.directory)
        let tool = PausingTool(settings: fixture.settings)
        let log = PresenterLog()
        let item = fixture.item(for: file)
        log.run { fixture.controller.perform(tool, on: item) }
        await TestSupport.waitUntil("convert 에서 멈춤") { tool.isPaused }
        let presenter = try #require(log.presenters.first)
        presenter.onCancel?()
        tool.release()
        await TestSupport.waitUntil("실행 끝") { presenter.isDone && ConversionRunner.runningTasks.isEmpty }
        #expect(presenter.events == [.cancelled("취소됨 · 1개는 이미 처리됨", [file])])
        // 취소로 끝났다: 검색창에 오류를 보이지 않고, 학습하지 않는다
        #expect(fixture.controller.shownErrorMessage == nil)
        #expect(fixture.usage.stats(for: item.id) == nil)
    }

    /// 검색창에서 ↩ 로 시트 도구('크기 지정…')를 실행하면 시트가 키 입력을 가져가고(검색창이 받은 ↩ 는 다른 앱의 키가 아니다),
    /// 값 입력 → ↩ 로 끝난다 (F-runner-1). 시트 UI 는 띄우지 않는다: 미리 넣은 답 경로가 실행 경로의 키 판정을 남긴다.
    @Test(.isolatedToolSheets) func sheetToolRunFromSearchFieldTakesKeyAndFinishes() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let png = try SampleFiles.makePNG(in: fixture.directory)
        let tool = ImageResizeTool(longEdge: nil, settings: fixture.settings)
        ToolInputSheet.scriptedAnswers = [["size": "320px"]]   // 시트에 320px 을 치고 ↩
        let log = PresenterLog()
        let item = fixture.item(for: png)
        // 검색창의 ↩: 세션의 마지막 keyDown 은 방금 친 이 ↩ 다 (사용자의 실제 키 입력과 상관없게 시각을 정해 둔다).
        // LauncherPanel 이 그 keyDown 을 받아 남긴 뒤 (field editor insertNewline → .submit →) perform 에 닿는다.
        let pressedAt = ProcessInfo.processInfo.systemUptime
        ToolInputSheet.scriptBox?.secondsSinceSessionKeyDown = { ProcessInfo.processInfo.systemUptime - pressedAt }
        let returnKey = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))
        OwnKeyInput.note(returnKey)
        await perform(tool, on: item, in: fixture, log: log)
        #expect(ToolInputSheet.scriptBox?.keyDecisions == [true], "시트가 키 입력을 가져간다 (클릭을 기다리지 않는다)")
        #expect(ToolInputSheet.scriptedAnswers.isEmpty)
        let output = fixture.directory.appending(path: "photo 320.png")
        #expect(log.presenters.first?.events == [.success("완료 · photo 320.png", [output])])
        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(fixture.usage.stats(for: item.id) != nil)
    }

    /// 진행을 알리지 않는 보통 액션(열기 등)은 지금처럼 검색창 경로로 돈다 (HUD 없음)
    @Test func plainActionsDoNotUseTheHUD() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let action = RecordingItemAction()
        let log = PresenterLog()
        log.run { fixture.controller.perform(action, on: TestSupport.fileItem("x.txt")) }
        await TestSupport.waitUntil("액션 실행") { action.performed == 1 }
        #expect(log.presenters.isEmpty)
    }
}

/// 실행 횟수만 세는 보통 액션
@MainActor
private final class RecordingItemAction: ItemAction {
    let id = "test.recording"
    let title = "기록"
    let symbol = "pencil"
    let shortcutHint: String? = nil
    private(set) var performed = 0

    func canHandle(_ item: SearchItem) -> Bool { true }

    func perform(_ item: SearchItem) async throws {
        performed += 1
    }
}
