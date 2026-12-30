import AppKit
import Foundation
import PDFKit
import Testing
import ToktokCore
@testable import Toktok

/// 한글 문서 변환. 대부분은 rhwp 자리에 스크립트를 두고 본다 (rhwp 가 없어도 돈다).
/// 진짜 rhwp 로 하는 시험은 깔려 있거나 `TEST_RUNNER_TOKTOK_RHWP=<실행 파일>` 을 주면 돈다.
@Suite("rhwp 로 한글 문서 바꾸기")
struct RhwpConversionTests: PictureDocumentTesting {
    private static let missing: Comment = "rhwp 가 없어 건너뜀 (github.com/edwardkim/rhwp/releases)"
    nonisolated static var rhwp: String? {
        ([ProcessInfo.processInfo.environment["TOKTOK_RHWP"]].compactMap { $0 } + ["/opt/homebrew/bin/rhwp", "/usr/local/bin/rhwp"])
            .first(where: ConverterBackendTests.installed)
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    /// 받은 인자를 `명령 입력 …` 그대로 받는 가짜 rhwp. 웹 문서로 바꿀 때는 `export-doclang`, `export-text`, `dump` 로 세 번 불린다.
    private func stub(_ script: String, in directory: URL) throws -> String {
        let url = directory.appending(path: "가짜 rhwp")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func convert(
        _ input: URL, to target: FileFormat, using tool: String, keepsPictures: Bool = true
    ) async throws -> (output: URL, notes: [String]) {
        let suite = TestSupport.makeDefaults("rhwp")
        defer { suite.cleanup() }
        let settings = DragWheelSettings(defaults: suite.defaults)
        settings.setToolPath(tool, for: .rhwp)
        let output = input.deletingLastPathComponent().appending(path: "결과-\(UUID().uuidString).\(target.preferredExtension)")
        let format = try #require(FileFormat(typeIdentifier: nil, fileName: input.lastPathComponent)), notes = ConversionNotes()
        let request = ConversionRequest(
            input: input, inputFormat: format, target: target, output: output, multipleOutputDirectory: nil,
            baseName: "공문", quality: 0.9, progress: { _ in }, keepsPictures: keepsPictures
        )
        #expect(try await ConversionNotes.$current.withValue(notes) { try await RhwpBackend(settings: settings).convert(request) } == [output])
        return (output, notes.all)
    }

    private func document(in directory: URL) throws -> URL {
        let url = directory.appending(path: "공문 #1.hwp")
        try Data("한글 문서".utf8).write(to: url)
        return url
    }

    // MARK: - 가짜 rhwp

    @Test func theResultIsMovedIntoPlace() async throws {
        try await withFolder { directory in
            let tool = try stub("[ \"$1 $3\" = 'export-pdf -o' ] && cat \"$2\" > \"$4\"", in: directory)
            let result = try await convert(try document(in: directory), to: .pdf, using: tool)
            #expect(try String(contentsOf: result.output, encoding: .utf8) == "한글 문서")
            #expect(result.notes.isEmpty)
        }
    }

    /// rhwp 는 작업 폴더에만 쓰고, 고른 문서만 읽고, 인터넷에 나가지 못한다 (없는 글꼴을 서버에서 받으려 한다)
    @Test func theToolIsShutIn() async throws {
        try await withFolder { directory in
            let server = try await LoopbackServer(response: Data())
            defer { server.stop() }
            let neighbor = directory.appending(path: "옆.txt"), planted = directory.appending(path: "심은 파일")
            try Data("비밀".utf8).write(to: neighbor)
            let tool = try stub("""
            cat "\(neighbor.path)" > "$4" 2>/dev/null; touch "\(planted.path)" 2>/dev/null; curl -s -m 2 "\(server.address)" >> "$4"; echo 끝 >> "$4"
            """, in: directory)
            let result = try await convert(try document(in: directory), to: .pdf, using: tool)
            #expect(try String(contentsOf: result.output, encoding: .utf8) == "끝\n")
            #expect(!FileManager.default.fileExists(atPath: planted.path))
            #expect(try await server.settledRequestCount() == 0)
        }
    }

    @Test func theStructureBecomesAWebPage() async throws {
        try await withFolder { directory in
            let png = try image([[.red]]).base64EncodedString()
            let tiff = try image([[.blue]], type: .tiff).base64EncodedString()
            let tool = try stub("""
            case "$1" in
            export-doclang)
            mkdir "$6"; echo \(png) | base64 -D > "$6/a.png"; echo \(tiff) | base64 -D > "$6/b.tiff"; echo x > "$6/c.wmf"
            cat > "$4" <<END
            <doclang version="0.6"><heading level="1">제목</heading><list class="ordered"><ldiv/><text>(목적)</text><ldiv/><text>번호 모름</text></list>\
            <picture><src uri="$6/a.png"/></picture><text>숨은 설명의 글</text>\
            <picture><src uri="$6/b.tiff"/></picture><picture><src uri="$6/c.wmf"/></picture><picture><src uri="$2"/></picture></doclang>
            END
            ;;
            export-text) printf '%s' '{"pages":[{"text":"1. 제목\\n제1조(목적)\\n그림 1 매출"}]}' ;;
            dump) printf '  텍스트: "[0] 그림: "\\n  [0] 그림: bin_id=1\\n  [0]       ctrl[0] 그림: bin_id=2\\n    child[0]     [그림] bin_data_id=1\\n  [1] 그림: \\n  [2] 그림: \\n' ;;
            esac
            """, in: directory)
            let input = try document(in: directory)
            let page = try await convert(input, to: .html, using: tool)
            let html = try String(contentsOf: page.output, encoding: .utf8)
            #expect(html.contains("<title>공문</title>") && html.contains("<h1>1. 제목</h1>\n<p>제1조(목적)</p>\n<p>번호 모름</p>"))
            #expect(html.components(separatedBy: "data:image/png;base64,").count == 3)
            #expect(page.notes == [
                "공문: 그림 2개를 넣지 못했습니다", "공문: 차트나 묶은 그림 같은 개체 1개를 넣지 못했습니다", "공문: 자동 번호 1개를 옮기지 못했습니다", "공문: 그림 설명 같은 글 1줄을 옮기지 못했습니다",
                "공문: 한글에서 보이지 않는 글(숨은 설명 등)이 본문에 들어갔을 수 있습니다. 보내기 전에 확인하세요",
            ])
            // 뒤따르는 변환이 글만 옮기면 그림을 만들지 않고 알린다
            let text = try await convert(input, to: .html, using: tool, keepsPictures: false)
            #expect(try !String(contentsOf: text.output, encoding: .utf8).contains("data:"))
            #expect(text.notes.first == "공문: 그림 5개는 넣지 못했습니다 (이 변환은 글만 옮깁니다)")
        }
    }

