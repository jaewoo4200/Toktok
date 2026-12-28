import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 받은 웹 아카이브를 PDF 로 바꿀 때 아카이브에 든 것만 쓰는지 (빨강은 아카이브 안, 파랑은 `data:`, 초록은 밖)
@Suite("웹 아카이브 → PDF")
struct WebArchivePDFTests: PictureDocumentTesting {
    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    /// 앱이 쓰는 길 그대로 (내장 변환기)
    private func convert(_ url: URL) async throws -> (paints: [PicturePaint: CGRect], notes: [String]) {
        let output = url.deletingPathExtension().appendingPathExtension("pdf")
        let notes = ConversionNotes()
        let request = ConversionRequest(
            input: url, inputFormat: .webarchive, target: .pdf, output: output, multipleOutputDirectory: nil,
            baseName: "쪽", quality: 0.9, progress: { _ in }
        )
        #expect(try await ConversionNotes.$current.withValue(notes) { try await BuiltinTextBackend().convert(request) } == [output])
        return (try paints(in: output), notes.all)
    }

    private func note(missing: Int) throws -> String { "쪽.webarchive: \(try #require(DocumentPictures.note(missing: missing)))" }

    @Test func filesOnThisMacStayOut() async throws {
        try await withFolder { directory in
            let secret = directory.appending(path: "secret.png"), memo = directory.appending(path: "secret.txt")
            try image([[.green]]).write(to: secret)
            try Data("비밀".utf8).write(to: memo)
            let body = "<p>가 <img src=\"\(secret.absoluteString)\"> 나 <img src=\"a.png\"> 다 <img src=\"data:image/png;base64,\(try image([[.blue]]).base64EncodedString())\"></p>"
                + "<p>라 <object data=\"\(secret.absoluteString)\" type=\"image/png\"></object> 마 <img src=\"\(memo.absoluteString)\"> 바</p>"
            let url = try webArchive(body, picture: image([[.red]]), in: directory)
            let result = try await convert(url)
            #expect(result.paints[.red] != nil && result.paints[.blue] != nil && result.paints[.green] == nil, "\(result.paints)")
            #expect(try result.notes == [note(missing: 3)])
            // 미리 읽어 두지 않고 불러도 마찬가지다
            let text = try DocumentPDFRenderer.attributedString(contentsOf: url)
            #expect(text.string.filter { $0 == "\u{FFFC}" }.count == 2 && text.string.contains("마"), "\(text.string)")
        }
    }

    @Test func serversAreNotAsked() async throws {
        try await withFolder { directory in
            let server = try await LoopbackServer(response: image([[.green]]))
            defer { server.stop() }
            let body = "<p><img src=\"\(server.address)/remote.png\"> 가 <img src=\"a.png\"></p><iframe src=\"\(server.address)/frame.html\"></iframe>"
            let result = try await convert(webArchive(body, picture: image([[.red]]), in: directory))
            #expect(result.paints[.red] != nil && result.paints[.green] == nil, "\(result.paints)")
            #expect(try result.notes == [note(missing: 1)])
            #expect(try await server.settledRequestCount() == 0)
        }
    }

    /// 아카이브에 다 들어 있으면 AppKit 이 그냥 읽은 것과 같다
    @Test func completeArchivesLookAsBefore() async throws {
        try await withFolder { directory in
            let body = "<link rel=\"stylesheet\" href=\"s.css\"><h1>제목</h1><figure><img src=\"a.png\"><figcaption>설명</figcaption></figure><p class=\"hidden\">감춘 글</p>"
                + "<table border=\"1\"><tr><td>가 <img src=\"b[1].png?w=1|2\"></td><td>나</td></tr></table><p><img src=\"data:image/png;base64,\(try image([[.green]]).base64EncodedString())\"> 끝</p>"
            let url = try webArchive(body, picture: image([[.red]]), extra: [
                ("http://localhost/s.css", "text/css", Data(".hidden { display: none }".utf8)),
                ("http://localhost/b[1].png?w=1|2", "image/png", image([[.blue]])),
            ], in: directory)
            let plain = try NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.webArchive], documentAttributes: nil)
            let expected = directory.appending(path: "그대로.pdf")
            try DocumentPDFRenderer.render(plain, to: expected, title: "쪽")

            let result = try await convert(url)
            #expect(try result.paints.count == 3 && result.paints == paints(in: expected), "\(result.paints)")
            #expect(result.notes.isEmpty, "\(result.notes)")
            #expect(try DocumentPDFRenderer.attributedString(contentsOf: url).string == plain.string)
            #expect(!plain.string.contains("감춘 글"))
        }
    }

    /// WebKit 은 `=` 를 빼거나 `#` 조각을 붙인 `data:` 주소도 읽고, 요청의 주소는 표준 꼴로 바꿔 적는다
    @Test func looselyWrittenArchivesKeepTheirPictures() async throws {
        try await withFolder { directory in
            // 길이가 3의 배수인 파일은 base64 끝에 `=` 가 없다
            let inline = try #require(try (20...40).map { try image([[.green]], cell: $0).base64EncodedString() }.first { $0.hasSuffix("=") })
            let body = "<p><img src=\"data:image/png;base64,\(inline.replacing("=", with: ""))#조각\"></p>"
            let addresses = ["HTTP://LOCALHOST/b.png", "http://localhost:80/b.png", "http://localhost/x/../b.png", "http://한글.test/b.png"]
            for address in addresses {
                let url = try webArchive(body + "<p><img src=\"\(address)\"></p>", picture: image([[.red]]), extra: [
                    (address, "image/png", image([[.blue]])),
                ], in: directory)
                let result = try await convert(url)
                #expect(result.paints[.green] != nil && result.paints[.blue] != nil, "\(address) \(result.paints)")
                #expect(result.notes.isEmpty, "\(address) \(result.notes)")
            }
        }
    }

    @Test func brokenArchivesFail() async throws {
        try await withFolder { directory in
            let url = directory.appending(path: "쪽.webarchive")
            try Data("아카이브가 아닌 글".utf8).write(to: url)
            await #expect(throws: DocumentFormatError.self) { _ = try await convert(url) }
        }
    }
}
