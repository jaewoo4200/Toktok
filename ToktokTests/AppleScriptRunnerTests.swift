import Foundation
import Testing
@testable import Toktok

/// 휴지통 비우기·다크 모드·터미널 명령의 AppleScript 가 메인 스레드 밖 osascript 로, 제한 시간을 두고 돈다 (leftovers-7).
/// 스크립트 본문은 프로세스 인자가 아니라 표준 입력으로 넘긴다 (`ps` 에 터미널 명령이 드러나지 않게).
/// 다른 앱을 제어하는 스크립트는 가짜 실행기로만 돌리고, 실제 osascript 는 앱에 아무 이벤트도 보내지 않는 스크립트로만 돌린다.
@Suite("AppleScriptRunner")
struct AppleScriptRunnerTests {
    /// 받은 스크립트·제한 시간을 기록하고 정해 둔 결과를 돌려주는 실행기
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [(String, TimeInterval)] = []
        var recorded: [(String, TimeInterval)] { lock.withLock { calls } }
        func record(_ source: String, _ timeout: TimeInterval) { lock.withLock { calls.append((source, timeout)) } }
    }

    /// 메인 액터에서만 바꾸는 진행 표시: osascript 가 도는 동안 메인 액터가 몇 번 일했는지 센다
    @MainActor
    private final class MainActorProgress {
        var ticks = 0
        var finished = false
    }

    private func runner(_ recorder: Recorder, returning output: FinderAutomation.RunOutput) -> FinderAutomation.Runner {
        { source, timeout in
            recorder.record(source, timeout)
            return output
        }
    }

    private func output(exit: Int32 = 0, stderr: String = "", timedOut: Bool = false) -> FinderAutomation.RunOutput {
        FinderAutomation.RunOutput(exitCode: exit, stdout: "", stderr: stderr, timedOut: timedOut)
    }

    /// 파이프 버퍼(64KB)보다 긴 주석 한 줄. 표준 입력 쓰기가 자식이 읽기를 기다리며 막히지 않는지 본다.
    private static let largePadding = "-- " + String(repeating: "x", count: 300_000)

    @Test func successPassesSourceAndTimeoutToTheRunner() async throws {
        let recorder = Recorder()
        try await AppleScriptRunner.run("tell app \"X\" to beep", controlling: "X", timeout: 7, runner: runner(recorder, returning: output()))
        #expect(recorder.recorded.count == 1)
        #expect(recorder.recorded.first?.0 == "tell app \"X\" to beep")
        #expect(recorder.recorded.first?.1 == 7)
    }

    @Test(arguments: ["6:12: execution error: 권한 없음 (-1743)", "1:2: execution error: 동의 필요 (-1744)"])
    func automationDenialExplainsWhereToAllow(stderr: String) async {
        await #expect(throws: SystemControl.Failure.self) {
            try await AppleScriptRunner.run("x", controlling: "Finder", runner: runner(Recorder(), returning: output(exit: 1, stderr: stderr)))
        }
        let message = AppleScriptRunner.failureMessage(for: .notAuthorized, appName: "Finder", timeout: 30)
        #expect(message?.contains("자동화") == true)
        #expect(message?.contains("Finder") == true)
    }

    @Test func messagesForEachOutcome() {
        #expect(AppleScriptRunner.failureMessage(for: .output("ok"), appName: "Finder", timeout: 30) == nil)
        #expect(AppleScriptRunner.failureMessage(for: .timedOut, appName: "System Events", timeout: 15)
            == "System Events 이(가) 15초 안에 답하지 않았습니다. 처음 쓰는 것이면 권한 창에서 허용한 뒤 다시 실행하세요")
        #expect(AppleScriptRunner.failureMessage(for: .failed("앱이 없습니다"), appName: "iTerm", timeout: 30) == "iTerm 실행 실패: 앱이 없습니다")
    }

    @Test func timeoutAndFailureAreThrownWithTheMessage() async {
        do {
            try await AppleScriptRunner.run("x", controlling: "Finder", timeout: 2, runner: runner(Recorder(), returning: output(timedOut: true)))
            Issue.record("시간 초과가 오류가 아님")
        } catch {
            #expect(error.localizedDescription.contains("2초 안에 답하지 않았습니다"))
        }
        do {
            try await AppleScriptRunner.run("x", controlling: "Finder", runner: runner(Recorder(), returning: output(exit: 1, stderr: "3:4: execution error: 망가짐 (-2700)")))
            Issue.record("실패가 오류가 아님")
        } catch {
            #expect(error.localizedDescription == "Finder 실행 실패: 망가짐 (-2700)")
        }
    }

    // MARK: - 제품 제한 시간 (기록만 하는 실행기: Finder·System Events 에 이벤트를 보내지 않는다)

    /// 휴지통 비우기: Finder 의 `empty trash` 를 2분 제한으로 (항목이 많으면 Finder 가 다 비운 뒤에 답한다)
    @MainActor
    @Test func emptyTrashAsksFinderWithATwoMinuteLimit() async throws {
        let recorder = Recorder()
        try await SystemControl.emptyTrash(runner: runner(recorder, returning: output()))
        let calls = recorder.recorded
        #expect(calls.count == 1)
        #expect(calls.first?.0 == #"tell application id "com.apple.finder" to empty trash"#)
        #expect(calls.first?.1 == 120)
        #expect(SystemControl.emptyTrashTimeout == 120)
    }

    /// 다크 모드 전환: System Events 의 appearance preferences 를 15초 제한으로
    @MainActor
    @Test func darkModeAsksSystemEventsWithAFifteenSecondLimit() async throws {
        let recorder = Recorder()
        try await SystemControl.toggleDarkMode(runner: runner(recorder, returning: output()))
        let calls = recorder.recorded
        #expect(calls.count == 1)
        #expect(calls.first?.0
            == #"tell application id "com.apple.systemevents" to tell appearance preferences to set dark mode to not dark mode"#)
        #expect(calls.first?.1 == 15)
        #expect(SystemControl.darkModeTimeout == 15)
    }

    /// 터미널 앱에 명령 넘기기(`runAppleScript`)는 제한 시간을 따로 주지 않으므로 기본 30초로 돈다
    @Test func terminalCommandsUseTheThirtySecondDefault() async throws {
        let recorder = Recorder()
        try await AppleScriptRunner.run("return 1", controlling: "Terminal", runner: runner(recorder, returning: output()))
        #expect(recorder.recorded.first?.1 == 30)
        #expect(AppleScriptRunner.defaultTimeout == 30)
    }

    // MARK: - 본문은 표준 입력으로

    /// osascript 인자에 스크립트 본문이 없다 (`-` 하나뿐): `ps` 로 보아도 터미널 명령이 드러나지 않는다
    @Test func osascriptArgumentsDoNotCarryTheScript() {
        let source = #"tell application id "com.apple.Terminal" to do script "export TOKEN=toktok-test-secret""#
        let invocation = FinderAutomation.osascriptInvocation(for: source)
        #expect(invocation.arguments == ["-"])
        #expect(!invocation.arguments.contains { $0.contains("toktok-test-secret") || $0.contains(source) })
        #expect(invocation.standardInput == Data(source.utf8))
    }

    /// 실제 osascript (`FinderAutomation.runOsascript`): 표준 입력으로만 넘긴 본문이 돌아 표식을 돌려준다. 큰 본문도 막히지 않는다.
    @Test func realOsascriptReadsTheScriptFromStandardInput() async {
        let marker = "toktok-stdin-\(UUID().uuidString)"
        let small = await FinderAutomation.runOsascript("return \"\(marker) 한글\"", timeout: 10)
        #expect(small.exitCode == 0, "\(small.stderr)")
        #expect(small.stdout == "\(marker) 한글\n")

        let large = await FinderAutomation.runOsascript(Self.largePadding + "\nreturn \"\(marker)-large\"", timeout: 10)
        #expect(!large.timedOut)
        #expect(large.exitCode == 0, "\(large.stderr)")
        #expect(large.stdout == "\(marker)-large\n")
    }

    /// 실제 osascript (`UserAppleScriptRunner`): 표준 입력으로 넘긴 본문이 돌아 오류 문구에 표식이 담긴다. 큰 본문도 끝난다.
    @Test func userAppleScriptReadsTheScriptFromStandardInput() async throws {
        let marker = "toktok-user-\(UUID().uuidString)"
        do {
            try await UserAppleScriptRunner.run("error \"\(marker)\" number 7", timeout: .seconds(10))
            Issue.record("error 문이 오류가 아님")
        } catch {
            #expect(error.localizedDescription.contains(marker), "\(error.localizedDescription)")
        }
        try await UserAppleScriptRunner.run(Self.largePadding + "\nreturn 1", timeout: .seconds(10))
    }

    // MARK: - 메인 스레드 밖, 제한 시간

    /// 실제 osascript: 도는 동안 메인 액터가 계속 일하고, 제한 시간이 지나면 프로세스를 끝낸다 (다른 앱에 이벤트를 보내지 않는 스크립트)
    @MainActor
    @Test func realOsascriptRunsOffTheMainThreadAndTimesOut() async throws {
        try await AppleScriptRunner.run("return 1", controlling: "테스트", timeout: 10)

        // delay 1 이 도는 동안 메인 액터에서 숫자를 올린다. osascript 를 메인 스레드에서 기다리면 끝날 때까지 한두 번밖에 못 올린다.
        let progress = MainActorProgress()
        let run = Task { @MainActor in
            defer { progress.finished = true }
            try await AppleScriptRunner.run("delay 1", controlling: "테스트", timeout: 10)
        }
        let deadline = ContinuousClock.now + .seconds(15)
        while !progress.finished, ContinuousClock.now < deadline {
            progress.ticks += 1
            try await Task.sleep(for: .milliseconds(10))
        }
        try await run.value
        let ticks = progress.ticks
        #expect(ticks >= 10, "delay 1 이 도는 동안 메인 액터가 \(ticks)번만 일했다")

        let started = Date()
        do {
            try await AppleScriptRunner.run("delay 5", controlling: "테스트", timeout: 0.3)
            Issue.record("delay 5 가 0.3초 제한에 걸리지 않음")
        } catch {
            #expect(error.localizedDescription.contains("답하지 않았습니다"))
        }
        #expect(Date().timeIntervalSince(started) < 4, "제한 시간에 프로세스를 끝낸다")
        do {
            try await AppleScriptRunner.run(#"error "nope" number -1743"#, controlling: "Finder", timeout: 10)
            Issue.record("-1743 이 오류가 아님")
        } catch {
            #expect(error.localizedDescription.hasPrefix("자동화 권한이 필요합니다"))
        }
    }
}
