import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import ToktokCore
@testable import Toktok

/// 변환 백엔드 통합 테스트 (SPEC F-31). 스크립트로 만든 표본(SampleFiles)을 실제 백엔드로 바꿔 본다.
/// 외부 도구(ffmpeg, cwebp, pandoc, LibreOffice …)가 없으면 그 테스트는 건너뛴다 (이유가 보고서에 나온다).
@Suite("변환 백엔드", .serialized, .isolatedToolSheets)
@MainActor
struct ConverterBackendTests {
    // MARK: - 도우미

    /// 테스트 전용 UserDefaults 도메인의 설정과 그 설정을 쓰는 변환기 모음
    private func makeEnvironment() -> (settings: DragWheelSettings, converters: ConverterRegistry, cleanup: () -> Void) {
        let suite = TestSupport.makeDefaults("backends")
        let settings = DragWheelSettings(defaults: suite.defaults)
        return (settings, ConverterRegistry(settings: settings), { suite.cleanup() })
    }

    private func makeDirectory() throws -> URL {
        try TestSupport.makeTemporaryDirectory()
    }

    private func convert(_ urls: [URL], to target: FileFormat, converters: ConverterRegistry, settings: DragWheelSettings) async throws -> [URL] {
        let action = FormatConvertAction(target: target, converters: converters, settings: settings)
        #expect(action.canHandle(urls), "\(urls.map(\.lastPathComponent)) → \(target) 가 메뉴에 없다")
        return try await action.perform(urls, progress: ConversionProgress())
    }

