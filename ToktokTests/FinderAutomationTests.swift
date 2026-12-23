import Foundation
import Testing
@testable import Toktok

/// osascript 대신 받은 스크립트를 기록하고 정해 둔 결과를 돌려주는 가짜 (Finder 에 이벤트를 보내지 않는다)
actor FakeFinderRunner {
    private(set) var calls: [(source: String, timeout: TimeInterval)] = []
    private var reply: FinderAutomation.RunOutput

    init(_ reply: FinderAutomation.RunOutput = .init(exitCode: 0, stdout: "\n", stderr: "", timedOut: false)) {
        self.reply = reply
    }

    func setReply(_ reply: FinderAutomation.RunOutput) {
        self.reply = reply
    }

    func run(_ source: String, _ timeout: TimeInterval) -> FinderAutomation.RunOutput {
        calls.append((source, timeout))
        return reply
    }

    var sources: [String] { calls.map(\.source) }
    var timeouts: [TimeInterval] { calls.map(\.timeout) }

    nonisolated var runner: FinderAutomation.Runner {
        { source, timeout in await self.run(source, timeout) }
    }
}

extension FinderAutomation.RunOutput {
    static func success(_ stdout: String) -> Self { .init(exitCode: 0, stdout: stdout, stderr: "", timedOut: false) }
    static func failure(_ stderr: String, exitCode: Int32 = 1) -> Self { .init(exitCode: exitCode, stdout: "", stderr: stderr, timedOut: false) }
    /// 제한 시간이 지나 SIGTERM 으로 끝낸 프로세스
    static let killedByTimeout = Self(exitCode: 15, stdout: "", stderr: "", timedOut: true)
}

@Suite("FinderAutomation")
struct FinderAutomationTests {
    // MARK: - 결과 해석

    @Test func interpretsOutputPermissionTimeoutAndOtherFailures() {
        #expect(FinderAutomation.interpret(.success("/a\u{0}\n")) == .output("/a\u{0}\n"))
        #expect(FinderAutomation.interpret(.failure("6:54: execution error: Not authorized to send Apple events to Finder. (-1743)\n")) == .notAuthorized)
        #expect(FinderAutomation.interpret(.failure("6:54: execution error: Not authorized to send Apple events to Finder. (-1744)\n")) == .notAuthorized)
        #expect(FinderAutomation.interpret(.killedByTimeout) == .timedOut)
        // 시간 초과로 죽인 프로세스는 오류 번호가 있어도 시간 초과
        #expect(FinderAutomation.interpret(.init(exitCode: 15, stdout: "", stderr: "x (-1743)", timedOut: true)) == .timedOut)

        guard case .failed(let message) = FinderAutomation.interpret(.failure("12:30: execution error: boom (-10000)\n")) else {
            Issue.record("그 밖의 오류는 실패")
            return
        }
        #expect(message == "boom (-10000)", "위치 머리를 뗀 문구 (번호는 남는다)")
        #expect(FinderAutomation.interpret(.failure("", exitCode: 3)) == .failed("osascript 가 3 로 끝났습니다"))
        #expect(FinderAutomation.interpret(.failure("10:10: syntax error: Expected expression. (-2741)")) == .failed("Expected expression. (-2741)"))
    }

    @Test func readsTheTrailingErrorNumber() {
        #expect(FinderAutomation.errorNumber(in: "6:12: execution error: boom (-1743)\n") == -1743)
        #expect(FinderAutomation.errorNumber(in: "boom (42)") == 42)
        #expect(FinderAutomation.errorNumber(in: "boom") == nil)
        #expect(FinderAutomation.errorNumber(in: "boom (x)") == nil)
        #expect(FinderAutomation.errorNumber(in: "") == nil)
    }

    // MARK: - 선택 경로

    @Test func selectionOutputSplitsOnNulAndKeepsOnlyExistingAbsolutePaths() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = directory.appending(path: "a.txt").path
        let newline = directory.appending(path: "줄\n바꿈.txt").path
        let folder = directory.appending(path: "폴더").path
        try Data("a".utf8).write(to: URL(fileURLWithPath: plain))
        try Data("b".utf8).write(to: URL(fileURLWithPath: newline))
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let missing = directory.appending(path: "없음.txt").path

