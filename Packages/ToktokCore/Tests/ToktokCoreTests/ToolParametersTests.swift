import Foundation
import Testing
@testable import ToktokCore

@Suite("Timecode")
struct TimecodeTests {
    @Test(arguments: [
        ("90", 90.0),
        ("90.5", 90.5),
        (".5", 0.5),
        ("0", 0.0),
        ("1:30", 90.0),
        ("1:30.25", 90.25),
        ("01:02:03", 3723.0),
        ("1:02:03,250", 3723.25),
        ("90:00", 5400.0),
        ("1m30s", 90.0),
        ("1h2m3s", 3723.0),
        ("1H 2M 3S", 3723.0),
        ("90s", 90.0),
        ("2m", 120.0),
        ("1.5m", 90.0),
        ("1h", 3600.0),
        ("2min 5sec", 125.0),
        ("1 m 30 s", 90.0),
        ("  1:30  ", 90.0),
        ("1분 30초", 90.0),
        ("1분30초", 90.0),
        ("90초", 90.0),
        ("1시간", 3600.0),
        ("1시간 2분 3초", 3723.0),
        ("2.5초", 2.5),
    ])
    func parses(text: String, expected: Double) throws {
        let value = try #require(Timecode.parse(text))
        #expect(abs(value - expected) < 1e-9)
    }

    @Test(arguments: ["", "   ", "-5", "-1:30", "1:60", "1:30:60", "1:", ":30", "1:2:3:4", "abc", "1x", "1m 30",
                      "30s 1m", "1m1m", "1..5", "1.2.3s", "m", "1h-2m", "nan", "inf", "1e3", "5 초 3", "1:30s"])
    func rejects(text: String) {
        #expect(Timecode.parse(text) == nil)
    }

    @Test(arguments: [
        (83.5, "1:23.5"),
        (3723, "1:02:03"),
        (5, "0:05"),
        (59.999, "1:00"),
        (0, "0:00"),
        (-4, "0:00"),
        (60, "1:00"),
        (3599.96, "1:00:00"),
        (3723.46, "1:02:03.5"),
        (36_000, "10:00:00"),
        (0.04, "0:00"),
        (0.06, "0:00.1"),
    ])
    func displays(seconds: Double, expected: String) {
        #expect(Timecode.display(seconds) == expected)
    }

    @Test func displayHandlesNonFinite() {
        #expect(Timecode.display(.nan) == "0:00")
        #expect(Timecode.display(.infinity) == "0:00")
    }

    @Test(arguments: [
        (3723.5, "01:02:03.500"),
        (0, "00:00:00.000"),
        (1.2346, "00:00:01.235"),
        (-1, "00:00:00.000"),
        (90.25, "00:01:30.250"),
    ])
    func formatsForFFmpeg(seconds: Double, expected: String) {
        #expect(Timecode.ffmpeg(seconds) == expected)
    }

    @Test(arguments: ["0:05", "1:23.5", "1:02:03", "12:34:56.7"])
    func displayRoundTripsThroughParse(text: String) throws {
        let seconds = try #require(Timecode.parse(text))
        #expect(Timecode.display(seconds) == text)
    }
}

@Suite("TimeRangeRule")
struct TimeRangeRuleTests {
    private func success(_ start: Double, _ end: Double?, _ duration: Double) -> [Double]? {
        guard case .success(let range) = TimeRangeRule.clamp(start: start, end: end, duration: duration) else { return nil }
        return [range.start, range.end]
    }

    private func failure(_ start: Double, _ end: Double?, _ duration: Double) -> TimeRangeError? {
        guard case .failure(let error) = TimeRangeRule.clamp(start: start, end: end, duration: duration) else { return nil }
        return error
    }

    @Test func passesValidRangeThrough() {
        #expect(success(10, 20, 60) == [10, 20])
        #expect(success(0, 60, 60) == [0, 60])
    }

    @Test func missingOrLongEndBecomesDuration() {
        #expect(success(10, nil, 60) == [10, 60])
        #expect(success(10, 90, 60) == [10, 60])
        #expect(success(0, .infinity, 60) == [0, 60])
        #expect(success(0, .nan, 60) == [0, 60])
    }

    @Test func negativeStartBecomesZero() {
        #expect(success(-5, 30, 60) == [0, 30])
        #expect(success(.nan, 30, 60) == [0, 30])
        #expect(success(-5, nil, 60) == [0, 60])
    }