    /// DocLang 으로 옮기지 못하는 것과 숨은 설명은 `dump` 에만 적힌다
    @Test func thingsLeftOutOfThePageAreReported() async throws {
        try await withFolder { directory in
            let input = try document(in: directory)
            for (dump, notes) in [
                ("  [0]   [OLE] bin_data_id=60007 extent=7200x7200", ["공문: 차트나 묶은 그림 같은 개체 1개를 넣지 못했습니다"]),
                ("  [0]       ctrl[0] OLE: tac=true\n  [1]       ctrl[0] 묶음: tac=true", ["공문: 차트나 묶은 그림 같은 개체 2개를 넣지 못했습니다"]),
                ("  [0]   [묶음] children=1\n    child[0]     [그림] bin_data_id=2", ["공문: 차트나 묶은 그림 같은 개체 1개를 넣지 못했습니다"]),
                ("  [0] 숨은설명", ["공문: 한글에서 보이지 않는 글(숨은 설명 등)이 본문에 들어갔을 수 있습니다. 보내기 전에 확인하세요"]),
                ("  텍스트: \"[OLE] 숨은설명 묶음\"", []),
            ] {
                let tool = try stub("case \"$1\" in export-doclang) echo '<doclang><text>본문</text></doclang>' > \"$4\";; export-text) exit 1;; dump) printf '%s\\n' '\(dump)';; esac", in: directory)
                #expect(try await convert(input, to: .html, using: tool).notes == notes, "\(dump)")
            }
        }
    }

