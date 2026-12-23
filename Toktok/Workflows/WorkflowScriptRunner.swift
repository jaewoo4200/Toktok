import Foundation
import ToktokCore

/// 스크립트 실행 결과
struct ScriptRunResult: Sendable {
    var stdout: String
    var stderr: String
    var exitCode: Int32
    var timedOut: Bool
    var duration: TimeInterval

    var succeeded: Bool { exitCode == 0 && !timedOut }

    /// stderr 의 첫 줄 (오류 표시용)
    var firstErrorLine: String {
        stderr.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }
}

enum ScriptRunError: LocalizedError {
    case interpreterMissing(String)
    case scriptFileMissing(String)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .interpreterMissing(let name): return "\(name) 이(가) 이 Mac 에 없습니다"
        case .scriptFileMissing(let path): return "스크립트 파일이 없습니다: \(path)"
        case .launchFailed(let reason): return "스크립트를 실행하지 못했습니다: \(reason)"
        }
    }
}

/// Alfred 스크립트를 Process 로 돌린다. 워크플로 폴더를 cwd 로, Alfred 와 같은 환경 변수를 넣고, 출력은 UTF-8 로 읽는다.
///
/// - `{query}` 모드: 본문의 `{query}` 를 이스케이프해서 치환한 뒤 임시 파일로 저장해 인터프리터에 넘긴다.
/// - `argv` 모드: 본문을 그대로 임시 파일로 저장하고 인자를 argv 로 넘긴다 (bash `$1`, python `sys.argv[1]`, osascript `on run argv`).
/// - 외부 스크립트(type 8): 워크플로 폴더의 파일을 직접 실행한다. 실행 권한이 없으면 확장자로 인터프리터를 고른다.
/// - 제한 시간이 지나면 직계 프로세스와 그 후손 전부에 SIGTERM, 1초 뒤에도 살아 있으면 SIGKILL. Task 가 취소돼도 같다.
/// - 직계가 끝났는데 `cmd &` 로 남긴 손자가 출력 파이프를 쥐고 있어도 잠깐(`pipeDrainGrace`)만 기다리고 돌려준다.
enum WorkflowScriptRunner {
    /// Alfred 가 Python 타입에 쓰던 /usr/bin/python 은 macOS 12.3 부터 없다. python3 로 대신한다.
    private static let interpreters: [AlfredScriptType: [String]] = [
        .bash: ["/bin/bash"],
        .zsh: ["/bin/zsh"],
        .php: ["/usr/bin/php", "/opt/homebrew/bin/php", "/usr/local/bin/php"],
        .ruby: ["/usr/bin/ruby", "/opt/homebrew/bin/ruby", "/usr/local/bin/ruby"],
        .python: ["/usr/bin/python", "/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"],
        .perl: ["/usr/bin/perl"],
        .appleScript: ["/usr/bin/osascript"],
        .javaScript: ["/usr/bin/osascript"],
    ]

    private static let fileExtensions: [AlfredScriptType: String] = [
        .bash: "sh", .zsh: "zsh", .php: "php", .ruby: "rb", .python: "py", .perl: "pl", .appleScript: "applescript", .javaScript: "js",
    ]

    /// 스크립트 프로세스에 주는 PATH. Alfred 처럼 로그인 셸의 PATH 를 쓰지 않고 표준 경로만 준다 (여기에 Homebrew 를 더했다).
    static let searchPath = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    /// `launch` 로 띄운 프로세스를 올리는 등록부. 기본은 앱 전체(`LaunchedProcessRegistry.shared`, 앱 종료 때 `terminateAll`).
    /// 테스트는 작업에 따로 묶어 다른 테스트의 프로세스를 건드리지 않는다.
    @TaskLocal static var processRegistry: LaunchedProcessRegistry = .shared

    /// 앱 종료 때: `launch` 로 띄워 아직 도는 프로세스와 그 후손을 끝낸다 (리뷰 G V1)
    static func terminateAll() {
        LaunchedProcessRegistry.shared.terminateAll()
    }

