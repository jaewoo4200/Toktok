import Foundation
import Testing
@testable import ToktokCore

private func file(_ name: String) -> FileDescriptor {
    FileDescriptor(name: name, format: FileFormat(typeIdentifier: nil, fileName: name))
}

private let builtin = Set(ConverterKind.allCases.filter(\.isBuiltin))

private func planner(_ extra: ConverterKind...) -> ConversionPlanner {
    ConversionPlanner(available: builtin.union(extra))
}

private func converters(_ route: ConversionRoute?) -> [ConverterKind] {
    route?.steps.map(\.converter) ?? []
}

@Suite("ConversionGraph")
struct ConversionGraphTests {
    // MARK: 능력표

    @Test func catalogHasNoSelfLoopsAndEveryConverterContributes() {
        #expect(!ConversionCatalog.edges.contains { $0.from == $0.to })
        for kind in ConverterKind.allCases {
            #expect(!ConversionCatalog.edges(for: kind).isEmpty, "\(kind)")
        }
        #expect(ConverterKind.allCases.filter { $0.isBuiltin }.allSatisfy { $0.installHint == nil })
        #expect(ConverterKind.allCases.filter { !$0.isBuiltin }.allSatisfy { $0.installHint != nil })
    }

    @Test func everyMenuTargetIsReachableWithAllTools() {
        // 모든 도구를 설치했을 때 메뉴에 올린 대상은 전부 갈 수 있어야 한다 (표 실수 방지)
        let all = ConversionPlanner(available: Set(ConverterKind.allCases))
        for source in FileFormat.allCases {
            for target in ConversionCatalog.menuTargets(for: source) where target != source {
                #expect(all.route(from: source, to: target) != nil, "\(source) → \(target)")
            }
        }
    }

    // MARK: 경로

    @Test func directBuiltinImageConversion() {
        let route = planner().route(from: .png, to: .jpeg)
        #expect(converters(route) == [.imageIO])
        #expect(route?.notes.isEmpty == true)
    }

    @Test func webPNeedsAnEncoder() {
        #expect(planner().route(from: .heic, to: .webp) == nil)
        #expect(converters(planner().idealRoute(from: .heic, to: .webp)) == [.cwebp])
        #expect(converters(planner(.cwebp).route(from: .heic, to: .webp)) == [.cwebp])
        // cwebp 가 없으면 ImageMagick 이 대신한다
        #expect(converters(planner(.imageMagick).route(from: .png, to: .webp)) == [.imageMagick])
    }

    @Test func markdownToDocxGoesThroughHTMLWithoutPandoc() {
        let route = planner().route(from: .markdown, to: .docx)
        #expect(converters(route) == [.builtinText, .textutil])
        #expect(route?.steps.first?.to == .html)
        #expect(converters(planner(.pandoc).route(from: .markdown, to: .docx)) == [.pandoc])
    }

    @Test func pdfToDocxIsTextOnlyBuiltinAndLayoutWithLibreOffice() {
        let route = planner().route(from: .pdf, to: .docx)
        #expect(converters(route) == [.pdfKit, .textutil])
        #expect(route?.notes == ["텍스트만"])
        let office = planner(.libreOffice).route(from: .pdf, to: .docx)
        #expect(converters(office) == [.libreOffice])
        #expect(office?.notes == ["레이아웃 근사"])
    }

    @Test func slidesGoThroughQuickLookOnlyWithoutAnOfficeApp() {
        let builtin = planner().route(from: .pptx, to: .pdf)
        #expect(converters(builtin) == [.webKit])
        #expect(builtin?.notes == ["배치 근사"])
        #expect(planner().route(from: .ppt, to: .jpeg)?.converters == [.webKit, .pdfKit])
        #expect(converters(planner().route(from: .xls, to: .pdf)) == [.webKit])
        #expect(converters(planner(.libreOffice).route(from: .pptx, to: .pdf)) == [.libreOffice])
        #expect(converters(planner(.libreOffice).route(from: .xls, to: .pdf)) == [.libreOffice])
        #expect(planner().route(from: .odp, to: .pdf) == nil)
        // 고칠 수 없는 그림 슬라이드를 만들지 않고 LibreOffice 를 안내한다
        #expect(planner().route(from: .ppt, to: .pptx) == nil)
        #expect(planner().idealRoute(from: .ppt, to: .pptx)?.converters == [.libreOffice])
        #expect(planner().idealRoute(from: .odp, to: .jpeg)?.converters == [.libreOffice, .pdfKit])
        let viaKeynote = planner(.keynote).route(from: .pptx, to: .pdf)
        #expect(converters(viaKeynote) == [.keynote, .keynote])
        #expect(viaKeynote?.steps.first?.to == .keynote)
    }

