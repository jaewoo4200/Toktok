import Foundation
import PDFKit
import Testing
import ToktokCore
@testable import Toktok

/// LibreOffice 로 바꿀 때 문서 밖 그림이 결과에 실리지 않는지 (빨강은 문서 안, 초록은 이 Mac 의 다른 파일이나 서버)
@Suite("LibreOffice 변환의 문서 밖 그림", .enabled(if: ConverterBackendTests.hasLibreOffice, "LibreOffice 가 없어 건너뜀 (brew install --cask libreoffice)"))
struct LinkedPictureConversionTests: PictureDocumentTesting {
    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    private func convert(_ url: URL, from format: FileFormat, to target: FileFormat = .pdf) async throws -> (output: URL, notes: [String]) {
        let suite = TestSupport.makeDefaults("linked-pictures")
        defer { suite.cleanup() }
        let output = url.deletingLastPathComponent().appending(path: "결과-\(UUID().uuidString).\(target.preferredExtension)")
        let notes = ConversionNotes()
        let request = ConversionRequest(
            input: url, inputFormat: format, target: target, output: output, multipleOutputDirectory: nil,
            baseName: "문서", quality: 0.9, progress: { _ in }
        )
        let backend = LibreOfficeBackend(settings: DragWheelSettings(defaults: suite.defaults))
        #expect(try await ConversionNotes.$current.withValue(notes) { try await backend.convert(request) } == [output])
        return (output, notes.all)
    }

    private func note(_ count: Int) -> [String] { ["문서: 그림 \(count)개는 넣지 않았습니다 (문서 밖 그림)"] }

    private func secret(in directory: URL) throws -> URL {
        let secret = directory.appending(path: "secret.png")
        try image([[.green]], cell: 40).write(to: secret)
        return secret
    }

    private func linkedDrawing(_ id: String) -> String { drawing(id, 60, 40).replacing("r:embed", with: "r:link") }

    private func rtf(_ body: String, in directory: URL, name: String = "문서.rtf") throws -> URL {
        let url = directory.appending(path: name)
        try Data("{\\rtf1\\ansi before\\par \(body)\\par after}".utf8).write(to: url)
        return url
    }

    @Test func filesOnThisMacStayOutOfWordDocuments() async throws {
        try await withFolder { directory in
            let address = try secret(in: directory).absoluteString
            let url = try docx(
                "<w:p>\(drawing("in", 60, 40))\(linkedDrawing("file"))\(linkedDrawing("beside"))</w:p>",
                media: ["in": image([[.red]])], external: ["file": address, "beside": "secret.png"], in: directory
            )
            let pdf = try await convert(url, from: .docx)
            let found = try paints(in: pdf.output)
            #expect(found[.red] != nil && found[.green] == nil, "\(found)")
            #expect(pdf.notes == note(2))

            // LibreOffice 는 구버전 Word 문서에도 그림의 주소를 그대로 적는다
            let doc = try await convert(url, from: .docx, to: .doc).output
            let fromDOC = try await convert(doc, from: .doc)
            let foundInDOC = try paints(in: fromDOC.output)
            #expect(foundInDOC[.red] != nil && foundInDOC[.green] == nil, "\(foundInDOC)")
            #expect(fromDOC.notes == note(2))
        }
    }

    @Test func filesOnThisMacStayOutOfRTF() async throws {
        try await withFolder { directory in
            let address = try secret(in: directory).absoluteString
            let stored = "{\\pict\\pngblip\\picwgoal1200\\pichgoal800 \(hex(try image([[.red]])))}"
            let body = "{\\field{\\*\\fldinst INCLUDEPICTURE \"\(address)\" \\\\d}{\\fldrslt }}"
                + "{\\field{\\*\\fldinst INCLUDEPICTURE \"secret.png\" \\\\d}{\\fldrslt old}}"
                + "{\\field{\\*\\fldinst INCLUDEPICTURE \"\(address)\"}{\\fldrslt \(stored)}}"
            // 확장자가 달라도 LibreOffice 는 내용을 보고 RTF 로 읽는다. 거짓 길이를 적은 `\bin` 은 건너뛰지 않는다.
            for (name, format, prefix) in [("문서.rtf", FileFormat.rtf, ""), ("문서.doc", .doc, ""), ("문서.html", .html, "{\\*\\x\\bin99999999999 }")] {
                let url = try rtf(prefix + body, in: directory, name: name)
                let pdf = try await convert(url, from: format)
                let found = try paints(in: pdf.output)
                #expect(found[.red] != nil && found[.green] == nil, "\(name) \(found)")
                #expect(pdf.notes == note(2), "\(name)")
                let text = try #require(PDFDocument(url: pdf.output)?.string)
                #expect(text.contains("before") && text.contains("old") && text.contains("after"), "\(text)")
            }
        }
    }

