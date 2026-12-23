import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// pandoc 결과에 그림을 넣는 방법과 빠진 그림 안내 (B-documents-1, B-documents-2).
/// - DOCX·ODT·EPUB·RTF: 그림을 작업 폴더에 짧은 이름으로 복사하고 Lua 필터로 mediabag 에 넣는다 (data URI 를 넘기지 않는다).
/// - 필터가 뺀 그림은 까닭별로 세어 ConversionNotes 로 결과 안내에 붙는다.
/// 모든 파일은 테스트마다 새 임시 폴더 안에서만 만들고 지운다. pandoc 이 없으면 그 테스트는 건너뛴다.
@Suite("pandoc 그림 넣기", .serialized)
@MainActor
struct PandocMediaTests {
    nonisolated static var pandocPath: String? {
        ["/opt/homebrew/bin/pandoc", "/usr/local/bin/pandoc"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated static var hasPandoc: Bool { pandocPath != nil }

    // MARK: - 도우미

    private func makeFolder(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private func image(_ source: String, alt: String) -> [String: Any] {
        ["t": "Image", "c": [["", [Any](), [Any]()] as [Any], [["t": "Str", "c": alt]], [source, ""]] as [Any]]
    }

    private func document(_ inlines: [Any], raw: String? = nil) throws -> Data {
        var blocks: [Any] = [["t": "Para", "c": inlines]]
        if let raw { blocks.append(["t": "RawBlock", "c": ["html", raw]]) }
        let object: [String: Any] = ["pandoc-api-version": [1, 23, 1], "meta": [String: Any](), "blocks": blocks]
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// AST 안의 모든 Image 대상 (순서대로)
    private func imageSources(_ value: Any) -> [String] {
        if let array = value as? [Any] { return array.flatMap(imageSources) }
        guard let object = value as? [String: Any] else { return [] }
        if object["t"] as? String == "Image", let content = object["c"] as? [Any], let target = content.last as? [Any],
           let source = target.first as? String {
            return [source]
        }
        return object.values.flatMap(imageSources)
    }

    /// AST 안의 날 HTML 글자들
    private func rawTexts(_ value: Any) -> [String] {
        if let array = value as? [Any] { return array.flatMap(rawTexts) }
        guard let object = value as? [String: Any] else { return [] }
        if ["RawBlock", "RawInline"].contains(object["t"] as? String), let content = object["c"] as? [Any], content.count == 2,
           let text = content[1] as? String {
            return [text]
        }
        return object.values.flatMap(rawTexts)
    }

    /// 날 HTML 의 (태그 이름, 속성 이름, 값)
    private func rawAttributes(_ html: String) -> [(tag: String, name: String, value: String)] {
        let tags = try! NSRegularExpression(pattern: #"<([A-Za-z][A-Za-z0-9:-]*)((?:[^>"']|"[^"]*"|'[^']*')*)>"#)
        let attributes = try! NSRegularExpression(pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*("[^"]*"|'[^']*'|[^\s"'=<>`]+)"#)
        let ns = html as NSString
        var found: [(String, String, String)] = []
        for tag in tags.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: tag.range(at: 1)).lowercased()
            let body = ns.substring(with: tag.range(at: 2)) as NSString
            for attribute in attributes.matches(in: body as String, range: NSRange(location: 0, length: body.length)) {
                var value = body.substring(with: attribute.range(at: 2))
                if let first = value.first, first == "\"" || first == "'" { value = String(value.dropFirst().dropLast()) }
                found.append((name, body.substring(with: attribute.range(at: 1)).lowercased(), value))
            }
        }
        return found
    }

    private func convert(
        _ pandoc: PandocBackend, input: URL, format: FileFormat, target: FileFormat, output: URL
    ) async throws {
        let base = input.deletingPathExtension().lastPathComponent
        let request = ConversionRequest(
            input: input, inputFormat: format, target: target, output: output, multipleOutputDirectory: nil,
            baseName: base, quality: 0.9, progress: { _ in }
        )
        #expect(try await pandoc.convert(request) == [output])
    }

    private func run(_ path: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// DOCX 가 macOS 의 DOCX 읽기기로 열리고, 그림은 word/media 에 한 번만 있고 document.xml 에 data URI 가 없다
    private func expectReadableDOCX(_ url: URL, picture: Data, text: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let reader = try ZipReader(url: url)
        let documentXML = try reader.data(for: "word/document.xml")
        let xml = String(decoding: documentXML, as: UTF8.self)
        #expect(!xml.contains("base64,"), "document.xml 에 data URI 가 들어 있음", sourceLocation: sourceLocation)
        #expect(!xml.contains("data:image"), sourceLocation: sourceLocation)
        #expect(documentXML.count < 100_000, "document.xml \(documentXML.count) 바이트", sourceLocation: sourceLocation)
        let media = try reader.entries.filter { $0.path.hasPrefix("word/media/") }.map { try reader.data(for: $0.path) }
        #expect(media.filter { $0 == picture }.count == 1, "word/media 에 큰 그림이 한 번 있어야 한다", sourceLocation: sourceLocation)
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        #expect(size < picture.count + 1_000_000, "결과 \(size) 바이트 (그림 \(picture.count))", sourceLocation: sourceLocation)
        // Toktok 의 DocumentPDFRenderer·TextutilBackend 와 같은 읽기기
        let attributed = try NSAttributedString(
            url: url, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil
        )
        #expect(attributed.string.contains(text), sourceLocation: sourceLocation)
        let info = try run("/usr/bin/textutil", ["-info", url.path])
        #expect(info.status == 0 && info.output.contains("Office Open XML"), "textutil -info: \(info.output)", sourceLocation: sourceLocation)
    }

    // MARK: - 거르기: mediabag 이름 (B-documents-1)

    /// mediabag 대상의 걸러진 AST 는 작업 폴더 안의 짧은 이름 말고는 어떤 로컬 경로도, data URI 도 가리키지 않는다
    @Test func mediaBagFilterLeavesOnlyWorkFolderNames() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let outer = directory.appending(path: "outer", directoryHint: .isDirectory)
        let input = try makeFolder(outer.appending(path: "a/b", directoryHint: .isDirectory))
        let images = try makeFolder(input.appending(path: "img", directoryHint: .isDirectory))
        try write("SAFETY-SECRET-TXT", to: outer.appending(path: "secret.txt"))
        try write("SAFETY-SECRET-PNG", to: outer.appending(path: "secret.png"))
        let ok = try SampleFiles.makePNG(in: images, name: "ok.png")
        let okData = try Data(contentsOf: ok)
        try write("memo", to: input.appending(path: "memo.txt"))
        let hidden = try makeFolder(input.appending(path: ".hidden", directoryHint: .isDirectory))
        try write("hidden", to: hidden.appending(path: "x.png"))
        try FileManager.default.createSymbolicLink(at: images.appending(path: "link.png"), withDestinationURL: outer.appending(path: "secret.png"))
        let inline = "data:image/png;base64," + okData.base64EncodedString()
        let json = try document([
            image("../../secret.png", alt: "s1"),
            image(outer.appending(path: "secret.png").path, alt: "s1 again"),
            image("img/ok.png", alt: "ok"),
            image("img/ok.png", alt: "ok again"),
            image("%69mg/ok.png", alt: "ok percent"),
            image("memo.txt", alt: "memo"),
            image(".hidden/x.png", alt: "hidden"),
            image("img/link.png", alt: "link"),
            image("missing.png", alt: "missing"),
            image("https://example.com/a.png", alt: "remote"),
            image(inline, alt: "inline"),
            image("file://" + outer.appending(path: "secret.txt").path, alt: "file url"),
        ], raw: """
        <img src="img/ok.png" srcset="img/ok.png 2x, https://example.com/b.png 3x"><video poster="../../secret.png" src="img/ok.png"></video>\
        <link rel="stylesheet" href="img/ok.png"><svg><image xlink:href="img/ok.png"/></svg><img src="https://example.com/c.png">\
        <a href="../../secret.txt">밖 링크</a>
        """)
        let output = try PandocResourceFilter.filter(
            json, baseDirectory: input, roots: [PandocResourceFilter.Root(directory: input, mediaOnly: true)],
            embedding: .mediaBag(folder: "embed")
        )
        let filtered = try JSONSerialization.jsonObject(with: output.json)
        let jsonText = String(decoding: output.json, as: UTF8.self)
        // 그림은 같은 파일이면 같은 이름 하나로, 문서 안 data URI 도 파일로
        #expect(imageSources(filtered) == ["embed/0001.png", "embed/0001.png", "embed/0001.png", "embed/0002.png"])
        #expect(output.media == [
            PandocResourceFilter.MediaFile(name: "embed/0001.png", mimeType: "image/png", contents: .file(ok)),
            PandocResourceFilter.MediaFile(name: "embed/0002.png", mimeType: "image/png", contents: .data(okData)),
        ])
        #expect(output.embedded == 2)
        #expect(!jsonText.contains("base64,"))
        #expect(!jsonText.contains("data:"))
        for marker in ["SAFETY-SECRET-TXT", "SAFETY-SECRET-PNG", "/etc/", outer.path] {
            #expect(!jsonText.contains(marker), "\(marker)")
        }
        // 날 HTML: 가져오는 속성은 모두 작업 폴더 안의 이름이고, 가리키기만 하는 로컬 속성도 남지 않는다 (<a> 링크는 문서 안 링크라 그대로)
        let raws = rawTexts(filtered)
        #expect(raws.count == 1)
        let attributes = rawAttributes(raws.joined())
        let fetching = attributes.filter { !($0.tag == "a" && $0.name == "href") && !["rel", "alt", "width"].contains($0.name) }
        #expect(fetching.map(\.value) == ["embed/0001.png", "embed/0001.png"], "\(fetching)")
        #expect(attributes.contains { $0.tag == "a" && $0.value == "../../secret.txt" })
        // 작업 폴더 기준으로 풀어도 그 안
        let work = URL(fileURLWithPath: "/work", isDirectory: true)
        for name in imageSources(filtered) + fetching.map(\.value) + output.media.map(\.name) {
            #expect(name.range(of: #"^embed/[0-9]{4}\.[a-z0-9]+$"#, options: .regularExpression) != nil, "\(name)")
            guard case .local(let url) = PandocResourceFilter.classify(name, baseDirectory: work) else {
                Issue.record("\(name) 가 로컬 이름이 아님")
                continue
            }
            #expect(url.path.hasPrefix("/work/embed/"))
        }
        // 빠진 그림은 까닭별로 한 번씩
        #expect(output.skipped == [.outsideFolder: 4, .format: 1, .unreadable: 1, .remote: 2], "\(output.skipped)")
        #expect(output.skippedNote == "그림 8개는 넣지 않았습니다 (입력 폴더 밖 4, 형식 1, 찾을 수 없음 1, 인터넷 주소 2)")
        // 지운 그림은 대체 텍스트만 남는다
        for alt in ["s1", "memo", "hidden", "link", "missing", "remote", "file url"] {
            #expect(jsonText.contains("\"\(alt)\""), "\(alt)")
        }
    }

    /// 크기 상한: 입력 폴더의 파일은 넘으면 빼고 알린다. 문서에서 꺼낸 그림은 빼지 않는다 (mediabag 은 상한 없음, data URI 는 실패로)
    @Test func containerPicturesAreNeverDroppedForSize() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = try makeFolder(directory.appending(path: "media", directoryHint: .isDirectory))
        let picture = try SampleFiles.makePNG(in: media, name: "image1.png")
        let local = try SampleFiles.makePNG(in: directory, name: "local.png")
        let tiny = PandocResourceFilter.Limits(perResourceBytes: 16, totalBytes: 16)
        let container = [PandocResourceFilter.Root(directory: media, mediaOnly: false)]
        let fromContainer = try document([image(picture.path, alt: "pic")])
        let bagged = try PandocResourceFilter.filter(
            fromContainer, baseDirectory: directory, roots: container, embedding: .mediaBag(folder: "embed"), limits: tiny
        )
        #expect(bagged.media.map(\.contents) == [.file(picture)])
        #expect(bagged.skipped.isEmpty && bagged.skippedNote == nil)
        #expect(throws: PandocResourceFilter.FilterError.self) {
            try PandocResourceFilter.filter(fromContainer, baseDirectory: directory, roots: container, embedding: .dataURI, limits: tiny)
        }
        let inputRoot = [PandocResourceFilter.Root(directory: directory, mediaOnly: true)]
        let fromInput = try document([image(local.lastPathComponent, alt: "local")])
        for embedding in [PandocResourceFilter.Embedding.dataURI, .mediaBag(folder: "embed")] {
            let limited = try PandocResourceFilter.filter(fromInput, baseDirectory: directory, roots: inputRoot, embedding: embedding, limits: tiny)
            #expect(imageSources(try JSONSerialization.jsonObject(with: limited.json)).isEmpty)
            #expect(limited.skippedNote == "그림 1개는 넣지 않았습니다 (크기 초과 1)")
        }
    }