    /// 웹 문서와 배치가 단순한 글은 LibreOffice 가 있어도 macOS 로, 머리글·각주가 있는 문서는 LibreOffice 로
    @Test func pagesAndPlainTextPreferTheMac() {
        let everything = ConversionPlanner(available: Set(ConverterKind.allCases))
        #expect(everything.routes(from: .html, to: .pdf).map(\.converters) == [[.webKit], [.libreOffice], [.builtinText]])
        #expect(everything.route(from: .markdown, to: .pdf)?.converters.last == .webKit)
        #expect(everything.route(from: .epub, to: .pdf)?.converters.last == .webKit)
        for format in [FileFormat.txt, .rtfd, .webarchive] {
            #expect(converters(everything.route(from: format, to: .pdf)) == [.builtinText], "\(format)")
        }
        for format in [FileFormat.csv, .tsv] {
            #expect(converters(everything.route(from: format, to: .pdf)) == [.builtinText, .webKit], "\(format)")
        }
        for format in [FileFormat.rtf, .doc, .docx, .odt] {
            #expect(converters(everything.route(from: format, to: .pdf)) == [.libreOffice], "\(format)")
            #expect(converters(planner().route(from: format, to: .pdf)) == [.builtinText], "\(format)")
        }
    }

    /// 한글 문서는 rhwp 하나로 읽는다. PDF 는 모양 그대로, 나머지는 글의 짜임을 HTML 로 뽑아 잇는다.
    @Test func hangulDocumentsNeedOnlyRhwp() {
        let tools = planner(.rhwp)
        for format in [FileFormat.hwp, .hwpx] {
            #expect(converters(tools.route(from: format, to: .pdf)) == [.rhwp])
            #expect(tools.route(from: format, to: .pdf)?.notes == [])
            #expect(tools.route(from: format, to: .docx)?.steps.map(\.to) == [.html, .docx])
            #expect(tools.route(from: format, to: .docx)?.notes == ["서식 단순화"])
            #expect(converters(tools.route(from: format, to: .markdown)) == [.rhwp, .builtinText])
            #expect(planner(.rhwp, .pandoc).route(from: format, to: .docx)?.keepsPictures(after: 0) == true)
            #expect(planner().route(from: format, to: .pdf) == nil)
            #expect(planner().idealRoute(from: format, to: .pdf)?.converters == [.rhwp])
        }
        #expect(converters(tools.route(from: .hwp, to: .hwpx)) == [.rhwp])
        #expect(converters(tools.route(from: .hwpx, to: .hwp)) == [.rhwp])
        // LibreOffice 까지 있어도 PDF 를 거쳐 글자를 다시 뽑지 않는다
        let everything = ConversionPlanner(available: Set(ConverterKind.allCases))
        #expect(everything.route(from: .hwp, to: .docx)?.steps.first?.to == .html)
        // 섞어 끌면 두 형식이 다 나온다 (이미 그 형식인 파일은 건너뛴다)
        let hangulTargets = { (names: [String]) in
            tools.options(for: names.map { file($0) }).map(\.target).filter { [.hwp, .hwpx].contains($0) }
        }
        #expect(hangulTargets(["a.hwp"]) == [.hwpx] && hangulTargets(["a.hwpx"]) == [.hwp])
        #expect(Set(hangulTargets(["a.hwp", "b.hwpx"])) == [.hwp, .hwpx])
        #expect(hangulTargets(["a.hwp", "b.docx"]).isEmpty && hangulTargets(["b.docx"]).isEmpty)
        #expect(FileFormat(typeIdentifier: nil, fileName: "공문.HWP") == .hwp)
        #expect(FileFormat(typeIdentifier: "dyn.ah62d4rv4ge80y8d", fileName: "공문.hwpx") == .hwpx)
    }

