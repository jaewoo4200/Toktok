import Foundation

/// 외부 실행 파일(ffmpeg, textutil, ditto, zip, cwebp)을 돌리는 도우미.
/// 표준 출력과 오류를 따로따로 동시에 읽어 파이프 버퍼가 차서 멈추는 일이 없게 한다. 작업(Task)이 취소되면 프로세스를 끝낸다
/// (SIGTERM, 그래도 `killDelay` 안에 안 끝나면 SIGKILL). 실행 중인 프로세스는 등록부에 올려 앱이 끝날 때 `terminateAll()` 로 한꺼번에 끝낸다.
enum Shell {
    /// 취소·시간 초과 때 SIGTERM 을 보낸 뒤 SIGKILL 로 올리기까지 기다리는 시간 (SIGTERM 을 무시하는 도구가 시간 초과 자체를 멈추지 않게)
    static let killDelay: TimeInterval = 2

    /// 띄운 프로세스를 올리는 등록부. 기본은 앱 전체(`ShellProcessRegistry.shared`). 테스트는 작업에 따로 묶어 다른 테스트의 프로세스를 건드리지 않는다.
    @TaskLocal static var registry: ShellProcessRegistry = .shared

    /// 앱 전체 등록부의 프로세스를 모두 끝낸다 (앱 종료 때 동기로). SIGTERM 뒤 0.5초 안에 안 끝나면 SIGKILL.
    static func terminateAll() {
        ShellProcessRegistry.shared.terminateAll()
    }

    /// 프로세스를 끝까지 돌리고 종료 코드와 표준 오류를 돌려준다. 표준 출력은 `onStdoutLine` 에 한 줄씩 넘긴다 (백그라운드 스레드에서 불린다).
    /// `environment` 는 기존 환경에 덧붙일 값, `stdoutFile` 을 주면 표준 출력을 그 파일에 그대로 쓴다 (gunzip -c 등. 이때 `onStdoutLine` 은 불리지 않는다).
    /// `timeout` 이 지나면 프로세스를 끝내고 오류를 던진다 (LibreOffice 처럼 가끔 멈추는 도구용).
    /// `tool` 은 오류에 적을 이름. 다른 실행 파일(`sandbox-exec`)을 거쳐 띄울 때 준다.
    static func run(
        _ executable: URL,
        _ args: [String],
        currentDirectory: URL? = nil,
        environment: [String: String] = [:],
        stdoutFile: URL? = nil,
        timeout: Duration? = nil,
        tool: String? = nil,
        onStdoutLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> (status: Int32, stderr: String) {
        let tool = tool ?? executable.lastPathComponent
        guard let timeout else {
            return try await runOnce(executable, args, currentDirectory: currentDirectory, environment: environment, stdoutFile: stdoutFile, tool: tool, onStdoutLine: onStdoutLine)
        }
        return try await withThrowingTaskGroup(of: (status: Int32, stderr: String)?.self) { group in
            group.addTask {
                try await runOnce(executable, args, currentDirectory: currentDirectory, environment: environment, stdoutFile: stdoutFile, tool: tool, onStdoutLine: onStdoutLine)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let result = first else {
                throw ActionError.failed("\(tool) 가 응답하지 않아 멈췄습니다")
            }
            return result
        }
    }

    private static func runOnce(
        _ executable: URL,
        _ args: [String],
        currentDirectory: URL?,
        environment: [String: String],
        stdoutFile: URL?,
        tool: String,
        onStdoutLine: (@Sendable (String) -> Void)?
    ) async throws -> (status: Int32, stderr: String) {
        try Task.checkCancellation()
        let registry = Shell.registry
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        var outputHandle: FileHandle?
        if let stdoutFile {
            FileManager.default.createFile(atPath: stdoutFile.path, contents: nil)
            outputHandle = try FileHandle(forWritingTo: stdoutFile)
        }
        defer { try? outputHandle?.close() }
        let writesToFile = outputHandle != nil
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = outputHandle ?? stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        let control = ProcessControl(process, killDelay: killDelay)

        let result: (status: Int32, stderr: String) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let group = DispatchGroup()
                let collected = ErrorBuffer()
                group.enter()
                process.terminationHandler = { process in
                    registry.remove(process)
                    group.leave()
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: ActionError.failed("\(tool) 를 실행할 수 없습니다: \(error.localizedDescription)"))
                    return
                }
                registry.add(process)
                control.didLaunch()

                // 표준 출력: 줄 단위로 넘긴다 (ffmpeg -progress). 넘길 곳이 없어도 끝까지 읽어 버린다. 파일로 보낼 때는 읽을 것이 없다.
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    if writesToFile {
                        group.leave()
                        return
                    }
                    let handle = stdout.fileHandleForReading
                    var pending = Data()
                    while true {
                        let chunk = handle.availableData
                        if chunk.isEmpty { break }
                        guard let onStdoutLine else { continue }
                        pending.append(chunk)
                        while let newline = pending.firstIndex(of: 0x0A) {
                            let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                            pending.removeSubrange(pending.startIndex...newline)
                            onStdoutLine(line.trimmingCharacters(in: .whitespacesAndNewlines))
                        }
                    }
                    if let onStdoutLine, !pending.isEmpty {
                        onStdoutLine(String(decoding: pending, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    group.leave()
                }
                // 표준 오류: 오류 메시지용으로 모아 둔다
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    collected.data = stderr.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.notify(queue: .global(qos: .userInitiated)) {
                    continuation.resume(returning: (process.terminationStatus, String(decoding: collected.data, as: UTF8.self)))
                }
            }
        } onCancel: {
            control.cancel()
        }
        if control.wasCancelled { throw CancellationError() }
        return result
    }

    /// 종료 코드가 0 이 아니면 표준 오류의 마지막 몇 줄로 오류를 던진다.
    static func check(_ result: (status: Int32, stderr: String), tool: String) throws {
        guard result.status != 0 else { return }
        let detail = tail(result.stderr)
        throw ActionError.failed(detail.isEmpty ? "\(tool) 실패 (종료 코드 \(result.status))" : "\(tool) 실패: \(detail)")
    }

    /// 마지막 n 줄 (빈 줄 제외)
    static func tail(_ text: String, lines: Int = 3) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(lines)
            .joined(separator: " / ")
    }
}

