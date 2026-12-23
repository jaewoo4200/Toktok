import AppKit
import Foundation
import ImageIO
import Testing
import ToktokCore
import UniformTypeIdentifiers
@testable import Toktok

/// 이미지 도구 (SPEC F-32): 압축·크기 줄이기·자르기·회전·배경 제거·메타데이터 지우기.
/// 파일은 테스트마다 새 임시 폴더에서만 만든다. 시트는 ToolInputSheet.scriptedAnswers 로 답한다
/// (값을 넣은 직후 메모리 안에서 바로 소비되도록 넣자마자 실행한다. 스위트는 차례로 돈다).
@Suite("이미지 도구", .serialized, .isolatedToolSheets)
@MainActor
struct ImageToolTests {
    // MARK: - 도우미

    /// 테스트 전용 UserDefaults 도메인의 설정. cleanup 은 값과 plist 파일을 함께 지운다 (TestSupport.makeDefaults).
    private func makeSettings() -> (settings: DragWheelSettings, cleanup: () -> Void) {
        let suite = TestSupport.makeDefaults("imagetools")
        return (DragWheelSettings(defaults: suite.defaults), suite.cleanup)
    }

    private func names(in directory: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    private func expectNoLeftovers(in directory: URL, sourceLocation: SourceLocation = #_sourceLocation) {
        let leftovers = names(in: directory).filter { $0.contains("toktok-tmp") }
        #expect(leftovers.isEmpty, "임시 파일이 남음: \(leftovers)", sourceLocation: sourceLocation)
    }

    private func signature(_ url: URL) throws -> [String] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return ["\(attributes[.size] ?? "")", "\(attributes[.modificationDate] ?? "")"]
    }