    @Test func rejectsStartAtOrBeyondDuration() {
        #expect(failure(60, nil, 60) == .startBeyondDuration)
        #expect(failure(75, 80, 60) == .startBeyondDuration)
        #expect(failure(0, 10, 0) == .startBeyondDuration)
    }

    @Test func rejectsEmptyOrReversedRange() {
        #expect(failure(30, 30, 60) == .startNotBeforeEnd)
        #expect(failure(40, 20, 60) == .startNotBeforeEnd)
        #expect(failure(-10, -5, 60) == .startNotBeforeEnd)
        #expect(failure(10, -1, 60) == .startNotBeforeEnd)
    }
}

@Suite("PageRanges")
struct PageRangesTests {
    @Test(arguments: [
        ("1-3, 5, 7-", 10, [0, 1, 2, 4, 6, 7, 8, 9]),
        ("5", 10, [4]),
        ("3,1,2", 5, [2, 0, 1]),
        ("1-3,2-4", 5, [0, 1, 2, 3]),
        ("4 2 4 1", 5, [3, 1, 0]),
        ("1;3;5", 5, [0, 2, 4]),
        ("-3", 10, [0, 1, 2]),
        ("8-", 10, [7, 8, 9]),
        ("3-끝", 5, [2, 3, 4]),
        ("끝", 5, [4]),
        ("last", 3, [2]),
        ("2-END", 3, [1, 2]),
        ("1~3", 5, [0, 1, 2]),
        ("1–3", 5, [0, 1, 2]),
        ("1—3", 5, [0, 1, 2]),
        ("1..3", 5, [0, 1, 2]),
        ("1 - 3", 5, [0, 1, 2]),
        ("1 -3, 5", 5, [0, 1, 2, 4]),
        ("  2 ,, 4 ", 5, [1, 3]),
        ("3-3", 5, [2]),
        ("1，2", 5, [0, 1]),
    ])
    func parses(text: String, pageCount: Int, expected: [Int]) {
        #expect(PageRanges.parse(text, pageCount: pageCount) == .success(expected))
    }

    @Test(arguments: [
        ("", 5, PageRangeError.empty),
        ("  , ;  ", 5, .empty),
        ("0", 5, .outOfRange(0)),
        ("6", 5, .outOfRange(6)),
        ("2-9", 5, .outOfRange(9)),
        ("0-2", 5, .outOfRange(0)),
        ("-0", 5, .outOfRange(0)),
        ("1", 0, .outOfRange(1)),
        ("끝", 0, .outOfRange(0)),
        ("5-3", 10, .invalid("5-3")),
        ("끝-2", 10, .invalid("끝-2")),
        ("abc", 5, .invalid("abc")),
        ("1-2-3", 5, .invalid("1-2-3")),
        ("-", 5, .invalid("-")),
        ("1.5", 5, .invalid("1.5")),
        ("2, x, 3", 5, .invalid("x")),
        ("99999999999999999999", 5, .invalid("99999999999999999999")),
    ] as [(String, Int, PageRangeError)])
    func rejects(text: String, pageCount: Int, expected: PageRangeError) {
        #expect(PageRanges.parse(text, pageCount: pageCount) == .failure(expected))
    }

    @Test func firstErrorWins() {
        #expect(PageRanges.parse("1, 9, 5-3", pageCount: 5) == .failure(.outOfRange(9)))
    }

    @Test(arguments: [
        ([0, 1, 2, 4], "1-3, 5"),
        ([4, 2, 0, 1], "1-3, 5"),
        ([0], "1"),
        ([0, 1], "1-2"),
        ([], ""),
        ([3, 3, 4], "4-5"),
        ([0, 2, 4, 5, 6, 9], "1, 3, 5-7, 10"),
        ([-1, 0], "1"),
    ])
    func describes(indices: [Int], expected: String) {
        #expect(PageRanges.describe(indices) == expected)
    }

    @Test func describeRoundTripsThroughParse() {
        let indices = [0, 1, 2, 5, 7, 8]
        #expect(PageRanges.parse(PageRanges.describe(indices), pageCount: 10) == .success(indices))
    }