    /// argv 로 넘길 값들 (workflows-23). 배열 인자는 원소마다 하나씩, "빈 인자를 nil 로"(`treatsEmptyQueryAsNil`)면 빈 인자일 때 아무것도 넘기지 않는다.
    /// 배열이 아니면 `{query}` 와 같은 문자열 하나 (빈 문자열도 하나로 넘긴다, 지금까지와 같다).
    static func argv(for arg: [String], treatsEmptyAsNil: Bool) -> [String] {
        if arg.count > 1 { return arg }
        let single = arg.first ?? ""
        if treatsEmptyAsNil, single.isEmpty { return [] }
        return [single]
    }

    /// 워크플로 스크립트를 돌린다.
    /// - Parameters:
    ///   - query: 인자 (빈 문자열 가능). `{query}` 모드의 치환 값.
    ///   - argv: argv 모드·외부 스크립트에 넘길 값들 (`argv(for:treatsEmptyAsNil:)`). nil 이면 `[query]`.
    ///   - environment: alfred_* 변수와 워크플로 변수 (PATH/HOME 은 여기서 채운다)
    static func run(
        _ script: AlfredScript,
        query: String,
        argv: [String]? = nil,
        workflowFolder: URL,
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> ScriptRunResult {
        let argvValues = argv ?? [query]
        let fm = FileManager.default
        var executable: String
        var arguments: [String] = []
        var temporaryFile: URL?

        switch script.type {
        case .external:
            let path = script.file.hasPrefix("/") ? script.file : workflowFolder.appendingPathComponent(script.file).path
            guard fm.fileExists(atPath: path) else { throw ScriptRunError.scriptFileMissing(script.file) }
            if fm.isExecutableFile(atPath: path) {
                executable = path
            } else {
                executable = try interpreter(forExtension: URL(fileURLWithPath: path).pathExtension)
                arguments = [path]
            }
            // 외부 스크립트는 {query} 모드라도 치환할 본문이 없으니 argv 로 넘긴다
            arguments.append(contentsOf: argvValues)
        default:
            executable = try interpreter(for: script.type)
            if script.type == .javaScript { arguments += ["-l", "JavaScript"] }
            let body: String
            if script.argumentMode == .query {
                body = AlfredTemplate.substitute(script.text, query: query, queryTransform: { script.escaping.escape($0) })
            } else {
                body = script.text
            }
            let file = fm.temporaryDirectory.appendingPathComponent("toktok-workflow-\(UUID().uuidString).\(fileExtensions[script.type] ?? "txt")")
            try body.write(to: file, atomically: true, encoding: .utf8)
            temporaryFile = file
            arguments.append(file.path)
            if script.argumentMode == .argv { arguments.append(contentsOf: argvValues) }
        }
        defer { if let temporaryFile { try? fm.removeItem(at: temporaryFile) } }

        return try await launch(executable: executable, arguments: arguments, currentDirectory: workflowFolder, environment: environment, timeout: timeout)
    }

    /// Run NSAppleScript 액션: `on alfred_script(q) … end alfred_script` 핸들러를 호출하는 줄을 붙여 osascript 로 돌린다.
    /// 핸들러가 없으면 (일반 스크립트) 본문만 돌린다.
    static func runAppleScript(
        _ source: String,
        query: String,
        workflowFolder: URL,
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> ScriptRunResult {
        let fm = FileManager.default
        var body = source
        if source.range(of: "on alfred_script", options: .caseInsensitive) != nil {
            let literal = query.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            body += "\n\nalfred_script(\"\(literal)\")\n"
        }
        let file = fm.temporaryDirectory.appendingPathComponent("toktok-workflow-\(UUID().uuidString).applescript")
        try body.write(to: file, atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: file) }
        return try await launch(executable: "/usr/bin/osascript", arguments: [file.path], currentDirectory: workflowFolder, environment: environment, timeout: timeout)
    }

    // MARK: - 인터프리터

    static func interpreter(for type: AlfredScriptType) throws -> String {
        let candidates = interpreters[type] ?? []
        guard let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw ScriptRunError.interpreterMissing(type.displayName)
        }
        return found
    }