    /// Lua 필터의 글자는 모두 이스케이프한다: 경로가 무엇이든 Lua 코드가 되지 않는다
    @Test func mediaBagLuaFilterEscapesEverything() {
        #expect(PandocResourceFilter.luaString("embed/0001.png") == "\"embed/0001.png\"")
        #expect(PandocResourceFilter.luaString("a\"b\\c]]\n한") == "\"a\\034b\\092c\\093\\093\\010\\237\\149\\156\"")
        let lua = PandocResourceFilter.mediaBagFilter([(path: "/tmp/x\"); os.exit(1) --/embed/0001.png", name: "embed/0001.png", mimeType: "image/png")])
        #expect(!lua.contains("x\""))
        #expect(lua.contains("pandoc.mediabag.insert(f[2], f[3], contents)"))
        #expect(PandocResourceFilter.mediaExtension(original: "PNG", mimeType: "image/png") == "png")
        #expect(PandocResourceFilter.mediaExtension(original: "p\"ng", mimeType: "image/jpeg") == "jpeg")
        #expect(PandocResourceFilter.mediaExtension(original: "", mimeType: "application/x-unknown-toktok") == "bin")
        #expect(PandocResourceFilter.decodeDataURI("data:image/gif;base64,R0lG")?.mimeType == "image/gif")
        #expect(PandocResourceFilter.decodeDataURI("data:,hello%20world")?.data == Data("hello world".utf8))
        #expect(PandocResourceFilter.decodeDataURI("data:image/png;base64,") == nil)
    }