    private func text(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func names(in directory: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    private func expectNoLeftovers(in directory: URL, sourceLocation: SourceLocation = #_sourceLocation) {
        let leftovers = names(in: directory).filter { $0.contains("toktok-tmp") }
        #expect(leftovers.isEmpty, "임시 파일이 남음: \(leftovers)", sourceLocation: sourceLocation)
    }

    private func pixelSize(_ url: URL) -> [Int]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return [width, height]
    }

    private func imageType(_ url: URL) -> String? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceGetType($0) as String? }
    }

    private func duration(_ url: URL) async throws -> Double {
        try await AVURLAsset(url: url).load(.duration).seconds
    }

    /// 압축 파일 안의 항목 이름들 (bsdtar 로 읽는다)
    private func archiveEntries(_ url: URL) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-tf", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    nonisolated static func installed(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }

    nonisolated static var hasFFmpeg: Bool { installed("/opt/homebrew/bin/ffmpeg") || installed("/usr/local/bin/ffmpeg") }
    nonisolated static var hasCWebP: Bool { installed("/opt/homebrew/bin/cwebp") || installed("/usr/local/bin/cwebp") }
    nonisolated static var hasPandoc: Bool { installed("/opt/homebrew/bin/pandoc") || installed("/usr/local/bin/pandoc") }
    nonisolated static var hasMagick: Bool { installed("/opt/homebrew/bin/magick") || installed("/usr/local/bin/magick") }
    nonisolated static var hasUnar: Bool { installed("/opt/homebrew/bin/unar") || installed("/usr/local/bin/unar") }
    nonisolated static var hasLibreOffice: Bool { installed("/Applications/LibreOffice.app/Contents/MacOS/soffice") }

    // MARK: - 변환기 모음·메뉴

    @Test func registryReportsBuiltinsAndMissingTools() {
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let statuses = Dictionary(uniqueKeysWithValues: converters.statuses().map { ($0.kind, $0.status) })
        #expect(Set(statuses.keys) == Set(ConverterKind.allCases))
        for kind in ConverterKind.allCases where kind.isBuiltin {
            #expect(statuses[kind]?.isAvailable == true, "\(kind)")
        }
        // 틀린 경로를 지정하면 기본 위치에 있어도 "없음" 이고 이유를 알려 준다
        settings.setToolPath("/nonexistent/pandoc", for: .pandoc)
        settings.ffmpegPath = "/nonexistent/ffmpeg"
        converters.invalidate()
        #expect(converters.backend(.pandoc)?.status() == .missing("지정한 경로에 실행 파일이 없음"))
        #expect(!converters.available.contains(.ffmpeg))
        #expect(!converters.available.contains(.pandoc))
        #expect(ConverterRegistry.missingMessage([.ffmpeg]) == "ffmpeg 필요 · brew install ffmpeg")
        #expect(ConverterRegistry.missingMessage([.pages]) == "Pages 필요 · App Store 에서 Pages 설치")
    }

    @Test func convertMenuGroupsLargeTargetListsAndFlattensSmallOnes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let menu = ConvertMenuAction(converters: converters, settings: settings)
        let png = try SampleFiles.makePNG(in: directory)
        #expect(menu.canHandle([png]))
        let entries = menu.expanded(for: [png])
        // 이미지 대상 6개 + PDF → "이미지로 변환 ▸" 묶음과 "PDF로 변환"
        #expect(entries.map(\.id) == ["convert.group.image", "convert.to.pdf"])
        let group = try #require(entries.first as? FileActionGroup)
        #expect(group.title == "이미지로 변환")
        #expect(group.children(for: [png]).map(\.id) == ["convert.to.jpeg", "convert.to.webp", "convert.to.heic", "convert.to.tiff", "convert.to.avif", "convert.to.bmp"])
        // 자막은 대상이 둘뿐이라 한 단
        let srt = try SampleFiles.makeSRT(in: directory)
        #expect(menu.expanded(for: [srt]).map(\.id) == ["convert.to.vtt", "convert.to.txt"])
        #expect(menu.expanded(for: [srt]).last?.title == "TXT로 변환 (대사만)")
        // 폴더·모르는 파일에는 메뉴가 없다
        let folder = try SampleFiles.makeFolder(in: directory)
        #expect(!menu.canHandle([folder]))
    }

    @Test func registryExpandsConvertMenuForWheelAndLauncher() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let registry = ActionRegistry()
        for action in ConversionActions.makeAll(settings: settings, converters: converters) { registry.register(action) }
        let pdf = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 2)
        let wheel = registry.fileActions(for: [pdf], category: .convert)
        #expect(!wheel.contains { $0.id == "convert.menu" }, "메뉴 자체는 펼쳐져 사라진다")
        #expect(wheel.contains { $0.id == "convert.group.document" })
        let item = SearchItem(id: "file:\(pdf.path)", title: "doc.pdf", kind: .file, path: pdf.path)
        let listed = registry.actions(for: item).map(\.id)
        #expect(listed.contains("convert.group.image"))
        let group = try #require(registry.actions(for: item).first { $0.id == "convert.group.image" } as? any ItemActionMenu)
        #expect(group.childActions(for: item).map(\.id) == ["convert.to.jpeg", "convert.to.png"])
    }

    @Test func missingToolGreysOutTargetWithInstallHint() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        settings.ffmpegPath = "/nonexistent/ffmpeg"
        converters.invalidate()
        let wav = try SampleFiles.makeWAV(in: directory)
        let toMP3 = FormatConvertAction(target: .mp3, converters: converters, settings: settings)
        #expect(toMP3.canHandle([wav]))
        #expect(toMP3.unavailableReason(for: [wav]) == "ffmpeg 필요 · brew install ffmpeg")
        await #expect(throws: Error.self) { try await toMP3.perform([wav], progress: ConversionProgress()) }
        // 내장으로 되는 대상은 그대로
        let toFLAC = FormatConvertAction(target: .flac, converters: converters, settings: settings)
        #expect(toFLAC.unavailableReason(for: [wav]) == nil)
        expectNoLeftovers(in: directory)
    }

    @Test func failedRouteFallsBackToAnotherConverter() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        // ImageIO 가 실패하는 가짜 + ImageMagick 대신 동작하는 가짜: 첫 경로가 실패하면 다음 경로로
        let failing = FakeBackend(kind: .imageIO, fails: true)
        let working = FakeBackend(kind: .imageMagick, fails: false)
        let converters = ConverterRegistry(settings: settings, backends: [failing, working])
        let png = try SampleFiles.makePNG(in: directory)
        let outputs = try await convert([png], to: .bmp, converters: converters, settings: settings)
        #expect(outputs.map(\.lastPathComponent) == ["photo.bmp"])
        #expect(failing.calls == 1 && working.calls == 1)
        expectNoLeftovers(in: directory)
    }

    // MARK: - ImageIO·cwebp·ImageMagick

    @Test func imageIOConvertsRasterSVGAndToPDF() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let jpg = try await convert([png], to: .jpeg, converters: converters, settings: settings)
        #expect(jpg.map(\.lastPathComponent) == ["photo.jpg"])
        #expect(imageType(jpg[0]) == "public.jpeg")
        // 이름이 겹치면 "이름 2"
        let again = try await convert([png], to: .jpeg, converters: converters, settings: settings)
        #expect(again.map(\.lastPathComponent) == ["photo 2.jpg"])
        let bmp = try await convert([png], to: .bmp, converters: converters, settings: settings)
        #expect(pixelSize(bmp[0]) == [640, 480])
        if ImageRaster.canWrite(.avif) {
            let avif = try await convert([png], to: .avif, converters: converters, settings: settings)
            #expect(imageType(avif[0]) == "public.avif")
        }
        // SVG: NSImage 로 래스터화 (64×48 → 긴 변 1024 이상, 비율 유지), PDF 는 벡터 한 쪽
        let svg = try SampleFiles.makeSVG(in: directory)
        let svgPNG = try await convert([svg], to: .png, converters: converters, settings: settings)
        let size = try #require(pixelSize(svgPNG[0]))
        #expect(size[0] >= 1024 && abs(Double(size[0]) / Double(size[1]) - 64.0 / 48.0) < 0.02)
        let svgPDF = try await convert([svg], to: .pdf, converters: converters, settings: settings)
        let page = try #require(PDFDocument(url: svgPDF[0])?.page(at: 0))
        #expect(page.bounds(for: .mediaBox).size == CGSize(width: 64, height: 48))
        // 이미지 → PDF 는 파일마다 하나씩 (합치기는 도구)
        let pdfs = try await convert([png, jpg[0]], to: .pdf, converters: converters, settings: settings)
        #expect(Set(pdfs.map(\.lastPathComponent)) == ["photo.pdf", "photo 2.pdf"])
        expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: ConverterBackendTests.hasCWebP, "cwebp 가 없어 건너뜀 (brew install webp)"))
    func cwebpWritesWebP() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let tall = try SampleFiles.makeTallJPEG(in: directory)
        let webp = try await convert([tall], to: .webp, converters: converters, settings: settings)
        #expect(webp.map(\.lastPathComponent) == ["photo-tall.webp"])
        #expect(imageType(webp[0]) == "org.webmproject.webp")
        // 방향을 바로 세워 쓴다 (세로 사진)
        #expect(pixelSize(webp[0]) == [480, 640])
        // WebP 는 다시 ImageIO 로 읽힌다
        let back = try await convert(webp, to: .png, converters: converters, settings: settings)
        #expect(pixelSize(back[0]) == [480, 640])
    }

    @Test(.enabled(if: ConverterBackendTests.hasMagick, "ImageMagick 이 없어 건너뜀 (brew install imagemagick)"))
    func imageMagickWritesWebPWithoutCwebp() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        let converters = ConverterRegistry(settings: settings, backends: [ImageIOBackend(), ImageMagickBackend(settings: settings)])
        let png = try SampleFiles.makePNG(in: directory)
        let webp = try await convert([png], to: .webp, converters: converters, settings: settings)
        #expect(imageType(webp[0]) == "org.webmproject.webp")
    }

    // MARK: - PDFKit

    @Test func pdfPagesBecomeImagesAndText() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let three = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 3)
        let one = try SampleFiles.makePDF(in: directory, name: "one.pdf", pages: 1)
        let pngs = try await convert([three], to: .png, converters: converters, settings: settings)
        #expect(pngs.map(\.lastPathComponent) == ["doc 쪽"])
        #expect(names(in: pngs[0]) == ["doc 1.png", "doc 2.png", "doc 3.png"])
        let single = try await convert([one], to: .jpeg, converters: converters, settings: settings)
        #expect(single.map(\.lastPathComponent) == ["one.jpg"])
        let txt = try await convert([three], to: .txt, converters: converters, settings: settings)
        #expect(try text(txt[0]).contains("1"))
        let markdown = try await convert([three], to: .markdown, converters: converters, settings: settings)
        #expect(markdown.map(\.lastPathComponent) == ["doc.md"])
        let html = try await convert([three], to: .html, converters: converters, settings: settings)
        #expect(try text(html[0]).contains("<html"))
        expectNoLeftovers(in: directory)
    }

    @Test func pdfToOfficeFormatsWithoutLibreOffice() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let pdf = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 2)
        // LibreOffice 가 없는 계획기로 내장 경로를 강제한다
        settings.setToolPath("/nonexistent/soffice", for: .libreOffice)
        converters.invalidate()
        let docx = try await convert([pdf], to: .docx, converters: converters, settings: settings)
        #expect(docx.map(\.lastPathComponent) == ["doc.docx"])
        let attributed = try NSAttributedString(url: docx[0], options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        #expect(attributed.length > 0)
        let pptx = try await convert([pdf], to: .pptx, converters: converters, settings: settings)
        let slides = try ZipReader(url: pptx[0])
        #expect(slides.contains("ppt/slides/slide1.xml") && slides.contains("ppt/slides/slide2.xml"))
        let xlsx = try await convert([pdf], to: .xlsx, converters: converters, settings: settings)
        #expect(!(try XLSXReader.sheets(at: xlsx[0])).isEmpty)
        let epub = try await convert([pdf], to: .epub, converters: converters, settings: settings)
        #expect(try EPUBReader.read(at: epub[0]).html.contains("<"))
        expectNoLeftovers(in: directory)
    }

    // MARK: - AVFoundation·afconvert

    @Test func avFoundationVideoAndAudio() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        settings.ffmpegPath = "/nonexistent/ffmpeg"
        converters.invalidate()
        let mov = try await SampleFiles.makeMOV(in: directory)
        let mp4 = try await convert([mov], to: .mp4, converters: converters, settings: settings)
        #expect(mp4.map(\.lastPathComponent) == ["clip.mp4"])
        #expect(abs(try await duration(mp4[0]) - (try await duration(mov))) < 0.2)
        let m4a = try await convert([mov], to: .m4a, converters: converters, settings: settings)
        #expect(m4a.map(\.lastPathComponent) == ["clip.m4a"])
        // 영상 → WAV 는 M4A 를 거쳐 afconvert 로
        let wavFromVideo = try await convert([mov], to: .wav, converters: converters, settings: settings)
        #expect(wavFromVideo.map(\.lastPathComponent) == ["clip.wav"])
        let wav = try SampleFiles.makeWAV(in: directory)
        for target in [FileFormat.flac, .aiff, .m4a] {
            let out = try await convert([wav], to: target, converters: converters, settings: settings)
            #expect(out.map(\.lastPathComponent) == ["tone.\(target.preferredExtension)"])
            #expect(abs(try await duration(out[0]) - 1) < 0.1, "\(target)")
        }
        expectNoLeftovers(in: directory)
    }

    // MARK: - ffmpeg

    @Test(.enabled(if: ConverterBackendTests.hasFFmpeg, "ffmpeg 가 없어 건너뜀 (brew install ffmpeg)"))
    func ffmpegCoversEveryVideoAndAudioFormat() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let mov = try await SampleFiles.makeMOV(in: directory)
        let source = try await duration(mov)
        for target in [FileFormat.mkv, .webm, .avi, .wmv] {
            let out = try await convert([mov], to: target, converters: converters, settings: settings)
            #expect(out.map(\.lastPathComponent) == ["clip.\(target.preferredExtension)"])
            #expect(FileManager.default.fileExists(atPath: out[0].path))
        }
        // MKV → MP4 (AVFoundation 이 못 읽는 입력)
        let mkv = directory.appending(path: "clip.mkv")
        let mp4 = try await convert([mkv], to: .mp4, converters: converters, settings: settings)
        #expect(abs(try await duration(mp4[0]) - source) < 0.3)
        let gif = try await convert([mov], to: .gif, converters: converters, settings: settings)
        #expect(imageType(gif[0]) == "com.compuserve.gif")
        let wav = try SampleFiles.makeWAV(in: directory)
        for target in [FileFormat.mp3, .ogg, .opus, .wma] {
            let out = try await convert([wav], to: target, converters: converters, settings: settings)
            #expect(out.map(\.lastPathComponent) == ["tone.\(target.preferredExtension)"])
        }
        // GIF → MP4
        let back = try await convert(gif, to: .mp4, converters: converters, settings: settings)
        #expect(back.map(\.lastPathComponent) == ["clip 2.mp4"])
        expectNoLeftovers(in: directory)
    }

    // MARK: - textutil·내장 문서

    @Test func documentsConvertWithoutExternalTools() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        settings.setToolPath("/nonexistent/pandoc", for: .pandoc)
        settings.setToolPath("/nonexistent/soffice", for: .libreOffice)
        converters.invalidate()
        let docx = try SampleFiles.makeDOCX(in: directory)
        let rtf = try await convert([docx], to: .rtf, converters: converters, settings: settings)
        #expect(rtf.map(\.lastPathComponent) == ["letter.rtf"] || rtf.map(\.lastPathComponent) == ["letter 2.rtf"])
        let markdown = try await convert([docx], to: .markdown, converters: converters, settings: settings)
        #expect(try text(markdown[0]).contains("편지 제목"))
        let pdf = try await convert([docx], to: .pdf, converters: converters, settings: settings)
        #expect((PDFDocument(url: pdf[0])?.string ?? "").contains("편지 제목"))
        let md = try SampleFiles.makeMarkdown(in: directory)
        let html = try await convert([md], to: .html, converters: converters, settings: settings)
        #expect(try text(html[0]).contains("<strong>굵게</strong>"))
        let mdDocx = try await convert([md], to: .docx, converters: converters, settings: settings)
        #expect(mdDocx.map(\.lastPathComponent) == ["notes.docx"])
        let epub = try await convert([md], to: .epub, converters: converters, settings: settings)
        let book = try EPUBReader.read(at: epub[0])
        #expect(book.html.contains("굵게"))
        let fromEPUB = try await convert(epub, to: .txt, converters: converters, settings: settings)
        #expect(try text(fromEPUB[0]).contains("굵게"))
        let page = try SampleFiles.makeHTML(in: directory)
        let pageMD = try await convert([page], to: .markdown, converters: converters, settings: settings)
        #expect(try text(pageMD[0]).contains("# 첫 장"))
        let clipping = try SampleFiles.makeTextClipping(in: directory)
        let clipText = try await convert([clipping], to: .txt, converters: converters, settings: settings)
        #expect(try text(clipText[0]).contains("클리핑 텍스트"))
        let txt = try SampleFiles.makeText(in: directory)
        let txtPDF = try await convert([txt], to: .pdf, converters: converters, settings: settings)
        #expect((PDFDocument(url: txtPDF[0])?.string ?? "").contains("톡톡 메모"))
        expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: ConverterBackendTests.hasPandoc, "pandoc 이 없어 건너뜀 (brew install pandoc)"))
    func pandocConvertsMarkdownAndDocx() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let md = try SampleFiles.makeMarkdown(in: directory)
        // pandoc 이 있으면 내장(HTML 을 거치는 두 단계)보다 pandoc 한 단계가 먼저
        for target in [FileFormat.docx, .odt, .epub, .rtf] {
            #expect(converters.planner.route(from: .markdown, to: target)?.converters == [.pandoc], "\(target)")
        }
        let docx = try await convert([md], to: .docx, converters: converters, settings: settings)
        #expect(docx.map(\.lastPathComponent) == ["notes.docx"])
        // DOCX 를 textutil 로 읽어 제목·굵게가 살아 있는지
        let attributed = try NSAttributedString(url: docx[0], options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        #expect(attributed.string.contains("톡톡 메모") && attributed.string.contains("굵게"))
        let back = try await convert(docx, to: .markdown, converters: converters, settings: settings)
        let markdown = try text(back[0])
        #expect(markdown.contains("# 톡톡 메모"))
        #expect(markdown.contains("**굵게**"))
        let odt = try await convert([md], to: .odt, converters: converters, settings: settings)
        #expect(odt.map(\.lastPathComponent) == ["notes.odt"])
        let epub = try await convert([md], to: .epub, converters: converters, settings: settings)
        let book = try EPUBReader.read(at: epub[0])
        #expect(book.html.contains("굵게"))
        #expect(book.title == "notes")
        let fromEPUB = try await convert(epub, to: .markdown, converters: converters, settings: settings)
        #expect(try text(fromEPUB[0]).contains("굵게"))
        let html = try await convert(docx, to: .html, converters: converters, settings: settings)
        #expect(try text(html[0]).contains("<strong>굵게</strong>"))
        let rtf = try SampleFiles.makeRTF(in: directory)
        let rtfMarkdown = try await convert([rtf], to: .markdown, converters: converters, settings: settings)
        #expect(try text(rtfMarkdown[0]).contains("편지 제목"))
        expectNoLeftovers(in: directory)
    }

    /// LibreOffice 는 변환마다 새 프로필로 처음부터 뜨므로 느리다 (한 번에 수 초)
    @Test(.enabled(if: ConverterBackendTests.hasLibreOffice, "LibreOffice 가 없어 건너뜀 (brew install --cask libreoffice)"), .timeLimit(.minutes(10)))
    func libreOfficeConvertsOfficeFiles() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        // 문서 → PDF: LibreOffice 가 내장 렌더러보다 먼저
        #expect(converters.planner.route(from: .docx, to: .pdf)?.converters == [.libreOffice])
        let docx = try SampleFiles.makeDOCX(in: directory)
        let pdf = try await convert([docx], to: .pdf, converters: converters, settings: settings)
        #expect((PDFDocument(url: pdf[0])?.string ?? "").contains("편지 제목"))
        // 표: CSV → ODS·XLS, XLS → XLSX → CSV
        let csv = try SampleFiles.makeCSV(in: directory)
        let ods = try await convert([csv], to: .ods, converters: converters, settings: settings)
        #expect(ods.map(\.lastPathComponent) == ["table.ods"])
        let xlsxFromODS = try await convert(ods, to: .xlsx, converters: converters, settings: settings)
        #expect(try XLSXReader.sheets(at: xlsxFromODS[0]).first?.rows.first == ["이름", "수량", "메모"])
        let odsCSV = try await convert(ods, to: .csv, converters: converters, settings: settings)
        #expect(TabularText.parse(try text(odsCSV[0]), delimiter: ",").last == ["배", "10", "따옴표 \"안\""])
        let sheetPDF = try await convert(ods, to: .pdf, converters: converters, settings: settings)
        #expect((PDFDocument(url: sheetPDF[0])?.string ?? "").contains("사과"))
        // 슬라이드: 내장으로 만든 PPTX(PDF 쪽을 그림으로) → PDF, → PNG(쪽마다), → ODP
        let source = try SampleFiles.makePDF(in: directory, name: "deck.pdf", pages: 2)
        settings.setToolPath("/nonexistent/soffice", for: .libreOffice)
        converters.invalidate()
        let pptx = try await convert([source], to: .pptx, converters: converters, settings: settings)
        settings.setToolPath("", for: .libreOffice)
        converters.invalidate()
        #expect(pptx.map(\.lastPathComponent) == ["deck.pptx"])
        let slidesPDF = try await convert(pptx, to: .pdf, converters: converters, settings: settings)
        #expect(slidesPDF.map(\.lastPathComponent) == ["deck 2.pdf"])
        #expect(PDFDocument(url: slidesPDF[0])?.pageCount == 2)
        let slideImages = try await convert(pptx, to: .png, converters: converters, settings: settings)
        #expect(slideImages.map(\.lastPathComponent) == ["deck 쪽"])
        #expect(names(in: slideImages[0]) == ["deck 1.png", "deck 2.png"])
        let odp = try await convert(pptx, to: .odp, converters: converters, settings: settings)
        #expect(odp.map(\.lastPathComponent) == ["deck.odp"])
        // PDF → DOCX·PPTX 는 LibreOffice 가 있으면 레이아웃 근사로
        #expect(converters.planner.route(from: .pdf, to: .docx)?.converters == [.libreOffice])
        let pdfDocx = try await convert([source], to: .docx, converters: converters, settings: settings)
        #expect(pdfDocx.map(\.lastPathComponent) == ["deck.docx"])
        #expect(FileFormat(typeIdentifier: nil, fileName: pdfDocx[0].lastPathComponent) == .docx)
        let pdfSlides = try await convert([source], to: .pptx, converters: converters, settings: settings)
        #expect(pdfSlides.map(\.lastPathComponent) == ["deck 2.pptx"])
        expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: ConverterBackendTests.hasUnar, "unar 가 없어 건너뜀 (brew install unar)"))
    func unarExtractsAndRepacks() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        let unar = UnarBackend(settings: settings)
        #expect(unar.status().isAvailable)
        // 7z (bsdtar 로 만든다) → unar 만 있는 변환기 모음으로 ZIP: 대체 경로가 실제로 동작하는지
        let zip = try SampleFiles.makeZip(in: directory)
        let sevenZip = directory.appending(path: "seven.7z")
        try SampleFiles.run("/usr/bin/tar", ["--format", "7zip", "-cf", sevenZip.path, "-C", directory.path, zip.lastPathComponent])
        let onlyUnar = ConverterRegistry(settings: settings, backends: [unar])
        #expect(onlyUnar.planner.route(from: .sevenZip, to: .zip)?.converters == [.unar])
        let repacked = try await convert([sevenZip], to: .tarGzip, converters: onlyUnar, settings: settings)
        #expect(repacked.map(\.lastPathComponent) == ["seven.tar.gz"])
        #expect(try archiveEntries(repacked[0]) == ["bundle.zip"])
        // 풀기만: 감싸는 폴더 없이 그 안에
        let target = directory.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try await unar.extract(zip, into: target)
        #expect(names(in: target) == ["folder"])
        #expect(names(in: target.appending(path: "folder")) == ["a.txt", "b.txt"])
        // 내장 압축 변환기가 있으면 그쪽이 먼저, unar 는 대체 경로
        let both = ConverterRegistry(settings: settings, backends: [ArchiverBackend(), unar])
        #expect(both.planner.routes(from: .rar, to: .zip).prefix(2).map(\.converters) == [[.archiver], [.unar]])
        expectNoLeftovers(in: directory)
    }

    // MARK: - 표·자막

    @Test func tablesAndSubtitlesAreBuiltin() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let csv = try SampleFiles.makeCSV(in: directory)
        let tsv = try await convert([csv], to: .tsv, converters: converters, settings: settings)
        #expect(TabularText.parse(try text(tsv[0]), delimiter: "\t") == [["이름", "수량", "메모"], ["사과", "3", "빨강, 큼"], ["배", "10", "따옴표 \"안\""]])
        let xlsx = try await convert([csv], to: .xlsx, converters: converters, settings: settings)
        let sheets = try XLSXReader.sheets(at: xlsx[0])
        #expect(sheets.first?.rows == [["이름", "수량", "메모"], ["사과", "3", "빨강, 큼"], ["배", "10", "따옴표 \"안\""]])
        let backToCSV = try await convert(xlsx, to: .csv, converters: converters, settings: settings)
        #expect(backToCSV.map(\.lastPathComponent) == ["table 2.csv"])
        #expect(TabularText.parse(try text(backToCSV[0]), delimiter: ",") == sheets.first?.rows)
        let tablePDF = try await convert([csv], to: .pdf, converters: converters, settings: settings)
        #expect((PDFDocument(url: tablePDF[0])?.string ?? "").contains("사과"))
        let srt = try SampleFiles.makeSRT(in: directory)
        let vtt = try await convert([srt], to: .vtt, converters: converters, settings: settings)
        #expect(try text(vtt[0]).hasPrefix("WEBVTT"))
        #expect(try text(vtt[0]).contains("00:00:01.000 --> 00:00:02.500"))
        let transcript = try await convert([srt], to: .txt, converters: converters, settings: settings)
        #expect(try text(transcript[0]) == "안녕하세요\nSecond line continued\n")
        let vttSource = try SampleFiles.makeVTT(in: directory)
        let srtBack = try await convert([vttSource], to: .srt, converters: converters, settings: settings)
        #expect(Subtitles.parseSRT(try text(srtBack[0])).count == 2)
        expectNoLeftovers(in: directory)
    }

    // MARK: - 압축

    @Test func archivesRepackAndExtract() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let zip = try SampleFiles.makeZip(in: directory)
        let tgz = try await convert([zip], to: .tarGzip, converters: converters, settings: settings)
        #expect(tgz.map(\.lastPathComponent) == ["bundle.tar.gz"])
        #expect(Set(try archiveEntries(tgz[0]).filter { !$0.hasSuffix("/") }) == ["folder/a.txt", "folder/b.txt"])
        let tar = try await convert(tgz, to: .tar, converters: converters, settings: settings)
        #expect(tar.map(\.lastPathComponent) == ["bundle.tar"])
        // 7z 는 bsdtar 로 만들고 내장으로 ZIP 으로
        let sevenZip = directory.appending(path: "seven.7z")
        try SampleFiles.run("/usr/bin/tar", ["--format", "7zip", "-cf", sevenZip.path, "-C", directory.path, "bundle.tar"])
        let fromSeven = try await convert([sevenZip], to: .zip, converters: converters, settings: settings)
        #expect(try archiveEntries(fromSeven[0]) == ["bundle.tar"])
        // 풀기: TAR.GZ 는 맨 위 항목(folder)이 하나라 그대로 꺼낸다 (이미 있으면 "folder 2")
        let extract = ExtractArchiveTool(settings: settings, converters: converters)
        try FileManager.default.createDirectory(at: directory.appending(path: "folder"), withIntermediateDirectories: true)
        let extracted = try await extract.perform(tgz, progress: ConversionProgress())
        #expect(extracted.map(\.lastPathComponent) == ["folder 2"])
        #expect(names(in: extracted[0]) == ["a.txt", "b.txt"])
        // .gz 하나는 파일 하나
        let gz = directory.appending(path: "memo.txt.gz")
        try SampleFiles.run("/bin/sh", ["-c", "printf 'gz 내용' | /usr/bin/gzip -c > '\(gz.path)'"])
        let unpacked = try await extract.perform([gz], progress: ConversionProgress())
        #expect(unpacked.map(\.lastPathComponent) == ["memo.txt"])
        #expect(try text(unpacked[0]) == "gz 내용")
        expectNoLeftovers(in: directory)
    }

    @Test func tarGzipToolPacksSeveralItems() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        let a = try SampleFiles.makeText(in: directory, name: "a.txt")
        let b = try SampleFiles.makeText(in: directory, name: "b.txt")
        let outputs = try await TarGzipAction(settings: settings).perform([a, b], progress: ConversionProgress())
        #expect(outputs.map(\.lastPathComponent) == ["a 외 1개.tar.gz"])
        #expect(Set(try archiveEntries(outputs[0])) == ["a.txt", "b.txt"])
    }

    // MARK: - 자막 도구

    @Test func subtitleShiftUsesSheetValue() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        let srt = try SampleFiles.makeSRT(in: directory)
        ToolInputSheet.scriptedAnswers = [["offset": "-0.5"]]
        defer { ToolInputSheet.scriptedAnswers = [] }
        let outputs = try await SubtitleShiftTool(settings: settings).perform([srt], progress: ConversionProgress())
        #expect(outputs.map(\.lastPathComponent) == ["movie 시간 조정.srt"])
        let cues = Subtitles.parseSRT(try text(outputs[0]))
        #expect(cues.first?.start == 0.5)
        // 취소하면 아무것도 만들지 않는다
        ToolInputSheet.scriptedAnswers = [nil]
        await #expect(throws: CancellationError.self) { try await SubtitleShiftTool(settings: settings).perform([srt], progress: ConversionProgress()) }
        #expect(SubtitleShiftTool.parseOffset("-1,5") == -1.5)
        #expect(SubtitleShiftTool.parseOffset("+2") == 2)
        #expect(SubtitleShiftTool.parseOffset("abc") == nil)
    }
}

/// 실패하거나 PNG 를 그대로 복사하는 가짜 변환기 (대체 경로 시험용)
@MainActor
private final class FakeBackend: ConverterBackend {
    let kind: ConverterKind
    let fails: Bool
    private(set) var calls = 0

    init(kind: ConverterKind, fails: Bool) {
        self.kind = kind
        self.fails = fails
    }

    func status() -> ConverterStatus { .builtin("가짜") }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        calls += 1
        if fails { throw ActionError.failed("가짜 실패") }
        try FileManager.default.copyItem(at: request.input, to: request.output)
        return [request.output]
    }
}
