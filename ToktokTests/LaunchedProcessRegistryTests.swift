import Foundation
import Testing
@testable import Toktok

/// `WorkflowScriptRunner.launch` 로 띄운 프로세스(워크플로 스크립트·osascript·사용자 AppleScript)는 등록부에 올라 있다가
/// 앱 종료 때 후손까지 끝난다 (리뷰 G V1: 제한 시간 타이머는 앱과 함께 사라지므로 멈춘 스크립트가 고아로 남았다).
/// 테스트마다 따로 만든 등록부를 쓴다 (`WorkflowScriptRunner.$processRegistry`): 다른 테스트의 프로세스를 건드리지 않는다.
@Suite("LaunchedProcessRegistry", .serialized)
struct LaunchedProcessRegistryTests {
    /// 표식 숫자가 든 명령줄로 다른 프로세스와 구별한다
    private let marker = String(Int.random(in: 70_000...79_999))

    private func pgrep(_ pattern: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", pattern]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private func waitUntil(_ limit: Duration = .seconds(10), _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func launch(_ script: String, in registry: LaunchedProcessRegistry) -> Task<ScriptRunResult, Error> {
        Task {
            try await WorkflowScriptRunner.$processRegistry.withValue(registry) {
                try await WorkflowScriptRunner.launch(
                    executable: "/bin/bash", arguments: ["-c", script],
                    currentDirectory: FileManager.default.temporaryDirectory, environment: [:], timeout: 120
                )
            }
        }
    }

    @Test func finishedProcessLeavesTheRegistry() async throws {
        let registry = LaunchedProcessRegistry()
        let result = try await launch("echo ok", in: registry).value
        #expect(result.stdout == "ok\n")
        #expect(registry.count == 0)
    }

    /// 제한 시간(120초)이 남아 있어도 앱 종료 때 끝낸다: launch 는 곧 돌아오고 프로세스는 남지 않는다
    @Test func terminateAllEndsRunningScriptsBeforeTheirTimeout() async throws {
        let registry = LaunchedProcessRegistry()
        let pattern = "sleep \(marker)1"
        let run = launch("sleep \(marker)1", in: registry)
        #expect(try await waitUntil { registry.count == 1 && pgrep(pattern) }, "띄운 프로세스가 등록부에 오른다")

        let started = ContinuousClock.now
        registry.terminateAll()
        let result = try await run.value
        #expect(ContinuousClock.now - started < .seconds(5), "제한 시간을 기다리지 않는다")
        #expect(result.exitCode != 0)
        #expect(registry.count == 0)
        #expect(try await waitUntil { !pgrep(pattern) }, "고아로 남지 않는다")
    }

    /// SIGTERM 을 무시하는 셸과 그 뒤에 남은 자식도 끝낸다 (후손은 직계보다 먼저 모은다)
    @Test func terminateAllEndsDescendantsAndTermIgnoringParents() async throws {
        let registry = LaunchedProcessRegistry()
        let pattern = "sleep \(marker)2"
        defer {
            let cleanup = Process()
            cleanup.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            cleanup.arguments = ["-KILL", "-f", pattern]
            try? cleanup.run()
            cleanup.waitUntilExit()
        }
        let run = launch("trap '' TERM; sleep \(marker)2 & wait", in: registry)
        #expect(try await waitUntil { registry.count == 1 && pgrep(pattern) })

        registry.terminateAll(grace: 0.3)
        _ = try await run.value
        #expect(try await waitUntil { !pgrep(pattern) }, "자식까지 끝난다")
        #expect(registry.count == 0)
    }

    /// 앱의 종료 경로는 앱 전체 등록부를 쓴다 (테스트 등록부와 섞이지 않는다)
    @Test func appTerminationUsesTheSharedRegistry() async throws {
        let registry = LaunchedProcessRegistry()
        let run = launch("sleep \(marker)3", in: registry)
        #expect(try await waitUntil { registry.count == 1 })
        #expect(WorkflowScriptRunner.processRegistry === LaunchedProcessRegistry.shared, "작업 밖의 기본값")
        registry.terminateAll()
        _ = try await run.value
    }
}
