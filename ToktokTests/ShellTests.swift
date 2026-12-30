import Foundation
import Testing
@testable import Toktok

/// Shell 이 띄운 외부 프로세스의 정리 (SEC-B-3, SEC-A-6): 취소·시간 초과·앱 종료 때 자식이 고아로 남지 않는다.
/// 프로세스 등록부는 테스트마다 따로 묶는다 (Shell.$registry): 동시에 도는 다른 스위트의 ffmpeg 등을 끝내지 않게.
/// 실험 대상은 /bin/sleep 같은 무해한 명령만 쓴다.
@Suite("Shell 프로세스 정리", .serialized)
struct ShellTests {
    private static let sleep = URL(fileURLWithPath: "/bin/sleep")
    private static let sh = URL(fileURLWithPath: "/bin/sh")
    /// SIGTERM 을 무시하는 프로세스 (무시 설정은 exec 뒤에도 유지된다)
    private static let ignoresTerm = ["-c", "trap '' TERM; exec /bin/sleep 30"]

    /// 프로세스가 완전히 사라졌는지 (좀비도 아님)
    private static func isGone(_ pid: Int32) -> Bool {
        kill(pid, 0) == -1 && errno == ESRCH
    }

    /// 등록부에 PID 가 오를 때까지 기다린다
    private static func waitForPID(in registry: ShellProcessRegistry, timeout: Duration = .seconds(3)) async -> Int32? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let pid = registry.processIdentifiers.first { return pid }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private static func waitUntilGone(_ pid: Int32, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if isGone(pid) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return isGone(pid)
    }

    /// 프로세스 이름 (`proc_name`). 없거나 읽지 못하면 nil.
    private static func processName(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// `ignoresTerm` 의 sh 가 TERM 무시를 걸고 `exec /bin/sleep` 까지 마쳤는지: 프로세스 이름이 sleep 으로 바뀔 때까지 기다린다.
    /// trap 은 exec 앞에서 실행되고 무시 설정은 exec 뒤에도 남으므로, 이름이 바뀌었으면 TERM 을 무시하는 상태다.
    private static func waitUntilExecutedSleep(_ pid: Int32, timeout: Duration = .seconds(5)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if processName(pid) == "sleep" { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return processName(pid) == "sleep"
    }

    @Test func cancellingTheTaskKillsTheChild() async throws {
        let registry = ShellProcessRegistry()
        let task = Task {
            try await Shell.$registry.withValue(registry) {
                try await Shell.run(Self.sleep, ["30"])
            }
        }
        let pid = try #require(await Self.waitForPID(in: registry))
        #expect(!Self.isGone(pid))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await Self.waitUntilGone(pid, timeout: .seconds(2)))
        #expect(registry.isEmpty)
    }

    @Test func terminateAllEndsRegisteredChildrenSynchronously() async throws {
        let registry = ShellProcessRegistry()
        let task = Task {
            try await Shell.$registry.withValue(registry) {
                try await Shell.run(Self.sleep, ["30"])
            }
        }
        let pid = try #require(await Self.waitForPID(in: registry))
        let started = ContinuousClock.now
        registry.terminateAll()
        #expect(ContinuousClock.now - started < .seconds(1))
        #expect(registry.isEmpty)
        #expect(await Self.waitUntilGone(pid, timeout: .seconds(2)))
        // 시그널로 끝난 프로세스: Shell.run 은 그 종료 코드를 돌려준다 (호출자가 check 로 오류 처리)
        let result = try await task.value
        #expect(result.status != 0)
    }

    @Test func terminateAllEscalatesToKillWhenTermIsIgnored() async throws {
        let registry = ShellProcessRegistry()
        let task = Task {
            try await Shell.$registry.withValue(registry) {
                try await Shell.run(Self.sh, Self.ignoresTerm)
            }
        }
        let pid = try #require(await Self.waitForPID(in: registry))
        // sh 가 trap 을 걸고 exec 할 때까지 (고정 시간이 아니라 프로세스가 sleep 으로 바뀐 것을 본다)
        #expect(await Self.waitUntilExecutedSleep(pid))
        let started = ContinuousClock.now
        registry.terminateAll(grace: 0.3)
        #expect(ContinuousClock.now - started < .seconds(1))
        #expect(await Self.waitUntilGone(pid, timeout: .seconds(2)))
        _ = try? await task.value
    }

    /// `sandbox-exec` 를 거쳐 띄운 도구의 오류에는 진짜 도구 이름을 적는다
    @Test func errorsNameTheRealTool() async throws {
        let late = await #expect(throws: ActionError.self) { try await Shell.run(URL(fileURLWithPath: "/bin/sleep"), ["5"], timeout: .milliseconds(200), tool: "rhwp") }
        #expect(late?.localizedDescription.hasPrefix("rhwp ") == true)
        let missing = await #expect(throws: ActionError.self) { try await Shell.run(URL(fileURLWithPath: "/없는/도구"), [], tool: "rhwp") }
        #expect(missing?.localizedDescription.hasPrefix("rhwp ") == true)
    }

    @Test func finishedProcessLeavesTheRegistry() async throws {
        let registry = ShellProcessRegistry()
        let result = try await Shell.$registry.withValue(registry) {
            try await Shell.run(URL(fileURLWithPath: "/usr/bin/true"), [])
        }
        #expect(result.status == 0)
        #expect(registry.isEmpty)
    }

    /// SIGTERM 을 무시하는 도구도 시간 초과가 멈추지 않는다: killDelay(2초) 뒤 SIGKILL
    @Test func timeoutEscalatesToKillWhenTermIsIgnored() async throws {
        let registry = ShellProcessRegistry()
        let started = ContinuousClock.now
        let task = Task {
            try await Shell.$registry.withValue(registry) {
                try await Shell.run(Self.sh, Self.ignoresTerm, timeout: .milliseconds(500))
            }
        }
        let pid = try #require(await Self.waitForPID(in: registry))
        let error = await #expect(throws: ActionError.self) { _ = try await task.value }
        #expect(error?.localizedDescription.contains("응답하지 않아") == true)
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(await Self.waitUntilGone(pid, timeout: .seconds(1)))
        #expect(registry.isEmpty)
    }

    @Test func cancelEscalatesToKillWhenTermIsIgnored() async throws {
        let registry = ShellProcessRegistry()
        let task = Task {
            try await Shell.$registry.withValue(registry) {
                try await Shell.run(Self.sh, Self.ignoresTerm)
            }
        }
        let pid = try #require(await Self.waitForPID(in: registry))
        // sh 가 trap 을 걸고 exec 할 때까지
        #expect(await Self.waitUntilExecutedSleep(pid))
        let started = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(ContinuousClock.now - started < .seconds(4))
        #expect(await Self.waitUntilGone(pid, timeout: .seconds(1)))
    }
}