    // MARK: - 실제 pandoc (B-documents-1)

    /// 8MB 넘는 그림이 든 Markdown·ODT → DOCX: macOS DOCX 읽기기로 열리고 document.xml 에 base64 가 없다
    @Test(.enabled(if: PandocMediaTests.hasPandoc, "pandoc 이 없어 건너뜀 (brew install pandoc)"), .timeLimit(.minutes(5)))
    func largePictureDOCXOpensWithAppleReader() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = TestSupport.makeDefaults("pandoc-media")
        defer { defaults.cleanup() }
        let pandoc = PandocBackend(settings: DragWheelSettings(defaults: defaults.defaults))
        let input = try makeFolder(directory.appending(path: "in", directoryHint: .isDirectory))
        let images = try makeFolder(input.appending(path: "img", directoryHint: .isDirectory))
        let big = try SampleFiles.makeNoisePNG(in: images, name: "big.png")
        let bigData = try Data(contentsOf: big)
        #expect(bigData.count > 8 << 20, "그림 \(bigData.count) 바이트")
        try SampleFiles.makePNG(in: images, name: "small.png")
        let markdown = input.appending(path: "notes.md")
        try write("# 큰 그림\n\n앞 글.\n\n![big pic](img/big.png)\n\n![small pic](img/small.png)\n\n![again](img/big.png)\n", to: markdown)
        let out = try makeFolder(directory.appending(path: "out", directoryHint: .isDirectory))
        let fromMarkdown = out.appending(path: "notes.docx")
        try await convert(pandoc, input: markdown, format: .markdown, target: .docx, output: fromMarkdown)
        try expectReadableDOCX(fromMarkdown, picture: bigData, text: "앞 글.")

