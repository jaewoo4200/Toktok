import Foundation
import Testing
@testable import ToktokCore

/// SPEC F-08 확장: 조건부 모드 (`caf until <앱>`, `caf until pid <n>`)
@Suite("Caffeinate 조건부 모드")
struct CaffeinateConditionTests {
    @Test(arguments: [
        ("until Xcode", CaffeinateProcessTarget.app("Xcode")),
        ("UNTIL  Final Cut Pro ", .app("Final Cut Pro")),
        ("while xcodebuild", .app("xcodebuild")),
        ("until pid 4321", .pid(4321)),
        ("until 99", .pid(99)),
    ])
    func parsesConditions(text: String, target: CaffeinateProcessTarget) {
        #expect(CaffeinateCommand.parse(text) == .untilProcess(target))
    }

    @Test(arguments: ["until", "until ", "until pid", "until pid abc", "until 0", "until pid -3", "untilXcode"])
    func incompleteConditionsAreNil(text: String) {
        #expect(CaffeinateCommand.parse(text) == nil)
    }

    @Test func conditionQueryKeepsTheRest() {
        #expect(CaffeinateCommand.conditionQuery("until") == "")
        #expect(CaffeinateCommand.conditionQuery("until  Xc ") == "Xc")
        #expect(CaffeinateCommand.conditionQuery("While Safari") == "Safari")
        #expect(CaffeinateCommand.conditionQuery("untilx") == nil)
        #expect(CaffeinateCommand.conditionQuery("1h") == nil)
    }

    @Test func timedAndOffStillWork() {
        #expect(CaffeinateCommand.parse("1h") == .timed(3600))
        #expect(CaffeinateCommand.parse("off") == .off)
        #expect(CaffeinateCommand.parse("") == .indefinite)
    }

    @Test func descriptionNamesTheProcess() {
        #expect(CaffeinateCommand.untilProcess(.app("Xcode")).description == "Xcode 종료까지")
        #expect(CaffeinateCommand.untilProcess(.pid(12)).description == "pid 12 종료까지")
    }

    @Test func appMatcherOrdersExactPrefixWord() {
        let apps: [CaffeinateAppMatcher.Candidate] = [
            .init(pid: 1, name: "Xcode Helper"),
            .init(pid: 2, name: "Final Cut Pro"),
            .init(pid: 3, name: "xcode"),
            .init(pid: 4, name: "Simulator"),
        ]
        #expect(CaffeinateAppMatcher.matches("Xcode", in: apps).map(\.pid) == [3, 1])
        #expect(CaffeinateAppMatcher.matches("cut", in: apps).map(\.pid) == [2])
        #expect(CaffeinateAppMatcher.matches("", in: apps).count == 4)
        #expect(CaffeinateAppMatcher.matches("zzz", in: apps).isEmpty)
    }

    @Test func activatedUntilNotice() {
        let notice = CaffeinateNotice.activatedUntil(name: "Xcode", keepsDisplayOn: false)
        #expect(notice.event == .activated)
        #expect(notice.title == "잠자기 방지 켜짐 · Xcode 종료까지")
        #expect(notice.body == "Xcode 종료 시 자동으로 꺼집니다 · 시스템 잠자기만 막음")
        let changed = CaffeinateNotice.activatedUntil(name: "pid 9", keepsDisplayOn: true, wasActive: true)
        #expect(changed.title == "잠자기 방지 조건 변경 · pid 9 종료까지")
        #expect(changed.body.hasSuffix("디스플레이도 켜 둠"))
    }

    @Test func conditionMetNotice() {
        let notice = CaffeinateNotice.conditionMet(name: "Xcode", duration: 4800)
        #expect(notice.event == .conditionMet)
        #expect(notice.title == "잠자기 방지 꺼짐")
        #expect(notice.body == "Xcode 종료 후 자동으로 꺼졌습니다 · 1시간 20분 동안 켜 둠")
    }
}
