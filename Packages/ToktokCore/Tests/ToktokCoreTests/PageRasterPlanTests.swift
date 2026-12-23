import Foundation
import Testing
@testable import ToktokCore

/// PDF 쪽 → 비트맵 크기 결정 (리뷰 H-5·23): 상한을 넘는 쪽만 해상도를 낮추고, 낮춘 쪽은 안내 문구로 알린다.
struct PageRasterPlanTests {
    /// (쪽 가로 pt, 세로 pt, 요청 DPI) → (실제 DPI, 가로 px, 세로 px)
    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        let width: Double
        let height: Double
        let requested: Int
        let dpi: Int
        let pixelWidth: Int
        let pixelHeight: Int

        var testDescription: String { name }
    }

    static let standardCases: [Case] = [
        // 상한 안: 요청한 해상도 그대로 (예전 계산과 같은 픽셀 수)
        Case(name: "Letter 300", width: 612, height: 792, requested: 300, dpi: 300, pixelWidth: 2550, pixelHeight: 3300),
        Case(name: "Letter 144", width: 612, height: 792, requested: 144, dpi: 144, pixelWidth: 1224, pixelHeight: 1584),
        Case(name: "A0 300 은 1억 4천만 픽셀이라 그대로", width: 2384, height: 3370, requested: 300, dpi: 300, pixelWidth: 9933, pixelHeight: 14042),
        // 긴 변 상한 (JPEG 한 변 65,535 보다 작은 65,000)
        Case(name: "긴 웹 페이지 300", width: 600, height: 20000, requested: 300, dpi: 234, pixelWidth: 1950, pixelHeight: 65000),
        Case(name: "가로로 긴 쪽 300", width: 20000, height: 600, requested: 300, dpi: 234, pixelWidth: 65000, pixelHeight: 1950),
        Case(name: "좁고 긴 쪽 600", width: 10, height: 14000, requested: 600, dpi: 334, pixelWidth: 46, pixelHeight: 64944),
        // 총 픽셀 상한 (1억 5천만)
        Case(name: "A0 600", width: 2384, height: 3370, requested: 600, dpi: 311, pixelWidth: 10298, pixelHeight: 14557),
        Case(name: "PDF 최대 쪽 72", width: 14400, height: 14400, requested: 72, dpi: 61, pixelWidth: 12200, pixelHeight: 12200),
        // 비정상적인 요청 해상도도 상한 안으로
        Case(name: "Letter Int.max", width: 612, height: 792, requested: Int.max, dpi: 1266, pixelWidth: 10761, pixelHeight: 13926),
        // 0 이하 DPI 는 1 로, 크기가 없거나 숫자가 아닌 쪽은 1픽셀로
        Case(name: "0 DPI", width: 72, height: 144, requested: 0, dpi: 1, pixelWidth: 1, pixelHeight: 2),
        Case(name: "빈 쪽", width: 0, height: 0, requested: 300, dpi: 300, pixelWidth: 1, pixelHeight: 1),
        Case(name: "NaN·음수 크기", width: .nan, height: -50, requested: 300, dpi: 300, pixelWidth: 1, pixelHeight: 1),
    ]

    @Test(arguments: standardCases)
    func planFitsTheStandardLimits(_ entry: Case) throws {
        let plan = try #require(PageRasterPlan(pageWidth: entry.width, pageHeight: entry.height, requestedDPI: entry.requested))

        #expect(plan.dpi == entry.dpi)
        #expect(plan.pixelWidth == entry.pixelWidth)
        #expect(plan.pixelHeight == entry.pixelHeight)
        #expect(plan.isReduced == (entry.dpi < max(entry.requested, 1)))
        #expect(max(plan.pixelWidth, plan.pixelHeight) <= PageRasterLimits.maximumLongSide)
        #expect(plan.pixelWidth * plan.pixelHeight <= PageRasterLimits.maximumPixelCount)
    }

    /// 낮춘 해상도는 상한 안의 가장 큰 정수 DPI 다: 1 DPI 만 올려도 넘는다
    @Test(arguments: standardCases.filter { $0.dpi < max($0.requested, 1) })
    func reducedDPIIsTheLargestThatFits(_ entry: Case) throws {
        let plan = try #require(PageRasterPlan(pageWidth: entry.width, pageHeight: entry.height, requestedDPI: entry.requested))
        let oneMore = try #require(PageRasterPlan(pageWidth: entry.width, pageHeight: entry.height, requestedDPI: plan.dpi + 1))

        #expect(oneMore.dpi == plan.dpi, "\(plan.dpi + 1) DPI 는 상한을 넘어야 한다")
    }

    @Test func standardLimitsStayBelowTheJPEGSideLimitAndInTheReviewedRange() {
        #expect(PageRasterLimits.maximumLongSide <= 65_000)
        #expect(PageRasterLimits.maximumLongSide < 65_535)
        #expect((100_000_000...200_000_000).contains(PageRasterLimits.maximumPixelCount))
        #expect(PageRasterLimits.standard == PageRasterLimits(longSide: PageRasterLimits.maximumLongSide, pixelCount: PageRasterLimits.maximumPixelCount))
    }

    @Test func customLimitsLowerOnlyWhatExceedsThem() throws {
        let sideOnly = PageRasterLimits(longSide: 1000, pixelCount: 10_000_000)
        let pixelsOnly = PageRasterLimits(longSide: 100_000, pixelCount: 500_000)

        // 긴 변: 792pt × d/72 ≤ 1000 → 90 DPI (91 이면 1001px)
        let tall = try #require(PageRasterPlan(pageWidth: 612, pageHeight: 792, requestedDPI: 300, limits: sideOnly))
        #expect(tall == PageRasterPlan(requestedDPI: 300, dpi: 90, pixelWidth: 765, pixelHeight: 990))
        #expect(tall.isReduced)
        // 총 픽셀: 1000pt 정사각 → 694×694 (51 DPI 면 708×708 = 50만 넘음)
        let square = try #require(PageRasterPlan(pageWidth: 1000, pageHeight: 1000, requestedDPI: 72, limits: pixelsOnly))
        #expect(square == PageRasterPlan(requestedDPI: 72, dpi: 50, pixelWidth: 694, pixelHeight: 694))
        // 상한 안의 쪽은 그대로
        let stamp = try #require(PageRasterPlan(pageWidth: 72, pageHeight: 72, requestedDPI: 300, limits: sideOnly))
        #expect(stamp == PageRasterPlan(requestedDPI: 300, dpi: 300, pixelWidth: 300, pixelHeight: 300))
        #expect(!stamp.isReduced)
    }

    @Test func pageThatCannotFitEvenAtOneDPIHasNoPlan() {
        #expect(PageRasterPlan(pageWidth: 1e12, pageHeight: 1e12, requestedDPI: 300) == nil)
        #expect(PageRasterPlan(pageWidth: .infinity, pageHeight: 100, requestedDPI: 300) == nil)
        #expect(PageRasterPlan(pageWidth: 612, pageHeight: 792, requestedDPI: 300, limits: PageRasterLimits(longSide: 0, pixelCount: 100)) == nil)
        #expect(PageRasterPlan(pageWidth: 612, pageHeight: 792, requestedDPI: 300, limits: PageRasterLimits(longSide: 100, pixelCount: 0)) == nil)
    }

    // MARK: - 안내 문구

    @Test func noReducedPagesMeansNoNote() {
        #expect(PageRasterNote.message(fileName: "doc.pdf", reduced: []) == nil)
    }

    @Test func notesNamePagesAndTheirResolution() {
        #expect(PageRasterNote.message(fileName: "doc.pdf", reduced: [ReducedRasterPage(pageNumber: 2, dpi: 150)])
            == "doc.pdf 의 2쪽은 너무 커서 150 DPI 로 낮췄습니다")
        #expect(PageRasterNote.message(fileName: "doc.pdf", reduced: [
            ReducedRasterPage(pageNumber: 5, dpi: 150), ReducedRasterPage(pageNumber: 2, dpi: 150),
        ]) == "doc.pdf 의 2·5쪽은 너무 커서 150 DPI 로 낮췄습니다")
        #expect(PageRasterNote.message(fileName: "도면.pdf", reduced: [
            ReducedRasterPage(pageNumber: 3, dpi: 120), ReducedRasterPage(pageNumber: 1, dpi: 311),
        ]) == "도면.pdf 의 1·3쪽은 너무 커서 120~311 DPI 로 낮췄습니다")
    }

    @Test func manyReducedPagesAreCountedInsteadOfListed() {
        let limit = PageRasterNote.listedPageLimit
        let listed = (1...limit).map { ReducedRasterPage(pageNumber: $0, dpi: 234) }
        let many = (1...(limit + 7)).map { ReducedRasterPage(pageNumber: $0, dpi: 234) }

        #expect(PageRasterNote.message(fileName: "a.pdf", reduced: listed) == "a.pdf 의 1·2·3·4·5쪽은 너무 커서 234 DPI 로 낮췄습니다")
        #expect(PageRasterNote.message(fileName: "a.pdf", reduced: many) == "a.pdf 의 \(limit + 7)개 쪽은 너무 커서 234 DPI 로 낮췄습니다")
    }
}
