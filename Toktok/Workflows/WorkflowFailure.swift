import Foundation

/// 워크플로 체인 실패. 알림에는 `userMessage`(원문 그대로)를 보이고, 로그 파일(toktok.log)에는 `logMessage` 를 남긴다.
///
/// 규칙:
/// - `summary` 는 톡톡이 정한 고정 문구라 로그에 그대로 남는다. 바깥에서 온 글(사용자 원문·치환한 값·스크립트 stderr)은 `detail` 로 따로 둔다.
///   summary 에는 사용자 원문·치환한 값·config 덮어쓰기 값을 넣지 않는다.
/// - 민감한 실행(클립보드·선택 텍스트로 시작했거나, 그 객체나 앞 객체가 `{clipboard}`·`{snippet:}` 을 치환한 체인)에서 난 실패는
///   빌드와 상관없이 detail 을 길이만 남긴다 (`<17 chars, sensitive>`, `WorkflowEngine.scriptExitLog` 와 같은 꼴).
///   민감 표식은 엔진이 실패한 객체를 나올 때 붙인다 (`marking(_:sensitive:)`): 던지는 곳은 민감한지 몰라도 된다.
/// - 민감하지 않은 실행: 사용자 원문(`userText`)은 `DebugLog.describe` (Debug 는 원문, Release 는 길이와 글자 종류),
///   스크립트 stderr(`scriptOutput`)는 앞 200자를 그대로 (`scriptExitLog` 가 민감하지 않은 실행의 stderr 를 남기는 것과 같다).
/// - 이 타입이 아닌 오류(`ActionError` 등)는 설명 전체를 사용자 원문으로 다룬다 (`logLine(for:)`).
struct WorkflowFailure: LocalizedError {
    /// 바깥에서 온 글
    enum Detail {
        /// 사용자가 친 검색어나 치환한 값이 든 글 (주소, 경로, 다른 오류의 설명)
        case userText(String)
        /// 스크립트 stderr 첫 줄
        case scriptOutput(String)

        var text: String {
            switch self {
            case .userText(let text), .scriptOutput(let text): return text
            }
        }
    }

    /// 로그에 그대로 남는 고정 문구 (detail 이 있으면 그 앞에 붙는다)
    let summary: String
    let detail: Detail?
    /// 민감한 실행에서 났다: 로그·디버거에 detail 을 길이만 남긴다
    private(set) var isSensitive = false

    /// 로그에 남기는 스크립트 stderr 최대 글자 수 (`scriptExitLog` 와 같다)
    static let maxLoggedScriptOutput = 200

    /// 바깥 글이 없는 실패 (고정 문구만)
    init(_ summary: String) {
        self.summary = summary
        detail = nil
    }

    /// 사용자 원문·치환한 값이 끝에 붙는 실패
    init(_ summary: String, userText: String) {
        self.summary = summary
        detail = .userText(userText)
    }

    /// 스크립트 stderr 가 끝에 붙는 실패
    init(_ summary: String, scriptOutput: String) {
        self.summary = summary
        detail = .scriptOutput(scriptOutput)
    }

    /// 알림 본문: 원문 그대로
    var userMessage: String { summary + (detail?.text ?? "") }

    var errorDescription: String? { userMessage }

    /// 로그 파일 한 조각. `keepsText`: 민감하지 않은 사용자 원문을 남길지 (기본은 이 빌드의 규칙, 테스트는 넣어 준다)
    func logMessage(keepsText: Bool = DebugLog.keepsSensitiveText) -> String {
        guard let detail else { return summary }
        if isSensitive { return summary + Self.sensitiveLength(detail.text) }
        switch detail {
        case .userText(let text):
            return summary + DebugLog.describe(sensitive: text, keepsText: keepsText)
        case .scriptOutput(let text):
            return summary + String(text.prefix(Self.maxLoggedScriptOutput))
        }
    }

    /// 민감한 실행에서 난 실패로 (새 값)
    func markingSensitive() -> WorkflowFailure {
        var copy = self
        copy.isSensitive = true
        return copy
    }

    /// 민감한 바깥 글의 로그 표기: 길이만
    static func sensitiveLength(_ text: String) -> String {
        "<\(text.count) chars, sensitive>"
    }

    // MARK: - 엔진이 쓰는 도우미

    /// 실패한 객체를 나올 때: 민감한 실행이면 표식을 붙인다. 이 타입이 아닌 오류는 설명 전체를 사용자 원문으로 감싼다 (알림 글은 그대로).
    static func marking(_ error: Error, sensitive: Bool) -> Error {
        guard sensitive else { return error }
        if let failure = error as? WorkflowFailure { return failure.markingSensitive() }
        return WorkflowFailure("", userText: error.localizedDescription).markingSensitive()
    }

    /// 로그 파일에 남길 실패 설명. 이 타입이 아닌 오류는 설명 전체를 `DebugLog.describe` 로.
    static func logLine(for error: Error, keepsText: Bool = DebugLog.keepsSensitiveText) -> String {
        if let failure = error as? WorkflowFailure { return failure.logMessage(keepsText: keepsText) }
        return DebugLog.describe(sensitive: error.localizedDescription, keepsText: keepsText)
    }

    /// 워크플로 디버거(메모리) 한 줄: 민감한 실행이면 로그와 같이 가리고, 아니면 알림과 같은 원문
    static func debuggerLine(for error: Error) -> String {
        guard let failure = error as? WorkflowFailure, failure.isSensitive else { return error.localizedDescription }
        return failure.logMessage(keepsText: false)
    }

    // MARK: - 엔진이 던지는 실패

    /// Run Script 가 stdout 없이 stderr 를 내고 0 이 아닌 코드로 끝났다
    static func script(exitCode: Int32, firstErrorLine: String) -> WorkflowFailure {
        WorkflowFailure("스크립트 오류 (exit \(exitCode)): ", scriptOutput: firstErrorLine)
    }

    /// Run NSAppleScript 가 실패했다 (stderr 가 없으면 종료 코드만)
    static func appleScript(exitCode: Int32, firstErrorLine: String) -> WorkflowFailure {
        firstErrorLine.isEmpty
            ? WorkflowFailure("AppleScript 오류: exit \(exitCode)")
            : WorkflowFailure("AppleScript 오류: ", scriptOutput: firstErrorLine)
    }

    /// Open URL: 치환한 글이 주소가 아니다
    static func invalidURL(_ string: String) -> WorkflowFailure {
        WorkflowFailure("URL 이 아닙니다: ", userText: string)
    }
}
