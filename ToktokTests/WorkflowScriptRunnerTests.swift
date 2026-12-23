import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// WorkflowScriptRunner: 인자 전달(argv / {query}), cwd, 환경 변수, 출력·종료 코드, 제한 시간, 취소, 외부 스크립트, 인터프리터.
@Suite("WorkflowScriptRunner")
final class WorkflowScriptRunnerTests {
    /// 워크플로 폴더 역할 (cwd)
    private let folder: URL

    init() throws {
        folder = try TestSupport.makeTemporaryDirectory()
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    private func run(
        _ text: String,
        type: AlfredScriptType = .bash,
        mode: AlfredScriptArgumentMode = .argv,
        escaping: AlfredEscaping = .alfredDefault,
        query: String = "",
        environment: [String: String] = [:],
        timeout: TimeInterval = 10
    ) async throws -> ScriptRunResult {
        let script = AlfredScript(type: type, argumentMode: mode, escaping: escaping, text: text)
        return try await WorkflowScriptRunner.run(script, query: query, workflowFolder: folder, environment: environment, timeout: timeout)
    }

    static func hasInterpreter(_ type: AlfredScriptType) -> Bool {
        (try? WorkflowScriptRunner.interpreter(for: type)) != nil
    }

    static let phpCandidates = ["/usr/bin/php", "/opt/homebrew/bin/php", "/usr/local/bin/php"]

    // MARK: - 인자

    /// 공백·따옴표·달러·백슬래시·한글이 섞인 인자
    private static let trickyQuery = #"a b "c" 'd' $HOME \n 한글 `x`"#

    @Test(arguments: [AlfredScriptType.bash, .zsh])
    func argvModePassesQueryIntact(type: AlfredScriptType) async throws {
        let result = try await run(#"printf '%s' "$1""#, type: type, query: Self.trickyQuery)
        #expect(result.stdout == Self.trickyQuery)
        #expect(result.exitCode == 0)
        #expect(result.succeeded)
        #expect(!result.timedOut)
    }

    @Test func argvModeWithEmptyQueryPassesEmptyArgument() async throws {
        let result = try await run(#"printf '%d:[%s]' "$#" "$1""#, query: "")
        #expect(result.stdout == "1:[]")
    }

    @Test func queryModeWithAlfredDefaultEscapingSurvivesDoubleQuotes() async throws {
        // 102 = backquotes + double quotes + dollars + backslashes: 큰따옴표 안의 "{query}" 에 맞는 조합
        let result = try await run(#"printf '%s' "{query}""#, mode: .query, escaping: AlfredEscaping(rawValue: 102), query: #"a "b" $c"#)
        #expect(result.stdout == #"a "b" $c"#)
    }

    @Test func queryModeWithAllEscapingAlsoEscapesSpaces() async throws {
        // 127 은 공백도 이스케이프한다. 큰따옴표 안에서 `\ ` 는 그대로 남는다.
        let result = try await run(#"printf '%s' "{query}""#, mode: .query, escaping: AlfredEscaping(rawValue: 127), query: #"a "b" $c"#)
        #expect(result.stdout == #"a\ "b"\ $c"#)
    }

    @Test func queryModeDoesNotPassArgv() async throws {
        let result = try await run(#"printf '%d' "$#""#, mode: .query, query: "ignored")
        #expect(result.stdout == "0")
    }

    @Test func queryModeSubstitutesEveryOccurrence() async throws {
        let result = try await run(#"printf '%s+%s' "{query}" "{query}""#, mode: .query, query: "x")
        #expect(result.stdout == "x+x")
    }

    // MARK: - 실행 환경

    @Test func workingDirectoryIsWorkflowFolder() async throws {
        let result = try await run("pwd")
        #expect(result.stdout.trimmingCharacters(in: .newlines) == folder.path)
    }

    @Test func environmentReachesScriptAndStandardVariablesAreFilled() async throws {
        let result = try await run(
            #"printf '%s\n%s\n%s\n%s\n%s' "$FOO" "$alfred_workflow_name" "$PATH" "$HOME" "$LANG""#,
            environment: ["FOO": "바 bar", "alfred_workflow_name": "Echo"]
        )
        let lines = result.stdout.components(separatedBy: "\n")
        #expect(lines == [
            "바 bar",
            "Echo",
            WorkflowScriptRunner.searchPath,
            FileManager.default.homeDirectoryForCurrentUser.path,
            "en_US.UTF-8",
        ])
    }

    @Test func givenPathAndHomeAreKept() async throws {
        let result = try await run(#"printf '%s|%s' "$PATH" "$HOME""#, environment: ["PATH": "/usr/bin:/bin", "HOME": "/tmp/fake-home"])
        #expect(result.stdout == "/usr/bin:/bin|/tmp/fake-home")
    }

    @Test func stderrAndExitCodeAreReported() async throws {
        let result = try await run("echo out; echo first-error >&2; echo second >&2; exit 3")
        #expect(result.stdout == "out\n")
        #expect(result.stderr == "first-error\nsecond\n")
        #expect(result.firstErrorLine == "first-error")
        #expect(result.exitCode == 3)
        #expect(!result.succeeded)
        #expect(!result.timedOut)
    }

    @Test func largeOutputDoesNotDeadlock() async throws {
        // 파이프 버퍼(64 KB)보다 큰 출력을 stdout/stderr 양쪽에
        let result = try await run("head -c 300000 /dev/zero | tr '\\0' 'a'; head -c 200000 /dev/zero | tr '\\0' 'b' >&2", timeout: 10)
        #expect(result.stdout.utf8.count == 300_000)
        #expect(result.stderr.utf8.count == 200_000)
        #expect(!result.timedOut)
    }

    @Test func largeOutputArrivesByteForByteInOrder() async throws {
        // readabilityHandler 가 조각으로 나눠 읽어도 순서·바이트가 그대로 이어 붙어야 한다 (stdout 약 169 KB, stderr 180 KB)
        let result = try await WorkflowScriptRunner.launch(
            executable: "/bin/bash",
            arguments: ["-c", "seq 1 30000; seq 30001 60000 >&2"],
            currentDirectory: folder,
            environment: [:],
            timeout: 10
        )
        let expectedStdout = (1...30000).map(String.init).joined(separator: "\n") + "\n"
        let expectedStderr = (30001...60000).map(String.init).joined(separator: "\n") + "\n"
        #expect(expectedStdout.utf8.count > 100_000)
        #expect(result.stdout.utf8.count == expectedStdout.utf8.count)
        #expect(result.stderr.utf8.count == expectedStderr.utf8.count)
        #expect(result.stdout == expectedStdout)
        #expect(result.stderr == expectedStderr)
        #expect(result.exitCode == 0)
        #expect(!result.timedOut)
    }

    // MARK: - 제한 시간 · 취소

    @Test func timeoutKillsScript() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        let result = try await run("sleep 5", timeout: 0.3)
        let elapsed = clock.now - started
        #expect(result.timedOut)
        #expect(!result.succeeded)
        #expect(elapsed < .seconds(2), "제한 시간 0.3초 + SIGKILL 유예 1초 안에 돌아와야 한다 (걸린 시간 \(elapsed))")
    }

    @Test func timeoutReturnsEvenWhenChildProcessKeepsRunning() async throws {
        // `sleep` 뒤에 명령이 더 있으면 bash 는 sleep 을 자식 프로세스로 띄운다. bash 만 죽이면 sleep 이 출력 파이프를 붙잡고 있다.
        let clock = ContinuousClock()
        let started = clock.now
        let result = try await run("sleep 5; echo after", timeout: 0.3)
        let elapsed = clock.now - started
        #expect(result.timedOut)
        #expect(!result.stdout.contains("after"))
        #expect(elapsed < .seconds(2), "자식 프로세스까지 정리하고 돌아와야 한다 (걸린 시간 \(elapsed))")
    }

    @Test func cancellationKillsScript() async throws {
        // 표식 숫자 7336: 스크립트가 실제로 돌기 시작한 것(양성 신호)을 본 뒤에 취소한다 (시작 전 취소는 아래 테스트가 본다)
        defer { Self.pkill("sleep 7336") }
        let script = AlfredScript(type: .bash, argumentMode: .argv, text: "sleep 7336")
        let folder = self.folder
        let clock = ContinuousClock()
        let task = Task {
            try await WorkflowScriptRunner.run(script, query: "", workflowFolder: folder, environment: [:], timeout: 30)
        }
        let running = try await Self.waitUntilProcessAppears(matching: "sleep 7336", within: .seconds(5))
        try #require(running, "스크립트가 시작되지 않았다")
        let cancelled = clock.now
        task.cancel()
        // CancellationError 로 끝나도, 죽은 프로세스의 결과를 돌려줘도 된다. sleep 을 다 기다리지만 않으면 된다.
        let outcome = await task.result
        let elapsed = clock.now - cancelled
        #expect(elapsed < .seconds(2), "취소 뒤 곧 끝나야 한다 (걸린 시간 \(elapsed))")
        if case .success(let result) = outcome {
            #expect(!result.succeeded)
        }
    }

    @Test func cancellationBeforeLaunchStillStops() async throws {
        let script = AlfredScript(type: .bash, argumentMode: .argv, text: "sleep 5")
        let folder = self.folder
        let clock = ContinuousClock()
        let started = clock.now
        let task = Task {
            try await WorkflowScriptRunner.run(script, query: "", workflowFolder: folder, environment: [:], timeout: 30)
        }
        task.cancel()
        _ = await task.result
        #expect(clock.now - started < .seconds(2))
    }

    // MARK: - 후손 프로세스

    // 표식 숫자(7331~7336)는 sleep 인자다. pgrep/pkill -f 가 다른 프로세스를 건드리지 않도록 흔치 않은 값을 쓴다.

    @Test func backgroundGrandchildHoldingPipesDoesNotBlockResult() async throws {
        // `&` 로 띄운 sleep 이 stdout/stderr 쓰기 끝을 물려받아 쥐고 있다. bash 는 곧 끝나지만 EOF 는 오지 않는다.
        defer { Self.pkill("sleep 7331") }
        let clock = ContinuousClock()
        let started = clock.now
        let result = try await WorkflowScriptRunner.launch(
            executable: "/bin/bash",
            arguments: ["-c", "sleep 7331 & echo hi"],
            currentDirectory: folder,
            environment: [:],
            timeout: 10
        )
        let elapsed = clock.now - started
        #expect(elapsed < .seconds(3), "직계가 끝나면 유예 뒤 돌아와야 한다 (걸린 시간 \(elapsed))")
        #expect(result.stdout.contains("hi"))
        #expect(result.exitCode == 0)
        #expect(!result.timedOut)
        // 정상 종료 뒤의 손자는 죽이지 않는다 (일부러 `daemon &` 로 띄우는 Run Script 가 있다)
        #expect(!Self.pgrep("sleep 7331").isEmpty, "정상 종료 뒤의 손자는 살아 있어야 한다")
    }

    @Test func timeoutTerminatesDescendants() async throws {
        // 파이프라인의 sleep 과 cat 은 bash 의 자식이다. bash 만 죽이면 둘 다 고아로 남아 파이프를 쥔다.
        defer { Self.pkill("sleep 7332") }
        let clock = ContinuousClock()
        let started = clock.now
        let result = try await WorkflowScriptRunner.launch(
            executable: "/bin/bash",
            arguments: ["-c", "sleep 7332 | cat"],
            currentDirectory: folder,
            environment: [:],
            timeout: 1
        )
        let elapsed = clock.now - started
        #expect(elapsed < .seconds(3), "제한 시간 1초 + 정리 뒤 돌아와야 한다 (걸린 시간 \(elapsed))")
        #expect(result.timedOut)
        #expect(!result.succeeded)
        let gone = try await Self.waitUntilNoProcess(matching: "sleep 7332", within: .milliseconds(1500))
        #expect(gone, "제한 시간이 지나면 후손까지 정리해야 한다: \(Self.pgrep("sleep 7332"))")
    }

    @Test func cancellationTerminatesDescendants() async throws {
        // `sleep; echo` 는 bash 가 sleep 을 자식으로 띄운다
        defer { Self.pkill("sleep 7333") }
        let folder = self.folder
        let clock = ContinuousClock()
        let task = Task {
            try await WorkflowScriptRunner.launch(
                executable: "/bin/bash",
                arguments: ["-c", "sleep 7333; echo done"],
                currentDirectory: folder,
                environment: [:],
                timeout: 30
            )
        }
        // 양성 신호: bash 가 띄운 자식 sleep 이 실제로 떴다 (명령줄이 "sleep 7333" 으로 시작하는 것만. bash 자신의 명령줄은 "/bin/bash -c …").
        // 이것 없이 취소하면 아래 '후손이 사라졌다'는 확인이 처음부터 없던 프로세스로도 통과한다.
        let childStarted = try await Self.waitUntilProcessAppears(matching: "^sleep 7333", within: .seconds(5))
        try #require(childStarted, "자식 sleep 이 시작되지 않았다")
        let cancelled = clock.now
        task.cancel()
        // throw 로 끝나도, 죽은 프로세스의 결과를 돌려줘도 된다
        let outcome = await task.result
        let elapsed = clock.now - cancelled
        #expect(elapsed < .seconds(2), "취소 뒤 곧 끝나야 한다 (걸린 시간 \(elapsed))")
        if case .success(let result) = outcome {
            #expect(!result.succeeded)
            #expect(!result.stdout.contains("done"))
        }
        let gone = try await Self.waitUntilNoProcess(matching: "sleep 7333", within: .milliseconds(1500))
        #expect(gone, "취소되면 후손까지 정리해야 한다: \(Self.pgrep("sleep 7333"))")
    }

    // Process.terminate() 는 직계의 프로세스 그룹 전체에 SIGTERM 을 보낸다 (실측: 자식의 pgid 는 자기 pid).
    // 그래서 위 두 테스트의 평범한 자식은 예전 구현에서도 죽었다. 예전 구현이 놓친 것은 아래 두 경우다.

    @Test func timeoutKillsDescendantsThatIgnoreSIGTERM() async throws {
        // `trap '' TERM` 은 자식에게도 물려진다. SIGTERM 이 안 먹으니 1초 뒤의 SIGKILL 이 직계만이 아니라 후손에도 가야 한다.
        defer { Self.pkill("sleep 7334") }
        let clock = ContinuousClock()
        let started = clock.now
        let result = try await WorkflowScriptRunner.launch(
            executable: "/bin/bash",
            arguments: ["-c", "trap '' TERM; sleep 7334 | cat"],
            currentDirectory: folder,
            environment: [:],
            timeout: 1
        )
        let elapsed = clock.now - started
        #expect(elapsed < .milliseconds(3500), "제한 시간 1초 + SIGKILL 유예 1초 뒤 돌아와야 한다 (걸린 시간 \(elapsed))")
        #expect(result.timedOut)
        let gone = try await Self.waitUntilNoProcess(matching: "sleep 7334", within: .milliseconds(1500))
        #expect(gone, "SIGTERM 을 무시하는 후손도 SIGKILL 로 정리해야 한다: \(Self.pgrep("sleep 7334"))")
    }

    @Test func timeoutTerminatesDescendantsOutsideProcessGroup() async throws {
        // `set -m` 이면 bash 가 백그라운드 작업을 따로 된 프로세스 그룹에 띄운다. 그룹 SIGTERM 이 닿지 않으니 pid 로 찾아야 한다.
        defer { Self.pkill("sleep 7335") }
        let clock = ContinuousClock()
        let started = clock.now
        let result = try await WorkflowScriptRunner.launch(
            executable: "/bin/bash",
            arguments: ["-c", "set -m; sleep 7335 & wait"],
            currentDirectory: folder,
            environment: [:],
            timeout: 1
        )
        let elapsed = clock.now - started
        #expect(elapsed < .seconds(3), "제한 시간 1초 + 정리 뒤 돌아와야 한다 (걸린 시간 \(elapsed))")
        #expect(result.timedOut)
        let gone = try await Self.waitUntilNoProcess(matching: "sleep 7335", within: .milliseconds(1500))
        #expect(gone, "프로세스 그룹을 벗어난 후손도 정리해야 한다: \(Self.pgrep("sleep 7335"))")
    }

    // MARK: - 도우미 (pgrep / pkill)

    /// 명령을 돌려 표준 출력을 돌려준다
    private static func runTool(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// 명령줄 전체가 pattern 에 맞는 프로세스의 pid
    private static func pgrep(_ pattern: String) -> [String] {
        runTool("/usr/bin/pgrep", ["-f", pattern]).split(whereSeparator: \.isNewline).map(String.init)
    }

    /// 테스트 뒷정리. SIGTERM 을 무시하는 표식 프로세스도 있으니 SIGKILL 로 보낸다.
    private static func pkill(_ pattern: String) {
        _ = runTool("/usr/bin/pkill", ["-KILL", "-f", pattern])
    }

    /// limit 안에 pattern 에 맞는 프로세스가 하나라도 나타나면 참 (취소 테스트가 '돌기 시작했다'를 본 뒤에 취소하게)
    private static func waitUntilProcessAppears(matching pattern: String, within limit: Duration) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while true {
            if !pgrep(pattern).isEmpty { return true }
            if clock.now >= deadline { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// limit 안에 pattern 에 맞는 프로세스가 모두 사라지면 참
    private static func waitUntilNoProcess(matching pattern: String, within limit: Duration) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while true {
            if pgrep(pattern).isEmpty { return true }
            if clock.now >= deadline { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: - 외부 스크립트

    @Test func externalExecutableScriptRunsDirectly() async throws {
        let file = folder.appendingPathComponent("run.sh")
        try Data("#!/bin/bash\nprintf 'ext:%s|%s' \"$1\" \"$(basename \"$(pwd)\")\"\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)

        let script = AlfredScript(type: .external, argumentMode: .query, text: "", file: "run.sh")
        let result = try await WorkflowScriptRunner.run(script, query: "q 1", workflowFolder: folder, environment: [:], timeout: 10)
        #expect(result.stdout == "ext:q 1|\(folder.lastPathComponent)")
        #expect(result.exitCode == 0)
    }

    @Test func externalScriptWithoutExecuteBitUsesInterpreterForExtension() async throws {
        let file = folder.appendingPathComponent("plain.sh")
        try Data("printf 'plain:%s' \"$1\"\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        let script = AlfredScript(type: .external, argumentMode: .argv, file: "plain.sh")
        let result = try await WorkflowScriptRunner.run(script, query: "z", workflowFolder: folder, environment: [:], timeout: 10)
        #expect(result.stdout == "plain:z")
    }

    @Test func missingExternalScriptThrows() async throws {
        let script = AlfredScript(type: .external, file: "nope.sh")
        let error = await #expect(throws: ScriptRunError.self) {
            try await WorkflowScriptRunner.run(script, query: "", workflowFolder: self.folder, environment: [:], timeout: 5)
        }
        guard case .scriptFileMissing(let path)? = error else {
            Issue.record("scriptFileMissing 가 아님: \(String(describing: error))")
            return
        }
        #expect(path == "nope.sh")
    }

    // MARK: - 인터프리터

    @Test(.enabled(if: !WorkflowScriptRunnerTests.phpCandidates.contains(where: { FileManager.default.isExecutableFile(atPath: $0) }), "php 가 설치된 Mac 에서는 건너뛴다"))
    func missingInterpreterThrows() async throws {
        let error = await #expect(throws: ScriptRunError.self) {
            try await self.run("<?php echo 1;", type: .php)
        }
        guard case .interpreterMissing? = error else {
            Issue.record("interpreterMissing 이 아님: \(String(describing: error))")
            return
        }
        #expect(throws: ScriptRunError.self) { try WorkflowScriptRunner.interpreter(for: .php) }
    }

    @Test func standardInterpretersResolve() throws {
        #expect(try WorkflowScriptRunner.interpreter(for: .bash) == "/bin/bash")
        #expect(try WorkflowScriptRunner.interpreter(for: .zsh) == "/bin/zsh")
        #expect(try WorkflowScriptRunner.interpreter(for: .appleScript) == "/usr/bin/osascript")
        #expect(try WorkflowScriptRunner.interpreter(for: .javaScript) == "/usr/bin/osascript")
        #expect(throws: ScriptRunError.self) { try WorkflowScriptRunner.interpreter(for: .external) }
    }

    @Test(.enabled(if: WorkflowScriptRunnerTests.hasInterpreter(.python), "python 이 없는 Mac"))
    func pythonArgvMode() async throws {
        let result = try await run("import sys; print(sys.argv[1])", type: .python, query: "héllo 한글")
        #expect(result.stdout == "héllo 한글\n")
        #expect(result.exitCode == 0)
    }

    @Test(.enabled(if: WorkflowScriptRunnerTests.hasInterpreter(.perl)))
    func perlArgvMode() async throws {
        let result = try await run("print $ARGV[0];", type: .perl, query: "p q")
        #expect(result.stdout == "p q")
    }

    @Test func javaScriptForAutomationArgvMode() async throws {
        let result = try await run("function run(argv) { return argv[0] + '?' }", type: .javaScript, query: "j")
        #expect(result.stdout.trimmingCharacters(in: .newlines) == "j?")
    }

    @Test func launchFailureThrows() async throws {
        let error = await #expect(throws: ScriptRunError.self) {
            try await WorkflowScriptRunner.launch(executable: "/nonexistent/toktok-tool", arguments: [], currentDirectory: self.folder, environment: [:], timeout: 5)
        }
        guard case .launchFailed? = error else {
            Issue.record("launchFailed 가 아님: \(String(describing: error))")
            return
        }
    }

    // MARK: - Run NSAppleScript

    @Test func appleScriptHandlerReceivesQuery() async throws {
        let source = """
        on alfred_script(q)
          return q & "!"
        end alfred_script
        """
        let result = try await WorkflowScriptRunner.runAppleScript(source, query: "x", workflowFolder: folder, environment: [:], timeout: 10)
        #expect(result.stdout.trimmingCharacters(in: .newlines) == "x!")
        #expect(result.exitCode == 0)
    }

    @Test func appleScriptQueryIsQuotedSafely() async throws {
        let source = """
        on alfred_script(q)
          return q & "!"
        end alfred_script
        """
        let query = #"a"b\c"#
        let result = try await WorkflowScriptRunner.runAppleScript(source, query: query, workflowFolder: folder, environment: [:], timeout: 10)
        #expect(result.stdout.trimmingCharacters(in: .newlines) == query + "!")
    }

    @Test func appleScriptWithoutHandlerRunsBody() async throws {
        let result = try await WorkflowScriptRunner.runAppleScript(#"return "plain""#, query: "ignored", workflowFolder: folder, environment: [:], timeout: 10)
        #expect(result.stdout.trimmingCharacters(in: .newlines) == "plain")
    }
}
