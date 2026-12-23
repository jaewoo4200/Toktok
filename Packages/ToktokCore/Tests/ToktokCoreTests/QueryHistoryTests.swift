import Foundation
import Testing
@testable import ToktokCore

/// 런처 입력 기록: 최근 순·중복 없음·최대 20개·원문 보존, 5분 안의 마지막 입력, 기록 여부 판단
@Suite("QueryHistory")
struct QueryHistoryTests {
    @Test func recordsNewestFirstWithoutDuplicatesKeepingRawText() {
        var history = QueryHistory()
        history.record("사파리")
        history.record(" 보고서")
        history.record("사파리")
        #expect(history.entries == ["사파리", " 보고서"], "앞 공백(파일 모드 표식)은 그대로 남는다")
        history.record("")
        history.record("   ")
        #expect(history.entries == ["사파리", " 보고서"], "공백만인 글자는 기록하지 않는다")
        history.record("open ")
        #expect(history.entries.first == "open ", "접두만 친 상태도 원문대로")
        history.record(" 보고서")
        #expect(history.entries == [" 보고서", "open ", "사파리"], "중복 비교도 원문 기준")
        #expect(!history.isEmpty)
    }

    @Test func capsAtLimit() {
        var history = QueryHistory(limit: 3)
        for i in 1...5 { history.record("q\(i)") }
        #expect(history.entries == ["q5", "q4", "q3"])
        let capped = QueryHistory(entries: ["a", "b", "c", "d"], limit: 2)
        #expect(capped.entries == ["a", "b"])
        #expect(QueryHistory.defaultLimit == 20)
        #expect(QueryHistory(limit: 0).limit == 1)
    }

    @Test func latestWithinWindow() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var history = QueryHistory()
        #expect(history.latest(now: t0) == nil)
        history.record(" 계약서", at: t0)
        #expect(history.latest(within: 300, now: t0.addingTimeInterval(299)) == " 계약서", "파일 모드 질의가 그대로 되살아난다")
        #expect(history.latest(within: 300, now: t0.addingTimeInterval(300)) == " 계약서")
        #expect(history.latest(within: 300, now: t0.addingTimeInterval(301)) == nil)
        #expect(history.latest(within: 300, now: t0.addingTimeInterval(-1)) == nil, "미래에 기록된 것은 돌려주지 않는다")
        history.record("def", at: t0.addingTimeInterval(10))
        #expect(history.latest(now: t0.addingTimeInterval(20)) == "def")
        #expect(history.lastRecordedAt == t0.addingTimeInterval(10))
    }

    @Test func clearRemovesEverything() {
        var history = QueryHistory(entries: ["a"], lastRecordedAt: Date())
        history.clear()
        #expect(history.isEmpty)
        #expect(history.lastRecordedAt == nil)
        #expect(history.latest() == nil)
    }

    @Test func shouldRecordSkipsBlankRestoredLongAndPrivateQueries() {
        #expect(QueryHistory.shouldRecord("safari", restored: nil, isPrivateKeywordMode: false))
        #expect(QueryHistory.shouldRecord(" 보고서", restored: nil, isPrivateKeywordMode: false), "파일 모드도 기록")
        #expect(!QueryHistory.shouldRecord("   ", restored: nil, isPrivateKeywordMode: false))
        // 되살린 글자를 손대지 않고 닫으면 다시 기록하지 않는다 (5분 창이 늘어나지 않게). 고치면 기록.
        #expect(!QueryHistory.shouldRecord("safari", restored: "safari", isPrivateKeywordMode: false))
        #expect(QueryHistory.shouldRecord("safari2", restored: "safari", isPrivateKeywordMode: false))
        // 길이 제한
        let long = String(repeating: "a", count: QueryHistory.maxRecordedLength + 1)
        #expect(!QueryHistory.shouldRecord(long, restored: nil, isPrivateKeywordMode: false))
        #expect(QueryHistory.shouldRecord(String(long.prefix(QueryHistory.maxRecordedLength)), restored: nil, isPrivateKeywordMode: false))
        #expect(QueryHistory.shouldRecord("abc", restored: nil, isPrivateKeywordMode: false, maxLength: 3))
        #expect(!QueryHistory.shouldRecord("abcd", restored: nil, isPrivateKeywordMode: false, maxLength: 3))
        // 비공개 키워드 모드 (clip/cb, >, 워크플로)
        #expect(!QueryHistory.shouldRecord("clip token", restored: nil, isPrivateKeywordMode: true))
    }

    /// 5분 창 연장 시나리오를 시계로 재현: 10:00 기록 → 10:04 복원 뒤 손대지 않고 닫음(기록 없음) → 10:06 에는 복원되지 않는다
    @Test func restoredQueryClosedUntouchedDoesNotExtendWindow() {
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        var history = QueryHistory()
        history.record("safari", at: t0)
        let restored = history.latest(now: t0.addingTimeInterval(240))
        #expect(restored == "safari")
        if QueryHistory.shouldRecord("safari", restored: restored, isPrivateKeywordMode: false) {
            history.record("safari", at: t0.addingTimeInterval(240))
        }
        #expect(history.lastRecordedAt == t0, "복원값 그대로 닫으면 시각이 갱신되지 않는다")
        #expect(history.latest(now: t0.addingTimeInterval(360)) == nil)
    }
}