    private func properties(_ url: URL, index: Int = 0) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [:] }
        return CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
    }

    /// 저장된 픽셀 크기와 방향 태그
    private func imageInfo(_ url: URL) -> (width: Int, height: Int, orientation: Int)? {
        let p = properties(url)
        guard let width = p[kCGImagePropertyPixelWidth] as? Int, let height = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height, p[kCGImagePropertyOrientation] as? Int ?? 1)
    }

    private func typeIdentifier(_ url: URL) -> String? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceGetType($0) as String? }
    }

    /// 방향을 반영해 바로 세운 RGBA 픽셀 (왼쪽 위 원점)
    private struct Pixels {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        func at(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
            let offset = (y * width + x) * 4
            return (Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2]), Int(bytes[offset + 3]))
        }

        func isWhite(_ x: Int, _ y: Int) -> Bool {
            let p = at(x, y)
            return p.r > 230 && p.g > 230 && p.b > 230
        }
    }

    private func pixels(_ url: URL, index: Int = 0) throws -> Pixels {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        // ImageIO 는 속성을 먼저 읽어야 PNG 의 방향(eXIf/XMP)을 썸네일에 반영한다 (앱의 ImageEngine.open 도 속성을 먼저 읽는다)
        _ = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 100_000,
        ]
        let image = try #require(CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        #expect(drawn)
        return Pixels(width: image.width, height: image.height, bytes: bytes)
    }

    private func perform(_ action: ConversionAction, _ urls: [URL]) async throws -> [URL] {
        try await action.perform(urls, progress: ConversionProgress())
    }

    /// 실패해야 하는 실행의 오류 문구
    private func failure(_ action: ConversionAction, _ urls: [URL], sourceLocation: SourceLocation = #_sourceLocation) async -> String? {
        do {
            _ = try await perform(action, urls)
            Issue.record("실패해야 한다", sourceLocation: sourceLocation)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func tool<T: FileAction>(_ id: String, in actions: [ItemAction], as type: T.Type = T.self) throws -> T {
        for action in actions {
            if action.id == id, let match = action as? T { return match }
            if let group = action as? FileActionGroup, let match = group.members.first(where: { $0.id == id }) as? T { return match }
        }
        throw SampleFiles.Failure(description: "\(id) 없음")
    }

    // MARK: - 표본

    /// 2000×1500 픽셀을 방향 6 으로 저장 → 화면에는 1500×2000
    private func makeBigTallJPEG(in directory: URL) throws -> URL {
        let url = directory.appending(path: "big-tall.jpg")
        try SampleFiles.writeImage(
            try SampleFiles.gradientImage(width: 2000, height: 1500), to: url, type: .jpeg,
            properties: [kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 0.8]
        )
        return url
    }

    /// GPS·EXIF·TIFF(제조사)·IPTC 가 든 640×480 사진
    private func makeGeoImage(in directory: URL, name: String, type: UTType, orientation: Int = 1) throws -> URL {
        let url = directory.appending(path: name)
        try SampleFiles.writeImage(try SampleFiles.gradientImage(width: 640, height: 480), to: url, type: type, properties: [
            kCGImagePropertyOrientation: orientation,
            kCGImageDestinationLossyCompressionQuality: 0.9,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 37.5665, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 126.978, kCGImagePropertyGPSLongitudeRef: "E",
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:10:01 12:34:56",
                kCGImagePropertyExifUserComment: "비밀 메모",
                kCGImagePropertyExifLensModel: "Toktok Lens",
            ],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Toktok", kCGImagePropertyTIFFModel: "Cam 1", kCGImagePropertyTIFFArtist: "Gildong"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCaptionAbstract: "캡션", kCGImagePropertyIPTCKeywords: ["톡톡"]],
        ])
        return url
    }

    /// 프레임 3개(색이 다름, 0.2초씩)인 40×20 GIF
    private func makeAnimatedGIF(in directory: URL) throws -> URL {
        let url = directory.appending(path: "anim.gif")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 3, nil))
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for frame in 0..<3 {
            let context = try #require(CGContext(
                data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(red: CGFloat(frame) / 2, green: 0.2, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
            // 방향을 알아볼 수 있게 왼쪽 아래에 흰 사각형
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 5))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2],
            ] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// 100×50pt SVG: 왼쪽 절반 빨강, 오른쪽 투명
    private func makeSVG(in directory: URL) throws -> URL {
        let url = directory.appending(path: "icon.svg")
        try """
        <svg xmlns="http://www.w3.org/2000/svg" width="100" height="50" viewBox="0 0 100 50">
          <rect x="0" y="0" width="50" height="50" fill="#e02020"/>
        </svg>
        """.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// 옅은 회색 바탕 가운데 빨간 원 (배경 제거용)
    private func makeSubject(in directory: URL, name: String = "subject.png", uniform: Bool = false) throws -> URL {
        let url = directory.appending(path: name)
        let context = try #require(CGContext(
            data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: uniform ? 0.5 : 0.92, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        if !uniform {
            context.setFillColor(CGColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1))
            context.fillEllipse(in: CGRect(x: 200, y: 100, width: 200, height: 200))
        }
        try SampleFiles.writeImage(try #require(context.makeImage()), to: url, type: .png)
        return url
    }

    // MARK: - 목록·적용 규칙

    @Test func makeAllListsGroupsInOrder() throws {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.jpegQuality = 0.85
        let actions = ImageTools.makeAll(settings: settings)
        #expect(actions.map(\.id) == [
            "tool.image.compress", "tool.image.resize", "tool.image.crop", "tool.image.rotate",
            "tool.image.removeBackground", "tool.image.stripMetadata", "tool.image.readQR",
        ])
        #expect(actions.map(\.title) == ["압축", "크기 줄이기", "자르기", "회전", "배경 제거", "메타데이터 지우기", "QR 코드 읽기"])
        #expect(actions.allSatisfy { $0.category == .tool })

        let groups = Dictionary(uniqueKeysWithValues: actions.compactMap { $0 as? FileActionGroup }.map { ($0.id, $0) })
        #expect(groups.count == 4)
        #expect(groups["tool.image.compress"]?.members.map(\.id) == ["tool.image.compress.jpeg", "tool.image.compress.custom"])
        #expect(groups["tool.image.compress"]?.members.map(\.title) == ["JPEG 85%", "품질 지정…"])
        #expect(groups["tool.image.resize"]?.members.map(\.title) == ["3840px", "1920px", "1280px", "800px", "크기 지정…"])
        #expect(groups["tool.image.resize"]?.members.map(\.id) == [
            "tool.image.resize.3840", "tool.image.resize.1920", "tool.image.resize.1280", "tool.image.resize.800", "tool.image.resize.custom",
        ])
        #expect(groups["tool.image.crop"]?.members.map(\.title) == ["1:1", "4:3", "3:2", "16:9", "9:16", "4:5", "비율 지정…"])
        #expect(groups["tool.image.crop"]?.members.map(\.id).contains("tool.image.crop.16x9") == true)
        #expect(groups["tool.image.rotate"]?.members.map(\.title) == ["왼쪽 90°", "오른쪽 90°", "180°", "좌우 뒤집기", "상하 뒤집기"])
        #expect(groups["tool.image.rotate"]?.members.map(\.id) == [
            "tool.image.rotate.left", "tool.image.rotate.right", "tool.image.rotate.180",
            "tool.image.rotate.flipHorizontal", "tool.image.rotate.flipVertical",
        ])

        // 모든 항목·하위 항목: 분류는 도구, ID 는 겹치지 않고, 이름은 휠 칸에 들어갈 길이, 아이콘은 실제 SF Symbol
        let all: [any FileAction] = actions.compactMap { $0 as? FileAction } + groups.values.flatMap(\.members)
        let ids = all.map(\.id)
        #expect(Set(ids).count == ids.count, "ID 가 겹친다")
        #expect(ids.allSatisfy { $0.hasPrefix("tool.image.") })
        for action in all {
            #expect(action.category == .tool, "\(action.id)")
            #expect(action.title.count <= 10, "\(action.title) 이 길다")
            #expect(NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) != nil, "\(action.symbol) 없음")
        }
        settings.jpegQuality = 0.6
        #expect(groups["tool.image.compress"]?.members.first?.title == "JPEG 60%", "제목은 실행 때 설정을 읽는다")
    }

    @Test func applicabilityAndGroupExpansion() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let jpg = try SampleFiles.makeJPEG(in: directory)
        let pdf = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 1)
        let svg = try makeSVG(in: directory)
        let text = try SampleFiles.makeText(in: directory)
        let actions = ImageTools.makeAll(settings: settings)
        let files = actions.compactMap { $0 as? FileAction }

        #expect(files.allSatisfy { $0.canHandle([png]) })
        #expect(files.allSatisfy { $0.canHandle([png, jpg]) }, "여러 이미지")
        #expect(files.allSatisfy { !$0.canHandle([pdf]) })
        #expect(files.allSatisfy { !$0.canHandle([png, pdf]) }, "섞이면 안 된다")
        #expect(files.allSatisfy { !$0.canHandle([text]) })
        #expect(files.allSatisfy { !$0.canHandle([]) })
        #expect(files.allSatisfy { !$0.canHandle([directory.appending(path: "없는.png")]) })
        // SVG: 메타데이터 지우기만 빠진다
        #expect(files.filter { $0.canHandle([svg]) }.map(\.id) == [
            "tool.image.compress", "tool.image.resize", "tool.image.crop", "tool.image.rotate", "tool.image.removeBackground",
            "tool.image.readQR",
        ])

        // 묶음은 하위 항목이 여럿 적용되므로 펼치지 않는다
        let expanded = ActionRegistry.expand(actions, for: [png])
        #expect(expanded.map(\.id) == actions.map(\.id))
        let rotate = try #require(actions.first { $0.id == "tool.image.rotate" } as? FileActionGroup)
        #expect(rotate.children(for: [png]).count == 5)
        #expect(rotate.expanded(for: [png]).map(\.id) == ["tool.image.rotate"])
        #expect(rotate.unavailableReason(for: [png]) == nil)
        let item = SearchItem(id: "file:\(png.path)", title: "photo.png", kind: .file, path: png.path)
        #expect(rotate.childActions(for: item).map(\.id) == rotate.members.map(\.id))
        // 하위 항목이 하나만 적용되면 그 항목이 그대로 대신 보인다
        let mixed = FileActionGroup(id: "test.group", title: "묶음", symbol: "square", category: .tool, members: [
            ImageStripMetadataTool(settings: settings), ImageRotateTool(turn: .right, settings: settings),
        ])
        #expect(mixed.expanded(for: [svg]).map(\.id) == ["tool.image.rotate.right"])
        #expect(mixed.expanded(for: [png]).map(\.id) == ["test.group"])
    }

    // MARK: - 압축

    @Test func compressPresetUsesSettingsQualityAndFlattensAlpha() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.jpegQuality = 0.5
        let alpha = try SampleFiles.makeAlphaPNG(in: directory)
        let png = try SampleFiles.makePNG(in: directory)
        let before = try signature(alpha)
        let compress = ImageCompressTool(custom: false, settings: settings)
        #expect(compress.title == "JPEG 50%")

        let outputs = try await perform(compress, [alpha, png])
        #expect(outputs.map(\.lastPathComponent) == ["alpha 압축.jpg", "photo 압축.jpg"])
        #expect(typeIdentifier(outputs[0]) == UTType.jpeg.identifier)
        let flat = try pixels(outputs[0])
        #expect(flat.width == 320 && flat.height == 240)
        #expect(flat.isWhite(300, 120), "투명한 곳은 흰색")
        #expect(!flat.isWhite(120, 60))
        #expect(flat.at(300, 120).a == 255)
        #expect(try signature(alpha) == before)

        // 다시 하면 이름이 겹치지 않는다
        let again = try await perform(compress, [png])
        #expect(again.map(\.lastPathComponent) == ["photo 압축 2.jpg"])
        expectNoLeftovers(in: directory)
    }

    @Test func compressCustomAsksQualityAndFormat() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        defer { ToolInputSheet.scriptedAnswers = [] }
        let png = try SampleFiles.makePNG(in: directory)
        let custom = ImageCompressTool(custom: true, settings: settings)
        #expect(custom.title == "품질 지정…")

        ToolInputSheet.scriptedAnswers = [["quality": "40%", "format": "jpg"]]
        let jpeg = try await perform(custom, [png])
        #expect(jpeg.map(\.lastPathComponent) == ["photo 압축.jpg"])

        if ImageEngine.canWrite(.heic) {
            ToolInputSheet.scriptedAnswers = [["quality": "60", "format": "heic"]]
            let heic = try await perform(custom, [png])
            #expect(heic.map(\.lastPathComponent) == ["photo 압축.heic"])
            #expect(typeIdentifier(heic[0]) == UTType.heic.identifier)
            #expect(imageInfo(heic[0]).map { [$0.width, $0.height] } == [640, 480])
        }

        let before = names(in: directory)
        ToolInputSheet.scriptedAnswers = [["quality": "5"]]
        let invalid = await failure(custom, [png])
        #expect(invalid == "품질은 10에서 100 사이의 숫자로 입력하세요")
        ToolInputSheet.scriptedAnswers = [nil]
        await #expect(throws: CancellationError.self) { _ = try await perform(custom, [png]) }
        #expect(names(in: directory) == before, "취소·잘못된 값이면 아무것도 만들지 않는다")

        #expect(ImageCompressTool.parseQuality("85") == 85)
        #expect(ImageCompressTool.parseQuality(" 100% ") == 100)
        #expect(ImageCompressTool.parseQuality("9") == nil)
        #expect(ImageCompressTool.parseQuality("abc") == nil)
    }

    // MARK: - 크기 줄이기

    @Test func resizeRequestParsing() {
        #expect(ImageResizeRequest.parse("1600") == .longEdge(1600))
        #expect(ImageResizeRequest.parse(" 1600 PX ") == .longEdge(1600))
        #expect(ImageResizeRequest.parse("1600px") == .longEdge(1600))
        #expect(ImageResizeRequest.parse("1600픽셀") == .longEdge(1600))
        #expect(ImageResizeRequest.parse("50%") == .percent(50))
        #expect(ImageResizeRequest.parse("50 %") == .percent(50))
        for bad in ["", "abc", "8", "100%", "0%", "150%", "-50%", "12.5", "1600x900"] {
            #expect(ImageResizeRequest.parse(bad) == nil, "\(bad)")
        }
        #expect(ImageResizeRequest.longEdge(1920).suffix == " 1920")
        #expect(ImageResizeRequest.percent(50).suffix == " 50%")
        #expect(ImageResizeRequest.percent(50).target(forLongEdge: 641) == 321)
        #expect(ImageResizeRequest.percent(1).target(forLongEdge: 10) == 1)
        #expect(ImageResizeRequest.longEdge(800).target(forLongEdge: 5000) == 800)
    }

    @Test func resizePresetsShrinkUprightAndNeverUpscale() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let big = try makeBigTallJPEG(in: directory)
        let png = try SampleFiles.makePNG(in: directory)
        let before = try signature(big)

        let outputs = try await perform(ImageResizeTool(longEdge: 1280, settings: settings), [big])
        #expect(outputs.map(\.lastPathComponent) == ["big-tall 1280.jpg"])
        let info = try #require(imageInfo(outputs[0]))
        #expect([info.width, info.height, info.orientation] as [Int] == [960, 1280, 1], "방향을 반영해 바로 세운 뒤 줄인다")
        #expect(try signature(big) == before)

        let tooBig = ImageResizeTool(longEdge: 3840, settings: settings)
        #expect(await failure(tooBig, [big]) == "이미 3840px 이하")
        // 여러 개: 큰 것만 줄이고 작은 것은 그 파일만 실패
        do {
            _ = try await perform(ImageResizeTool(longEdge: 800, settings: settings), [big, png])
            Issue.record("640px 이미지는 실패해야 한다")
        } catch let error as ConversionError {
            #expect(error.produced.map(\.lastPathComponent) == ["big-tall 800.jpg"])
            #expect(error.failures.map(\.url) == [png])
            #expect(error.localizedDescription == "2개 중 1개 실패: 이미 800px 이하")
        }
        #expect(!names(in: directory).contains("photo 800.png"))
        expectNoLeftovers(in: directory)
    }

    @Test func resizeCustomAcceptsPixelsAndPercent() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        defer { ToolInputSheet.scriptedAnswers = [] }
        let png = try SampleFiles.makePNG(in: directory)
        let alpha = try SampleFiles.makeAlphaPNG(in: directory)
        let custom = ImageResizeTool(longEdge: nil, settings: settings)
        #expect(custom.title == "크기 지정…" && custom.id == "tool.image.resize.custom")

        ToolInputSheet.scriptedAnswers = [["size": "320px"]]
        let bySize = try await perform(custom, [png])
        #expect(bySize.map(\.lastPathComponent) == ["photo 320.png"])
        #expect(imageInfo(bySize[0]).map { [$0.width, $0.height] } == [320, 240])

        ToolInputSheet.scriptedAnswers = [["size": "50%"]]
        let halves = try await perform(custom, [png, alpha])
        #expect(halves.map(\.lastPathComponent) == ["photo 50%.png", "alpha 50%.png"])
        #expect(imageInfo(halves[0]).map { [$0.width, $0.height] } == [320, 240])
        #expect(imageInfo(halves[1]).map { [$0.width, $0.height] } == [160, 120])
        #expect(try pixels(halves[1]).at(150, 60).a == 0, "알파는 그대로")

        let before = names(in: directory)
        ToolInputSheet.scriptedAnswers = [["size": "150%"]]
        #expect(await failure(custom, [png]) == "1600, 1600px, 50% 처럼 입력하세요")
        ToolInputSheet.scriptedAnswers = [["size": "1000"]]
        #expect(await failure(custom, [png]) == "이미 1000px 이하")
        ToolInputSheet.scriptedAnswers = [nil]
        await #expect(throws: CancellationError.self) { _ = try await perform(custom, [png]) }
        #expect(names(in: directory) == before)
        expectNoLeftovers(in: directory)
    }

    // MARK: - 자르기

    @Test func cropPresetsCenterTheUprightImage() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let tall = try SampleFiles.makeTallJPEG(in: directory)
        let actions = ImageTools.makeAll(settings: settings)

        let wide: ImageCropTool = try tool("tool.image.crop.16x9", in: actions)
        let wideOutputs = try await perform(wide, [png])
        #expect(wideOutputs.map(\.lastPathComponent) == ["photo 16x9.png"])
        #expect(imageInfo(wideOutputs[0]).map { [$0.width, $0.height] } == [640, 360])

        // 방향 6 사진(화면 480×640, 흰 사각형은 왼쪽 위)을 1:1 로: 바로 세운 뒤 위아래 80px 씩 잘린다
        let square: ImageCropTool = try tool("tool.image.crop.1x1", in: actions)
        let squareOutputs = try await perform(square, [tall])
        #expect(squareOutputs.map(\.lastPathComponent) == ["photo-tall 1x1.jpg"])
        let info = try #require(imageInfo(squareOutputs[0]))
        #expect([info.width, info.height, info.orientation] as [Int] == [480, 480, 1])
        let cropped = try pixels(squareOutputs[0])
        #expect(cropped.isWhite(10, 10), "흰 사각형이 왼쪽 위에 남는다")
        #expect(!cropped.isWhite(10, 120))
        #expect(!cropped.isWhite(470, 470))

        let same: ImageCropTool = try tool("tool.image.crop.4x3", in: actions)
        #expect(await failure(same, [png]) == "이미 4:3 비율입니다")
        expectNoLeftovers(in: directory)
    }

    @Test func cropCustomRatioFromSheet() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        defer { ToolInputSheet.scriptedAnswers = [] }
        let png = try SampleFiles.makePNG(in: directory)
        let custom = ImageCropTool(ratio: nil, settings: settings)
        #expect(custom.title == "비율 지정…" && custom.id == "tool.image.crop.custom")

        ToolInputSheet.scriptedAnswers = [["ratio": "2.39:1"]]
        let outputs = try await perform(custom, [png])
        #expect(outputs.map(\.lastPathComponent) == ["photo 239x100.png"])
        #expect(imageInfo(outputs[0]).map { [$0.width, $0.height] } == [640, 268])

        ToolInputSheet.scriptedAnswers = [["ratio": "1920x1080"]]
        #expect(try await perform(custom, [png]).map(\.lastPathComponent) == ["photo 16x9.png"])

        let before = names(in: directory)
        ToolInputSheet.scriptedAnswers = [["ratio": "가로"]]
        #expect(await failure(custom, [png]) == "16:9 처럼 가로:세로 비율을 입력하세요")
        ToolInputSheet.scriptedAnswers = [nil]
        await #expect(throws: CancellationError.self) { _ = try await perform(custom, [png]) }
        #expect(names(in: directory) == before)
    }

    // MARK: - 회전

    @Test func rotateAndFlipMovePixels() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        // photo.png: 640×480, 흰 사각형은 왼쪽 아래
        let png = try SampleFiles.makePNG(in: directory)
        let before = try signature(png)
        let cases: [(ImageTurn, name: String, size: [Int], white: (Int, Int))] = [
            (.right, "photo 회전.png", [480, 640], (10, 10)),          // 왼쪽 아래 → 왼쪽 위
            (.left, "photo 회전 2.png", [480, 640], (470, 630)),       // → 오른쪽 아래
            (.half, "photo 회전 3.png", [640, 480], (630, 10)),        // → 오른쪽 위
            (.flipHorizontal, "photo 뒤집음.png", [640, 480], (630, 470)),
            (.flipVertical, "photo 뒤집음 2.png", [640, 480], (10, 10)),
        ]
        for (turn, name, size, white) in cases {
            let outputs = try await perform(ImageRotateTool(turn: turn, settings: settings), [png])
            #expect(outputs.map(\.lastPathComponent) == [name], "\(turn)")
            let result = try pixels(outputs[0])
            #expect([result.width, result.height] == size, "\(turn)")
            #expect(result.isWhite(white.0, white.1), "\(turn): 흰 사각형 위치")
            #expect(typeIdentifier(outputs[0]) == UTType.png.identifier)
        }
        // 원래 자리에는 흰 사각형이 없다 (오른쪽 90°)
        let right = try pixels(directory.appending(path: "photo 회전.png"))
        #expect(!right.isWhite(470, 630))
        #expect(try signature(png) == before)
        expectNoLeftovers(in: directory)
    }

    @Test func rotateComposesWithExifOrientationAndKeepsMetadata() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        // 방향 6: 화면에는 480×640, 흰 사각형은 왼쪽 위
        let geo = try makeGeoImage(in: directory, name: "geo.jpg", type: .jpeg, orientation: 6)
        let shown = try pixels(geo)
        #expect([shown.width, shown.height] as [Int] == [480, 640])
        #expect(shown.isWhite(10, 10))

        let right = try await perform(ImageRotateTool(turn: .right, settings: settings), [geo])
        let rightInfo = try #require(imageInfo(right[0]))
        #expect([rightInfo.width, rightInfo.height, rightInfo.orientation] as [Int] == [640, 480, 1])
        #expect(try pixels(right[0]).isWhite(630, 10), "보이는 그대로 시계 방향: 왼쪽 위 → 오른쪽 위")

        let left = try await perform(ImageRotateTool(turn: .left, settings: settings), [geo])
        #expect(try pixels(left[0]).isWhite(10, 470), "반시계 방향: 왼쪽 위 → 왼쪽 아래")

        let flip = try await perform(ImageRotateTool(turn: .flipHorizontal, settings: settings), [geo])
        let flipInfo = try #require(imageInfo(flip[0]))
        #expect([flipInfo.width, flipInfo.height, flipInfo.orientation] as [Int] == [480, 640, 1])
        #expect(try pixels(flip[0]).isWhite(470, 10), "좌우 뒤집기: 왼쪽 위 → 오른쪽 위")

        // 방향 말고 나머지 메타데이터는 그대로
        let kept = properties(right[0])
        let exif = kept[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:10:01 12:34:56")
        let tiff = kept[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFMake] as? String == "Toktok")
        #expect((tiff?[kCGImagePropertyTIFFOrientation] as? Int ?? 1) == 1)
        #expect(kept[kCGImagePropertyGPSDictionary] != nil)
        #expect(imageInfo(geo)?.orientation == 6, "원본은 그대로")
    }

    @Test func animatedGIFKeepsEveryFrame() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let gif = try makeAnimatedGIF(in: directory)

        let outputs = try await perform(ImageRotateTool(turn: .right, settings: settings), [gif])
        #expect(outputs.map(\.lastPathComponent) == ["anim 회전.gif"])
        let source = try #require(CGImageSourceCreateWithURL(outputs[0] as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 3)
        for index in 0..<3 {
            let frame = try pixels(outputs[0], index: index)
            #expect([frame.width, frame.height] as [Int] == [20, 40])
            #expect(frame.isWhite(1, 1), "프레임 \(index): 왼쪽 아래 → 왼쪽 위")
            let gifProperties = properties(outputs[0], index: index)[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            #expect((gifProperties?[kCGImagePropertyGIFDelayTime] as? Double).map { abs($0 - 0.2) < 0.01 } == true)
        }
        let file = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let loop = (file?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int
        #expect(loop == 0, "무한 반복 유지")

        let stripped = try await perform(ImageStripMetadataTool(settings: settings), [gif])
        #expect(stripped.map(\.lastPathComponent) == ["anim 메타데이터 없음.gif"])
        #expect(CGImageSourceCreateWithURL(stripped[0] as CFURL, nil).map(CGImageSourceGetCount) == 3)
    }

    @Test func svgIsRasterizedAtTwiceItsSize() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        defer { ToolInputSheet.scriptedAnswers = [] }
        let svg = try makeSVG(in: directory)
        try #require(NSImage(contentsOf: svg) != nil, "이 Mac 의 NSImage 가 SVG 를 읽지 못한다")

        let rotated = try await perform(ImageRotateTool(turn: .right, settings: settings), [svg])
        #expect(rotated.map(\.lastPathComponent) == ["icon 회전.png"])
        let image = try pixels(rotated[0])
        #expect([image.width, image.height] as [Int] == [100, 200], "100×50pt 의 2배를 돌린 크기")
        #expect(image.at(50, 20).r > 200 && image.at(50, 20).a == 255, "빨간 왼쪽 절반 → 위쪽")
        #expect(image.at(50, 180).a == 0, "투명한 오른쪽 절반 → 아래쪽")

        ToolInputSheet.scriptedAnswers = [["size": "50%"]]
        let half = try await perform(ImageResizeTool(longEdge: nil, settings: settings), [svg])
        #expect(half.map(\.lastPathComponent) == ["icon 50%.png"])
        #expect(imageInfo(half[0]).map { [$0.width, $0.height] } == [100, 50])

        let compressed = try await perform(ImageCompressTool(custom: false, settings: settings), [svg])
        #expect(compressed.map(\.lastPathComponent) == ["icon 압축.jpg"])
        #expect(try pixels(compressed[0]).isWhite(190, 50), "투명한 곳은 흰색")
    }

    // MARK: - 배경 제거

    @Test func removeBackgroundCutsOutTheSubject() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let subject = try makeSubject(in: directory)
        let uniform = try makeSubject(in: directory, name: "plain.png", uniform: true)
        let tool = ImageRemoveBackgroundTool(settings: settings)
        #expect(tool.canHandle([subject]))

        do {
            let outputs = try await perform(tool, [subject])
            #expect(outputs.map(\.lastPathComponent) == ["subject 배경 제거.png"])
            let cutout = try pixels(outputs[0])
            #expect([cutout.width, cutout.height] as [Int] == [600, 400])
            #expect(cutout.at(5, 5).a < 10, "배경은 투명")
            #expect(cutout.at(300, 200).a > 245, "대상은 불투명")
            #expect(cutout.at(300, 200).r > 180, "대상의 색은 그대로")
        } catch let error where error.localizedDescription.contains("배경을 지우지 못했습니다") {
            withKnownIssue("이 환경에서는 Vision 전경 마스크가 실행되지 않는다") { Issue.record(error) }
        }

        do {
            _ = try await perform(tool, [uniform])
            Issue.record("대상이 없는 이미지는 실패해야 한다")
        } catch let error where error.localizedDescription.contains("배경을 지우지 못했습니다") {
            withKnownIssue("이 환경에서는 Vision 전경 마스크가 실행되지 않는다") { Issue.record(error) }
        } catch {
            #expect(error.localizedDescription == ImageToolEngine.noForegroundMessage)
        }
        #expect(!names(in: directory).contains("plain 배경 제거.png"))
        expectNoLeftovers(in: directory)
    }

    // MARK: - 메타데이터 지우기

    @Test func stripMetadataCopiesJPEGWithoutPrivateData() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let geo = try makeGeoImage(in: directory, name: "geo.jpg", type: .jpeg)
        let turned = try makeGeoImage(in: directory, name: "turned.jpg", type: .jpeg, orientation: 6)
        let before = try signature(geo)
        #expect(!ImageToolEngine.privateMetadata(at: geo).isEmpty)

        let outputs = try await perform(ImageStripMetadataTool(settings: settings), [geo, turned])
        #expect(outputs.map(\.lastPathComponent) == ["geo 메타데이터 없음.jpg", "turned 메타데이터 없음.jpg"])
        for output in outputs {
            let stripped = properties(output)
            #expect(stripped[kCGImagePropertyGPSDictionary] == nil)
            #expect(stripped[kCGImagePropertyExifDictionary] == nil)
            #expect(stripped[kCGImagePropertyIPTCDictionary] == nil)
            #expect((stripped[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] == nil)
            #expect(ImageToolEngine.privateMetadata(at: output).isEmpty, "\(ImageToolEngine.privateMetadata(at: output))")
            let xmp = CGImageSourceCreateWithURL(output as CFURL, nil).flatMap { CGImageSourceCopyMetadataAtIndex($0, 0, nil) }
            let tags = xmp.flatMap { CGImageMetadataCopyTags($0) as? [CGImageMetadataTag] } ?? []
            #expect(tags.count <= 1, "방향 말고는 XMP 가 없다")
        }
        // JPEG 은 다시 압축하지 않는다: 픽셀이 똑같고, 방향 태그만 남아 그대로 바로 보인다
        #expect(try pixels(outputs[0]).bytes == pixels(geo).bytes)
        #expect(imageInfo(outputs[1])?.orientation == 6)
        let shown = try pixels(outputs[1])
        #expect([shown.width, shown.height] as [Int] == [480, 640])
        #expect(shown.bytes == (try pixels(turned)).bytes)
        #expect(try signature(geo) == before)
        #expect(!ImageToolEngine.privateMetadata(at: geo).isEmpty, "원본은 그대로")
        expectNoLeftovers(in: directory)
    }

    @Test func stripMetadataRewritesOtherFormatsUpright() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let png = try makeGeoImage(in: directory, name: "geo.png", type: .png)
        let turnedPNG = try makeGeoImage(in: directory, name: "turned.png", type: .png, orientation: 6)
        var inputs = [png, turnedPNG]
        if ImageEngine.canWrite(.heic) { inputs.append(try makeGeoImage(in: directory, name: "geo.heic", type: .heic)) }

        let outputs = try await perform(ImageStripMetadataTool(settings: settings), inputs)
        let expected = ["geo 메타데이터 없음.png", "turned 메타데이터 없음.png", "geo 메타데이터 없음.heic"]
        #expect(outputs.map(\.lastPathComponent) == Array(expected.prefix(inputs.count)))
        for output in outputs {
            let stripped = properties(output)
            #expect(stripped[kCGImagePropertyGPSDictionary] == nil, "\(output.lastPathComponent)")
            #expect(stripped[kCGImagePropertyIPTCDictionary] == nil)
            let exif = stripped[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            #expect(exif[kCGImagePropertyExifUserComment] == nil && exif[kCGImagePropertyExifDateTimeOriginal] == nil)
            #expect(ImageToolEngine.privateMetadata(at: output).isEmpty, "\(ImageToolEngine.privateMetadata(at: output))")
        }
        #expect(try pixels(outputs[0]).bytes == pixels(png).bytes, "PNG 는 픽셀 그대로")
        // 방향 태그를 지우므로 픽셀을 바로 세워 쓴다
        let upright = try #require(imageInfo(outputs[1]))
        #expect([upright.width, upright.height, upright.orientation] as [Int] == [480, 640, 1])
        #expect(try pixels(outputs[1]).bytes == pixels(turnedPNG).bytes)
        expectNoLeftovers(in: directory)
    }

    // MARK: - 여러 파일

    @Test func multipleFilesContinuePastAFailure() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let broken = directory.appending(path: "broken.png")
        try Data("PNG 가 아니다".utf8).write(to: broken)
        let tool = ImageRotateTool(turn: .half, settings: settings)
        let progress = ConversionProgress()
        do {
            _ = try await tool.perform([broken, png], progress: progress)
            Issue.record("깨진 파일은 실패해야 한다")
        } catch let error as ConversionError {
            #expect(error.produced.map(\.lastPathComponent) == ["photo 회전.png"])
            #expect(error.failures.map(\.url) == [broken])
            #expect(error.localizedDescription.hasPrefix("2개 중 1개 실패: "))
        }
        #expect(progress.produced.map(\.lastPathComponent) == ["photo 회전.png"])
        #expect(!names(in: directory).contains("broken 회전.png"))
        expectNoLeftovers(in: directory)
    }
}
