import CoreGraphics
import Foundation
import ImageIO
import Testing
import ToktokCore
@testable import Toktok

/// 쪽 크기를 정해 만든 PDF (모두 테스트가 임시 폴더에 만든다). 쪽마다 왼쪽 아래에 작은 검은 사각형 하나.
private func makePDF(in directory: URL, name: String, pageSizes: [CGSize]) throws -> URL {
    let url = directory.appending(path: name)
    var defaultBox = CGRect(origin: .zero, size: pageSizes.first ?? CGSize(width: 612, height: 792))
    guard let context = CGContext(url as CFURL, mediaBox: &defaultBox, nil) else {
        throw SampleFiles.Failure(description: "PDF 컨텍스트 실패")
    }
    for size in pageSizes {
        var box = CGRect(origin: .zero, size: size)
        let boxData = withUnsafeBytes(of: &box) { Data($0) }
        context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: min(size.width, 20), height: min(size.height, 20)))
        context.endPDFPage()
    }
    context.closePDF()
    return url
}

/// 저장된 이미지의 픽셀 크기와 해상도 정보
private func imageProperties(_ url: URL) -> (width: Int, height: Int, dpi: Double)? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue else { return nil }
    return (width, height, dpi)
}

/// 쪽을 하나 쓸 때마다 부르는 진행 콜백에서 쪽 수를 센다. `pauseAfter` 쪽을 쓴 뒤에는 테스트가 놓아줄 때까지 멈춘다
/// (그동안 테스트가 실행을 취소한다: 다음 쪽 앞에서 멈추는지 정확히 볼 수 있다).
private final class PageGate: @unchecked Sendable {
    private let lock = NSLock()
    private let pauseAfter: Int
    private let gate = DispatchSemaphore(value: 0)
    private var finished = 0

    init(pauseAfter: Int) {
        self.pauseAfter = pauseAfter
    }

    var finishedPages: Int { lock.withLock { finished } }

    func pageFinished() {
        let count = lock.withLock { () -> Int in
            finished += 1
            return finished
        }
        if count == pauseAfter { _ = gate.wait(timeout: .now() + 10) }
    }

    func resume() { gate.signal() }
}

/// PDF → JPG/PNG 의 쪽 크기 상한(리뷰 H-5·23)과 취소(리뷰 H-6·11). 모든 파일은 테스트마다 새 임시 폴더 안에서만 만들고 지운다.
@Suite("PDF → 이미지 상한·취소")
@MainActor
struct PDFRasterTests {
    private func request(
        _ input: URL, target: FileFormat, folder: URL, baseName: String, dpi: Int, progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) -> ConversionRequest {
        ConversionRequest(
            input: input,
            inputFormat: .pdf,
            target: target,
            output: folder.appending(path: "\(baseName).\(target.preferredExtension)"),
            multipleOutputDirectory: folder,
            baseName: baseName,
            quality: 0.8,
            progress: progress,
            rasterDPI: dpi
        )
    }