        // 스크립트는 경로마다 NUL 을 붙이고, osascript 가 끝에 줄바꿈을 붙인다. 폴더 경로는 `/` 로 끝난다.
        let output = [plain, newline, folder + "/", missing, "Applications", ""].joined(separator: "\u{0}") + "\u{0}\n"
        #expect(FinderAutomation.paths(fromSelectionOutput: output) == [plain, newline, folder],
                "줄바꿈이 든 이름은 한 경로, 상대 경로 조각·없는 경로는 버린다")
        #expect(FinderAutomation.paths(fromSelectionOutput: "\n").isEmpty)
        #expect(FinderAutomation.paths(fromSelectionOutput: "").isEmpty)
        #expect(FinderAutomation.paths(fromSelectionOutput: "/\u{0}\n", fileExists: { _ in true }) == ["/"], "루트의 `/` 는 남긴다")
    }

    @Test func selectionSendsOneFinderEventWithAThreeSecondLimit() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "b.txt").path
        try Data("b".utf8).write(to: URL(fileURLWithPath: file))
        let fake = FakeFinderRunner(.success(file + "\u{0}\n"))

        #expect(await FinderAutomation.selection(run: fake.runner) == .paths([file]))
        #expect(await fake.timeouts == [FinderAutomation.selectionTimeout])
        #expect(FinderAutomation.selectionTimeout == 3)
        let script = try #require(await fake.sources.first)
        #expect(script.components(separatedBy: "tell application \"Finder\"").count == 2, "Finder 에는 한 번만")
        #expect(script.contains("selection as alias list"))
        #expect(script.contains("character id 0"))
        #expect(!script.contains("with timeout"), "제한은 프로세스 단위")

        await fake.setReply(.failure("execution error: Not authorized (-1743)"))
        #expect(await FinderAutomation.selection(run: fake.runner) == .denied)
        await fake.setReply(.failure("execution error: needs consent (-1744)"))
        #expect(await FinderAutomation.selection(run: fake.runner) == .denied)
        await fake.setReply(.killedByTimeout)
        #expect(await FinderAutomation.selection(run: fake.runner) == .timedOut)
        await fake.setReply(.failure("1:2: execution error: boom (-10000)"))
        #expect(await FinderAutomation.selection(run: fake.runner) == .failed("boom (-10000)"))
        await fake.setReply(.success("\n"))
        #expect(await FinderAutomation.selection(run: fake.runner) == .paths([]))
    }

    // MARK: - 정보 창

    @Test func informationScriptEscapesQuotesAndBackslashes() {
        let urls = [URL(fileURLWithPath: "/tmp/a \"b\"\\c.txt"), URL(fileURLWithPath: "/tmp/폴더/d.txt")]
        let expected = """
            tell application "Finder"
                activate
                open information window of (POSIX file "/tmp/a \\"b\\"\\\\c.txt" as alias)
                open information window of (POSIX file "/tmp/폴더/d.txt" as alias)
            end tell
            """
        #expect(FinderAutomation.informationScript(for: urls) == expected)
        #expect(FinderAutomation.escaped(#"a\"b"#) == #"a\\\"b"#)
    }

    @Test func informationWindowsUseATenSecondLimit() async {
        let fake = FakeFinderRunner(.success("\n"))
        let urls = [URL(fileURLWithPath: "/tmp/a.txt")]
        #expect(await FinderAutomation.openInformationWindows(for: urls, run: fake.runner) == .output("\n"))
        #expect(await fake.sources == [FinderAutomation.informationScript(for: urls)])
        #expect(await fake.timeouts == [FinderAutomation.informationTimeout])
        #expect(FinderAutomation.informationTimeout == 10)
    }

    // MARK: - 실제 osascript (Finder·다른 앱을 건드리지 않는 스크립트만)

    @Test func osascriptOutputKeepsNulSeparators() async {
        let result = await FinderAutomation.runOsascript(#"return "a" & (character id 0) & "b""#, timeout: 10)
        #expect(result.exitCode == 0)
        #expect(result.stdout == "a\u{0}b\n", "NUL 이 표준 출력으로 그대로 온다 (경로 구분자로 쓸 수 있다)")
        #expect(FinderAutomation.paths(fromSelectionOutput: "/a\u{0}/b\u{0}\n", fileExists: { _ in true }) == ["/a", "/b"])
    }

    @Test func osascriptErrorsAndTimeoutsAreInterpreted() async {
        let denied = await FinderAutomation.runOsascript(#"error "Not authorized" number -1743"#, timeout: 10)
        #expect(FinderAutomation.interpret(denied) == .notAuthorized)

        let started = ContinuousClock.now
        let slow = await FinderAutomation.runOsascript("delay 10", timeout: 0.5)
        #expect(slow.timedOut)
        #expect(FinderAutomation.interpret(slow) == .timedOut)
        #expect(ContinuousClock.now - started < .seconds(5), "제한 시간이 지나면 프로세스를 끝낸다")
    }
}