    private static func interpreter(forExtension ext: String) throws -> String {
        switch ext.lowercased() {
        case "sh", "bash", "": return try interpreter(for: .bash)
        case "zsh": return try interpreter(for: .zsh)
        case "py": return try interpreter(for: .python)
        case "rb": return try interpreter(for: .ruby)
        case "php": return try interpreter(for: .php)
        case "pl": return try interpreter(for: .perl)
        case "js": return try interpreter(for: .javaScript)
        case "scpt", "applescript": return try interpreter(for: .appleScript)
        default: return try interpreter(for: .bash)
        }
    }

    // MARK: - 실행

    /// 직계 프로세스가 끝난 뒤 두 파이프의 EOF 를 기다리는 유예.
    /// 손자가 없으면 EOF 는 종료와 거의 동시에(수 ms 안) 온다. 그보다 늦으면 `cmd &` 처럼 리디렉션 없이 남긴 손자가
    /// 파이프 쓰기 끝을 물려받아 쥐고 있는 것이고, EOF 는 손자가 끝날 때까지 오지 않는다. 그때는 이만큼만 기다리고
    /// 그때까지 읽은 출력으로 결과를 확정한다. 입력이 바뀔 때마다 도는 Script Filter 의 응답이 늦어 보이지 않을 만큼 짧고,
    /// 직계가 끝나기 직전에 쓴 출력이 읽기 핸들러에 닿기에는 넉넉한 값이다.
    private static let pipeDrainGrace: TimeInterval = 0.25

    /// SIGTERM 을 보낸 뒤 SIGKILL 까지 기다리는 시간
    private static let killGrace: TimeInterval = 1

