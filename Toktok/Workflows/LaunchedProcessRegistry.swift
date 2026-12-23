import Foundation

/// `WorkflowScriptRunner.launch` 로 띄워 아직 끝나지 않은 프로세스 (워크플로 스크립트, Finder·시스템 명령·터미널 osascript,
/// 사용자 AppleScript). 앱이 끝날 때 `terminateAll` 로 후손까지 끝낸다 (리뷰 G V1):
/// 제한 시간 타이머는 앱과 함께 사라지므로, 그러지 않으면 멈춘 스크립트가 launchd 밑의 고아로 남는다.
/// `Shell` 의 등록부(`ShellProcessRegistry`)와 같은 규칙이지만, launch 처럼 그룹을 벗어난 후손도 pid 로 찾아 끝낸다.
final class LaunchedProcessRegistry: @unchecked Sendable {
    static let shared = LaunchedProcessRegistry()

    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]

    init() {}

    /// 실행 중일 때만 올린다: 곧바로 끝나 종료 처리(remove)가 먼저 돌았으면 isRunning 이 이미 거짓이라 남지 않는다.
    func add(_ process: Process) {
        lock.withLock {
            if process.isRunning { processes[ObjectIdentifier(process)] = process }
        }
    }

    func remove(_ process: Process) {
        lock.withLock { processes[ObjectIdentifier(process)] = nil }
    }

    /// 올라 있는 프로세스 수 (테스트용)
    var count: Int {
        lock.withLock { processes.count }
    }

    /// 올라 있는 프로세스와 그 후손에 SIGTERM, `grace` 안에 안 끝나면 SIGKILL. 앱 종료 때 메인 스레드에서 동기로 부른다.
    /// 후손은 직계를 끝내기 **전에** 모은다 (부모가 먼저 죽으면 손자는 launchd 로 넘어가 더는 찾을 수 없다).
    func terminateAll(grace: TimeInterval = 0.5) {
        let targets = lock.withLock { Array(processes.values) }.filter(\.isRunning)
        defer { lock.withLock { for process in targets { processes[ObjectIdentifier(process)] = nil } } }
        guard !targets.isEmpty else { return }
        let descendants = targets.flatMap { WorkflowScriptRunner.descendantPIDs(of: $0.processIdentifier) }
        for process in targets { process.terminate() }
        for pid in descendants { _ = kill(pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline, targets.contains(where: \.isRunning) || descendants.contains(where: { kill($0, 0) == 0 }) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        for process in targets where process.isRunning && process.processIdentifier > 0 {
            _ = kill(process.processIdentifier, SIGKILL)
        }
        for pid in descendants where kill(pid, 0) == 0 {
            _ = kill(pid, SIGKILL)
        }
    }
}
