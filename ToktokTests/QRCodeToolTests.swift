import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// QR 코드 읽기 (이미지 도구). QR 표본은 CoreImage 로 만들어 테스트마다 새 임시 폴더에만 쓴다.
/// 클립보드는 바꿔 끼운 기록기로 받아 실제 클립보드를 건드리지 않는다.
@Suite("QR 코드 읽기", .serialized)
@MainActor
struct QRCodeToolTests {
    /// 클립보드 대신 받은 글
    final class ClipboardRecorder {
        var texts: [String] = []
    }

    // MARK: - 도우미

    private func makeSettings() -> (settings: DragWheelSettings, cleanup: () -> Void) {
        let suite = TestSupport.makeDefaults("qrcode")
        return (DragWheelSettings(defaults: suite.defaults), suite.cleanup)
    }

    private func makeTool(_ settings: DragWheelSettings, _ recorder: ClipboardRecorder) -> ImageReadQRCodeTool {
        ImageReadQRCodeTool(settings: settings, copyToClipboard: { recorder.texts.append($0) })
    }

    /// 모듈 하나를 `scale` 픽셀로 키운 QR 코드
    private func qrImage(_ text: String, scale: CGFloat = 8) throws -> CGImage {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        let output = try #require(filter.outputImage).transformed(by: CGAffineTransform(scaleX: scale, y: scale)).samplingNearest()
        return try #require(CIContext().createCGImage(output, from: output.extent))
    }

