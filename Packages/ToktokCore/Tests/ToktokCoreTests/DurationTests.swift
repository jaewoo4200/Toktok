import Foundation
import Testing
@testable import ToktokCore

@Suite("DurationParser")
struct DurationParserTests {
    @Test(arguments: [
        ("1h", 3600.0),
        ("30m", 1800.0),
        ("1h30m", 5400.0),
        ("1h 30m", 5400.0),
        ("1H30M", 5400.0),
        ("1.5h", 5400.0),
        ("90s", 90.0),
        ("2hr", 7200.0),
        ("10min", 600.0),
        ("2시간", 7200.0),
        ("30분", 1800.0),
        ("1시간30분", 5400.0),
        ("1시간 30분", 5400.0),
        ("45초", 45.0),
        ("1:30", 5400.0),
        ("0:45", 2700.0),
        ("30", 1800.0),
        ("1h 30", 5400.0),
        ("  2h  ", 7200.0),
    ])
    func parsesDurations(text: String, expected: TimeInterval) {
        #expect(DurationParser.parse(text) == expected)
    }

    @Test(arguments: ["", "   ", "h", "abc", "1x", "0", "0m", "-5m", "1:60", "1:", "30 1h", "1h abc", "1hh"])
    func rejectsInvalid(text: String) {
        #expect(DurationParser.parse(text) == nil)
    }
}

@Suite("DurationFormatter")
struct DurationFormatterTests {
    @Test(arguments: [
        (5400.0, "1시간 30분"),
        (1800.0, "30분"),
        (3600.0, "1시간"),
        (45.0, "45초"),
        (0.0, "0초"),
        (-3.0, "0초"),
        (3659.0, "1시간"),
        (7320.0, "2시간 2분"),
        (59.6, "1분"),
    ])
    func formatsKorean(seconds: TimeInterval, expected: String) {
        #expect(DurationFormatter.korean(seconds) == expected)
    }
}
