import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import ToktokCore
@testable import Toktok

/// 변환·도구·액션 엔진 (SPEC F-31, F-32, F-33). 모든 파일은 테스트마다 새 임시 폴더 안에서만 만들고 지운다.
@Suite("변환 엔진")
@MainActor
struct ConversionTests {
    // MARK: - 도우미

    /// 테스트 전용 UserDefaults 도메인을 쓰는 설정. 값을 바꾼 테스트는 끝에 cleanup 으로 도메인을 지운다.
    private func makeSettings() -> (settings: DragWheelSettings, cleanup: () -> Void) {
        let suite = TestSupport.makeDefaults("conversion")
        return (DragWheelSettings(defaults: suite.defaults), { suite.cleanup() })
    }

    private func makeDirectory() throws -> URL {
        try TestSupport.makeTemporaryDirectory()
    }

    private func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    private func names(in directory: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    /// 임시 파일(.toktok-tmp)이 남지 않았는지
    private func expectNoLeftovers(in directory: URL, sourceLocation: SourceLocation = #_sourceLocation) {
        let leftovers = names(in: directory).filter { $0.contains("toktok-tmp") }
        #expect(leftovers.isEmpty, "임시 파일이 남음: \(leftovers)", sourceLocation: sourceLocation)
    }

    /// 크기와 수정 시각 (원본이 그대로인지 비교)
    private func signature(_ url: URL) throws -> [String] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return ["\(attributes[.size] ?? "")", "\(attributes[.modificationDate] ?? "")"]
    }