    /// 흰 바탕에 코드들을 (왼쪽 아래 원점 기준 위치에) 그린 이미지
    private func canvas(width: Int, height: Int, codes: [(image: CGImage, origin: CGPoint)]) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for code in codes {
            context.draw(code.image, in: CGRect(origin: code.origin, size: CGSize(width: code.image.width, height: code.image.height)))
        }
        return try #require(context.makeImage())
    }

    private func writePNG(_ image: CGImage, in directory: URL, name: String) throws -> URL {
        let url = directory.appending(path: name)
        try SampleFiles.writeImage(image, to: url, type: .png)
        return url
    }

    private func names(in directory: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    // MARK: - 읽기 (Vision)

    @Test func readsGeneratedCode() throws {
        let text = "https://example.com/톡톡?q=1&lang=ko"
        #expect(try QRCodeReader.payloads(in: try qrImage(text)) == [text])
        #expect(try QRCodeReader.payloads(in: try canvas(width: 200, height: 200, codes: [])).isEmpty, "코드가 없으면 빈 배열")
    }

    @Test func readsSeveralCodesInReadingOrderOnce() throws {
        // 내용 길이가 달라 코드 크기도 다르다 (아래 오른쪽이 가장 크다)
        let codes = try ["위 왼쪽", "위 오른쪽", "아래 왼쪽", "아래 오른쪽 — 조금 더 긴 내용"].map { try qrImage($0) }
        let side = try #require(codes.map(\.width).max())
        let gap = 40
        let image = try canvas(width: side * 2 + gap * 3, height: side * 2 + gap * 3, codes: [
            (codes[3], CGPoint(x: side + gap * 2, y: gap)),
            (codes[0], CGPoint(x: gap, y: side + gap * 2)),
            (codes[2], CGPoint(x: gap, y: gap + side - codes[2].height)),
            (codes[1], CGPoint(x: side + gap * 2, y: side + gap * 2)),
        ])
        #expect(
            try QRCodeReader.payloads(in: image) == ["위 왼쪽", "위 오른쪽", "아래 왼쪽", "아래 오른쪽 — 조금 더 긴 내용"],
            "위에서 아래, 왼쪽에서 오른쪽"
        )

        let same = try qrImage("같은 내용")
        let twice = try canvas(width: same.width * 2 + gap * 3, height: same.height + gap * 2, codes: [
            (same, CGPoint(x: gap, y: gap)), (same, CGPoint(x: same.width + gap * 2, y: gap)),
        ])
        #expect(try QRCodeReader.payloads(in: twice) == ["같은 내용"], "같은 내용은 한 번")
    }

    @Test func readingOrderGroupsRowsOfDifferentSizes() {
        // Vision 좌표 (왼쪽 아래 원점, 0…1): 같은 줄의 크기가 다른 상자, 조금 기운 줄
        let boxes = [
            CGRect(x: 0.6, y: 0.1, width: 0.3, height: 0.35),  // 아래 오른쪽 (크다)
            CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.2),  // 위 왼쪽
            CGRect(x: 0.1, y: 0.15, width: 0.2, height: 0.2),  // 아래 왼쪽 (작다)
            CGRect(x: 0.6, y: 0.62, width: 0.2, height: 0.2),  // 위 오른쪽 (조금 높다)
        ]
        let ordered = QRCodeReader.inReadingOrder(Array(boxes.indices), box: { boxes[$0] })
        #expect(ordered == [1, 3, 2, 0])
        #expect(QRCodeReader.inReadingOrder([Int](), box: { _ in .zero }).isEmpty)
    }

    @Test func noteShowsShortPreview() {
        #expect(QRCodeReader.note(for: ["hello"]) == "클립보드에 복사함: hello")
        #expect(QRCodeReader.note(for: ["WIFI:S:home;\nT:WPA;;", "b"]) == "클립보드에 복사함 (QR 2개): WIFI:S:home; / T:WPA;; / b")
        let long = String(repeating: "가", count: 100)
        #expect(QRCodeReader.note(for: [long]) == "클립보드에 복사함: " + String(repeating: "가", count: 60) + "…")
        #expect(QRCodeReader.notFoundMessage("a.png") == "QR 코드를 찾지 못했습니다: a.png")
    }

    // MARK: - 도구 실행

    @Test func copiesAllCodesOnceAndNotesThem() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let first = try writePNG(try qrImage("https://example.com"), in: directory, name: "first.png")
        let left = try qrImage("둘째 왼쪽")
        let right = try qrImage("둘째 오른쪽")
        let pair = try writePNG(
            try canvas(width: left.width + right.width + 120, height: max(left.height, right.height) + 80, codes: [
                (left, CGPoint(x: 40, y: 40)), (right, CGPoint(x: left.width + 80, y: 40)),
            ]),
            in: directory, name: "pair.png"
        )
        let before = names(in: directory)
        let recorder = ClipboardRecorder()
        let tool = makeTool(settings, recorder)
        #expect(tool.id == "tool.image.readQR" && tool.title == "QR 코드 읽기" && tool.category == .tool)
        #expect(tool.canHandle([first, pair]))

        let progress = ConversionProgress()
        let outputs = try await tool.perform([first, pair], progress: progress)
        #expect(outputs.isEmpty, "파일은 만들지 않는다")
        #expect(recorder.texts == ["https://example.com\n둘째 왼쪽\n둘째 오른쪽"], "실행이 끝날 때 한 번만 복사")
        #expect(progress.notes == ["클립보드에 복사함 (QR 3개): https://example.com / 둘째 왼쪽 / 둘째 오른쪽"])
        #expect(progress.completed == 2)
        #expect(names(in: directory) == before)
    }

    @Test func imageWithoutCodeFailsOnlyThatFile() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let code = try writePNG(try qrImage("찾음"), in: directory, name: "code.png")
        let blank = try SampleFiles.makePNG(in: directory, name: "blank.png")
        let recorder = ClipboardRecorder()
        let tool = makeTool(settings, recorder)

        let progress = ConversionProgress()
        let error = await MediaToolFixtures.error { try await tool.perform([blank, code], progress: progress) }
        let partial = try #require(error as? ConversionError)
        #expect(partial.produced.isEmpty)
        #expect(partial.failures.map(\.url) == [blank])
        #expect(partial.failures.first?.error.localizedDescription == "QR 코드를 찾지 못했습니다: blank.png")
        #expect(recorder.texts == ["찾음"], "찾은 것은 복사한다")
        #expect(progress.notes == ["클립보드에 복사함: 찾음"])

        let onlyBlank = await MediaToolFixtures.error { try await tool.perform([blank], progress: ConversionProgress()) }
        #expect(onlyBlank?.localizedDescription == "QR 코드를 찾지 못했습니다: blank.png")
        #expect(recorder.texts == ["찾음"], "찾은 것이 없으면 클립보드를 건드리지 않는다")
    }

    @Test func overlappingRunsKeepTheirOwnCodes() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let a = try writePNG(try qrImage("가"), in: directory, name: "a.png")
        let b = try writePNG(try qrImage("나"), in: directory, name: "b.png")
        let recorder = ClipboardRecorder()
        let tool = makeTool(settings, recorder)
        // 레지스트리의 같은 인스턴스를 겹쳐 실행해도 서로의 내용이 섞이지 않는다
        let first = Task { try await tool.perform([a], progress: ConversionProgress()) }
        let second = Task { try await tool.perform([b], progress: ConversionProgress()) }
        _ = try await (first.value, second.value)
        #expect(recorder.texts.sorted() == ["가", "나"])
    }

    /// 마지막 파일을 읽는 중에 취소했고 그 파일에 코드가 없어도, 앞 파일에서 읽은 내용을 클립보드에 복사하지 않는다 (리뷰 H V3)
    @Test func cancellingWhileReadingTheLastFileCopiesNothing() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let first = try SampleFiles.makePNG(in: directory, name: "a.png")
        let last = try SampleFiles.makePNG(in: directory, name: "b.png")
        let gate = DetachedGate()
        let recorder = ClipboardRecorder()
        let tool = ImageReadQRCodeTool(settings: settings, copyToClipboard: { recorder.texts.append($0) }) { url in
            guard url.lastPathComponent == "b.png" else { return ["가"] }
            gate.block()   // 읽는 중 (취소를 무시하는 동기 읽기)
            throw ActionError.failed(QRCodeReader.notFoundMessage(url.lastPathComponent))
        }
        let task = Task { try await tool.perform([first, last], progress: ConversionProgress()) }
        await TestSupport.waitUntil("마지막 파일을 읽는 중") { gate.started }
        task.cancel()
        gate.release()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(recorder.texts.isEmpty, "취소하면 아무것도 복사하지 않는다")
        #expect(names(in: directory) == ["a.png", "b.png"])
    }
}