    @Test func renderedPDFIsNotReusedAsSource() {
        // 이미지 → PDF 는 그림을 담은 PDF 라서 거기서 텍스트를 뽑는 경로를 만들지 않는다
        let all = ConversionPlanner(available: Set(ConverterKind.allCases))
        #expect(all.route(from: .png, to: .txt) == nil)
        #expect(all.route(from: .png, to: .docx) == nil)
        // PDF → 이미지 폴더도 다음 단계의 입력이 되지 않는다
        #expect(all.route(from: .pdf, to: .webp) == nil)
    }

    @Test func mediaRoutes() {
        #expect(converters(planner().route(from: .mov, to: .mp4)) == [.avFoundation])
        #expect(planner().route(from: .mkv, to: .mp4) == nil)
        #expect(planner().idealRoute(from: .mkv, to: .mp4)?.converters == [.ffmpeg])
        #expect(planner().route(from: .wav, to: .mp3) == nil)
        // 영상 → WAV 는 내장으로 M4A 를 거친다
        let wav = planner().route(from: .mov, to: .wav)
        #expect(converters(wav) == [.avFoundation, .avFoundation])
        #expect(wav?.steps.first?.to == .m4a)
        // ffmpeg 가 있으면 한 번에
        #expect(converters(planner(.ffmpeg).route(from: .mov, to: .wav)) == [.ffmpeg])
    }

    @Test func alternativesUseDifferentConverters() {
        let routes = planner(.ffmpeg).routes(from: .mov, to: .mp4)
        #expect(routes.prefix(2).map(\.converters) == [[.avFoundation], [.ffmpeg]])
        let archives = planner(.unar).routes(from: .rar, to: .zip)
        #expect(archives.prefix(2).map(\.converters) == [[.archiver], [.unar]])
    }

    @Test func textFormatsAreBuiltin() {
        #expect(converters(planner().route(from: .srt, to: .vtt)) == [.builtinText])
        #expect(planner().route(from: .vtt, to: .txt)?.notes == ["대사만"])
        #expect(converters(planner().route(from: .csv, to: .xlsx)) == [.builtinText])
        #expect(converters(planner().route(from: .xlsx, to: .tsv)) == [.builtinText])
        #expect(planner().route(from: .xls, to: .csv) == nil)
        #expect(planner().idealRoute(from: .xls, to: .csv)?.converters == [.libreOffice])
        #expect(converters(planner().route(from: .epub, to: .docx)) == [.builtinText, .textutil])
        #expect(converters(planner().route(from: .textClipping, to: .docx)) == [.builtinText, .textutil])
        #expect(converters(planner().route(from: .docx, to: .pdf)) == [.builtinText])
    }

    // MARK: 메뉴 대상

    @Test func imageOptionsHideSourceFormatAndFlagMissingEncoder() {
        let options = planner().options(for: [file("a.png")])
        #expect(options.map(\.target) == [.jpeg, .webp, .heic, .tiff, .avif, .bmp, .pdf])
        let webp = options.first { $0.target == .webp }
        #expect(webp?.isAvailable == false)
        #expect(webp?.missing == [.cwebp])
        #expect(options.filter { $0.target != .webp }.allSatisfy { $0.isAvailable })
    }

    @Test func multipleFilesUseIntersectionAndKeepPartialTargets() {
        let images = planner().options(for: [file("a.png"), file("b.jpg")]).map(\.target)
        #expect(images.contains(.jpeg))
        #expect(images.contains(.png))
        // 이미지 + PDF: 둘 다 갈 수 있는 이미지 형식만
        #expect(planner().options(for: [file("a.png"), file("b.pdf")]).map(\.target) == [.jpeg, .png])
        // 영상 + 음성: 음성 대상만
        let media = planner(.ffmpeg).options(for: [file("a.mov"), file("b.wav")]).map(\.target)
        #expect(media == [.mp3, .m4a, .wav, .flac, .ogg, .opus, .aiff, .wma])
    }

    @Test func unknownOrFolderInputHasNoOptions() {
        #expect(planner().options(for: []).isEmpty)
        #expect(planner().options(for: [FileDescriptor(name: "Pics", isDirectory: true)]).isEmpty)
        #expect(planner().options(for: [file("a.png"), FileDescriptor(name: "data.bin")]).isEmpty)
        #expect(planner().options(for: [file("notes.gz")]).isEmpty)
    }

