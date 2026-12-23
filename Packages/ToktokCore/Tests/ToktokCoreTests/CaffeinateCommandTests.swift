import Foundation
import Testing
@testable import ToktokCore

@Suite("CaffeinateCommand")
struct CaffeinateCommandTests {
    @Test(arguments: ["", "  "])
    func emptyIsIndefinite(text: String) {
        #expect(CaffeinateCommand.parse(text) == .indefinite)
    }

    @Test(arguments: ["off", "OFF", "stop", "끄기", "해제", "0", " off "])
    func offWords(text: String) {
        #expect(CaffeinateCommand.parse(text) == .off)
    }

    @Test(arguments: [("1h", 3600.0), ("30m", 1800.0), ("1h30m", 5400.0), ("2시간", 7200.0), ("45", 2700.0)])
    func durations(text: String, seconds: TimeInterval) {
        #expect(CaffeinateCommand.parse(text) == .timed(seconds))
    }

    @Test(arguments: ["abc", "1x", "on 1h", "-1h"])
    func unknownIsNil(text: String) {
        #expect(CaffeinateCommand.parse(text) == nil)
    }

    @Test func descriptions() {
        #expect(CaffeinateCommand.indefinite.description == "무기한")
        #expect(CaffeinateCommand.timed(5400).description == "1시간 30분 동안")
        #expect(CaffeinateCommand.off.description == "끄기")
    }
}