        // ODT 안의 그림 (--extract-media 로 꺼낸 그림 폴더 경로)
        let odt = directory.appending(path: "notes.odt")
        let make = directory.appending(path: "make.md")
        try write("# 큰 그림\n\n앞 글.\n\n![big pic](\(big.path))\n", to: make)
        try SampleFiles.run(try #require(Self.pandocPath), ["-o", odt.path, make.path])
        let fromODT = out.appending(path: "notes-odt.docx")
        try await convert(pandoc, input: odt, format: .odt, target: .docx, output: fromODT)
        try expectReadableDOCX(fromODT, picture: bigData, text: "앞 글.")
        // 같은 경로의 EPUB·ODT·RTF 도 그림을 그대로 담는다 (mediabag)
        for target in [FileFormat.odt, .epub, .rtf] {
            let output = out.appending(path: "notes.\(target.preferredExtension)")
            try await convert(pandoc, input: markdown, format: .markdown, target: target, output: output)
            if target == .rtf {
                #expect(try String(contentsOf: output, encoding: .utf8).contains("pngblip"))
            } else {
                let reader = try ZipReader(url: output)
                let pictures = try reader.entries.filter { !$0.isDirectory }.map { try reader.data(for: $0.path) }
                #expect(pictures.contains(bigData), "\(target)")
                let text = try reader.entries.filter { $0.path.hasSuffix(".xml") || $0.path.hasSuffix(".xhtml") }
                    .map { String(decoding: try reader.data(for: $0.path), as: UTF8.self) }.joined()
                #expect(!text.contains("base64,"), "\(target)")
            }
        }
    }