/// 취소 처리: 실행 전에 취소되면 실행 직후 끝내고, 실행 중이면 바로 끝낸다 (실행 전 terminate 는 예외를 낸다).
/// SIGTERM 을 보낸 뒤 `killDelay` 가 지나도 살아 있으면 SIGKILL 로 끝낸다.
private final class ProcessControl: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private let killDelay: TimeInterval
    private var launched = false
    private var cancelled = false

    init(_ process: Process, killDelay: TimeInterval) {
        self.process = process
        self.killDelay = killDelay
    }

    var wasCancelled: Bool {
        lock.withLock { cancelled }
    }

    func didLaunch() {
        let terminated = lock.withLock {
            launched = true
            return cancelled && terminateIfRunning()
        }
        if terminated { scheduleKill() }
    }

    func cancel() {
        let terminated = lock.withLock {
            guard !cancelled else { return false }
            cancelled = true
            return launched && terminateIfRunning()
        }
        if terminated { scheduleKill() }
    }

    /// 잠금 안에서 부른다
    private func terminateIfRunning() -> Bool {
        guard process.isRunning else { return false }
        process.terminate()
        return true
    }

    private func scheduleKill() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + killDelay) { [self] in
            lock.withLock {
                if process.isRunning, process.processIdentifier > 0 { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}

/// 실행 중인 외부 프로세스 등록부. Shell 이 띄운 직후 올리고 끝나면(terminationHandler) 내린다.
/// 앱이 끝날 때 남은 것을 `terminateAll` 로 끝낸다: 그러지 않으면 ffmpeg·soffice 등이 launchd 밑의 고아로 끝까지 돌며 숨김 임시 파일을 남긴다.
final class ShellProcessRegistry: @unchecked Sendable {
    static let shared = ShellProcessRegistry()

    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]

    init() {}

    /// 실행 중일 때만 올린다: 곧바로 끝나 terminationHandler(remove)가 먼저 돌았으면 isRunning 이 이미 거짓이라 남지 않는다.
    func add(_ process: Process) {
        lock.withLock {
            if process.isRunning { processes[ObjectIdentifier(process)] = process }
        }
    }

    func remove(_ process: Process) {
        lock.withLock { processes[ObjectIdentifier(process)] = nil }
    }

    /// 등록된(아직 끝나지 않은) 프로세스의 PID
    var processIdentifiers: [Int32] {
        lock.withLock { processes.values.map(\.processIdentifier) }
    }

    var isEmpty: Bool {
        lock.withLock { processes.isEmpty }
    }

    /// 등록된 프로세스를 모두 끝낸다 (동기). SIGTERM 을 보내고 `grace` 동안 기다린 뒤 남은 것은 SIGKILL. 끝나면 등록부를 비운다.
    func terminateAll(grace: TimeInterval = 0.5) {
        let targets = lock.withLock { Array(processes.values) }
        guard !targets.isEmpty else { return }
        for process in targets where process.isRunning {
            process.terminate()
        }
        let deadline = Date().addingTimeInterval(grace)
        while targets.contains(where: \.isRunning), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        for process in targets where process.isRunning && process.processIdentifier > 0 {
            kill(process.processIdentifier, SIGKILL)
        }
        lock.withLock {
            for process in targets { processes[ObjectIdentifier(process)] = nil }
        }
    }
}

/// 읽기 스레드가 채우고 notify 블록이 읽는다 (DispatchGroup 이 순서를 보장한다)
private final class ErrorBuffer: @unchecked Sendable {
    var data = Data()
}

/// 변환에 쓰는 외부 도구의 위치
enum ExternalTools {
    static let textutil = URL(fileURLWithPath: "/usr/bin/textutil")
    static let ditto = URL(fileURLWithPath: "/usr/bin/ditto")
    static let zip = URL(fileURLWithPath: "/usr/bin/zip")

    /// ffmpeg 옆의 ffprobe (영상 길이를 알아 진행률을 계산하는 데만 쓴다. 없어도 된다)
    static func ffprobe(nextTo ffmpeg: URL) -> URL? {
        let url = ffmpeg.deletingLastPathComponent().appending(path: "ffprobe", directoryHint: .notDirectory)
        return ToolLocator.isRunnableFile(url.path) ? url : nil
    }

    /// WebP 인코더 cwebp (ImageIO 가 WebP 를 쓰지 못하므로). ffmpeg 옆 → Homebrew 기본 위치 순으로 찾는다.
    static func cwebp(ffmpegPath: String) -> URL? {
        var candidates: [String] = []
        let ffmpeg = (ffmpegPath as NSString).expandingTildeInPath
        if !ffmpeg.isEmpty {
            candidates.append(((ffmpeg as NSString).deletingLastPathComponent as NSString).appendingPathComponent("cwebp"))
        }
        candidates += ["/opt/homebrew/bin/cwebp", "/usr/local/bin/cwebp"]
        // 폴더는 실행 파일이 아니다 (ToolLocator 와 같은 판정)
        return candidates.first(where: ToolLocator.isRunnableFile).map(URL.init(fileURLWithPath:))
    }
}
