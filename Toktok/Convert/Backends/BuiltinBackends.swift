import AppKit
import Foundation
import PDFKit
import ToktokCore

/// 톡톡 내장 변환기: CSV/TSV, SRT/VTT, Markdown↔HTML, 텍스트 클리핑, XLSX 읽기/쓰기, EPUB 읽기/쓰기, 문서 → PDF 렌더링.
/// 외부 도구 없이 동작한다 (Core 의 TabularText·Subtitles, Formats/ 의 ZIP 기반 작성기).
@MainActor
final class BuiltinTextBackend: ConverterBackend {
    let kind = ConverterKind.builtinText

    func status() -> ConverterStatus { .builtin("톡톡 내장 (CSV·자막·Markdown·EPUB·XLSX·문서 → PDF)") }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        let input = request.input
        let output = request.output
        let base = request.baseName
        switch (request.inputFormat, request.target) {
        case (.markdown, .html):
            try await runDetached {
                let html = MarkdownHTML.render(try BackendSupport.readText(input), title: base, includeStyle: true)
                try BackendSupport.writeText(html, to: output)
            }
        case (.html, .markdown):
            try await runDetached {
                try BackendSupport.writeText(HTMLToMarkdown.convert(try BackendSupport.readText(input)), to: output)
            }
        case (.txt, .markdown), (.markdown, .txt):
            try await runDetached { try BackendSupport.writeText(try BackendSupport.readText(input), to: output) }
        case (.textClipping, _):
            try writeClipping(input, target: request.target, to: output)
        case (.csv, _), (.tsv, _):
            try await convertTable(request)
        case (.xlsx, .csv), (.xlsx, .tsv):
            return try await splitWorkbook(request)
        case (.xlsx, .html):
            try await runDetached {
                let sheets = try XLSXReader.sheets(at: input)
                try BackendSupport.writeText(Self.workbookHTML(sheets, title: base), to: output)
            }
        case (.srt, _), (.vtt, _):
            let target = request.target
            let format = request.inputFormat
            try await runDetached {
                let text = try BackendSupport.readText(input)
                let cues = format == .srt ? Subtitles.parseSRT(text) : Subtitles.parseVTT(text)
                guard !cues.isEmpty else { throw ActionError.failed("자막을 읽지 못했습니다: \(input.lastPathComponent)") }
                let result: String
                switch target {
                case .srt: result = Subtitles.serializeSRT(cues)
                case .vtt: result = Subtitles.serializeVTT(cues)
                default: result = Subtitles.plainText(cues)
                }
                try BackendSupport.writeText(result, to: output)
            }
        case (.html, .epub):
            try await runDetached {
                let html = try BackendSupport.readText(input)
                let chapters = EPUBWriter.chapters(fromHTML: html, fallbackTitle: base)
                let language = Self.containsHangul(html) ? "ko" : "en"
                let data = try EPUBWriter.data(title: base, author: nil, language: language, chapters: chapters)
                try data.write(to: output)
            }
            if let note = try await runDetached({ DocumentPictures.noteForWebPage(input) }) { ConversionNotes.add("\(base): \(note)") }
        case (.epub, .html):
            try await runDetached { try BackendSupport.writeText(try EPUBReader.read(at: input).html, to: output) }
        case (_, .pdf) where DocumentPDFRenderer.sourceKind(for: input) == .plainText:
            // 긴 글은 꾸미는 데만 몇 초가 걸린다: 통째로 메인 밖에서
            try await runDetached { try DocumentPDFRenderer.render(DocumentPDFRenderer.plainAttributedString(DocumentPDFRenderer.readText(input)), to: output, title: base) }
        case (_, .pdf):
            // HTML·DOCX 가져오기는 메인 스레드에서만 된다. 그림 꺼내기와 그리기는 메인 밖에서.
            let work = try BackendSupport.makeWorkDirectory("document")
            defer { BackendSupport.removeWorkDirectory(work) }
            let source = try await request.correctingWordDirection(in: work).input
            let pictures = try await runDetached { DocumentPDFRenderer.preparePictures(source) }
            let document = try DocumentPDFRenderer.load(source, pictures: pictures)
            let copy = SendableAttributedString(document.text)
            try await runDetached { try DocumentPDFRenderer.render(copy.value, to: output, title: base) }
            // 여러 파일을 함께 바꾸면 안내가 한데 모이고 같은 문구는 한 번만 남는다: 어느 파일인지 적는다
            if let note = document.pictureNote { ConversionNotes.add("\(input.lastPathComponent): \(note)") }
        default:
            throw ActionError.failed("내장 변환기로 \(request.inputFormat.displayName) → \(request.target.displayName) 을(를) 할 수 없습니다")
        }
        request.progress(1)
        return try BackendSupport.requireOutput(output, tool: "톡톡")
    }

    // MARK: - 텍스트 클리핑

    private func writeClipping(_ input: URL, target: FileFormat, to output: URL) throws {
        let contents = try TextClipping.read(input)
        switch target {
        case .rtf:
            if let rtf = contents.rtf {
                try rtf.write(to: output)
            } else {
                let text = NSAttributedString(string: try TextClipping.plainText(input))
                let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
                try data.write(to: output)
            }
        case .html:
            if let html = contents.html {
                try BackendSupport.writeText(html, to: output)
            } else {
                let rows = try TextClipping.plainText(input).components(separatedBy: "\n")
                let body = rows.map { "<p>\(Self.escapeHTML($0))</p>" }.joined(separator: "\n")
                try BackendSupport.writeText("<!doctype html>\n<html><head><meta charset=\"utf-8\"></head><body>\n\(body)\n</body></html>\n", to: output)
            }
        default:
            try BackendSupport.writeText(try TextClipping.plainText(input), to: output)
        }
    }

    // MARK: - 표

    private func convertTable(_ request: ConversionRequest) async throws {
        let input = request.input
        let output = request.output
        let base = request.baseName
        let inputFormat = request.inputFormat
        let target = request.target
        try await runDetached {
            let text = try BackendSupport.readText(input)
            let delimiter: Character = inputFormat == .tsv ? "\t" : TabularText.detectDelimiter(text)
            let rows = TabularText.parse(text, delimiter: delimiter)
            switch target {
            case .csv:
                try BackendSupport.writeText(TabularText.serialize(rows, delimiter: ","), to: output)
            case .tsv:
                try BackendSupport.writeText(TabularText.serialize(rows, delimiter: "\t", lineEnding: "\n"), to: output)
            case .xlsx:
                try XLSXWriter.data(sheets: [XLSXWriter.Sheet(name: base, rows: rows)]).write(to: output)
            case .html:
                try BackendSupport.writeText(TabularText.htmlTable(rows, title: base), to: output)
            default:
                throw ActionError.failed("표를 \(target.displayName) 로 바꿀 수 없습니다")
            }
        }
    }

    /// XLSX → CSV/TSV: 시트가 하나면 한 파일, 여럿이면 (받을 수 있을 때) 시트마다 "이름 - 시트.csv"
    private func splitWorkbook(_ request: ConversionRequest) async throws -> [URL] {
        let input = request.input
        let sheets = try await runDetached { try XLSXReader.sheets(at: input).filter { !$0.rows.isEmpty } }
        guard let first = sheets.first else { throw ActionError.failed("빈 통합 문서입니다: \(input.lastPathComponent)") }
        let delimiter: Character = request.target == .tsv ? "\t" : ","
        let lineEnding = request.target == .tsv ? "\n" : "\r\n"
        if sheets.count == 1 || request.multipleOutputDirectory == nil {
            try BackendSupport.writeText(TabularText.serialize(first.rows, delimiter: delimiter, lineEnding: lineEnding), to: request.output)
            request.progress(1)
            return [request.output]
        }
        var produced: [URL] = []
        for sheet in sheets {
            let safe = sheet.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let url = OutputLocation.uniqueURL(
                in: request.multipleOutputDirectory ?? request.output.deletingLastPathComponent(),
                preferred: "\(request.baseName) - \(safe).\(request.target.preferredExtension)"
            )
            try BackendSupport.writeText(TabularText.serialize(sheet.rows, delimiter: delimiter, lineEnding: lineEnding), to: url)
            produced.append(url)
        }
        request.progress(1)
        return produced
    }

    /// 시트마다 제목과 표가 있는 HTML 문서
    nonisolated static func workbookHTML(_ sheets: [XLSXWriter.Sheet], title: String) -> String {
        guard sheets.count > 1 else { return TabularText.htmlTable(sheets.first?.rows ?? [], title: title) }
        var head = ""
        var body = ""
        for sheet in sheets {
            let document = TabularText.htmlTable(sheet.rows, title: sheet.name)
            if head.isEmpty, let start = document.range(of: "<style"), let end = document.range(of: "</style>") {
                head = String(document[start.lowerBound..<end.upperBound])
            }
            if let start = document.range(of: "<table"), let end = document.range(of: "</table>", options: .backwards) {
                body += "<h2>\(escapeHTML(sheet.name))</h2>\n" + document[start.lowerBound..<end.upperBound] + "\n"
            }
        }
        return "<!doctype html>\n<html><head><meta charset=\"utf-8\"><title>\(escapeHTML(title))</title>\(head)</head><body>\n\(body)</body></html>\n"
    }

    nonisolated static func escapeHTML(_ text: String) -> String {
        HTMLText.escaped(text)
    }

    nonisolated static func containsHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
    }
}