    private func makeFolder(_ name: String, in directory: URL) throws -> URL {
        let folder = directory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    // MARK: - 쪽 크기 상한

    /// 상한을 넘는 쪽만 해상도를 낮추고, 파일의 해상도 정보는 실제 값, 낮춘 쪽은 결과 안내로 알린다
    @Test func onlyPagesOverTheLimitAreLoweredAndNoted() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let square = CGSize(width: 200, height: 200)
        let pdf = try makePDF(in: directory, name: "mixed.pdf", pageSizes: [square, CGSize(width: 200, height: 2000), square])
        let folder = try makeFolder("pages", in: directory)
        // 긴 변 1000px: 72 DPI 에서 2쪽(2000pt → 2000px)만 넘는다 → 36 DPI (2000 × 36/72 = 1000)
        let backend = PDFKitBackend(rasterLimits: PageRasterLimits(longSide: 1000, pixelCount: 10_000_000))
        let conversion = request(pdf, target: .png, folder: folder, baseName: "mixed", dpi: 72)
        let notes = ConversionNotes()

        // 안내는 실행마다 거는 작업 지역값으로 모인다 (ConversionAction.perform 과 같게)
        let outputs = try await ConversionNotes.$current.withValue(notes) {
            try await backend.convert(conversion)
        }

        #expect(outputs.map(\.lastPathComponent) == ["mixed 1.png", "mixed 2.png", "mixed 3.png"])
        let pages = try outputs.map { try #require(imageProperties($0)) }
        #expect(pages.map { [$0.width, $0.height] } == [[200, 200], [100, 1000], [200, 200]])
        // PNG 는 해상도를 미터당 정수 픽셀로 적어 조금 어긋날 수 있다
        #expect(pages.map { $0.dpi.rounded() } == [72, 36, 72])
        #expect(notes.all == ["mixed.pdf 의 2쪽은 너무 커서 36 DPI 로 낮췄습니다"])
    }

    /// 기본 상한으로 실제 변환 경로(설정 600 DPI)를 거친다: 좁고 긴 쪽은 JPG 한 변 한계를 넘지 않게 334 DPI 로 낮춰 쓴다.
    /// (가로가 좁아 비트맵은 300만 픽셀 남짓이다)
    @Test func longPageIsLoweredBelowTheJPEGSideLimitThroughTheAction() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        settings.pdfRasterDPI = 600
        let pdf = try makePDF(in: directory, name: "long.pdf", pageSizes: [CGSize(width: 10, height: 14000)])
        let action = FormatConvertAction(target: .jpeg, converters: ConverterRegistry(settings: settings), settings: settings)
        let progress = ConversionProgress()

        let outputs = try await action.perform([pdf], progress: progress)

        #expect(outputs.map(\.lastPathComponent) == ["long.jpg"])
        let output = try #require(outputs.first)
        let image = try #require(imageProperties(output))
        #expect(image.width == 46)
        #expect(image.height == 64944)
        #expect(image.height <= PageRasterLimits.maximumLongSide)
        #expect(image.dpi.rounded() == 334)
        #expect(progress.notes == ["long.pdf 의 1쪽은 너무 커서 334 DPI 로 낮췄습니다"])
        RunnerTestSupport.expectNoLeftovers(in: directory)
    }

    // MARK: - 취소

    /// 취소하면 다음 쪽 앞에서 멈춘다 (runDetachedCancellable + 쪽마다 취소 확인). 30쪽 중 3쪽에서 취소 → 3쪽만 남는다.
    @Test func cancellingStopsBeforeTheNextPage() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pdf = try makePDF(in: directory, name: "many.pdf", pageSizes: Array(repeating: CGSize(width: 200, height: 200), count: 30))
        let folder = try makeFolder("pages", in: directory)
        let gate = PageGate(pauseAfter: 3)
        let backend = PDFKitBackend()
        let conversion = request(pdf, target: .png, folder: folder, baseName: "many", dpi: 72) { _ in gate.pageFinished() }

        let task = Task { try await backend.convert(conversion) }
        await TestSupport.waitUntil("3쪽을 쓰고 멈춤") { gate.finishedPages >= 3 }
        task.cancel()
        gate.resume()
        let result = await task.result

        switch result {
        case .success(let outputs):
            Issue.record("취소돼야 한다 (\(outputs.count)쪽을 끝까지 그렸다)")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        #expect(gate.finishedPages == 3)
        #expect(RunnerTestSupport.names(in: folder) == ["many 1.png", "many 2.png", "many 3.png"])
    }

    /// 실제 변환 경로에서 취소: 몇 쪽 안에 멈추고, 원본 옆에 결과 폴더나 임시 항목(toktok-tmp)을 남기지 않는다. 원본은 그대로.
    @Test func cancelledConversionStopsEarlyAndLeavesNoLeftovers() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        settings.pdfRasterDPI = 144
        let pdf = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 60)
        let original = try Data(contentsOf: pdf)
        let action = FormatConvertAction(target: .png, converters: ConverterRegistry(settings: settings), settings: settings)
        let progress = ConversionProgress()

        let task = Task { try await action.perform([pdf], progress: progress) }
        await TestSupport.waitUntil("첫 쪽을 씀") { (progress.fraction ?? 0) > 0 }
        task.cancel()
        let result = await task.result
        try await Task.sleep(for: .milliseconds(100))   // 메인 액터로 넘어오는 마지막 진행률까지 반영되게

        switch result {
        case .success(let outputs):
            Issue.record("취소돼야 한다 (\(outputs.map(\.lastPathComponent)))")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        #expect((progress.fraction ?? 0) < 0.5, "60쪽을 끝까지 그리기 전에 멈춘다")
        #expect(RunnerTestSupport.names(in: directory) == ["doc.pdf"])
        RunnerTestSupport.expectNoLeftovers(in: directory)
        #expect(try Data(contentsOf: pdf) == original)
    }
}