    /// 칸이 차례로 적혀 있지 않으면 어느 칸의 그림인지 모른다. 틀린 칸에 넣지 않고 알린다.
    @Test func picturesAreNotPutInTheWrongCell() async throws {
        try await withFolder { directory in
            let png = try image([[.red]]).base64EncodedString()
            // 안쪽 표의 칸은 더 들여 적는다: 바깥 칸과 번호가 이어져도 순서를 견주지 않는다
            let nested = "  [1]       셀[0] r=0,c=0 rs=1\\n  [1]       셀[1] r=1,c=0 rs=1\\n"
            let dumps = [
                "  [0]   셀[0] r=0,c=0 rs=1\\n  [0]   셀[1] r=0,c=1 rs=1\\n",
                "  [0]   셀[0] r=0,c=0 rs=1\\n  [0]   셀[1] r=0,c=1 rs=1\\n\(nested)  [0]   셀[2] r=1,c=0 rs=1\\n",
                "  [0]   셀[0] r=0,c=1 rs=1\\n  [0]   셀[1] r=0,c=0 rs=1\\n",
            ]
            for (index, dump) in dumps.enumerated() {
                let tool = try stub("""
                case "$1" in
                export-doclang) mkdir "$6"; echo \(png) | base64 -D | tee "$6/cell-0.png" > "$6/cell-1.png"
                echo '<doclang><table><fcel/><picture><src uri="cell-0-0.png"/></picture><fcel/><picture><src uri="cell-0-1.png"/></picture><nl/></table></doclang>' > "$4" ;;
                export-text) exit 1 ;;
                dump) printf '\(dump)' ;;
                esac
                """, in: directory)
                let page = try await convert(try document(in: directory), to: .html, using: tool)
                #expect(try String(contentsOf: page.output, encoding: .utf8).components(separatedBy: "data:image/").count == (index < 2 ? 3 : 1), "\(index)")
                #expect(page.notes == (index < 2 ? [] : ["공문: 그림 2개를 넣지 못했습니다"]))
            }
        }
    }

    /// 쪽에 그린 글을 얻지 못해도 글의 짜임은 옮긴다
    @Test func extraInformationIsOptional() async throws {
        try await withFolder { directory in
            let tool = try stub("[ \"$1\" = export-doclang ] || exit 1\necho '<doclang><text>본문</text></doclang>' > \"$4\"", in: directory)
            let page = try await convert(try document(in: directory), to: .html, using: tool)
            #expect(try String(contentsOf: page.output, encoding: .utf8).contains("<p>본문</p>") && page.notes.isEmpty)
        }
    }

    /// rhwp 0.9.3 은 표 칸 안의 그림에 XML 과 다른 파일 이름을 쓴다
    @Test func picturesInCellsAreMatchedByOrder() async throws {
        try await withFolder { directory in
            let files = ["section-0-block-2.png", "section-0-block-10.png", "section-0-block-8-cell-1-block-0.png", "section-0-block-8-cell-1-block-0-cell-0-block-0.png"]
            for name in files { try Data().write(to: directory.appending(path: name)) }
            let addresses = ["x/section-0-block-2.png", "x/section-0-block-8-cell-0-1-block-0.png", "x/section-0-block-8-cell-0-1-block-0-cell-0-0-block-0.png", "x/section-0-block-10.png"]
            let pairs = RhwpPage.pictureFiles(for: addresses, in: directory).mapValues(\.lastPathComponent)
            #expect(addresses.map { pairs[$0] } == [files[0], files[2], files[3], files[1]])
            // 수가 다르면 이름이 같은 것만
            let known = RhwpPage.pictureFiles(for: Array(addresses.dropLast()), in: directory)
            #expect(known.keys.sorted() == [addresses[0]])
        }
    }

    @Test func enormousDocumentsAreRefused() async throws {
        try await withFolder { directory in
            let tool = try stub("dd if=/dev/zero of=\"$4\" bs=1048576 count=0 seek=60 2>/dev/null", in: directory)
            let error = await #expect(throws: ActionError.self) { try await convert(try document(in: directory), to: .html, using: tool) }
            #expect(error?.localizedDescription.contains("너무 커서") == true)
        }
    }