    @Test func complementForDeletion() {
        #expect(PageRanges.complement(of: [0, 2], pageCount: 5) == [1, 3, 4])
        #expect(PageRanges.complement(of: [4, 0, 4, 9], pageCount: 5) == [1, 2, 3])
        #expect(PageRanges.complement(of: [], pageCount: 3) == [0, 1, 2])
        #expect(PageRanges.complement(of: [0, 1, 2], pageCount: 3) == [])
        #expect(PageRanges.complement(of: [], pageCount: 0) == [])
        #expect(PageRanges.complement(of: [], pageCount: -2) == [])
    }
}

@Suite("AspectRatio")
struct AspectRatioTests {
    @Test func presetsInMenuOrder() {
        #expect(AspectRatio.presets.map(\.label) == ["1:1", "4:3", "3:2", "16:9", "9:16", "4:5"])
    }

    @Test(arguments: [
        ("16:9", 16, 9),
        ("16x9", 16, 9),
        ("16X9", 16, 9),
        ("16×9", 16, 9),
        ("16/9", 16, 9),
        (" 16 : 9 ", 16, 9),
        ("1920x1080", 16, 9),
        ("4:2", 2, 1),
        ("1.5", 3, 2),
        ("2", 2, 1),
        ("2.39:1", 239, 100),
        ("1.85:1", 37, 20),
        ("4.5:3", 3, 2),
        ("9:16", 9, 16),
        ("1:1", 1, 1),
    ])
    func parses(text: String, width: Int, height: Int) {
        #expect(AspectRatio.parse(text) == AspectRatio(width: width, height: height))
    }

    @Test(arguments: ["", "abc", "0", "0:1", "16:0", "-16:9", "16:-9", "16:9:1", "16:", ":9", "1..5", "16:9x", "x", "0.001:1",
                      "99999999999:1"])
    func rejects(text: String) {
        #expect(AspectRatio.parse(text) == nil)
    }

    @Test func labelUsesColon() {
        #expect(AspectRatio(width: 16, height: 9).label == "16:9")
        #expect(AspectRatio(width: 239, height: 100).label == "239:100")
    }

    @Test(arguments: [
        // 가로 사진
        (AspectRatio(width: 1, height: 1), 1920, 1080, 420, 0, 1080, 1080),
        (AspectRatio(width: 16, height: 9), 1920, 1080, 0, 0, 1920, 1080),
        (AspectRatio(width: 4, height: 3), 1920, 1080, 240, 0, 1440, 1080),
        (AspectRatio(width: 9, height: 16), 1920, 1080, 656, 0, 608, 1080),
        (AspectRatio(width: 21, height: 9), 1920, 1080, 0, 128, 1920, 823),
        // 세로 사진
        (AspectRatio(width: 1, height: 1), 1080, 1920, 0, 420, 1080, 1080),
        (AspectRatio(width: 16, height: 9), 1080, 1920, 0, 656, 1080, 608),
        (AspectRatio(width: 4, height: 5), 1080, 1920, 0, 285, 1080, 1350),
        // 정사각형
        (AspectRatio(width: 4, height: 3), 1000, 1000, 0, 125, 1000, 750),
        (AspectRatio(width: 3, height: 4), 1000, 1000, 125, 0, 750, 1000),
        (AspectRatio(width: 1, height: 1), 1000, 1000, 0, 0, 1000, 1000),
        // 극단: 최소 1×1, 이미지보다 커지지 않음
        (AspectRatio(width: 100, height: 1), 10, 10, 0, 4, 10, 1),
        (AspectRatio(width: 1, height: 1), 1, 1, 0, 0, 1, 1),
        (AspectRatio(width: 0, height: 1), 300, 200, 0, 0, 300, 200),
        (AspectRatio(width: 1, height: 1), 0, 0, 0, 0, 1, 1),
    ])
    func centeredCrops(ratio: AspectRatio, imageWidth: Int, imageHeight: Int, x: Int, y: Int, width: Int, height: Int) {
        let crop = ratio.centeredCrop(width: imageWidth, height: imageHeight)
        #expect(crop.x == x)
        #expect(crop.y == y)
        #expect(crop.width == width)
        #expect(crop.height == height)
    }