    /// 문서(DOCX) 안에 원래 있던 10MB 그림은 크기로 빼지 않는다
    @Test(.enabled(if: PandocMediaTests.hasPandoc, "pandoc 이 없어 건너뜀 (brew install pandoc)"), .timeLimit(.minutes(5)))
    func containerPictureOverTenMegabytesIsKept() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = TestSupport.makeDefaults("pandoc-media")
        defer { defaults.cleanup() }
        let pandoc = PandocBackend(settings: DragWheelSettings(defaults: defaults.defaults))
        let big = try SampleFiles.makeNoisePNG(in: directory, name: "photo.png", width: 2000, height: 1800)
        let bigData = try Data(contentsOf: big)
        #expect(bigData.count > 10 << 20, "그림 \(bigData.count) 바이트")
        let make = directory.appending(path: "make.md")
        try write("사진 보고서\n\n![photo](\(big.path))\n", to: make)
        let docx = directory.appending(path: "report.docx")
        try SampleFiles.run(try #require(Self.pandocPath), ["-o", docx.path, make.path])
        for target in [FileFormat.odt, .epub] {
            let output = directory.appending(path: "report-out.\(target.preferredExtension)")
            try await convert(pandoc, input: docx, format: .docx, target: target, output: output)
            let reader = try ZipReader(url: output)
            #expect(try reader.entries.filter { !$0.isDirectory }.contains { try reader.data(for: $0.path) == bigData }, "\(target)")
        }
    }

    // MARK: - 빠진 그림 안내 (B-documents-2)

    /// 입력 폴더 밖·형식이 다른 그림은 빠지고, 실행의 progress.notes 에 안내가 남는다 (HUD 완료 문구에 붙는다)
    @Test(.enabled(if: PandocMediaTests.hasPandoc, "pandoc 이 없어 건너뜀 (brew install pandoc)"), .timeLimit(.minutes(5)))
    func skippedPicturesAreReportedInProgressNotes() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = TestSupport.makeDefaults("pandoc-media")
        defer { defaults.cleanup() }
        let settings = DragWheelSettings(defaults: defaults.defaults)
        let converters = ConverterRegistry(settings: settings, backends: [PandocBackend(settings: settings)])
        // mkdocs 처럼 docs/guide/intro.md 가 ../img/fig.png 를 가리킨다
        let docs = try makeFolder(directory.appending(path: "docs", directoryHint: .isDirectory))
        let guide = try makeFolder(docs.appending(path: "guide", directoryHint: .isDirectory))
        let shared = try makeFolder(docs.appending(path: "img", directoryHint: .isDirectory))
        try SampleFiles.makePNG(in: shared, name: "fig.png")
        let local = try SampleFiles.makePNG(in: guide, name: "local.png")
        try SampleFiles.makePDF(in: guide, name: "chart.pdf", pages: 1)
        let intro = guide.appending(path: "intro.md")
        try write("# 안내\n\n![Figure 1](../img/fig.png)\n\n![Local](local.png)\n\n![Chart](chart.pdf)\n", to: intro)
        let action = FormatConvertAction(target: .docx, converters: converters, settings: settings)
        #expect(action.canHandle([intro]))
        let progress = ConversionProgress()
        let outputs = try await action.perform([intro], progress: progress)
        #expect(outputs.map(\.lastPathComponent) == ["intro.docx"])
        #expect(progress.notes == ["그림 2개는 넣지 않았습니다 (입력 폴더 밖 1, 형식 1)"])
        // 입력 폴더 안의 그림은 들어간다
        let reader = try ZipReader(url: outputs[0])
        let localData = try Data(contentsOf: local)
        #expect(try reader.entries.filter { $0.path.hasPrefix("word/media/") }.map { try reader.data(for: $0.path) } == [localData])
        // 빠진 그림이 없으면 안내도 없다
        let clean = guide.appending(path: "clean.md")
        try write("# 깨끗\n\n![Local](local.png)\n", to: clean)
        let cleanProgress = ConversionProgress()
        _ = try await action.perform([clean], progress: cleanProgress)
        #expect(cleanProgress.notes.isEmpty)
    }
}
