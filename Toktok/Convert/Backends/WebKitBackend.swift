import Foundation
import ToktokCore

/// macOS 에 든 WebKit 으로 PDF 를 그린다: 웹 문서는 그대로, PPTX·PPT·XLS 는 빠른 보기가 만든 웹 문서를.
@MainActor
final class WebKitBackend: ConverterBackend {
    let kind = ConverterKind.webKit
    private static let quickLook = URL(fileURLWithPath: "/usr/bin/qlmanage")
    private static let quickLookLimit: Duration = .seconds(60)

    func status() -> ConverterStatus { .builtin("macOS WebKit·빠른 보기 (웹 문서, PPTX·PPT·XLS → PDF)") }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        guard request.target == .pdf else {
            throw ActionError.failed("WebKit 으로 \(request.inputFormat.displayName) → \(request.target.displayName) 을(를) 할 수 없습니다")
        }
        if request.inputFormat == .html {
            try await convertPage(request)
        } else {
            try await convertOfficeFile(request)
        }
        request.progress(1)
        return try BackendSupport.requireOutput(request.output, tool: "WebKit")
    }

    private func convertPage(_ request: ConversionRequest) async throws {
        // 링크로 고른 페이지는 원래 자리의 그림과 스타일시트를 쓴다
        let input = request.input.resolvingSymlinksInPath()
        guard try await runDetached({ OutsidePictures.isWebPage(input) }) else { throw DocumentFormatError.cannotParse(input.lastPathComponent) }
        let renderer = try WebPageRenderer(folder: input.deletingLastPathComponent(), reach: .page)
        try await renderer.load(input)
        try await renderer.unfold()
        let pages = try await renderer.drawPages(progress: request.progress)
        try await WebPageRenderer.write(pages, to: request.output, title: request.baseName)
        let missing = renderer.missingPictures
        if missing > 0 { ConversionNotes.add("\(request.baseName): 그림 \(missing)개를 불러오지 못했습니다") }
    }

    /// 빠른 보기는 스스로 샌드박스 안에서 돌고 문서 밖의 그림을 넣지 않는다
    private func convertOfficeFile(_ request: ConversionRequest) async throws {
        let work = try BackendSupport.makeWorkDirectory("quicklook")
        defer { BackendSupport.removeWorkDirectory(work) }
        let result = try await Shell.run(Self.quickLook, ["-p", "-o", work.path, request.input.path], timeout: Self.quickLookLimit)
        let preview = work.appending(path: "\(request.input.lastPathComponent).qlpreview", directoryHint: .isDirectory)
        let page = preview.appending(path: "Preview.html")
        guard result.status == 0, FileManager.default.fileExists(atPath: page.path) else {
            DebugLog.log("quick look made no page for \(request.input.lastPathComponent): \(Shell.tail(result.stderr))")
            throw ActionError.failed("macOS 빠른 보기가 읽지 못하는 문서입니다. LibreOffice 를 설치하면 바꿀 수 있습니다")
        }
        let renderer = try WebPageRenderer(folder: preview, reach: .sealed)
        try await renderer.load(page)
        let pages = request.inputFormat == .xls ? try await drawSheets(renderer, of: preview) : try await renderer.drawBoxes("div.slide")
        try await WebPageRenderer.write(pages, to: request.output, title: request.baseName)
    }

    /// 시트가 여럿이면 빠른 보기는 탭으로 바꿔 보는 페이지를 만든다: 탭이 가리키는 시트를 차례로 그린다
    private func drawSheets(_ renderer: WebPageRenderer, of preview: URL) async throws -> [WebPageRenderer.DrawnPage] {
        let links = await renderer.evaluate("[...document.querySelectorAll('.TabViewItem a')].map(a => a.getAttribute('href'))") as? [String] ?? []
        guard !links.isEmpty else { return try await renderer.drawPages() }
        var pages: [WebPageRenderer.DrawnPage] = []
        for link in links {
            try await renderer.load(preview.appending(path: link))
            pages += try await renderer.drawPages()
        }
        return pages
    }
}