    /// 프로세스를 띄우고 결과를 돌려준다.
    ///
    /// - stdout/stderr 는 `readabilityHandler` 로 비동기로 모은다 (스레드를 막지 않고, 파이프가 차서 멈추지도 않는다).
    /// - 직계 프로세스가 끝나고 두 파이프가 EOF 에 닿으면 곧바로 돌려준다.
    /// - 직계가 끝났는데 `pipeDrainGrace` 안에 EOF 가 안 오면 (손자가 파이프를 쥠) 그때까지 읽은 출력으로 돌려준다.
    ///   정상 종료 뒤의 손자는 죽이지 않는다 (일부러 `daemon &` 로 띄우는 Run Script 가 있다).
    /// - 제한 시간이 지나거나 Task 가 취소되면 직계와 그 후손 전부에 SIGTERM, `killGrace` 뒤 살아 있는 것에 SIGKILL.
    ///   취소된 결과는 호출자가 `Task.isCancelled` 로 버린다.
    /// - `standardInput` 을 주면 띄운 뒤 자식의 표준 입력에 쓰고 닫는다 (`feedStandardInput`: 기다리지 않고, 큰 입력도 막히지 않는다).
    ///   인자로 넘기면 `ps` 에 보이는 스크립트 본문용 (`FinderAutomation.runOsascript`, `UserAppleScriptRunner`). 없으면 지금처럼 /dev/null.
    static func launch(
        executable: String,
        arguments: [String],
        currentDirectory: URL,
        environment: [String: String],
        timeout: TimeInterval,
        standardInput: Data? = nil
    ) async throws -> ScriptRunResult {
        let registry = processRegistry
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        var env = environment
        env["PATH"] = env["PATH"] ?? searchPath
        env["HOME"] = env["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        env["USER"] = env["USER"] ?? NSUserName()
        env["TMPDIR"] = env["TMPDIR"] ?? FileManager.default.temporaryDirectory.path
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["SHELL"] = env["SHELL"] ?? "/bin/zsh"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let inputPipe = standardInput == nil ? nil : Pipe()
        if let inputPipe {
            process.standardInput = inputPipe
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        let state = LaunchState(stdout: stdoutPipe.fileHandleForReading, stderr: stderrPipe.fileHandleForReading)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ScriptRunResult, Error>) in
                state.attach(continuation)
                stdoutPipe.fileHandleForReading.readabilityHandler = { _ in state.readAvailable(.stdout) }
                stderrPipe.fileHandleForReading.readabilityHandler = { _ in state.readAvailable(.stderr) }
                process.terminationHandler = { finished in
                    registry.remove(finished)
                    state.processExited(status: finished.terminationStatus)
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    // 프로세스가 뜨지 않았으니 부모가 쥔 쓰기 끝도 닫는다
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    try? inputPipe?.fileHandleForWriting.close()
                    state.failLaunch(ScriptRunError.launchFailed(error.localizedDescription))
                    return
                }
                // 앱이 끝날 때 함께 끝내도록 올린다 (제한 시간 타이머는 앱과 함께 사라진다)
                registry.add(process)
                // 표준 입력은 띄운 뒤에, 잠금·continuation 밖의 백그라운드 큐에서 쓴다 (자식이 늦게 읽어도 여기서 막히지 않는다)
                if let inputPipe, let standardInput { feedStandardInput(standardInput, into: inputPipe) }
                if state.didLaunch(process) { terminateProcessTree(process) }
                // 확정 뒤에는 상태를 붙잡지 않는다 (제한 시간이 길어도 버퍼가 남지 않게)
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak state] in
                    state?.handleTimeout()
                }
            }
        } onCancel: {
            state.cancel()
        }
    }

    /// 자식의 표준 입력으로 `data` 를 백그라운드 큐에서 쓰고 쓰기 끝을 닫는다 (자식이 EOF 를 받게). 프로세스를 띄운 **뒤에** 부른다.
    /// 쓰기를 기다리지 않으므로 파이프 버퍼(64KB)보다 큰 입력도 호출자를 막지 않는다 (자식이 읽는 만큼 흘러간다).
    /// 자식이 다 읽기 전에 끝나면(제한 시간·취소로 끝낸 때 포함) 쓰기는 앱을 끝내는 SIGPIPE 대신 EPIPE 로 실패하고 그대로 닫는다
    /// (F_SETNOSIGPIPE. 그 결과는 자식의 종료 코드·stderr 로 이미 드러나므로 쓰기 오류는 버린다).
    /// 읽기 끝은 `Process.run()` 이 부모 쪽에서 닫는다 (실측: 띄운 뒤 `fileHandleForReading` 은 이미 닫혀 있다).
    private static func feedStandardInput(_ data: Data, into pipe: Pipe) {
        let handle = pipe.fileHandleForWriting
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global(qos: .userInitiated).async {
            try? handle.write(contentsOf: data)
            try? handle.close()
        }
    }

    // MARK: - 프로세스 트리 정리

    /// 직계 프로세스와 그 후손 전부에 SIGTERM, `killGrace` 뒤에도 살아 있는 것에 SIGKILL.
    /// 후손은 직계를 죽이기 **전에** 모은다. 부모가 먼저 죽으면 손자는 launchd 로 재부모화되어 더는 찾을 수 없다.
    ///
    /// `Process.terminate()` 는 직계의 프로세스 그룹 전체에 SIGTERM 을 보낸다 (실측: 자식의 pgid 는 자기 pid).
    /// 그것만으로는 그룹을 벗어난 후손(`set -m`, setsid/setpgrp)과 SIGTERM 을 무시하는 후손(`trap '' TERM`)이 남으므로
    /// pid 로 모은 후손에게도 따로 보낸다.
    private static func terminateProcessTree(_ process: Process) {
        guard process.isRunning else { return }
        let root = process.processIdentifier
        let descendants = descendantPIDs(of: root)
        // 직계부터: 자식이 먼저 죽으면 bash 가 다음 명령으로 넘어가 출력을 더 쓸 수 있다
        process.terminate()
        for pid in descendants { _ = Darwin.kill(pid, SIGTERM) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + killGrace) {
            if process.isRunning { _ = Darwin.kill(root, SIGKILL) }
            for pid in descendants where Darwin.kill(pid, 0) == 0 {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
    }

    /// pid 의 후손(자식, 손자, …)을 너비 우선으로 모은다
    static func descendantPIDs(of root: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var seen: Set<pid_t> = [root, getpid()]
        var frontier = [root]
        while !frontier.isEmpty {
            var next: [pid_t] = []
            for parent in frontier {
                for child in childPIDs(of: parent) where seen.insert(child).inserted {
                    result.append(child)
                    next.append(child)
                }
            }
            frontier = next
        }
        return result
    }

    private static func childPIDs(of pid: pid_t) -> [pid_t] {
        var capacity = 256
        while true {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let count = Int(proc_listchildpids(pid, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size)))
            guard count > 0 else { return [] }
            // 버퍼가 꽉 찼으면 잘렸을 수 있으니 키워서 다시 묻는다
            if count < capacity || capacity >= 16_384 {
                // 0 이하는 kill 에 넘기면 프로세스 그룹 전체(0)나 모든 프로세스(-1)를 뜻하니 걸러 낸다
                return buffer.prefix(min(count, capacity)).filter { $0 > 0 }
            }
            capacity *= 2
        }
    }

    // MARK: - 실행 상태

    /// 스레드를 넘나드는 상태. 읽기 핸들러(백그라운드 큐), 종료 핸들러, 유예·제한 시간 타이머, 취소 핸들러가 모두 이 잠금을 거친다.
    /// continuation 은 `resumed` 플래그로 정확히 한 번만 재개한다.
    private final class LaunchState: @unchecked Sendable {
        enum Stream { case stdout, stderr }

        /// 재개할 continuation 과 결과. 잠금 밖에서 `deliver` 로 넘긴다.
        struct Outcome {
            var continuation: CheckedContinuation<ScriptRunResult, Error>?
            var result: Result<ScriptRunResult, Error>
        }

        private let lock = NSLock()
        private let stdoutHandle: FileHandle
        private let stderrHandle: FileHandle
        /// 핸들러에서 `fileDescriptor` 를 다시 묻지 않도록 미리 받아 둔다 (닫힌 핸들에 물으면 예외가 난다)
        private let stdoutFD: Int32
        private let stderrFD: Int32
        private let started = Date()

        private var readBuffer = [UInt8](repeating: 0, count: 65_536)
        private var stdoutData = Data()
        private var stderrData = Data()
        private var stdoutEOF = false
        private var stderrEOF = false
        private var exitStatus: Int32?
        private var process: Process?
        private var timedOut = false
        private var cancelled = false
        private var continuation: CheckedContinuation<ScriptRunResult, Error>?
        /// continuation 을 재개했는지. 참이 된 뒤에는 읽기 핸들이 닫혔거나 곧 닫히므로 fd 를 건드리지 않는다.
        private var resumed = false

        init(stdout: FileHandle, stderr: FileHandle) {
            stdoutHandle = stdout
            stderrHandle = stderr
            stdoutFD = stdout.fileDescriptor
            stderrFD = stderr.fileDescriptor
            // 읽기는 잠금 안에서 하므로 읽을 것이 없을 때 막히지 않게 한다 (EAGAIN 으로 돌아온다)
            for fd in [stdoutFD, stderrFD] {
                let flags = fcntl(fd, F_GETFL)
                if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
            }
        }

        func attach(_ continuation: CheckedContinuation<ScriptRunResult, Error>) {
            lock.withLock { self.continuation = continuation }
        }

        /// 프로세스가 떴다. 그 전에 취소됐으면 참을 돌려준다 (호출자가 정리한다).
        func didLaunch(_ process: Process) -> Bool {
            lock.withLock { () -> Bool in
                guard !resumed else { return false }
                self.process = process
                return cancelled
            }
        }

        /// readabilityHandler 에서 부른다. 읽은 만큼 쌓고, EOF 면 핸들러를 뗀다.
        /// 읽기는 잠금 안에서 한다: 확정(`resumed`)과 엇갈려 닫힌 fd(번호가 다른 파일에 재사용됐을 수도 있다)를 읽지 않게.
        func readAvailable(_ stream: Stream) {
            let outcome = lock.withLock { () -> Outcome? in
                guard !resumed else { return nil }
                let fd = stream == .stdout ? stdoutFD : stderrFD
                let count = readBuffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if count > 0 {
                    switch stream {
                    case .stdout: stdoutData.append(contentsOf: readBuffer[0..<count])
                    case .stderr: stderrData.append(contentsOf: readBuffer[0..<count])
                    }
                    return nil
                }
                if count < 0, errno == EINTR || errno == EAGAIN { return nil }
                // 0 은 EOF. 그 밖의 읽기 오류도 더 읽을 수 없으니 EOF 로 친다.
                switch stream {
                case .stdout:
                    stdoutEOF = true
                    stdoutHandle.readabilityHandler = nil
                case .stderr:
                    stderrEOF = true
                    stderrHandle.readabilityHandler = nil
                }
                return completeIfFinishedLocked()
            }
            deliver(outcome)
        }

        /// 직계 프로세스가 끝났다. EOF 까지 왔으면 곧바로, 아니면 `pipeDrainGrace` 뒤에 확정한다.
        func processExited(status: Int32) {
            let outcome = lock.withLock { () -> Outcome? in
                exitStatus = status
                return completeIfFinishedLocked()
            }
            if outcome != nil {
                deliver(outcome)
                return
            }
            // 손자가 파이프를 쥐었을 수 있다. 유예 안에 EOF 가 안 오면 그때까지 읽은 출력으로 확정한다 (손자는 죽이지 않는다).
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + WorkflowScriptRunner.pipeDrainGrace) {
                let outcome = self.lock.withLock { self.finishLocked() }
                self.deliver(outcome)
            }
        }

        /// 제한 시간. 직계가 아직 살아 있을 때만 표시하고 트리를 정리한다. 이미 끝났으면 유예가 처리한다.
        func handleTimeout() {
            let target = lock.withLock { () -> Process? in
                guard !resumed, exitStatus == nil, let process, process.isRunning else { return nil }
                timedOut = true
                return process
            }
            if let target { WorkflowScriptRunner.terminateProcessTree(target) }
        }

        /// Task 취소. 제한 시간과 같은 정리를 한다. 아직 뜨지 않았으면 `didLaunch` 가 알려 준다.
        func cancel() {
            let target = lock.withLock { () -> Process? in
                cancelled = true
                guard !resumed, exitStatus == nil else { return nil }
                return process
            }
            if let target { WorkflowScriptRunner.terminateProcessTree(target) }
        }

        func failLaunch(_ error: Error) {
            let outcome = lock.withLock { () -> Outcome? in
                guard !resumed else { return nil }
                resumed = true
                let continuation = self.continuation
                self.continuation = nil
                return Outcome(continuation: continuation, result: .failure(error))
            }
            deliver(outcome)
        }

        /// 직계가 끝났고 두 파이프가 EOF 면 확정한다 (잠금 안에서 부른다)
        private func completeIfFinishedLocked() -> Outcome? {
            guard exitStatus != nil, stdoutEOF, stderrEOF else { return nil }
            return finishLocked()
        }

        /// 지금까지 읽은 출력으로 확정한다 (잠금 안에서 부른다). 이미 확정했으면 nil.
        private func finishLocked() -> Outcome? {
            guard !resumed else { return nil }
            resumed = true
            let continuation = self.continuation
            self.continuation = nil
            // 종료 핸들러 → 상태 → 프로세스 순환 참조를 끊는다
            process = nil
            let result = ScriptRunResult(
                stdout: String(decoding: stdoutData, as: UTF8.self),
                stderr: String(decoding: stderrData, as: UTF8.self),
                exitCode: exitStatus ?? -1,
                timedOut: timedOut,
                duration: Date().timeIntervalSince(started)
            )
            return Outcome(continuation: continuation, result: .success(result))
        }

        /// 잠금 밖에서: 읽기 핸들러를 떼고 읽기 핸들을 닫은 뒤 continuation 을 재개한다.
        /// `resumed` 가 이미 참이라 이후의 핸들러 호출은 fd 를 건드리지 않는다. 손자가 쓰기 끝을 쥐고 있어도 우리 쪽 fd 는 풀린다.
        private func deliver(_ outcome: Outcome?) {
            guard let outcome else { return }
            for handle in [stdoutHandle, stderrHandle] {
                handle.readabilityHandler = nil
                try? handle.close()
            }
            outcome.continuation?.resume(with: outcome.result)
        }
    }
}
