import Foundation
import Testing
@testable import ToktokCore

/// File Filter 의 'Limit and Sort' 탭: 날짜 범위, 정렬, 결과 수 (workflows-24)
@Suite("AlfredFileFilterOptions")
struct AlfredFileFilterOptionsTests {
    private func fileFilter(_ config: [String: Any]) throws -> AlfredFileFilterInput {
        var full = config
        full["keyword"] = "f"
        let parsed = AlfredWorkflowParser.parse(dictionary: ["objects": [["uid": "FF", "type": "alfred.workflow.input.filefilter", "config": full]]])
        guard case .fileFilter(let input) = parsed.objects[0].config else { throw ParseFailure() }
        return input
    }

    private struct ParseFailure: Error {}

    // MARK: 결과 수

    @Test(arguments: [
        (nil, 40), (0, 40), (-5, 40), (5, 10), (10, 10), (100, 100), (200, 200), (500, 200),
    ] as [(Int?, Int)])
    func limitIsClamped(raw: Int?, expected: Int) throws {
        let config: [String: Any] = raw.map { ["limit": $0] } ?? [:]
        #expect(try fileFilter(config).limit == expected)
        #expect(AlfredFileFilterInput.resultLimit(plistValue: raw ?? 0) == expected)
    }

    // MARK: 날짜 범위

    @Test(arguments: [
        (1, AlfredFileDateRange(period: .today, field: .modified)),
        (2, AlfredFileDateRange(period: .last3Days, field: .modified)),
        (3, AlfredFileDateRange(period: .last7Days, field: .modified)),
        (4, AlfredFileDateRange(period: .last30Days, field: .modified)),
        (5, AlfredFileDateRange(period: .olderThan30Days, field: .modified)),
        (6, AlfredFileDateRange(period: .today, field: .created)),
        (7, AlfredFileDateRange(period: .last3Days, field: .created)),
        (8, AlfredFileDateRange(period: .last7Days, field: .created)),
        (9, AlfredFileDateRange(period: .last30Days, field: .created)),
        (10, AlfredFileDateRange(period: .olderThan30Days, field: .created)),
    ])
    func decodesDateRange(raw: Int, expected: AlfredFileDateRange) throws {
        #expect(AlfredFileDateRange(plistValue: raw) == expected)
        #expect(try fileFilter(["daterange": raw]).dateRangeFilter == expected)
        #expect(expected.plistValue == raw)
    }

    @Test func noDateRange() throws {
        #expect(AlfredFileDateRange(plistValue: 0) == nil)
        #expect(AlfredFileDateRange(plistValue: 11) == nil)
        #expect(AlfredFileDateRange(plistValue: -1) == nil)
        #expect(try fileFilter([:]).dateRangeFilter == nil)
        #expect(try fileFilter(["daterange": 2]).dateRange == 2, "원문도 남긴다")
    }

    @Test(arguments: [
        (AlfredFileDateRange(period: .today, field: .modified), "kMDItemContentModificationDate >= $time.today"),
        (AlfredFileDateRange(period: .last3Days, field: .modified), "kMDItemContentModificationDate >= $time.today(-3)"),
        (AlfredFileDateRange(period: .last7Days, field: .modified), "kMDItemContentModificationDate >= $time.today(-7)"),
        (AlfredFileDateRange(period: .last30Days, field: .created), "kMDItemContentCreationDate >= $time.today(-30)"),
        (AlfredFileDateRange(period: .olderThan30Days, field: .modified), "kMDItemContentModificationDate < $time.today(-30)"),
        (AlfredFileDateRange(period: .olderThan30Days, field: .created), "kMDItemContentCreationDate < $time.today(-30)"),
    ])
    func spotlightClause(range: AlfredFileDateRange, expected: String) {
        #expect(range.spotlightClause == expected)
    }

    // MARK: 정렬

    @Test func decodesSortMode() throws {
        #expect(try fileFilter([:]).sort == .alfredKnowledge)
        #expect(try fileFilter(["sortmode": 1]).sort == .created)
        #expect(try fileFilter(["sortmode": 2]).sort == .modified)
        #expect(try fileFilter(["sortmode": 9]).sort == .alfredKnowledge, "모르는 값은 Alfred Knowledge(톡톡 순위)")
        #expect(try fileFilter(["sortmode": 2]).sortMode == 2)
        #expect(AlfredFileFilterSort.alfredKnowledge.dateField == nil)
        #expect(AlfredFileFilterSort.created.dateField == .created)
        #expect(AlfredFileFilterSort.modified.dateField == .modified)
        #expect(AlfredFileDateField.modified.spotlightAttribute == "kMDItemContentModificationDate")
        #expect(AlfredFileDateField.created.spotlightAttribute == "kMDItemContentCreationDate")
    }

    @Test func dateSortPutsNewestFirstAndMissingDatesLast() {
        let day: TimeInterval = 86_400
        let items: [(String, Date?)] = [
            ("old", Date(timeIntervalSince1970: 1 * day)),
            ("none1", nil),
            ("new", Date(timeIntervalSince1970: 3 * day)),
            ("mid", Date(timeIntervalSince1970: 2 * day)),
            ("none2", nil),
            ("mid2", Date(timeIntervalSince1970: 2 * day)),
        ]
        let sorted = AlfredFileFilterSort.modified.ordered(items) { $0.1 }.map(\.0)
        #expect(sorted == ["new", "mid", "mid2", "old", "none1", "none2"], "같은 날짜·날짜 없음은 원래 순서")
        #expect(AlfredFileFilterSort.created.ordered(items) { $0.1 }.map(\.0) == sorted)
        #expect(AlfredFileFilterSort.alfredKnowledge.ordered(items) { $0.1 }.map(\.0) == items.map(\.0), "Alfred Knowledge 는 그대로")
    }
}