    @Test func optionsCarryQualityNotesAndInstallHints() {
        let pdf = planner().options(for: [file("report.pdf")])
        #expect(pdf.first { $0.target == .docx }?.note == "텍스트만")
        #expect(pdf.first { $0.target == .pptx }?.note == "쪽을 그림으로")
        #expect(pdf.first { $0.target == .pages }?.missing == [.pages])
        let slides = planner().options(for: [file("deck.pptx")])
        #expect(slides.first { $0.target == .pdf }?.note == "배치 근사")
        #expect(slides.first { $0.target == .odp }?.missing == [.libreOffice])
        let video = planner().options(for: [file("clip.mkv")])
        #expect(video.allSatisfy { $0.missing == [.ffmpeg] })
    }

    @Test func installHintsAskForTheFewestTools() {
        // ODT → Pages: textutil 로 DOCX 를 거치면 Pages 하나만 있으면 된다 (pandoc 경로가 더 싸도 둘을 설치하라고 하지 않는다)
        let odt = planner().options(for: [file("a.odt")]).first { $0.target == .pages }
        #expect(odt?.missing == [.pages])
        // Keynote → ODP: LibreOffice 가 .key 를 직접 읽는다
        let key = planner().options(for: [file("deck.key")]).first { $0.target == .odp }
        #expect(key?.missing == [.libreOffice])
        let pages = planner().options(for: [file("memo.pages")]).first { $0.target == .markdown }
        #expect(pages?.missing == [.pages])
    }

    @Test func gifCanBecomeVideo() {
        let targets = planner(.ffmpeg).options(for: [file("loop.gif")]).map(\.target)
        #expect(targets.contains(.mp4))
        #expect(targets.contains(.webm))
    }

    // MARK: 메뉴 정리

    @Test func smallMenusStayFlat() {
        let entries = ConversionMenu.arrange([.vtt, .txt])
        #expect(entries == [.single(.vtt), .single(.txt)])
        #expect(ConversionMenu.arrange([.jpeg, .png, .webp, .heic, .tiff, .pdf]).count == 6)
    }

    @Test func largeMenusGroupByFamilyAndUnwrapSingletons() {
        let entries = ConversionMenu.arrange([.jpeg, .webp, .heic, .tiff, .avif, .bmp, .pdf])
        #expect(entries == [.group(.image, [.jpeg, .webp, .heic, .tiff, .avif, .bmp]), .single(.pdf)])
        let video = ConversionMenu.arrange([.mp4, .mkv, .webm, .gif, .mp3, .m4a])
        #expect(video.count == 6)
        let more = ConversionMenu.arrange([.mp4, .mkv, .webm, .avi, .gif, .mp3, .m4a, .wav])
        #expect(more == [.group(.video, [.mp4, .mkv, .webm, .avi]), .single(.gif), .group(.audio, [.mp3, .m4a, .wav])])
        #expect(ConversionMenu.Group.image.title == "이미지로")
    }

    // MARK: - 그림

    @Test func routesKnowWhetherPicturesSurvive() {
        func route(_ steps: [(ConverterKind, FileFormat, FileFormat)]) -> ConversionRoute {
            ConversionRoute(steps: steps.map { ConversionEdge(from: $0.1, to: $0.2, converter: $0.0, cost: 1) })
        }
        #expect(route([(.textutil, .docx, .html)]).keepsPictures(after: 0))
        #expect(route([(.textutil, .odt, .docx), (.pages, .docx, .pages)]).keepsPictures(after: 0))
        #expect(route([(.textutil, .rtfd, .docx), (.pandoc, .docx, .epub)]).keepsPictures(after: 0))
        #expect(!route([(.textutil, .docx, .html), (.builtinText, .html, .markdown)]).keepsPictures(after: 0))
        #expect(!route([(.textutil, .docx, .html), (.builtinText, .html, .epub)]).keepsPictures(after: 0))
        #expect(!route([(.textutil, .rtfd, .docx), (.pandoc, .docx, .epub), (.builtinText, .epub, .html)]).keepsPictures(after: 0))
        #expect(!route([(.textutil, .rtfd, .rtf), (.pandoc, .rtf, .markdown)]).keepsPictures(after: 0))
        #expect(!route([(.textutil, .docx, .html), (.textutil, .html, .odt)]).keepsPictures(after: 0))
    }
}
