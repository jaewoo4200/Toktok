import Foundation
import Testing
@testable import Toktok

/// 로그 파일에 사용자 원문(검색어·워크플로 인자·민감한 실행의 stderr)을 남기지 않는 규칙 (leftovers-4).
/// Debug 빌드는 원문을 남기고 Release 설치본은 길이와 글자 종류만 남긴다. 민감한 워크플로 실행은 빌드와 상관없이 길이만.
@Suite("LogRedaction")
struct LogRedactionTests {
    @Test func sensitiveTextKeepsOriginalInDebugAndOnlyLengthAndKindsOtherwise() {
        #expect(DebugLog.describe(sensitive: "사과 12", keepsText: true) == "\"사과 12\"")
        #expect(DebugLog.describe(sensitive: "사과 12", keepsText: false) == "<len=5 hangul+digit+space>")
        #expect(DebugLog.describe(sensitive: "pw!", keepsText: false) == "<len=3 latin+other>")
        #expect(DebugLog.describe(sensitive: "", keepsText: false) == "<len=0>")
        // 이 테스트는 Debug 빌드로 돈다
        #expect(DebugLog.sensitive("abc") == "\"abc\"")
    }

    @Test func characterKindsUseAFixedOrder() {
        #expect(DebugLog.characterKinds(of: "1a가") == ["hangul", "latin", "digit"])
        #expect(DebugLog.characterKinds(of: "ㅎ\t") == ["hangul", "space"])
        #expect(DebugLog.characterKinds(of: "é/") == ["other"])
    }

    @Test func workflowScriptExitLogHidesStderrOfSensitiveRuns() {
        let result = ScriptRunResult(stdout: "", stderr: "token=sk-test-123\nsecond", exitCode: 1, timedOut: false, duration: 0.1)
        let plain = WorkflowEngine.scriptExitLog(workflowName: "W", kind: "script", result: result, sensitive: false)
        #expect(plain == "workflow W script exit=1 timedOut=false stderr=token=sk-test-123")
        let sensitive = WorkflowEngine.scriptExitLog(workflowName: "W", kind: "applescript", result: result, sensitive: true)
        #expect(sensitive == "workflow W applescript exit=1 timedOut=false stderr=<17 chars, sensitive>")
        #expect(!sensitive.contains("sk-test"))
    }
}