    @Test func differencesAfterSavingAreReported() async throws {
        try await withFolder { directory in
            let tool = try stub("[ \"$1 $4\" = 'export-hwpx --verify' ] && cat \"$2\" > \"$3\"; exit 3", in: directory)
            let result = try await convert(try document(in: directory), to: .hwpx, using: tool)
            #expect(result.notes == ["공문: 옮긴 문서가 원본과 조금 다릅니다. 한글에서 확인하세요"])
        }
    }

    /// rhwp 는 구역이나 개체를 잃어도 경고만 적고 성공으로 끝난다
    @Test func lostContentIsNotCalledASuccess() async throws {
        try await withFolder { directory in
            let input = try document(in: directory)
            let result = "case \"$1\" in export-pdf|export-doclang) out=\"$4\";; *) out=\"$3\";; esac; echo '<doclang/>' > \"$out\""
            for warning in ["Contents/section1.xml 파싱 실패: XML", "Section1 읽기 실패"] {
                let tool = try stub("\(result); echo '경고: \(warning)' >&2", in: directory)
                for target in [FileFormat.pdf, .hwpx, .html] {
                    let error = await #expect(throws: ActionError.self) { try await convert(input, to: target, using: tool) }
                    #expect(error?.localizedDescription.contains("일부를 읽지 못했습니다") == true, "\(target)")
                }
            }
            for (warning, isLoss) in [
                ("경고: 차트 1개는 HWP5 로 옮기지 못해 빈 개체로 남깁니다", true), ("경고: BinData image1 로드 실패", true),
                ("[hwpx] 경고: 인식할 수 없는 컨트롤(ctrl_id=0x1)을 HWPX로 저장할 수 없어 드롭됩니다", true),
                ("경고: PDF 변환 중 하위 SVG 그림을 파싱하지 못해 건너뜁니다", true),
                ("경고: Contents/section0.xml masterPage 참조 파싱 실패", false), ("웹폰트를 준비하지 못한 글꼴: 함초롬바탕", false),
            ] {
                let done = try await convert(input, to: .hwpx, using: try stub("\(result); echo '\(warning)' >&2", in: directory))
                #expect(done.notes == (isLoss ? ["공문: 차트나 그림 같은 개체 일부를 옮기지 못했습니다"] : []), "\(warning)")
            }
        }
    }

    @Test func lockedAndBrokenDocumentsSayWhy() async throws {
        try await withFolder { directory in
            let input = try document(in: directory)
            for (message, expected) in [
                ("비밀번호가 필요한 암호 문서입니다", "비밀번호가 걸린 한글 문서입니다"), ("encrypted HWP documents are not supported", "비밀번호가 걸린 한글 문서입니다"),
                ("배포용으로 저장한 HWPX입니다", "배포용으로 저장한 한글 문서"), ("지원하지 않는 포맷입니다", "rhwp 실패: 오류: 지원하지 않는 포맷입니다"),
            ] {
                let tool = try stub("echo '오류: \(message)' >&2; exit 1", in: directory)
                for target in [FileFormat.pdf, .html] {
                    let error = await #expect(throws: ActionError.self) { try await convert(input, to: target, using: tool) }
                    #expect(error?.localizedDescription.contains(expected) == true, "\(message)")
                }
            }
            // 성공했다면서 결과가 없을 때
            await #expect(throws: ActionError.self) { try await convert(input, to: .pdf, using: try stub("exit 0", in: directory)) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)
        }
    }

    // MARK: - 진짜 rhwp

    /// rhwp 로 만든 한글 문서
    private func sample(in directory: URL, tool: String) throws -> URL {
        let specification = directory.appending(path: "견본.json"), url = directory.appending(path: "견본.hwpx")
        try Data("""
        {"version":"1","title":"주간 회의록","blocks":[{"type":"heading","level":1,"text":"정한 일"},{"type":"paragraph","text":"가나다라마바사 <문단> & 끝"},\
        {"type":"table","rows":[["이름","금액"],["김철수","10,000"]]}]}
        """.utf8).write(to: specification)
        try SampleFiles.run(tool, ["scaffold", specification.path, "-o", url.path])
        return url
    }

