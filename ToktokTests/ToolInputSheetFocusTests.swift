import AppKit
import Testing
@testable import Toktok

/// 도구 시트가 길이 측정 뒤 늦게 떠도 다른 앱에 치던 키를 가로채지 않는다 (SEC-B-4).
/// 실제 패널은 띄우지 않는다 (사용자의 화면·키 입력을 건드리지 않게): 판정 함수와 미리 넣은 답 경로만 본다.
@Suite("도구 시트 키 입력", .isolatedToolSheets)
@MainActor
struct ToolInputSheetFocusTests {
    /// 방금(0.5초 안) 키를 쳤으면 키 입력을 가져가지 않는다
    @Test func takesKeyOnlyAfterTypingPause() {
        #expect(ToolInputSheet.recentKeyDownWindow == 0.5)
        #expect(!ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0))
        #expect(!ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.2))
        #expect(!ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.499))
        #expect(ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.5))
        #expect(ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 5))
        #expect(ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: .greatestFiniteMagnitude), "로그인 뒤 키를 친 적이 없으면")
        #expect(ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: .nan), "값을 못 읽으면 예전처럼 가져간다")
        #expect(!ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: -1))
        // 실제 값도 읽힌다 (공개 API, 권한 없이)
        #expect(!ToolInputSheet.secondsSinceLastKeyDown().isNaN)
    }

    /// 최근 키라도 톡톡 자신이 받은 키(검색창의 ↩, 앞 시트의 ↩)였으면 가져간다. 그 뒤 다른 앱으로 간 키가 있으면 가져가지 않는다 (F-runner-1)
    @Test func takesKeyWhenTheRecentKeyWentToToktok() {
        #expect(ToolInputSheet.ownKeyTolerance == 0.05)
        // 검색창에서 ↩ 를 치자마자 시트가 뜬다: 세션의 마지막 키 = 톡톡이 받은 키
        #expect(ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.004, secondsSinceOwnKeyDown: 0.003))
        #expect(ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.01, secondsSinceOwnKeyDown: 0.01))
        #expect(ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.01, secondsSinceOwnKeyDown: 0.06), "허용 오차 안")
        // 톡톡이 받은 뒤 다른 앱으로 간 키가 있다 (길이 측정 중 다른 앱에 입력)
        #expect(!ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.01, secondsSinceOwnKeyDown: 0.061))
        #expect(!ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.2, secondsSinceOwnKeyDown: 1.5))
        #expect(!ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.2, secondsSinceOwnKeyDown: nil), "톡톡이 키를 받은 적 없음")
        // 검색창이 키 창이면 키 입력은 이미 톡톡으로 오고 있다
        #expect(ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.01, secondsSinceOwnKeyDown: nil, launcherIsKey: true))
        #expect(ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 0.01, secondsSinceOwnKeyDown: 3, launcherIsKey: true))
        // 오래전 키는 누구 것이든 가져간다
        #expect(ToolInputSheet.shouldTakeKey(secondsSinceLastKeyDown: 2, secondsSinceOwnKeyDown: nil))
    }

    /// 검색창·시트 패널은 keyDown 만 톡톡이 받은 키로 남긴다 (keyUp·수정키는 아님)
    @Test func ownKeyInputRecordsOnlyKeyDown() throws {
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            // 프로세스 안의 이벤트 객체만 만든다 (세션에 보내지 않는다)
            try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0, context: nil, characters: type == .flagsChanged ? "" : "\r",
                charactersIgnoringModifiers: type == .flagsChanged ? "" : "\r", isARepeat: false, keyCode: type == .flagsChanged ? 56 : 36
            ))
        }
        OwnKeyInput.note(try event(.keyDown))
        let recorded = try #require(OwnKeyInput.lastKeyDownUptime)
        let elapsed = try #require(OwnKeyInput.secondsSinceLastKeyDown())
        #expect(elapsed >= 0 && elapsed < 1)
        #expect(abs((OwnKeyInput.secondsSinceLastKeyDown(now: recorded + 2) ?? 0) - 2) < 1e-6)
        OwnKeyInput.note(try event(.keyUp))
        OwnKeyInput.note(try event(.flagsChanged))
        #expect(OwnKeyInput.lastKeyDownUptime == recorded)
    }

    /// 키 입력을 받은 직후(0.3초 안)의 ↩ 는 실행하지 않는다. 마우스로 누른 것은 늘 실행한다.
    @Test func returnRightAfterSheetBecomesKeyIsIgnored() {
        #expect(ToolInputSheet.confirmGuard == 0.3)
        #expect(!ToolInputSheet.confirmAllowed(elapsed: 0))
        #expect(!ToolInputSheet.confirmAllowed(elapsed: 0.05))
        #expect(!ToolInputSheet.confirmAllowed(elapsed: 0.299))
        #expect(ToolInputSheet.confirmAllowed(elapsed: 0.3))
        #expect(ToolInputSheet.confirmAllowed(elapsed: 0.5))
        #expect(ToolInputSheet.confirmAllowed(elapsed: 60))
        #expect(!ToolInputSheet.confirmAllowed(elapsed: nil), "아직 키 입력을 받은 적이 없다")
        #expect(ToolInputSheet.confirmAllowed(elapsed: 0, byKey: false), "클릭은 바로 된다 (첫 클릭이 키 창으로 만든다)")
        #expect(ToolInputSheet.confirmAllowed(elapsed: nil, byKey: false))
        // 검색창에서 도구를 실행한 ↩ 를 눌러 둔 채면 자동 반복이 시트로 온다: 시간이 지나도 실행하지 않는다
        #expect(!ToolInputSheet.confirmAllowed(elapsed: 0.5, isRepeat: true))
        #expect(!ToolInputSheet.confirmAllowed(elapsed: 60, isRepeat: true))
        #expect(ToolInputSheet.confirmAllowed(elapsed: 0.5, isRepeat: false))
    }

    /// 미리 넣은 답(테스트·자동화) 경로는 판정을 거치지 않고 그대로 돌려준다
    @Test func scriptedAnswersSkipKeyGuard() async throws {
        ToolInputSheet.scriptedAnswers = [["start": "1"]]
        let values = try await ToolInputSheet.present(
            title: "시험", fields: [
                ToolField(id: "start", label: "시작", kind: .time(placeholder: "0:00"), value: "0:00"),
                ToolField(id: "end", label: "끝", kind: .time(placeholder: "끝까지"), value: "2"),
            ]
        )
        #expect(values == ["start": "1", "end": "2"])
        #expect(ToolInputSheet.scriptedAnswers.isEmpty)
    }
}