    @Test func cropsStayInsideImageForEveryPreset() {
        for ratio in AspectRatio.presets {
            for (imageWidth, imageHeight) in [(4032, 3024), (3024, 4032), (1000, 1000), (7, 3), (1, 999)] {
                let crop = ratio.centeredCrop(width: imageWidth, height: imageHeight)
                #expect(crop.width >= 1 && crop.height >= 1)
                #expect(crop.x >= 0 && crop.y >= 0)
                #expect(crop.x + crop.width <= imageWidth)
                #expect(crop.y + crop.height <= imageHeight)
                // 한 변은 이미지를 꽉 채운다
                #expect(crop.width == imageWidth || crop.height == imageHeight)
            }
        }
    }
}

@Suite("SegmentPlan")
struct SegmentPlanTests {
    private func pairs(_ segments: [(start: Double, end: Double)]) -> [[Double]] {
        segments.map { [$0.start, $0.end] }
    }

    @Test func cutsIntoEqualSegmentsWithShorterLast() {
        #expect(pairs(SegmentPlan.bySegmentLength(3, total: 10)) == [[0, 3], [3, 6], [6, 9], [9, 10]])
        #expect(pairs(SegmentPlan.bySegmentLength(5, total: 10)) == [[0, 5], [5, 10]])
        #expect(pairs(SegmentPlan.bySegmentLength(60, total: 150)) == [[0, 60], [60, 120], [120, 150]])
    }

    @Test func mergesShortTailIntoPrevious() {
        #expect(pairs(SegmentPlan.bySegmentLength(3, total: 10, minimumTail: 2)) == [[0, 3], [3, 6], [6, 10]])
        #expect(pairs(SegmentPlan.bySegmentLength(60, total: 120.5)) == [[0, 60], [60, 120.5]])
        // 꼬리가 딱 minimumTail 이면 남긴다
        #expect(pairs(SegmentPlan.bySegmentLength(60, total: 121)) == [[0, 60], [60, 120], [120, 121]])
        #expect(pairs(SegmentPlan.bySegmentLength(3, total: 10, minimumTail: 0)) == [[0, 3], [3, 6], [6, 9], [9, 10]])
    }

    @Test func singleShortSegmentIsKept() {
        #expect(pairs(SegmentPlan.bySegmentLength(10, total: 0.5)) == [[0, 0.5]])
        #expect(pairs(SegmentPlan.bySegmentLength(10, total: 10)) == [[0, 10]])
    }

    @Test func floatingPointDoesNotCreateSliverSegments() {
        let segments = SegmentPlan.bySegmentLength(0.1, total: 0.3, minimumTail: 0)
        #expect(segments.count == 3)
        #expect(segments.last?.end == 0.3)
        let many = SegmentPlan.bySegmentLength(0.2, total: 0.6, minimumTail: 0)
        #expect(many.count == 3)
    }

    @Test func segmentsAreContiguousAndCoverTotal() {
        let segments = SegmentPlan.bySegmentLength(7.3, total: 123.4)
        #expect(segments.first?.start == 0)
        #expect(segments.last?.end == 123.4)
        for (previous, next) in zip(segments, segments.dropFirst()) {
            #expect(previous.end == next.start)
            #expect(previous.end > previous.start)
        }
    }

    @Test(arguments: [(0.0, 10.0), (-1.0, 10.0), (5.0, 0.0), (5.0, -3.0), (.nan, 10.0), (5.0, .infinity), (0.0001, 1e9)])
    func degenerateLengthPlansNothing(length: Double, total: Double) {
        #expect(SegmentPlan.bySegmentLength(length, total: total).isEmpty)
    }

    @Test func cutsIntoCountEqualParts() {
        #expect(pairs(SegmentPlan.byCount(4, total: 10)) == [[0, 2.5], [2.5, 5], [5, 7.5], [7.5, 10]])
        #expect(pairs(SegmentPlan.byCount(1, total: 10)) == [[0, 10]])
        let thirds = SegmentPlan.byCount(3, total: 10)
        #expect(thirds.count == 3)
        #expect(thirds.last?.end == 10)
        #expect(abs((thirds.first?.end ?? 0) - 10.0 / 3) < 1e-9)
    }

    @Test(arguments: [(0, 10.0), (-2, 10.0), (3, 0.0), (3, -1.0), (1_000_000, 10.0)])
    func degenerateCountPlansNothing(count: Int, total: Double) {
        #expect(SegmentPlan.byCount(count, total: total).isEmpty)
    }
}
