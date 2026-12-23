import Foundation

/// Finder 선택 읽기 결과
enum FinderSelectionResult: Equatable {
    /// 고른 항목의 절대 경로 (디스크에 있는 것만, 폴더 끝의 `/` 없음)
    case paths([String])
    /// 자동화 권한 없음 (-1743·-1744): 그 기능만 쓰지 못한다 (N-05)
    case denied
    /// Finder 가 제한 시간 안에 답하지 않았다 (처음 쓸 때 권한 창이 떠 있는 동안 포함)
    case timedOut
    case failed(String)
}

/// Finder 로 가는 Apple Event (Universal Actions 의 선택 읽기, 정보 가져오기). NSAppleScript 는 메인 스레드 전용이라
/// `/usr/bin/osascript` 를 따로 띄워(`WorkflowScriptRunner.launch`) 메인 스레드를 막지 않는다. 제한 시간이 지나면 프로세스를 끝낸다
/// (`with timeout` 은 이벤트마다 걸릴 뿐이라 전체 시간을 자르지 못한다). 권한은 처음 쓸 때 시스템이 톡톡 이름으로 묻는다 (N-05).
/// 스크립트 본문은 `ps` 에 보이지 않게 표준 입력으로 넘긴다 (`osascriptInvocation`).
/// 실행(`Runner`)은 테스트가 가짜로 바꾸고, 결과 해석(`interpret`)·경로 나누기(`paths(fromSelectionOutput:)`)는 순수 함수다.
enum FinderAutomation {
    /// osascript 한 번의 결과
    struct RunOutput: Equatable, Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let timedOut: Bool
    }

    /// 스크립트를 돌린다 (`source`, 제한 시간 초). 제한 시간이 지나면 프로세스를 끝내고 `timedOut` 을 참으로.
    typealias Runner = @Sendable (_ source: String, _ timeout: TimeInterval) async -> RunOutput

    /// 해석한 결과
    enum Outcome: Equatable {
        /// 정상 종료 (표준 출력)
        case output(String)
        case notAuthorized
        case timedOut
        case failed(String)
    }

    /// 선택 읽기 제한 (핫키를 누르고 기다릴 만한 시간)
    static let selectionTimeout: TimeInterval = 3
    /// 정보 창 열기 제한 (창 10개까지)
    static let informationTimeout: TimeInterval = 10
    /// 자동화 권한이 없다 (-1743 errAEEventNotPermitted, -1744 errAEEventWouldRequireUserConsent)
    static let notAuthorizedErrorNumbers: Set<Int> = [-1743, -1744]
    static let permissionMessage = "Finder 를 제어할 권한이 없습니다. 시스템 설정 > 개인정보 보호 및 보안 > 자동화에서 톡톡의 Finder 를 켜세요."
    static let timeoutMessage = "Finder 가 제때 답하지 않았습니다. 처음이면 권한 창에서 허용한 뒤 다시 누르세요."
    /// 경로 구분자. 파일 이름에 올 수 없는 NUL (osascript 표준 출력으로 그대로 나오는 것을 확인했다)
    static let pathSeparator: Character = "\u{0}"
    static let osascriptPath = "/usr/bin/osascript"

    // MARK: - 선택 읽기

    /// Finder 에는 `selection as alias list` 이벤트 한 번만 보내고, 경로 변환·합치기는 tell 밖(스크립트 안)에서 한다.
    /// 경로마다 NUL 을 붙인다 (이름에 줄바꿈이 든 파일도 한 경로로 받는다). 고른 것이 없으면 빈 문자열.
    static let selectionScript = """
        tell application "Finder" to set picked to selection as alias list
        set output to {}
        repeat with anItem in picked
            set end of output to POSIX path of (contents of anItem)
        end repeat
        if output is {} then return ""
        set AppleScript's text item delimiters to (character id 0)
        return (output as text) & (character id 0)
        """

    /// Finder 의 선택 (경로 배열 또는 거부·시간 초과·실패). 런처 상태를 모르는 순수 읽기라 다른 기능(워크플로 핫키 인자)도 그대로 부를 수 있다.
    static func selection(run: Runner = live) async -> FinderSelectionResult {
        switch interpret(await run(selectionScript, selectionTimeout)) {
        case .output(let text): return .paths(paths(fromSelectionOutput: text))
        case .notAuthorized: return .denied
        case .timedOut: return .timedOut
        case .failed(let message): return .failed(message)
        }
    }

    /// 선택 출력 → 경로들. osascript 가 붙인 끝 줄바꿈 하나를 떼고 NUL 로 나눈다. 절대 경로이고 디스크에 있는 것만 남긴다
    /// (상대 경로 조각이 `/Applications` 같은 실제 폴더로 풀리지 않게). 폴더 끝의 `/` 는 뗀다.
    static func paths(
        fromSelectionOutput output: String,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [String] {
        let body = output.hasSuffix("\n") ? String(output.dropLast()) : output
        return body.split(separator: pathSeparator).map(String.init)
            .filter { $0.hasPrefix("/") }
            .map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
            .filter(fileExists)
    }

    // MARK: - 정보 창

    /// 파일마다 Finder 정보 창을 연다 (제한 10초)
    static func openInformationWindows(for urls: [URL], run: Runner = live) async -> Outcome {
        interpret(await run(informationScript(for: urls), informationTimeout))
    }

    /// 정보 창 스크립트. 경로의 `\` 와 `"` 는 AppleScript 문자열 안에 맞게 이스케이프한다.
    static func informationScript(for urls: [URL]) -> String {
        let opens = urls.map { "    open information window of (POSIX file \"\(escaped($0.path))\" as alias)" }
        return (["tell application \"Finder\"", "    activate"] + opens + ["end tell"]).joined(separator: "\n")
    }

    /// AppleScript 문자열 리터럴 이스케이프 (`\` 를 먼저)
    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    // MARK: - 결과 해석 (순수)

    /// 시간 초과 → `.timedOut`, 종료 코드 0 → 출력, stderr 끝의 `(-1743)`·`(-1744)` → 권한 없음, 그 밖에는 stderr 문구로 실패
    static func interpret(_ result: RunOutput) -> Outcome {
        if result.timedOut { return .timedOut }
        if result.exitCode == 0 { return .output(result.stdout) }
        if let number = errorNumber(in: result.stderr), notAuthorizedErrorNumbers.contains(number) { return .notAuthorized }
        return .failed(failureMessage(stderr: result.stderr, exitCode: result.exitCode))
    }

    /// osascript 가 오류 문구 끝에 붙이는 번호 ("6:12: execution error: … (-1743)")
    static func errorNumber(in stderr: String) -> Int? {
        let line = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasSuffix(")"), let open = line.lastIndex(of: "(") else { return nil }
        return Int(line[line.index(after: open)..<line.index(before: line.endIndex)])
    }

    /// 보일 실패 문구: 위치 머리("6:12: execution error: ")를 뗀 stderr. 비었으면 종료 코드.
    static func failureMessage(stderr: String, exitCode: Int32) -> String {
        let line = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return "osascript 가 \(exitCode) 로 끝났습니다" }
        guard let head = line.range(of: #"^\d+:\d+: [a-z ]*error: "#, options: .regularExpression) else { return line }
        return String(line[head.upperBound...])
    }

    // MARK: - 실행

    /// 기본 실행 (`runOsascript`)
    static let live: Runner = { source, timeout in await runOsascript(source, timeout: timeout) }

    /// osascript 한 번에 넘길 인자와 표준 입력. 스크립트 본문은 인자(`-e`)가 아니라 표준 입력으로 넘긴다 (`-` = 표준 입력에서 읽기):
    /// 프로세스 인자는 `ps` 로 같은 Mac 의 다른 프로세스에도 보여 `>export TOKEN=…` 같은 터미널 명령이 드러난다.
    /// 사용자 AppleScript(`UserAppleScriptRunner`)도 이것으로 띄운다.
    static func osascriptInvocation(for source: String) -> (arguments: [String], standardInput: Data) {
        (arguments: ["-"], standardInput: Data(source.utf8))
    }

    /// osascript 를 비동기로 띄운다 (임시 폴더에서, 표준 환경 변수만, 본문은 표준 입력으로). 띄우지 못하면 그 이유를 stderr 로.
    static func runOsascript(_ source: String, timeout: TimeInterval) async -> RunOutput {
        let invocation = osascriptInvocation(for: source)
        do {
            let result = try await WorkflowScriptRunner.launch(
                executable: osascriptPath,
                arguments: invocation.arguments,
                currentDirectory: FileManager.default.temporaryDirectory,
                environment: [:],
                timeout: timeout,
                standardInput: invocation.standardInput
            )
            return RunOutput(exitCode: result.exitCode, stdout: result.stdout, stderr: result.stderr, timedOut: result.timedOut)
        } catch {
            return RunOutput(exitCode: -1, stdout: "", stderr: error.localizedDescription, timedOut: false)
        }
    }
}