    @Test(.enabled(if: RhwpConversionTests.rhwp != nil, missing))
    func hangulDocumentsAreConverted() async throws {
        let tool = try #require(Self.rhwp)
        try await withFolder { directory in
            let hwpx = try sample(in: directory, tool: tool)
            let hwp = try await convert(hwpx, to: .hwp, using: tool)
            let back = try await convert(hwp.output, to: .hwpx, using: tool)
            #expect(hwp.notes.isEmpty && back.notes.isEmpty)
            for input in [hwpx, hwp.output, back.output] {
                let pdf = try await convert(input, to: .pdf, using: tool)
                let document = try #require(PDFDocument(url: pdf.output))
                #expect(document.pageCount == 1)
                for text in ["주간 회의록", "정한 일", "가나다라마바사", "10,000"] { #expect(document.string?.contains(text) == true, "\(text)") }
                let html = try String(contentsOf: try await convert(input, to: .html, using: tool).output, encoding: .utf8)
                #expect(html.contains("가나다라마바사 &lt;문단&gt; &amp; 끝") && html.contains("<td>김철수</td><td>10,000</td>"))
                #expect(html.contains("1. <strong>정한 일"), "제목의 자동 번호")
            }
        }
    }

    /// 파일 이름을 짝짓는 규칙과 `dump` 의 모양은 rhwp 판이 바뀌면 달라질 수 있다
    @Test(.enabled(if: RhwpConversionTests.rhwp != nil, missing))
    func picturesInTheBodyAndInCellsAreKept() async throws {
        let tool = try #require(Self.rhwp)
        try await withFolder { directory in
            let picture = directory.appending(path: "그림.png"), hwpx = try sample(in: directory, tool: tool)
            try image([[.red]]).write(to: picture)
            let first = directory.appending(path: "1.hwpx"), second = directory.appending(path: "2.hwpx")
            try SampleFiles.run(tool, ["edit", "insert-picture", hwpx.path, "--image", picture.path, "--table", "0", "--row", "1", "--col", "1", "-o", first.path])
            try SampleFiles.run(tool, ["edit", "insert-picture", first.path, "--image", picture.path, "--section", "0", "--para", "1", "-o", second.path])
            let page = try await convert(second, to: .html, using: tool)
            let html = try String(contentsOf: page.output, encoding: .utf8)
            #expect(html.components(separatedBy: "data:image/").count == 3 && page.notes.isEmpty, "\(page.notes)")
            #expect(html.contains(/<td>[^<]*<p><img src="data:image\/|<td>[^<]*<br><img|<td><img/))
        }
    }

    @Test(.enabled(if: RhwpConversionTests.rhwp != nil, missing))
    func otherFormatsFollowTheWebPage() async throws {
        let tool = try #require(Self.rhwp)
        try await withFolder { directory in
            let input = try sample(in: directory, tool: tool)
            let suite = TestSupport.makeDefaults("rhwp-routes")
            defer { suite.cleanup() }
            let settings = DragWheelSettings(defaults: suite.defaults)
            settings.setToolPath(tool, for: .rhwp)
            let converters = ConverterRegistry(settings: settings)
            for target in [FileFormat.docx, .markdown, .txt, .rtf, .odt, .epub] {
                let action = FormatConvertAction(target: target, converters: converters, settings: settings)
                let output = try #require(try await action.perform([input], progress: ConversionProgress()).first)
                #expect(output.lastPathComponent == "견본.\(target.preferredExtension)")
                if target == .markdown || target == .txt { #expect(try String(contentsOf: output, encoding: .utf8).contains("김철수")) }
                if target == .docx { #expect(try DocumentPDFRenderer.load(output, pictures: nil).text.string.contains("김철수")) }
            }
        }
    }

    @Test(.enabled(if: RhwpConversionTests.rhwp != nil, missing))
    func filesThatAreNotHangulDocumentsAreErrors() async throws {
        let tool = try #require(Self.rhwp)
        try await withFolder { directory in
            let input = try document(in: directory)
            for target in [FileFormat.pdf, .html, .hwpx] {
                await #expect(throws: ActionError.self) { try await convert(input, to: target, using: tool) }
            }
        }
    }
}