    /// 저장된 픽셀 크기와 방향 태그
    private func imageInfo(_ url: URL) -> (width: Int, height: Int, orientation: Int?)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height, properties[kCGImagePropertyOrientation] as? Int)
    }

    /// 방향을 반영한 화면 크기
    private func displaySize(_ url: URL) -> (width: Int, height: Int)? {
        guard let info = imageInfo(url) else { return nil }
        return (info.orientation ?? 1) >= 5 ? (info.height, info.width) : (info.width, info.height)
    }

    private func pageCount(_ url: URL) -> Int? {
        PDFDocument(url: url)?.pageCount
    }

    private func fileSize(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
    }

    /// 형식 변환 하나 (테스트 설정을 쓰는 변환기 모음으로)
    private func to(_ target: FileFormat, _ settings: DragWheelSettings) -> FormatConvertAction {
        FormatConvertAction(target: target, converters: ConverterRegistry(settings: settings), settings: settings)
    }

    private func perform(_ action: ConversionAction, _ urls: [URL]) async throws -> (outputs: [URL], progress: ConversionProgress) {
        let progress = ConversionProgress()
        let outputs = try await action.perform(urls, progress: progress)
        return (outputs, progress)
    }

    // MARK: - 등록

    @Test func registersAllActionsInOrderWithUniqueIDs() {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let ids = ConversionActions.makeAll(settings: settings).map(\.id)
        // 변환은 메뉴 하나가 입력에 맞게 펼쳐지고, 도구는 묶음(›)으로 2단
        #expect(ids.first == "convert.menu")
        #expect(Array(ids.suffix(4)) == ["action.airdrop", "action.copyTo", "action.moveTo", "action.float"])
        for id in [
            "tool.image.compress", "tool.image.resize", "tool.image.crop", "tool.image.rotate", "tool.image.removeBackground",
            "tool.image.stripMetadata", "tool.pdf.combine", "tool.pdf.split", "tool.pdf.compress", "tool.pdf.extract",
            "tool.pdf.delete", "tool.pdf.rotate", "tool.video.trim", "tool.video.split", "tool.video.gif", "tool.video.mute",
            "tool.video.frames", "tool.video.compress", "tool.video.concat", "tool.audio.trim", "tool.audio.normalize",
            "tool.audio.concat", "tool.audio.fade", "tool.document.pdf", "tool.subtitle.shift", "tool.archive.compress", "tool.archive.extract",
        ] {
            #expect(ids.contains(id), "\(id) 가 등록되지 않았다")
        }
        let registry = ActionRegistry.makeDefault()
        let allIDs = registry.actions.map(\.id)
        #expect(Set(allIDs).count == allIDs.count, "액션 ID 가 겹친다")
        #expect(ids.allSatisfy(allIDs.contains))
        // 묶음 안의 하위 항목까지 ID 가 겹치지 않는다
        let actions = ConversionActions.makeAll(settings: settings)
        let childIDs = actions.compactMap { $0 as? FileActionGroup }.flatMap { $0.members.map(\.id) }
        #expect(Set(childIDs).count == childIDs.count)
        #expect(Set(childIDs).isDisjoint(with: Set(allIDs)))
        #expect(actions.first { $0.id == "tool.archive.extract" }?.category == .tool)
        #expect(actions.first { $0.id == "action.moveTo" }?.category == .action)
        #expect(actions.first { $0.id == "convert.menu" }?.category == .convert)
    }

    // MARK: - 이미지

    @Test func imageFormatApplicability() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let txt = try SampleFiles.makeText(in: directory)
        let toJPG = to(.jpeg, settings)
        let toPNG = to(.png, settings)
        #expect(toJPG.canHandle([png]))
        #expect(!toPNG.canHandle([png]), "PNG → PNG 는 숨긴다")
        #expect(!toJPG.canHandle([txt]))
        #expect(!toJPG.canHandle([png, txt]))
        #expect(!toJPG.canHandle([]))
        // 검색창 항목 경로로도 같은 판정
        #expect(toJPG.canHandle(SearchItem(id: "file:\(png.path)", title: "photo.png", kind: .file, path: png.path)))
    }

    @Test func pngToJPGWritesNewFileAndNeverOverwrites() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let before = try signature(png)
        let action = to(.jpeg, settings)

        let (first, progress) = try await perform(action, [png])
        #expect(first.map(\.lastPathComponent) == ["photo.jpg"])
        #expect(first.first?.deletingLastPathComponent().path == directory.path)
        #expect(try signature(png) == before, "원본이 바뀌었다")
        let info = try #require(imageInfo(first[0]))
        #expect(info.width == 640 && info.height == 480)
        let written = try #require(CGImageSourceCreateWithURL(first[0] as CFURL, nil))
        #expect(CGImageSourceGetType(written) as String? == "public.jpeg")
        #expect(progress.completed == 1 && progress.total == 1)

        let (second, _) = try await perform(action, [png])
        #expect(second.map(\.lastPathComponent) == ["photo 2.jpg"])
        expectNoLeftovers(in: directory)
    }

    @Test func orientationIsBakedIntoPixels() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let tall = try SampleFiles.makeTallJPEG(in: directory)
        #expect(displaySize(tall).map { [$0.width, $0.height] } == [480, 640])

        let (outputs, _) = try await perform(to(.png, settings), [tall])
        let info = try #require(imageInfo(outputs[0]))
        #expect(outputs[0].lastPathComponent == "photo-tall.png")
        #expect(info.width == 480 && info.height == 640)
        #expect(info.orientation == nil || info.orientation == 1)
    }

    /// HEIC 를 쓸 수 없는 환경이면 건너뛴다
    @Test(.enabled(if: ImageEngine.canWrite(.heic), "이 Mac 은 HEIC 를 쓸 수 없다"))
    func heicRoundTrip() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let (heic, _) = try await perform(to(.heic, settings), [png])
        #expect(heic.map(\.lastPathComponent) == ["photo.heic"])
        #expect(imageInfo(heic[0]).map { [$0.width, $0.height] } == [640, 480])

        let (jpg, _) = try await perform(to(.jpeg, settings), heic)
        #expect(jpg.map(\.lastPathComponent) == ["photo.jpg"])
        #expect(imageInfo(jpg[0]).map { [$0.width, $0.height] } == [640, 480])
    }

    @Test func webpUsesCwebpWhenAvailable() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let tall = try SampleFiles.makeTallJPEG(in: directory)
        let action = to(.webp, settings)
        #expect(action.canHandle([tall]))
        let available = ConverterRegistry(settings: settings).available
        let hasEncoder = ImageEngine.canWrite(.webP) || available.contains(.cwebp) || available.contains(.imageMagick)
        guard hasEncoder else {
            #expect(action.unavailableReason(for: [tall]) != nil)
            return
        }
        #expect(action.unavailableReason(for: [tall]) == nil)
        let (outputs, _) = try await perform(action, [tall])
        #expect(outputs.map(\.lastPathComponent) == ["photo-tall.webp"])
        #expect(displaySize(outputs[0]).map { [$0.width, $0.height] } == [480, 640])
        expectNoLeftovers(in: directory)
    }

    @Test func transparentPNGToJPGIsFlattened() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let alpha = try SampleFiles.makeAlphaPNG(in: directory)
        let (outputs, _) = try await perform(to(.jpeg, settings), [alpha])
        let source = try #require(CGImageSourceCreateWithURL(outputs[0] as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        // 투명했던 오른쪽은 흰색이어야 한다 (검정이 아니라)
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let offset = (image.height / 2) * image.width * 4 + (image.width - 10) * 4
        #expect(pixels[offset] > 240 && pixels[offset + 1] > 240 && pixels[offset + 2] > 240)
    }

    @Test func partialFailureKeepsOtherOutputs() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let broken = directory.appending(path: "broken.png")
        try Data("이건 PNG 가 아니다".utf8).write(to: broken)
        let action = to(.jpeg, settings)
        let progress = ConversionProgress()
        do {
            _ = try await action.perform([png, broken], progress: progress)
            Issue.record("실패가 있어야 한다")
        } catch let error as ConversionError {
            #expect(error.produced.map(\.lastPathComponent) == ["photo.jpg"])
            #expect(error.failures.map(\.url) == [broken])
            #expect(error.localizedDescription.hasPrefix("2개 중 1개 실패: "))
        }
        #expect(progress.produced.map(\.lastPathComponent) == ["photo.jpg"])
        #expect(!names(in: directory).contains("broken.jpg"))
        expectNoLeftovers(in: directory)
    }

    // MARK: - PDF

    @Test func pdfPagesToImages() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let three = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 3)
        let one = try SampleFiles.makePDF(in: directory, name: "doc2.pdf", pages: 1)
        let toPNG = to(.png, settings)
        let toJPG = to(.jpeg, settings)
        let png = try SampleFiles.makePNG(in: directory)
        #expect(toPNG.canHandle([three, one]))
        // PDF + PNG 도 PNG 대상은 된다 (PNG 는 이미 그 형식이라 건너뛴다)
        #expect(toPNG.canHandle([three, png]))
        let txt = try SampleFiles.makeText(in: directory)
        #expect(!toPNG.canHandle([three, txt]))

        let (folders, _) = try await perform(toPNG, [three])
        #expect(folders.map(\.lastPathComponent) == ["doc 쪽"])
        #expect(names(in: folders[0]) == ["doc 1.png", "doc 2.png", "doc 3.png"])
        let page = try #require(imageInfo(folders[0].appending(path: "doc 2.png")))
        #expect(settings.pdfRasterDPI == 300, "기본 해상도")
        #expect(page.width == 2550 && page.height == 3300, "300dpi: 612×792pt × 300/72")

        // 설정의 해상도를 따른다 (tangerine-8)
        settings.pdfRasterDPI = 144
        let (single, _) = try await perform(toJPG, [one])
        #expect(single.map(\.lastPathComponent) == ["doc2.jpg"])
        #expect(imageInfo(single[0]).map { [$0.width, $0.height] } == [1224, 1584], "144dpi = 2배")
        settings.pdfRasterDPI = 300

        let (again, _) = try await perform(toPNG, [three])
        #expect(again.map(\.lastPathComponent) == ["doc 쪽 2"])
        expectNoLeftovers(in: directory)
    }

    /// 합치기·나누기·쪽 추출 등은 PDFToolTests 에 있다. 여기는 압축(기존 액션)만.
    @Test func pdfCompress() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let three = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 3)
        let before = try signature(three)

        let (compressed, _) = try await perform(PDFCompressAction(settings: settings), [three])
        #expect(compressed.map(\.lastPathComponent) == ["doc 압축.pdf"])
        #expect(pageCount(compressed[0]) == 3)
        #expect(fileSize(compressed[0]) > 0)

        // 필터 파일이 없을 때: 쪽마다 비트맵(JPEG)으로 다시 그린다
        let fallback = PDFCompressAction(settings: settings, filterURL: directory.appending(path: "없는 필터.qfilter"))
        let (rasterized, _) = try await perform(fallback, [three])
        #expect(rasterized.map(\.lastPathComponent) == ["doc 압축 2.pdf"])
        let document = try #require(PDFDocument(url: rasterized[0]))
        #expect(document.pageCount == 3)
        #expect(document.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 612, height: 792))

        #expect(try signature(three) == before)
        expectNoLeftovers(in: directory)
    }

    // MARK: - 영상·음성 (내장)

    @Test func movToMP4AndM4AWithAVFoundation() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.ffmpegPath = "/nonexistent/ffmpeg" // 내장 경로만 쓰는지 확인
        let mov = try await SampleFiles.makeMOV(in: directory)

        let toMP4 = to(.mp4, settings)
        let toMOV = to(.mov, settings)
        let toGIF = to(.gif, settings)
        #expect(toMP4.canHandle([mov]))
        #expect(toMP4.unavailableReason(for: [mov]) == nil)
        #expect(!toMOV.canHandle([mov]), "MOV → MOV 는 숨긴다")
        #expect(toGIF.canHandle([mov]))
        #expect(toGIF.unavailableReason(for: [mov]) == "ffmpeg 필요 · brew install ffmpeg")

        let (mp4, progress) = try await perform(toMP4, [mov])
        #expect(mp4.map(\.lastPathComponent) == ["clip.mp4"])
        let asset = AVURLAsset(url: mp4[0])
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        let seconds = try await asset.load(.duration).seconds
        #expect(abs(seconds - 1) < 0.2)
        #expect(progress.completed == 1)

        let toM4A = to(.m4a, settings)
        #expect(toM4A.canHandle([mov]))
        let (m4a, _) = try await perform(toM4A, [mov])
        #expect(m4a.map(\.lastPathComponent) == ["clip.m4a"])
        let audio = AVURLAsset(url: m4a[0])
        #expect(try await audio.loadTracks(withMediaType: .audio).count == 1)
        #expect(try await audio.loadTracks(withMediaType: .video).isEmpty)

        // ffmpeg 가 없으면 GIF·MP3 는 실행하지 않는다
        await #expect(throws: (any Error).self) { _ = try await toGIF.perform([mov], progress: ConversionProgress()) }
        expectNoLeftovers(in: directory)
    }

    // MARK: - 영상·음성 (ffmpeg)

    /// 기본 경로에 ffmpeg 가 있을 때만 (없으면 건너뛴다)
    @Test(.enabled("ffmpeg 가 설치돼 있을 때만") {
        await MainActor.run { FileManager.default.isExecutableFile(atPath: DragWheelSettings.defaultFFmpegPath) }
    })
    func ffmpegConversions() async throws {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let ffmpeg = try #require(settings.ffmpegURL)
        let directory = try makeDirectory()
        defer { remove(directory) }
        let mov = try await SampleFiles.makeMOV(in: directory)
        let mkv = directory.appending(path: "clip.mkv")
        let made = try await Shell.run(ffmpeg, ["-hide_banner", "-nostdin", "-loglevel", "error", "-i", mov.path, "-c", "copy", mkv.path])
        try Shell.check(made, tool: "ffmpeg")

        let toMP4 = to(.mp4, settings)
        #expect(toMP4.canHandle([mkv]))
        #expect(toMP4.unavailableReason(for: [mkv]) == nil)
        let (mp4, _) = try await perform(toMP4, [mkv])
        #expect(mp4.map(\.lastPathComponent) == ["clip.mp4"])
        #expect(try await AVURLAsset(url: mp4[0]).loadTracks(withMediaType: .video).count == 1)

        let (gif, _) = try await perform(to(.gif, settings), [mov])
        #expect(gif.map(\.lastPathComponent) == ["clip.gif"])
        let gifSource = try #require(CGImageSourceCreateWithURL(gif[0] as CFURL, nil))
        #expect(CGImageSourceGetCount(gifSource) > 1, "움직이는 GIF")

        let (mp3, _) = try await perform(to(.mp3, settings), [mov])
        #expect(mp3.map(\.lastPathComponent) == ["clip.mp3"])
        #expect(try await AVURLAsset(url: mp3[0]).loadTracks(withMediaType: .audio).count == 1)

        // ffmpeg 경로가 틀리면 MKV 변환은 보이되 비활성
        settings.ffmpegPath = "/nonexistent/ffmpeg"
        let withoutFFmpeg = to(.mp4, settings)
        #expect(withoutFFmpeg.canHandle([mkv]))
        #expect(withoutFFmpeg.unavailableReason(for: [mkv]) == "ffmpeg 필요 · brew install ffmpeg")
        #expect(withoutFFmpeg.unavailableReason(for: [mov]) == nil, "MOV→MP4 는 내장이라 ffmpeg 가 없어도 된다")
        expectNoLeftovers(in: directory)
    }

    // MARK: - 문서

    /// 내장 경로(textutil·Markdown 렌더러)를 본다: pandoc·LibreOffice 가 설치돼 있어도 쓰지 않게 경로를 막는다
    @Test func documentConversions() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.setToolPath("/nonexistent/pandoc", for: .pandoc)
        settings.setToolPath("/nonexistent/soffice", for: .libreOffice)
        let txt = try SampleFiles.makeText(in: directory)
        let md = try SampleFiles.makeMarkdown(in: directory)
        let docx = try SampleFiles.makeDOCX(in: directory)
        let rtf = try SampleFiles.makeRTF(in: directory)

        let toDOCX = to(.docx, settings)
        let toHTML = to(.html, settings)
        let toTXT = to(.txt, settings)
        let toRTF = to(.rtf, settings)
        #expect(toDOCX.canHandle([txt]))
        #expect(!toTXT.canHandle([txt]))
        #expect(toTXT.canHandle([md]), "Markdown → TXT 는 글자 그대로")
        let png = try SampleFiles.makePNG(in: directory)
        #expect(!toDOCX.canHandle([png]))

        let (fromText, _) = try await perform(toDOCX, [txt])
        #expect(fromText.map(\.lastPathComponent) == ["notes.docx"])
        #expect(fileSize(fromText[0]) > 0)

        let (html, _) = try await perform(toHTML, [md])
        #expect(html.map(\.lastPathComponent) == ["notes.html"])
        let htmlText = try String(contentsOf: html[0], encoding: .utf8)
        #expect(htmlText.contains("<h1>톡톡 메모</h1>"))
        #expect(htmlText.contains("<strong>굵게</strong>"))
        #expect(htmlText.contains("<meta charset=\"utf-8\">"))

        let (mdDOCX, _) = try await perform(toDOCX, [md])
        #expect(mdDOCX.map(\.lastPathComponent) == ["notes 2.docx"])
        #expect(fileSize(mdDOCX[0]) > 0)

        let (mdRTF, _) = try await perform(toRTF, [md])
        let rtfText = try String(contentsOf: mdRTF[0], encoding: .utf8)
        #expect(rtfText.hasPrefix("{\\rtf"))

        let (plain, _) = try await perform(toTXT, [rtf, docx])
        #expect(plain.map(\.lastPathComponent) == ["letter.txt", "letter 2.txt"])
        for url in plain {
            #expect(try String(contentsOf: url, encoding: .utf8).contains("안녕하세요"))
        }
        expectNoLeftovers(in: directory)
    }

    @Test func markdownRenderer() {
        let body = MarkdownHTML.renderBody("""
        ## 제목 <b>

        - **굵게** 와 `a < b`
        - [링크](https://example.com/a_b)

        > 인용
        """)
        #expect(body.contains("<h2>제목 &lt;b&gt;</h2>"))
        #expect(body.contains("<li><strong>굵게</strong> 와 <code>a &lt; b</code></li>"))
        #expect(body.contains("<a href=\"https://example.com/a_b\">링크</a>"))
        #expect(body.contains("<blockquote>\n<p>인용</p>\n</blockquote>"))
        #expect(MarkdownHTML.inline("snake_case_name") == "snake_case_name")
    }

    // MARK: - 압축

    @Test func zipAndUnzipRoundTrip() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let folder = try SampleFiles.makeFolder(in: directory)
        let zip = ZipAction(settings: settings)
        let unzip = ExtractArchiveTool(settings: settings, converters: ConverterRegistry(settings: settings))
        #expect(zip.canHandle([folder]))
        #expect(!unzip.canHandle([folder]))

        let (archives, _) = try await perform(zip, [folder])
        #expect(archives.map(\.lastPathComponent) == ["folder.zip"])
        #expect(unzip.canHandle(archives))

        // ZIP 맨 위에 "folder" 하나뿐이므로 그대로 꺼낸다. 이미 있으니 "folder 2".
        let (extracted, _) = try await perform(unzip, archives)
        #expect(extracted.map(\.lastPathComponent) == ["folder 2"])
        #expect(names(in: extracted[0]) == ["a.txt", "b.txt"])
        #expect(try String(contentsOf: extracted[0].appending(path: "a.txt"), encoding: .utf8) == "에이\n")

        // 같은 폴더의 여러 항목 → ZIP 하나 ("첫이름 외 N개.zip"), 풀면 그 이름의 폴더
        let a = folder.appending(path: "a.txt")
        let b = folder.appending(path: "b.txt")
        let (multi, _) = try await perform(zip, [a, b])
        #expect(multi.map(\.lastPathComponent) == ["a 외 1개.zip"])
        let (multiExtracted, _) = try await perform(unzip, multi)
        #expect(multiExtracted.map(\.lastPathComponent) == ["a 외 1개"])
        #expect(names(in: multiExtracted[0]) == ["a.txt", "b.txt"])

        // 미리 만든 ZIP (ditto)
        let bundle = try SampleFiles.makeZip(in: directory)
        let (bundleExtracted, _) = try await perform(unzip, [bundle])
        #expect(bundleExtracted.map(\.lastPathComponent) == ["folder 3"])
        expectNoLeftovers(in: directory)
        expectNoLeftovers(in: folder)
    }

    // MARK: - 복사·이동

    @Test func copyAndMoveToChosenFolder() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let destination = directory.appending(path: "dest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)

        let copy = CopyToFolderAction(settings: settings)
        copy.chooseFolder = { _, _ in destination }
        let (copied, _) = try await perform(copy, [png])
        #expect(copied.map(\.path) == [destination.appending(path: "photo.png").path])
        let (copiedAgain, _) = try await perform(copy, [png])
        #expect(copiedAgain.map(\.lastPathComponent) == ["photo 2.png"])
        #expect(FileManager.default.fileExists(atPath: png.path))

        let move = MoveToFolderAction(settings: settings)
        move.chooseFolder = { _, _ in destination }
        let (moved, _) = try await perform(move, [png])
        #expect(moved.map(\.lastPathComponent) == ["photo 3.png"])
        #expect(!FileManager.default.fileExists(atPath: png.path))

        // 이미 그 폴더에 있으면 건너뛴다
        let (stayed, _) = try await perform(move, [moved[0]])
        #expect(stayed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: moved[0].path))

        // 폴더를 자기 안으로는 안 된다
        move.chooseFolder = { _, _ in destination }
        await #expect(throws: (any Error).self) { _ = try await move.perform([directory], progress: ConversionProgress()) }

        // 취소하면 CancellationError
        copy.chooseFolder = { _, _ in nil }
        await #expect(throws: CancellationError.self) { _ = try await copy.perform([moved[0]], progress: ConversionProgress()) }
    }

    /// 복사가 중간에 실패하면 대상에 최종 이름의 (반쯤 복사된) 항목도, 임시 항목도 남지 않는다 (SEC-B-8)
    @Test func copyToFolderFailureLeavesNothing() async throws {
        let directory = try makeDirectory()
        let folder = directory.appending(path: "src/Folder", directoryHint: .isDirectory)
        let unreadable = folder.appending(path: "sub/z.txt")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path)
            remove(directory)
        }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        try FileManager.default.createDirectory(at: unreadable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folder.appending(path: "a.txt"))
        try Data("z".utf8).write(to: unreadable)
        let loose = directory.appending(path: "src/loose.txt")
        try Data("loose".utf8).write(to: loose)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        let destination = directory.appending(path: "dest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)

        let copy = CopyToFolderAction(settings: settings)
        copy.chooseFolder = { _, _ in destination }
        let failedProgress = ConversionProgress()
        await #expect(throws: ConversionError.self) { _ = try await copy.perform([folder], progress: failedProgress) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty, "숨김 임시 항목도 없다")
        #expect(failedProgress.produced.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "a.txt").path), "원본은 그대로")

        // 여럿 중 하나만 실패하면 나머지 복사본은 남는다
        let error = await #expect(throws: ConversionError.self) {
            _ = try await copy.perform([loose, folder], progress: ConversionProgress())
        }
        #expect(error?.produced.map(\.lastPathComponent) == ["loose.txt"])
        #expect(error?.failures.map(\.url) == [folder])
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)) == ["loose.txt"])

        // 읽을 수 있게 되면 그대로 복사된다. 앞선 실패가 이름을 차지하지 않는다 ("Folder 2" 가 아님)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path)
        let (copied, _) = try await perform(copy, [folder])
        #expect(copied.map(\.path) == [destination.appending(path: "Folder").path])
        #expect(try String(contentsOf: copied[0].appending(path: "a.txt"), encoding: .utf8) == "a")
        #expect(try String(contentsOf: copied[0].appending(path: "sub/z.txt"), encoding: .utf8) == "z")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)) == ["loose.txt", "Folder"])
        // 같은 이름이 있으면 다음 번호 (덮어쓰지 않는다)
        let (again, _) = try await perform(copy, [folder])
        #expect(again.map(\.lastPathComponent) == ["Folder 2"])
        expectNoLeftovers(in: destination)
    }

    // MARK: - 출력 위치·셸

    @Test func outputGoesToDownloadsWhenSourceFolderIsReadOnly() throws {
        let directory = try makeDirectory()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            remove(directory)
        }
        let file = directory.appending(path: "photo.png")
        #expect(OutputLocation.directory(for: file) == directory)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        #expect(OutputLocation.directory(for: file) == OutputLocation.downloadsDirectory)
    }

    @Test func uniqueNamesAreCaseInsensitive() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        try Data().write(to: directory.appending(path: "Photo.PNG"))
        // APFS 기본 볼륨은 대소문자를 구분하지 않는다: "photo.png" 도 이미 있는 것
        let unique = OutputLocation.uniqueURL(in: directory, preferred: "photo.png")
        #expect(unique.lastPathComponent == "photo 2.png")
    }

    /// 첫 변환기가 실패해 다른 것으로 바꿨으면, 메뉴에 없던 주의를 결과에 알린다. 실패한 쪽이 남긴 말은 버린다.
    @Test func fallbackConvertersTellWhatTheyLose() async throws {
        let (settings, cleanup) = makeSettings()
        let directory = try makeDirectory()
        defer { cleanup(); try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "발표.pptx")
        try Data("슬라이드".utf8).write(to: url)
        let backends = [StubBackend(kind: .libreOffice, note: "실패한 쪽의 말", fails: true), StubBackend(kind: .webKit, note: "그림 1개를 뺐습니다", fails: false)]
        let action = FormatConvertAction(target: .pdf, converters: ConverterRegistry(settings: settings, backends: backends), settings: settings)
        let result = try await perform(action, [url])
        #expect(result.outputs.map(\.lastPathComponent) == ["발표.pdf"])
        #expect(result.progress.notes == ["그림 1개를 뺐습니다", "발표: 배치 근사"])
    }

    @Test func shellCancellationTerminatesProcess() async throws {
        let started = ContinuousClock.now
        let task = Task {
            try await Shell.run(URL(fileURLWithPath: "/bin/sleep"), ["5"])
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(ContinuousClock.now - started < .seconds(3))

        let collector = LockedLines()
        let result = try await Shell.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "printf 'a\\nb\\n'; echo err >&2; exit 3"]) { collector.append($0) }
        #expect(collector.lines == ["a", "b"])
        #expect(result.status == 3)
        #expect(result.stderr.contains("err"))
        #expect(throws: ActionError.self) { try Shell.check(result, tool: "sh") }
    }
}

/// 표준 출력 줄을 스레드 안전하게 모은다
private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var lines: [String] { lock.withLock { storage } }
    func append(_ line: String) { lock.withLock { storage.append(line) } }
}

@MainActor
private final class StubBackend: ConverterBackend {
    let kind: ConverterKind
    private let note: String
    private let fails: Bool

    init(kind: ConverterKind, note: String, fails: Bool) {
        self.kind = kind
        self.note = note
        self.fails = fails
    }

    func status() -> ConverterStatus { .builtin("시험") }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        ConversionNotes.add(note)
        if fails { throw ActionError.failed("실패") }
        try Data("결과".utf8).write(to: request.output)
        return [request.output]
    }
}
