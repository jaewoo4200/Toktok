import Foundation
import Testing
@testable import ToktokCore

@Suite("UsageStatisticsLedger")
struct UsageStatisticsLedgerTests {
    /// 시간대를 고정한 달력 (실행 환경의 시간대·로케일과 무관하게 결정적으로 검증한다)
    private static func calendar(_ timeZone: String, _ identifier: Calendar.Identifier = .gregorian) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: timeZone)!
        return calendar
    }

    private let seoul = Self.calendar("Asia/Seoul")
    private let utc = Self.calendar("UTC")
    private let newYork = Self.calendar("America/New_York")

    private func date(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// 서울 시각
    private func kst(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        date(seoul, year, month, day, hour, minute)
    }

    private func key(_ date: Date) -> String {
        UsageStatisticsLedger.dayKey(date, calendar: seoul)
    }

    // MARK: - 카테고리

    @Test func categoryRawValuesAreStableJSONKeys() {
        #expect(UsageCategory.allCases.map(\.rawValue) == [
            "panel.doubleTap", "panel.menu", "panel.hook", "panel.clipboardHotkey", "panel.hotkey", "panel.snippetHotkey", "panel.workflow", "panel.universalActionsHotkey", "search",
            "action.app", "action.file", "action.contact", "action.web", "action.command",
            "clipboard", "action.other",
        ])
    }

    @Test func displayNamesAreKoreanAndDistinct() {
        #expect(UsageCategory.allCases.map(\.displayName) == [
            "더블 탭 호출", "메뉴 호출", "훅 호출", "클립보드 핫키 호출", "키 조합 호출", "스니펫 핫키 호출", "워크플로 호출", "선택 항목 액션 핫키 호출", "검색", "앱 열기", "파일 액션", "연락처", "웹 검색", "명령", "클립보드", "기타",
        ])
        #expect(Set(UsageCategory.allCases.map(\.displayName)).count == UsageCategory.allCases.count)
    }

    @Test func actionCategoryFollowsItemKind() {
        let expected: [ItemKind: UsageCategory] = [
            .application: .openApp, .preferencePane: .openApp,
            .folder: .openFile, .file: .openFile, .image: .openFile, .textFile: .openFile, .document: .openFile,
            .contact: .contact, .webSearch: .webSearch, .command: .command,
            .calculation: .other, .clipboard: .clipboard, .other: .other,
        ]
        #expect(Set(expected.keys) == Set(ItemKind.allCases))
        for (kind, category) in expected {
            #expect(UsageCategory.forAction(on: kind) == category, "\(kind)")
        }
    }

    // MARK: - 날짜 키

    @Test func dayKeyUsesCalendarTimeZone() {
        // 2026-10-20 15:30 UTC = 2026-10-21 00:30 KST
        let instant = date(utc, 2026, 10, 20, 15, 30)
        #expect(UsageStatisticsLedger.dayKey(instant, calendar: seoul) == "2026-10-21")
        #expect(UsageStatisticsLedger.dayKey(instant, calendar: utc) == "2026-10-20")
        #expect(UsageStatisticsLedger.dayKey(instant, calendar: newYork) == "2026-10-20")
        // 자정 경계
        #expect(key(kst(2026, 10, 21, 23, 59)) == "2026-10-21")
        #expect(key(kst(2026, 10, 22, 0, 0)) == "2026-10-22")
    }

    @Test func dayKeyIsZeroPaddedGregorianDigitsRegardlessOfCalendarAndLocale() {
        #expect(key(kst(2026, 1, 5)) == "2026-01-05")
        #expect(key(kst(2026, 12, 31)) == "2026-12-31")

        var buddhist = Self.calendar("Asia/Seoul", .buddhist)
        buddhist.locale = Locale(identifier: "th_TH")
        var japanese = Self.calendar("Asia/Seoul", .japanese)
        japanese.locale = Locale(identifier: "ja_JP")
        var arabic = seoul
        arabic.locale = Locale(identifier: "ar_SA")
        var korean = seoul
        korean.locale = Locale(identifier: "ko_KR")
        for calendar in [buddhist, japanese, arabic, korean] {
            #expect(UsageStatisticsLedger.dayKey(kst(2026, 10, 21), calendar: calendar) == "2026-10-21", "\(calendar.identifier)")
        }
    }

    @Test func dateFromDayKeyIsStartOfDayInCalendarTimeZone() throws {
        #expect(UsageStatisticsLedger.date(fromDayKey: "2026-10-21", calendar: seoul) == kst(2026, 10, 21, 0, 0))
        #expect(UsageStatisticsLedger.date(fromDayKey: "2026-10-21", calendar: utc) == date(utc, 2026, 10, 21, 0, 0))
        // 다른 달력을 줘도 그레고리력 키로 읽는다
        #expect(UsageStatisticsLedger.date(fromDayKey: "2026-10-21", calendar: Self.calendar("Asia/Seoul", .buddhist)) == kst(2026, 10, 21, 0, 0))

        for valid in ["2026-01-01", "2026-02-28", "2028-02-29", "2026-12-31", "2027-03-14"] {
            let parsed = try #require(UsageStatisticsLedger.date(fromDayKey: valid, calendar: seoul), "\(valid)")
            #expect(key(parsed) == valid)
        }
    }

    @Test func dateFromDayKeyRejectsMalformedOrImpossibleKeys() {
        let invalid = [
            "", "2026-10", "2026-10-21-01", "2026-1-5", "26-10-21", "20261021", "2026/10/21",
            "2026-02-30", "2027-02-29", "2026-13-01", "2026-00-10", "2026-10-00", "2026-10-32",
            "abcd-ef-gh", " 2026-10-21", "2026-10-21 ", "２０２６-10-21", "+026-10-21", "-001-01-01",
        ]
        for key in invalid {
            #expect(UsageStatisticsLedger.date(fromDayKey: key, calendar: seoul) == nil, "\(key)")
        }
    }

    // MARK: - record

    @Test func recordAccumulatesPerDayAndCategory() {
        var ledger = UsageStatisticsLedger()
        ledger.record(.panelDoubleTap, at: kst(2026, 10, 21, 9), calendar: seoul)
        ledger.record(.panelDoubleTap, at: kst(2026, 10, 21, 18), calendar: seoul)
        ledger.record(.search, at: kst(2026, 10, 21, 18), calendar: seoul, count: 3)
        // 자정을 넘기면 다음 날
        ledger.record(.openApp, at: kst(2026, 10, 22, 0, 5), calendar: seoul)
        // count 가 0 이하면 무시
        ledger.record(.openFile, at: kst(2026, 10, 22), calendar: seoul, count: 0)
        ledger.record(.openFile, at: kst(2026, 10, 22), calendar: seoul, count: -2)

        #expect(ledger.days == [
            "2026-10-21": ["panel.doubleTap": 2, "search": 3],
            "2026-10-22": ["action.app": 1],
        ])
        #expect(ledger.totalCount == 6)
    }

    @Test func recordUsesCalendarTimeZoneForTheDay() {
        var ledger = UsageStatisticsLedger()
        let instant = date(utc, 2026, 10, 20, 15, 30)
        ledger.record(.search, at: instant, calendar: seoul)
        ledger.record(.search, at: instant, calendar: utc)
        #expect(ledger.days == ["2026-10-21": ["search": 1], "2026-10-20": ["search": 1]])
    }

    // MARK: - 합계

    @Test func totalsSumAcrossDaysAndFoldUnknownKeysIntoOther() {
        let ledger = UsageStatisticsLedger(days: [
            "2026-10-20": ["search": 2, "action.app": 1, "future.feature": 4],
            "2026-10-21": ["search": 1, "action.other": 1],
        ])
        #expect(ledger.totalCount == 9)
        #expect(ledger.total(for: .search) == 3)
        #expect(ledger.total(for: .openApp) == 1)
        #expect(ledger.total(for: .other) == 5)
        #expect(ledger.total(for: .contact) == 0)
        #expect(ledger.totals() == [.search: 3, .openApp: 1, .other: 5])
        #expect(ledger.totals().values.reduce(0, +) == ledger.totalCount)

        let empty = UsageStatisticsLedger()
        #expect(empty.totalCount == 0)
        #expect(empty.totals().isEmpty)
        #expect(empty.rankedTotals().isEmpty)
    }

    @Test func rankedTotalsSortByCountThenCategoryOrder() {
        let ledger = UsageStatisticsLedger(days: [
            "2026-10-20": ["action.file": 2, "search": 3, "action.contact": 2],
            "2026-10-21": ["search": 2, "panel.doubleTap": 2],
        ])
        #expect(ledger.rankedTotals() == [
            .init(category: .search, count: 5),
            .init(category: .panelDoubleTap, count: 2),
            .init(category: .openFile, count: 2),
            .init(category: .contact, count: 2),
        ])
        #expect(ledger.rankedTotals().map(\.id) == [.search, .panelDoubleTap, .openFile, .contact])
    }

    // MARK: - summary

    @Test func summaryCountsCalendarDaysFromFirstRecord() {
        var ledger = UsageStatisticsLedger()
        ledger.record(.search, at: kst(2026, 10, 12, 23, 50), calendar: seoul, count: 4)
        ledger.record(.openApp, at: kst(2026, 10, 20), calendar: seoul, count: 3)
        ledger.record(.panelDoubleTap, at: kst(2026, 10, 21, 0, 10), calendar: seoul, count: 3)

        let summary = ledger.summary(now: kst(2026, 10, 21, 8), calendar: seoul)
        #expect(summary == .init(firstDay: "2026-10-12", totalCount: 10, dayCount: 10, averagePerDay: 1.0))
        #expect(summary.text == "2026-10-12 부터 10회 사용, 하루 평균 1.0회")

        // 하루 평균은 소수 첫째 자리까지
        let later = ledger.summary(now: kst(2026, 10, 14, 23, 59), calendar: seoul)
        #expect(later.dayCount == 3)
        #expect(later.text == "2026-10-12 부터 10회 사용, 하루 평균 3.3회")
    }

    @Test func summaryOnFirstDayIsOneDayAndFutureFirstDayStaysOne() {
        var ledger = UsageStatisticsLedger()
        ledger.record(.search, at: kst(2026, 10, 21, 0, 1), calendar: seoul, count: 7)
        #expect(ledger.summary(now: kst(2026, 10, 21, 23, 59), calendar: seoul)
            == .init(firstDay: "2026-10-21", totalCount: 7, dayCount: 1, averagePerDay: 7))
        // 시계가 뒤로 가서 첫 기록일이 미래여도 최소 1일
        #expect(ledger.summary(now: kst(2026, 10, 18), calendar: seoul).dayCount == 1)
    }

    @Test func summaryWhenEmptyOrOnlyZeroDays() {
        let empty = UsageStatisticsLedger().summary(now: kst(2026, 10, 21), calendar: seoul)
        #expect(empty == .init(firstDay: nil, totalCount: 0, dayCount: 0, averagePerDay: 0))
        #expect(empty.text == "아직 기록이 없습니다.")

        // 횟수가 없는 날은 첫날로 치지 않는다
        let ledger = UsageStatisticsLedger(days: [
            "2026-10-01": [:],
            "2026-10-02": ["search": 0],
            "2026-10-05": ["search": 2],
        ])
        let summary = ledger.summary(now: kst(2026, 10, 6), calendar: seoul)
        #expect(summary.firstDay == "2026-10-05")
        #expect(summary.dayCount == 2)
        #expect(summary.averagePerDay == 1)
    }

    @Test func summaryDayCountIsCalendarDaysAcrossDaylightSaving() {
        // 미국 동부: 2026-11-01 서머타임 해제(25시간), 2027-03-14 서머타임 시작(23시간)
        var autumn = UsageStatisticsLedger()
        autumn.record(.search, at: date(newYork, 2026, 10, 31, 23, 30), calendar: newYork)
        #expect(autumn.summary(now: date(newYork, 2026, 11, 2, 0, 30), calendar: newYork).dayCount == 3)

        var spring = UsageStatisticsLedger()
        spring.record(.search, at: date(newYork, 2027, 3, 13, 0, 10), calendar: newYork)
        #expect(spring.summary(now: date(newYork, 2027, 3, 15, 23, 50), calendar: newYork).dayCount == 3)
    }

    // MARK: - dailySeries

    @Test func dailySeriesFillsMissingDaysWithZeroInOrder() {
        var ledger = UsageStatisticsLedger()
        ledger.record(.search, at: kst(2026, 10, 19), calendar: seoul, count: 2)
        ledger.record(.openApp, at: kst(2026, 10, 21, 1), calendar: seoul)
        ledger.record(.panelDoubleTap, at: kst(2026, 10, 21, 23), calendar: seoul)
        // 창 밖의 기록은 들어가지 않는다
        ledger.record(.webSearch, at: kst(2026, 10, 10), calendar: seoul)
        ledger.record(.webSearch, at: kst(2026, 10, 23), calendar: seoul)

        let series = ledger.dailySeries(days: 5, endingOn: kst(2026, 10, 21, 15), calendar: seoul)
        #expect(series.map(\.day) == ["2026-10-17", "2026-10-18", "2026-10-19", "2026-10-20", "2026-10-21"])
        #expect(series.map(\.id) == series.map(\.day))
        #expect(series.map(\.date) == (17...21).map { kst(2026, 10, $0, 0, 0) })
        #expect(series.map(\.total) == [0, 0, 2, 0, 2])
        #expect(series[0].counts.isEmpty)
        #expect(series[2].counts == [.search: 2])
        #expect(series[4].counts == [.openApp: 1, .panelDoubleTap: 1])
    }

    @Test func dailySeriesLengthAndEmptyLedger() {
        let end = kst(2026, 10, 21)
        let series = UsageStatisticsLedger().dailySeries(days: UsageStatisticsLedger.recentDays, endingOn: end, calendar: seoul)
        #expect(series.count == 28)
        #expect(series.first?.day == "2026-09-24")
        #expect(series.last?.day == "2026-10-21")
        #expect(series.allSatisfy { $0.total == 0 && $0.counts.isEmpty })
        #expect(Set(series.map(\.day)).count == 28)

        #expect(UsageStatisticsLedger().dailySeries(days: 1, endingOn: end, calendar: seoul).map(\.day) == ["2026-10-21"])
        #expect(UsageStatisticsLedger().dailySeries(days: 0, endingOn: end, calendar: seoul).isEmpty)
        #expect(UsageStatisticsLedger().dailySeries(days: -3, endingOn: end, calendar: seoul).isEmpty)
    }

    @Test func dailySeriesCrossesYearAndDaylightSavingBoundaries() {
        let ledger = UsageStatisticsLedger()
        #expect(ledger.dailySeries(days: 3, endingOn: kst(2027, 1, 1, 0, 0), calendar: seoul).map(\.day)
            == ["2026-12-30", "2026-12-31", "2027-01-01"])

        let autumn = ledger.dailySeries(days: 4, endingOn: date(newYork, 2026, 11, 2, 23, 59), calendar: newYork)
        #expect(autumn.map(\.day) == ["2026-10-30", "2026-10-31", "2026-11-01", "2026-11-02"])
        #expect(autumn.map(\.date) == [30, 31].map { date(newYork, 2026, 10, $0, 0, 0) } + [1, 2].map { date(newYork, 2026, 11, $0, 0, 0) })

        let spring = ledger.dailySeries(days: 3, endingOn: date(newYork, 2027, 3, 15, 0, 0), calendar: newYork)
        #expect(spring.map(\.day) == ["2027-03-13", "2027-03-14", "2027-03-15"])
    }

    @Test func dailySeriesFoldsUnknownKeysIntoOtherButKeepsTotal() {
        let ledger = UsageStatisticsLedger(days: ["2026-10-21": ["future.feature": 2, "action.other": 1, "search": 1]])
        let day = ledger.dailySeries(days: 1, endingOn: kst(2026, 10, 21), calendar: seoul)[0]
        #expect(day.counts == [.other: 3, .search: 1])
        #expect(day.total == 4)
    }

    // MARK: - prune

    @Test func pruneKeepsOnlyRecentDays() {
        var ledger = UsageStatisticsLedger(days: [
            "2026-10-21": ["search": 1],  // 오늘
            "2026-10-19": ["search": 1],  // 오늘 포함 3일째: 남는다
            "2026-10-18": ["search": 1],  // 지운다
            "2025-01-01": ["search": 1],  // 지운다
            "2026-10-25": ["search": 1],  // 미래(시계가 뒤로 간 경우): 남는다
            "garbage": ["search": 1],     // 날짜가 아닌 키: 지운다
            "2026-10-20": [:],            // 빈 날: 지운다
        ])
        ledger.prune(keepingDays: 3, now: kst(2026, 10, 21, 0, 30), calendar: seoul)
        #expect(Set(ledger.days.keys) == ["2026-10-19", "2026-10-21", "2026-10-25"])
    }

    @Test func pruneDefaultKeeps400Days() throws {
        #expect(UsageStatisticsLedger.defaultRetentionDays == 400)
        let today = kst(2026, 10, 21, 0, 0)
        let kept = key(try #require(seoul.date(byAdding: .day, value: -399, to: today)))
        let dropped = key(try #require(seoul.date(byAdding: .day, value: -400, to: today)))
        var ledger = UsageStatisticsLedger(days: [kept: ["search": 1], dropped: ["search": 1], "2026-10-21": ["search": 1]])
        ledger.prune(now: kst(2026, 10, 21, 22), calendar: seoul)
        #expect(Set(ledger.days.keys) == [kept, "2026-10-21"])
    }

    @Test func pruneWithNonPositiveKeepingDaysRemovesEverything() {
        var ledger = UsageStatisticsLedger(days: ["2026-10-21": ["search": 1]])
        ledger.prune(keepingDays: 0, now: kst(2026, 10, 21), calendar: seoul)
        #expect(ledger == UsageStatisticsLedger())
    }

    // MARK: - report

    @Test func reportListsSummaryTotalsAndRecentDays() {
        var ledger = UsageStatisticsLedger()
        ledger.record(.webSearch, at: kst(2026, 9, 1), calendar: seoul)            // 최근 28일 밖
        ledger.record(.openApp, at: kst(2026, 10, 20), calendar: seoul, count: 4)
        ledger.record(.panelDoubleTap, at: kst(2026, 10, 21, 8), calendar: seoul, count: 3)
        ledger.record(.search, at: kst(2026, 10, 21, 9), calendar: seoul, count: 2)

        let report = ledger.report(now: kst(2026, 10, 21, 20), calendar: seoul)

        // 2026-09-01 ~ 2026-10-21 = 51일, 10 / 51 = 0.196…
        let header = [
            "2026-09-01 부터 10회 사용, 하루 평균 0.2회",
            "",
            "앱 열기\t4",
            "더블 탭 호출\t3",
            "검색\t2",
            "웹 검색\t1",
            "",
        ]
        let september = (24...30).map { "2026-09-\($0)\t0" }
        let october = (1...21).map { day -> String in
            let key = day < 10 ? "2026-10-0\(day)" : "2026-10-\(day)"
            switch day {
            case 20: return "\(key)\t4"
            case 21: return "\(key)\t5"
            default: return "\(key)\t0"
            }
        }
        #expect(september.count + october.count == 28)
        #expect(report == (header + september + october).joined(separator: "\n"))
    }

    @Test func reportWhenEmpty() {
        #expect(UsageStatisticsLedger().report(now: kst(2026, 10, 21), calendar: seoul) == "아직 기록이 없습니다.")
    }

    // MARK: - Codable

    @Test func jsonRoundTripPreservesUnknownCategoryKeys() throws {
        let json = #"{"days":{"2026-10-20":{"search":2,"future.feature":7},"2026-10-21":{"panel.doubleTap":1}}}"#
        var ledger = try JSONDecoder().decode(UsageStatisticsLedger.self, from: Data(json.utf8))
        #expect(ledger.days["2026-10-20"]?["future.feature"] == 7)
        #expect(ledger.totalCount == 10)

        // 이어서 기록해도 모르는 키는 그대로 남는다
        ledger.record(.search, at: kst(2026, 10, 20), calendar: seoul)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(ledger)
        #expect(String(decoding: data, as: UTF8.self)
            == #"{"days":{"2026-10-20":{"future.feature":7,"search":3},"2026-10-21":{"panel.doubleTap":1}}}"#)
        #expect(try JSONDecoder().decode(UsageStatisticsLedger.self, from: data) == ledger)
    }

    @Test func jsonRoundTripOfRecordedLedger() throws {
        var ledger = UsageStatisticsLedger()
        for (index, category) in UsageCategory.allCases.enumerated() {
            ledger.record(category, at: kst(2026, 10, 1 + index), calendar: seoul, count: index + 1)
        }
        let decoded = try JSONDecoder().decode(UsageStatisticsLedger.self, from: JSONEncoder().encode(ledger))
        #expect(decoded == ledger)
        #expect(decoded.totals() == ledger.totals())
    }

    @Test func decodesEmptyObjectAsEmptyLedger() throws {
        let ledger = try JSONDecoder().decode(UsageStatisticsLedger.self, from: Data("{}".utf8))
        #expect(ledger == UsageStatisticsLedger())
    }
}