/// 메인 액터에서 만든 속성 문자열을 그리기 작업으로 넘길 때 (복사본이라 공유되지 않는다)
struct SendableAttributedString: @unchecked Sendable {
    let value: NSAttributedString
    init(_ value: NSAttributedString) {
        self.value = value.copy() as? NSAttributedString ?? value
    }
}

/// PDFKit 백엔드 (내장): PDF → PNG/JPG(쪽마다), TXT/Markdown/HTML/RTF(텍스트), PPTX(쪽을 그림으로), XLSX(텍스트 줄을 칸으로).
@MainActor
final class PDFKitBackend: ConverterBackend {
    let kind = ConverterKind.pdfKit
    /// PDF → JPG/PNG 의 쪽 크기 상한 (넘는 쪽만 해상도를 낮춘다). 테스트는 작은 상한을 넣는다.
    private let rasterLimits: PageRasterLimits

    init(rasterLimits: PageRasterLimits = .standard) {
        self.rasterLimits = rasterLimits
    }

    func status() -> ConverterStatus { .builtin("macOS PDFKit") }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        let input = request.input
        let output = request.output
        let base = request.baseName
        let quality = request.quality
        let dpi = request.rasterDPI
        let report = request.progress
        switch request.target {
        case .png, .jpeg:
            // 쪽을 그리는 일은 runDetachedCancellable 로: HUD 로 취소하면 다음 쪽 앞에서 멈춘다 (쪽 사이에서 취소를 확인한다)
            guard let type = ImageEngine.utType(for: request.target) else { throw ActionError.failed("지원하지 않는 형식") }
            let limits = rasterLimits
            let pageCount = try await runDetached { try PDFEngine.open(input).pageCount }
            guard pageCount > 0 else { throw ActionError.failed("빈 PDF 입니다: \(input.lastPathComponent)") }
            guard pageCount > 1, let folder = request.multipleOutputDirectory else {
                let reduced = try await runDetachedCancellable {
                    try PDFEngine.rasterizeFirstPage(input, to: output, type: type, quality: quality, dpi: dpi, limits: limits)
                }
                Self.noteReducedPages(reduced, of: input)
                report(1)
                return [output]
            }
            let ext = request.target.preferredExtension
            let reduced = try await runDetachedCancellable {
                try PDFEngine.rasterizePages(
                    input, into: folder, baseName: base, fileExtension: ext, type: type, quality: quality, dpi: dpi,
                    limits: limits, onProgress: report
                )
            }
            Self.noteReducedPages(reduced, of: input)
            return (1...pageCount).map { folder.appending(path: "\(base) \($0).\(ext)") }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
        case .txt:
            try await runDetached { try BackendSupport.writeText(try PDFTextExtractor.plainText(at: input), to: output) }
        case .markdown:
            try await runDetached { try BackendSupport.writeText(try PDFTextExtractor.markdown(at: input), to: output) }
        case .html:
            try await runDetached { try BackendSupport.writeText(try PDFTextExtractor.html(at: input, title: base), to: output) }
        case .rtf:
            try await runDetached {
                let text = try PDFTextExtractor.attributedText(at: input)
                let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
                try data.write(to: output)
            }
        case .pptx:
            try await runDetached { try Self.writeSlides(input, to: output, onProgress: report) }
        case .xlsx:
            try await runDetached {
                let rows = try PDFTextExtractor.tableRows(at: input)
                try XLSXWriter.data(sheets: [XLSXWriter.Sheet(name: base, rows: rows)], headerRow: false).write(to: output)
            }
        default:
            throw ActionError.failed("PDF 를 \(request.target.displayName) 로 바꿀 수 없습니다")
        }
        report(1)
        return try BackendSupport.requireOutput(output, tool: "PDFKit")
    }

    /// 상한 때문에 해상도를 낮춘 쪽을 결과 안내에 남긴다. 작업 지역값(ConversionNotes.current)은 detached 작업 안에서 보이지 않으므로 여기(부르는 쪽)서.
    private static func noteReducedPages(_ reduced: [ReducedRasterPage], of input: URL) {
        guard let note = PageRasterNote.message(fileName: input.lastPathComponent, reduced: reduced) else { return }
        DebugLog.log("pdf raster: \(reduced.count) page(s) reduced in \(input.lastPathComponent)")
        ConversionNotes.add(note)
    }

    /// 쪽마다 144dpi PNG 를 그려 슬라이드 하나씩. 슬라이드 크기는 첫 쪽 크기, 쪽 글자는 발표자 노트로.
    nonisolated static func writeSlides(_ input: URL, to output: URL, onProgress: @Sendable (Double) -> Void) throws {
        let document = try PDFEngine.open(input)
        let count = document.pageCount
        guard count > 0, let first = document.page(at: 0) else { throw ActionError.failed("빈 PDF 입니다") }
        var slides: [PPTXWriter.Slide] = []
        for index in 0..<count {
            try autoreleasepool {
                guard let page = document.page(at: index) else { return }
                let image = try PDFEngine.render(page)
                let data = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
                    throw ActionError.failed("쪽을 그림으로 만들지 못했습니다")
                }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { throw ActionError.failed("쪽을 그림으로 만들지 못했습니다") }
                let notes = page.string?.trimmingCharacters(in: .whitespacesAndNewlines)
                slides.append(PPTXWriter.Slide(imageData: data as Data, kind: .png, notes: notes?.isEmpty == false ? notes : nil))
            }
            onProgress(Double(index + 1) / Double(count) * 0.9)
        }
        let size = PDFEngine.displaySize(of: first)
        try PPTXWriter.data(slides: slides, slideSize: size).write(to: output)
    }
}