    /// DOCX 에는 HTML 이나 RTF 문서를 통째로 끼울 수 있다. LibreOffice 의 링크 차단 설정은 여기에 듣지 않는다.
    @Test func chunksInsideWordDocumentsDoNotReachOutside() async throws {
        try await withFolder { directory in
            let server = try await LoopbackServer(response: image([[.green]]))
            defer { server.stop() }
            let address = try secret(in: directory).absoluteString
            let inline = "data:image/png;base64,\(try image([[.red]]).base64EncodedString())"
            let url = try docx("<w:p>\(words("body"))</w:p><w:altChunk r:id=\"html\"/><w:altChunk r:id=\"rtf\"/><w:p/>", chunks: [
                "html": ("text/html", "<html><body><p>web</p><img src=\"\(address)\"><img src=\"\(server.address)/a.png\"><img src=\"\(inline)\"></body></html>"),
                "rtf": ("application/rtf", "{\\rtf1 rich {\\field{\\*\\fldinst INCLUDEPICTURE \"\(address)\" \\\\d}{\\fldrslt }}}"),
            ], in: directory)
            let pdf = try await convert(url, from: .docx)
            let found = try paints(in: pdf.output)
            #expect(found[.red] != nil && found[.green] == nil, "\(found)")
            let text = try #require(PDFDocument(url: pdf.output)?.string)
            #expect(text.contains("body") && text.contains("web") && text.contains("rich"), "\(text)")
            #expect(pdf.notes == note(3))
            #expect(try await server.settledRequestCount() == 0)
        }
    }

    @Test func serversAreNotAsked() async throws {
        try await withFolder { directory in
            let server = try await LoopbackServer(response: image([[.green]]))
            defer { server.stop() }
            let url = try docx("<w:p>\(linkedDrawing("remote"))</w:p>", external: ["remote": "\(server.address)/remote.png"], in: directory)
            let pdf = try await convert(url, from: .docx)
            #expect(try paints(in: pdf.output)[.green] == nil)
            #expect(pdf.notes == note(1))
            #expect(try await server.settledRequestCount() == 0)
        }
    }

    /// 다 들어 있는 문서는 안내 없이 그대로 바뀐다. 그림을 담지 못하는 결과에는 안내하지 않는다.
    @Test func completeDocumentsConvertWithoutANote() async throws {
        try await withFolder { directory in
            let link = "{\\field{\\*\\fldinst HYPERLINK \"https://example.com/a\"}{\\fldrslt link}}"
            let url = try rtf(link + "{\\pict\\pngblip\\picwgoal1200\\pichgoal800 \(hex(try image([[.red]])))}", in: directory)
            let pdf = try await convert(url, from: .rtf)
            #expect(try paints(in: pdf.output)[.red] != nil)
            #expect(pdf.notes.isEmpty, "\(pdf.notes)")
            let annotations = try #require(PDFDocument(url: pdf.output)?.page(at: 0)).annotations
            #expect(annotations.compactMap(\.url?.absoluteString) == ["https://example.com/a"])

            let linked = try docx("<w:p>\(words("글"))\(linkedDrawing("file"))</w:p>", external: ["file": "secret.png"], in: directory)
            let text = try await convert(linked, from: .docx, to: .txt)
            #expect(try String(contentsOf: text.output, encoding: .utf8).contains("글"))
            #expect(text.notes.isEmpty, "\(text.notes)")
        }
    }

    /// 규칙에 적는 경로는 이름이 무엇이든 그대로 통한다
    @Test func unusualNamesStillConvert() async throws {
        try await withFolder { directory in
            let folder = directory.appending(path: "폴더 \"따옴표\" (1) = \\".decomposedStringWithCanonicalMapping, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let source = try rtf("{\\pict\\pngblip\\picwgoal1200\\pichgoal800 \(hex(try image([[.red]])))}", in: folder, name: "한글 \"(가)\" \\1.rtf".decomposedStringWithCanonicalMapping)
            let link = directory.appending(path: "링크.rtf")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
            for url in [source, link] { #expect(try await paints(in: convert(url, from: .rtf).output)[.red] != nil, "\(url.path)") }
        }
    }

    /// 사용자가 연 웹 페이지는 옆에 둔 CSS 를 그대로 쓴다
    @Test func webPagesKeepTheirStyleSheet() async throws {
        try await withFolder { directory in
            try Data("p { background-color: rgb(220,20,20) }".utf8).write(to: directory.appending(path: "s.css"))
            let url = directory.appending(path: "쪽.html")
            try Data("<html><head><link rel=\"stylesheet\" type=\"text/css\" href=\"s.css\"></head><body><p>글</p></body></html>".utf8).write(to: url)
            let pdf = try await convert(url, from: .html)
            #expect(try paints(in: pdf.output)[.red] != nil)
            #expect(pdf.notes.isEmpty)
        }
    }
}
