import AppKit
import ToktokCore

/// 사용자 정의 명령 스크립트 실행 (테스트는 가짜)
protocol CustomCommandScriptRunning: Sendable {
    func run(_ command: CustomCommand, query: String, timeout: TimeInterval) async throws -> ScriptRunResult
}

/// 워크플로 Run Script 와 같은 실행기·규칙: `WorkflowScriptRunner.run` (표준 PATH, 제한 시간 뒤 후손까지 종료, UTF-8 출력).
/// 현재 폴더는 홈, 인자는 `{query}` 치환(`CustomCommand.scriptBody`)과 argv(`$1`, AppleScript `on run argv`) 둘 다로 넘긴다.
/// 셸 스크립트는 `{ 본문 } | head -c` 로 감싸 출력을 `maxOutputBytes` 넘게 모으지 않는다 (잘린 쪽은 SIGPIPE 141 로 끝난다, `cappedShell`).
struct WorkflowCustomCommandRunner: CustomCommandScriptRunning {
    func run(_ command: CustomCommand, query: String, timeout: TimeInterval) async throws -> ScriptRunResult {
        let type: AlfredScriptType
        let body = command.scriptBody(query: query)
        let text: String
        switch command.language {
        case .zsh, .bash:
            type = command.language == .zsh ? .zsh : .bash
            text = Self.cappedShell(body, limit: CustomCommandExecutor.maxOutputBytes)
        case .appleScript:
            type = .appleScript
            text = body
        }
        let script = AlfredScript(type: type, argumentMode: .argv, escaping: [], text: text)
        return try await WorkflowScriptRunner.run(
            script,
            query: query,
            workflowFolder: FileManager.default.homeDirectoryForCurrentUser,
            environment: ["toktok_query": query],
            timeout: timeout
        )
    }

    /// 셸 본문을 출력 상한으로 감싼다. 종료 코드는 본문 묶음의 것만 돌려준다 (zsh `pipestatus[1]`, bash `PIPESTATUS[0]`):
    /// 본문의 `exit n` 은 묶음(부속 셸) 안이라 그대로 종료 코드가 되고, 상한을 넘겨 `head` 가 먼저 닫히면 본문이 SIGPIPE(141)로 끝난다.
    /// `set -o pipefail` 은 쓰지 않는다: 본문 안의 사용자 파이프까지 바꿔 `grep x f | wc -l` 이 실패가 되고 `… | head -1` 이 141 이 된다.
    static func cappedShell(_ body: String, limit: Int) -> String {
        "{\n\(body)\n} | head -c \(limit)\nexit ${pipestatus[1]:-${PIPESTATUS[0]}}\n"
    }
}

/// 출력을 보내는 곳 (테스트는 가짜)
@MainActor
protocol CustomCommandOutputHandling: AnyObject {
    func showLargeType(_ text: String)
    func notify(title: String, body: String)
    func copy(_ text: String)
}

@MainActor
final class SystemCustomCommandOutput: CustomCommandOutputHandling {
    static let shared = SystemCustomCommandOutput()
    private let notifier = UserNotifier(identifierPrefix: "toktok.command")

    func showLargeType(_ text: String) {
        LargeTypeController.shared.show(text)
    }

    func notify(title: String, body: String) {
        notifier.post(title: title, body: body)
    }

    func copy(_ text: String) {
        Pasteboard.copy(text)
    }
}

/// 명령 하나를 돌리고 출력을 설정대로 보낸다 (SPEC F-55).
///
/// - 제한 시간은 워크플로 스크립트와 같은 설정(`WorkflowStore.scriptTimeout`).
/// - 종료 코드가 0 이 아니거나 시간을 넘기면 던진다 (런처가 오류 문구를 보인다). 오류 문구는 stderr 첫 줄.
/// - 출력이 비면: 큰 글자·알림은 "(출력 없음)" 을 보이지 않고 조용히 끝내고, 클립보드는 비우지 않고 던진다.
/// - 로그에는 명령 키워드와 결과 크기만 남긴다 (인자·출력 내용은 남기지 않는다).
@MainActor
final class CustomCommandExecutor {
    static let shared = CustomCommandExecutor()

    /// 모으는 출력의 상한 (넘으면 잘라 멈추고 알린다)
    static let maxOutputBytes = 1_048_576
    /// 출력 상한에 걸려 잘린 셸 파이프의 종료 코드 (SIGPIPE)
    static let truncatedExitCode: Int32 = 141

    private let runner: CustomCommandScriptRunning
    private let output: CustomCommandOutputHandling
    private let timeout: @MainActor () -> TimeInterval

    init(
        runner: CustomCommandScriptRunning = WorkflowCustomCommandRunner(),
        output: CustomCommandOutputHandling = SystemCustomCommandOutput.shared,
        timeout: @escaping @MainActor () -> TimeInterval = { WorkflowStore.shared.scriptTimeout }
    ) {
        self.runner = runner
        self.output = output
        self.timeout = timeout
    }

    func execute(_ command: CustomCommand, query: String) async throws {
        let limit = timeout()
        let result = try await runner.run(command, query: query, timeout: limit)
        DebugLog.log("custom command \(command.keyword): exit \(result.exitCode), \(result.stdout.utf8.count) bytes out, timedOut=\(result.timedOut)")
        if result.timedOut {
            throw ActionError.failed("\(command.displayTitle): 제한 시간 \(Int(limit))초를 넘겨 멈췄습니다")
        }
        if result.exitCode == Self.truncatedExitCode || result.stdout.utf8.count >= Self.maxOutputBytes {
            throw ActionError.failed("\(command.displayTitle): 출력이 \(Self.maxOutputBytes / 1_048_576)MB 를 넘어 중간에 멈췄습니다")
        }
        guard result.exitCode == 0 else {
            let reason = result.firstErrorLine.isEmpty ? "종료 코드 \(result.exitCode)" : result.firstErrorLine
            throw ActionError.failed("\(command.displayTitle) 실패: \(reason)")
        }
        let text = CustomCommand.outputText(result.stdout)
        let fullText = CustomCommand.clipboardText(result.stdout)
        switch command.output {
        case .largeType:
            if !text.isEmpty { output.showLargeType(text) }
        case .notification:
            if !text.isEmpty { output.notify(title: command.displayTitle, body: text) }
        case .clipboard:
            // 클립보드는 자르지 않는다 (큰 글자·알림 표시만 자른다)
            guard !fullText.isEmpty else { throw ActionError.failed("\(command.displayTitle): 출력이 없어 복사하지 않았습니다") }
            output.copy(fullText)
        case .none:
            break
        }
    }
}
