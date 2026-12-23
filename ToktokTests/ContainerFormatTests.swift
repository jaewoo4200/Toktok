import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Toktok

/// 내장 컨테이너 형식 (ZIP·XLSX·PPTX·EPUB 읽기/쓰기). 파일은 테스트마다 새 임시 폴더 안에서만 만들고 지운다.
@Suite("컨테이너 형식", .serialized)
struct ContainerFormatTests {
    // MARK: - 도우미

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private func makeDirectory() throws -> URL {
        try TestSupport.makeTemporaryDirectory()
    }

    private func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 명령 실행 → (종료 코드, 표준 출력 + 오류)
    private func runTool(_ path: String, _ arguments: [String], in directory: URL? = nil) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }

    private func randomData(_ count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { buffer in
            let words = buffer.bindMemory(to: UInt64.self)
            for index in words.indices { words[index] = UInt64.random(in: .min ... .max) }
            for index in (words.count * 8)..<count { buffer[index] = UInt8.random(in: 0...255) }
        }
        return data
    }

    private func text(_ zip: ZipReader, _ path: String) throws -> String {
        String(decoding: try zip.data(for: path), as: UTF8.self)
    }

    private func isWellFormedXML(_ data: Data) -> Bool {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        return parser.parse()
    }

    private func imageData(width: Int, height: Int, type: UTType) throws -> Data {
        let image = try SampleFiles.gradientImage(width: width, height: height)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw Failure(description: "\(type.identifier) 로 쓸 수 없다")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure(description: "이미지 저장 실패") }
        return data as Data
    }

    private func u16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset]) | UInt16(data[data.startIndex + offset + 1]) << 8
    }

    private func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(u16(data, offset)) | UInt32(u16(data, offset + 2)) << 16
    }

    // MARK: - ZIP

    @Test func zipRoundTripKeepsOrderAndContents() throws {
        let text = Data(String(repeating: "톡톡 hello zip ", count: 2_000).utf8)
        let random = randomData(1 << 20)
        let korean = Data("안녕하세요".utf8)
        var writer = ZipWriter()
        writer.addFile("mimetype", data: Data("application/epub+zip".utf8), compress: false)
        writer.addFile("docs/readme.txt", data: text)
        writer.addFile("폴더/한글 이름.txt", data: korean)
        writer.addFile("empty.txt", data: Data())
        writer.addFile("dir/", data: Data())
        writer.addFile("random.bin", data: random)
        let archive = try writer.archiveData()

        let reader = try ZipReader(data: archive)
        #expect(reader.entries.map(\.path) == ["mimetype", "docs/readme.txt", "폴더/한글 이름.txt", "empty.txt", "dir/", "random.bin"])
        #expect(try reader.data(for: "mimetype") == Data("application/epub+zip".utf8))
        #expect(try reader.data(for: "docs/readme.txt") == text)
        #expect(try reader.data(for: "폴더/한글 이름.txt") == korean)
        #expect(try reader.data(for: "empty.txt") == Data())
        #expect(try reader.data(for: "random.bin") == random)

        func entry(_ path: String) -> ZipReader.Entry? { reader.entries.first { $0.path == path } }
        #expect(entry("mimetype")?.compressedSize == 20)
        #expect((entry("docs/readme.txt")?.compressedSize ?? .max) < text.count / 10, "반복 글자는 deflate 로 줄어야 한다")
        #expect(entry("random.bin")?.compressedSize == random.count, "줄지 않는 데이터는 저장")
        #expect(entry("dir/")?.isDirectory == true)
        #expect(entry("empty.txt")?.isDirectory == false)
        #expect(entry("empty.txt")?.uncompressedSize == 0)

        // 대소문자 무시 찾기 (OOXML), 앞쪽 "/" 무시
        #expect(reader.contains("DOCS/README.TXT"))
        #expect(try reader.data(for: "/Docs/ReadMe.txt") == text)
        #expect(!reader.contains("missing.txt"))
        #expect(throws: ContainerFormatError.missingEntry("missing.txt")) { try reader.data(for: "missing.txt") }

        // 앞에 다른 데이터가 붙은 ZIP, startIndex 가 0 이 아닌 Data 조각
        let prefixed = try ZipReader(data: Data(repeating: 0x41, count: 100) + archive)
        #expect(try prefixed.data(for: "폴더/한글 이름.txt") == korean)
        let slice = (Data(count: 7) + archive)[7...]
        #expect(try ZipReader(data: slice).data(for: "docs/readme.txt") == text)
    }

    @Test func zipWriterFlagsAndReplacement() throws {
        func flags(_ name: String) throws -> UInt16 {
            var writer = ZipWriter()
            writer.addFile(name, data: Data("x".utf8))
            return u16(try writer.archiveData(), 6)
        }
        #expect(try flags("plain.txt") & 0x0800 == 0)
        #expect(try flags("한글.txt") & 0x0800 != 0)

        // 같은 경로는 자리를 지키며 바뀐다, 앞쪽 "/" 는 떼고 빈 경로는 무시
        var writer = ZipWriter()
        writer.addFile("/a.txt", data: Data("1".utf8))
        writer.addFile("b.txt", data: Data("b".utf8))
        writer.addFile("a.txt", data: Data("2".utf8))
        writer.addFile("", data: Data("?".utf8))
        let reader = try ZipReader(data: try writer.archiveData())
        #expect(reader.entries.map(\.path) == ["a.txt", "b.txt"])
        #expect(try reader.data(for: "a.txt") == Data("2".utf8))

        // 빈 ZIP 도 올바르다
        #expect(try ZipReader(data: try ZipWriter().archiveData()).entries.isEmpty)
    }

    @Test func zipDetectsCorruption() throws {
        var writer = ZipWriter()
        writer.addFile("note.txt", data: Data("hello, toktok".utf8), compress: false)
        let archive = try writer.archiveData()

        // 저장된 내용 첫 바이트(로컬 헤더 30 + 이름 8)를 바꾸면 CRC 불일치
        var flipped = archive
        flipped[30 + 8] ^= 0xFF
        #expect(throws: ContainerFormatError.checksumMismatch("note.txt")) { try ZipReader(data: flipped).data(for: "note.txt") }

        // deflate 항목을 망가뜨리면 풀리지 않거나 CRC 가 틀린다
        var deflating = ZipWriter()
        deflating.addFile("big.txt", data: Data(String(repeating: "abcdefgh", count: 1_000).utf8))
        var broken = try deflating.archiveData()
        #expect(u16(broken, 8) == 8)
        for offset in 0..<8 { broken[30 + 7 + 4 + offset] ^= 0x5A }
        #expect(throws: ContainerFormatError.self) { try ZipReader(data: broken).data(for: "big.txt") }

        // 중앙 디렉터리의 암호 비트
        var encrypted = archive
        let centralOffset = Int(u32(encrypted, encrypted.count - 6))
        encrypted[centralOffset + 8] |= 0x01
        #expect(throws: ContainerFormatError.encryptedEntry("note.txt")) { try ZipReader(data: encrypted).data(for: "note.txt") }

        // 잘림·쓰레기
        #expect(throws: ContainerFormatError.corruptArchive) { try ZipReader(data: Data("not a zip at all, sorry".utf8)) }
        #expect(throws: ContainerFormatError.corruptArchive) { try ZipReader(data: archive.prefix(archive.count - 5)) }
        #expect(throws: ContainerFormatError.corruptArchive) { try ZipReader(data: Data()) }
    }

    @Test func systemToolsAcceptZipWriterOutput() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let random = randomData(64 * 1024)
        var writer = ZipWriter()
        writer.addFile("mimetype", data: Data("application/epub+zip".utf8), compress: false)
        writer.addFile("폴더/", data: Data())
        writer.addFile("폴더/한글 이름.txt", data: Data("안녕하세요\n".utf8))
        writer.addFile("text.txt", data: Data(String(repeating: "line of text\n", count: 500).utf8))
        writer.addFile("empty.txt", data: Data())
        writer.addFile("random.bin", data: random)
        let url = directory.appending(path: "out.zip")
        try writer.write(to: url)

        let test = try runTool("/usr/bin/unzip", ["-t", url.path])
        #expect(test.status == 0, "unzip -t: \(test.output)")
        #expect(test.output.contains("No errors detected"))

        let extracted = directory.appending(path: "extracted", directoryHint: .isDirectory)
        let ditto = try runTool("/usr/bin/ditto", ["-x", "-k", url.path, extracted.path])
        #expect(ditto.status == 0, "ditto: \(ditto.output)")
        #expect(try Data(contentsOf: extracted.appending(path: "폴더/한글 이름.txt")) == Data("안녕하세요\n".utf8))
        #expect(try Data(contentsOf: extracted.appending(path: "random.bin")) == random)
        #expect(try Data(contentsOf: extracted.appending(path: "empty.txt")).isEmpty)
    }

    @Test func zipReaderReadsArchivesFromSystemTools() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let folder = directory.appending(path: "folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        let files: [String: Data] = [
            "a.txt": Data(String(repeating: "에이 a ", count: 3_000).utf8),
            "한글.txt": Data("한글 파일\n".utf8),
            "sub/b.bin": randomData(10_000),
            "empty": Data(),
        ]
        for (name, data) in files { try data.write(to: folder.appending(path: name)) }

        // ditto 는 데이터 기술자(비트 3)를 쓴다, zip 은 확장 필드(UT·ux)를 쓴다
        let dittoURL = directory.appending(path: "ditto.zip")
        #expect(try runTool("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", folder.path, dittoURL.path]).status == 0)
        let zipURL = directory.appending(path: "info.zip")
        #expect(try runTool("/usr/bin/zip", ["-q", "-r", "-X", zipURL.path, "folder"], in: directory).status == 0)

        for url in [dittoURL, zipURL] {
            let reader = try ZipReader(url: url)
            for (name, data) in files {
                #expect(try reader.data(for: "folder/\(name)") == data, "\(url.lastPathComponent): \(name)")
            }
        }

        // ZIP64 (zip -fz) 는 분명한 오류
        let zip64URL = directory.appending(path: "zip64.zip")
        #expect(try runTool("/usr/bin/zip", ["-q", "-fz", zip64URL.path, "folder/한글.txt"], in: directory).status == 0)
        #expect(throws: ContainerFormatError.zip64Unsupported) { try ZipReader(url: zip64URL) }
    }

    @Test func crcMatchesKnownValues() {
        #expect(ZipCRC32.checksum(Data()) == 0)
        #expect(ZipCRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(ZipCRC32.checksum(Data("The quick brown fox jumps over the lazy dog".utf8)) == 0x414F_A339)
    }

    // MARK: - XLSX 쓰기 → 읽기

    @Test func xlsxRoundTrip() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let first = XLSXWriter.Sheet(name: "데이터", rows: [
            ["이름", "수량", "메모"],
            ["사과", "12", "\"따옴표\" 와 , 쉼표"],
            ["배", "-3.5", "여러\n줄"],
            ["  앞뒤 공백  ", "0.25", "1e3"],
            ["007", "1,234", "+1"],
            [".5", "1.", "-0"],
            ["=SUM(A1:A2)", "TRUE", "_x0041_ 그대로"],
            ["<tag>&amp;", "", "가운데 빈 칸"],
            ["하나만"],
            [],
            ["끝", "12345678901234567890", "1.50"],
        ])
        let second = XLSXWriter.Sheet(name: "Second", rows: [["a"], ["b", "c", "d", "e"]])
        let data = try XLSXWriter.data(sheets: [first, second])
        let url = directory.appending(path: "round.xlsx")
        try data.write(to: url)

        let sheets = try XLSXReader.sheets(at: url)
        #expect(sheets.map(\.name) == ["데이터", "Second"])
        #expect(sheets.first?.rows == first.rows)
        #expect(sheets.last?.rows == second.rows)

        // 숫자 칸과 글자 칸, 굵은 머리 행, 줄 바꿈 스타일, 열 너비
        let zip = try ZipReader(data: data)
        let sheetXML = try text(zip, "xl/worksheets/sheet1.xml")
        #expect(sheetXML.contains("<c r=\"B2\"><v>12</v></c>"))
        #expect(sheetXML.contains("<c r=\"B3\"><v>-3.5</v></c>"))
        #expect(sheetXML.contains("<c r=\"C4\"><v>1e3</v></c>"))
        #expect(sheetXML.contains("<c r=\"A5\" t=\"inlineStr\"><is><t>007</t></is></c>"))
        #expect(sheetXML.contains("<c r=\"C6\" t=\"inlineStr\"><is><t>-0</t></is></c>"))
        #expect(sheetXML.contains("<c r=\"B11\" t=\"inlineStr\">"), "15자리 넘는 숫자는 글자")
        #expect(sheetXML.contains("<t xml:space=\"preserve\">  앞뒤 공백  </t>"))
        #expect(sheetXML.contains("<c r=\"A1\" t=\"inlineStr\" s=\"1\">"))
        #expect(sheetXML.contains("<c r=\"C3\" t=\"inlineStr\" s=\"2\">"))
        #expect(sheetXML.contains("_x005F_x0041_"))
        #expect(sheetXML.contains("&lt;tag&gt;&amp;amp;"))
        #expect(sheetXML.contains("<pane ySplit=\"1\""))
        #expect(sheetXML.contains("<cols><col min=\"1\" max=\"1\" width=\"15\" customWidth=\"1\"/>"))
        #expect(sheetXML.contains("<dimension ref=\"A1:C11\"/>"))
        for entry in zip.entries where entry.path.hasSuffix(".xml") || entry.path.hasSuffix(".rels") {
            #expect(isWellFormedXML(try zip.data(for: entry.path)), "\(entry.path)")
        }
    }

    @Test func xlsxCleansCellText() throws {
        let data = try XLSXWriter.data(sheets: [XLSXWriter.Sheet(name: "S", rows: [
            ["a\u{0001}b\u{FFFE}", "줄\r\n바꿈", "끝\r", String(repeating: "가", count: 40_000)],
        ])], headerRow: false)
        let rows = try XLSXReader.sheets(in: try ZipReader(data: data)).first?.rows
        #expect(rows?.first?.prefix(3) == ["ab", "줄\n바꿈", "끝\n"])
        #expect(rows?.first?.last?.count == XLSXWriter.maxCellLength)
        let sheetXML = try text(try ZipReader(data: data), "xl/worksheets/sheet1.xml")
        #expect(!sheetXML.contains("s=\"1\""), "headerRow 가 거짓이면 굵게 하지 않는다")
        #expect(!sheetXML.contains("<pane"))
    }

    @Test func xlsxNumberRule() {
        for numeric in ["12", "-3.5", "0.25", "1e3", "0", "0.0", "-12.75", "1E-3", "123456789012345", "9.5e+10"] {
            #expect(XLSXWriter.isNumeric(numeric), "\(numeric)")
        }
        for text in ["007", "1,234", "+1", "", ".5", "1.", "-0", "-0.0", "1e", "1e400", "1e-400", " 1", "1 ",
                     "0x10", "NaN", "inf", "1234567890123456", "١٢", "12a"] {
            #expect(!XLSXWriter.isNumeric(text), "\(text)")
        }
        #expect(XLSXWriter.columnName(0) == "A")
        #expect(XLSXWriter.columnName(25) == "Z")
        #expect(XLSXWriter.columnName(26) == "AA")
        #expect(XLSXWriter.columnName(16_383) == "XFD")
    }

    @Test func xlsxSanitizesSheetNames() throws {
        let raw = ["", "a/b", "Sheet1", "sheet1", "[x]:*?", "'quoted'", "History",
                   String(repeating: "가", count: 40), String(repeating: "가", count: 40), "줄\n바꿈"]
        let names = XLSXWriter.sanitizedSheetNames(raw)
        #expect(names == [
            "Sheet1", "ab", "Sheet1 (2)", "sheet1 (3)", "x", "quoted", "History (2)",
            String(repeating: "가", count: 31), String(repeating: "가", count: 27) + " (2)", "줄바꿈",
        ])
        #expect(names.allSatisfy { $0.utf16.count <= 31 })

        // 통합 문서에도 그대로, 시트가 없으면 빈 Sheet1 하나
        let data = try XLSXWriter.data(sheets: raw.map { XLSXWriter.Sheet(name: $0, rows: [["v"]]) })
        #expect(try XLSXReader.sheets(in: try ZipReader(data: data)).map(\.name) == names)
        let empty = try XLSXReader.sheets(in: try ZipReader(data: try XLSXWriter.data(sheets: [])))
        #expect(empty == [XLSXWriter.Sheet(name: "Sheet1", rows: [])])
        #expect(throws: ContainerFormatError.sheetTooLarge("넓음")) {
            try XLSXWriter.data(sheets: [XLSXWriter.Sheet(name: "넓음", rows: [Array(repeating: "x", count: 16_385)])])
        }
    }

    // MARK: - XLSX 읽기 (손으로 만든 부품)

    private let spreadsheetNS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private let relationshipNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    /// 손으로 만든 통합 문서. `relationships` 가 nil 이면 workbook.xml.rels 를 넣지 않는다.
    private func handBuiltWorkbook(
        workbook: String, relationships: [(id: String, type: String, target: String)]?,
        parts: [String: String]
    ) throws -> ZipReader {
        var writer = ZipWriter()
        writer.addFile("_rels/.rels", data: OOXMLPackage.rootRelationshipsXML(mainPart: "xl/workbook.xml"))
        writer.addFile("xl/workbook.xml", data: Data(workbook.utf8))
        if let relationships {
            writer.addFile("xl/_rels/workbook.xml.rels", data: OOXMLPackage.relationshipsXML(relationships.map {
                OOXMLPackage.Relationship(id: $0.id, type: relationshipNS + "/" + $0.type, target: $0.target)
            }))
        }
        for (path, xml) in parts.sorted(by: { $0.key < $1.key }) { writer.addFile(path, data: Data(xml.utf8)) }
        return try ZipReader(data: try writer.archiveData())
    }

    @Test func xlsxReaderHandlesSharedStringsStylesAndGaps() throws {
        let workbook = """
        <?xml version="1.0" encoding="UTF-8"?>
        <workbook xmlns="\(spreadsheetNS)" xmlns:r="\(relationshipNS)"><sheets>
        <sheet name="Second" sheetId="2" r:id="rId2"/><sheet name="First" sheetId="1" r:id="rId1"/>
        <sheet name="Chart" sheetId="3" r:id="rId5"/></sheets></workbook>
        """
        let sharedStrings = """
        <sst xmlns="\(spreadsheetNS)" count="4" uniqueCount="4">
        <si><t>plain</t></si>
        <si><r><rPr><b/></rPr><t>Rich </t></r><r><t xml:space="preserve">text</t></r><rPh sb="0" eb="1"><t>ふりがな</t></rPh></si>
        <si><t>line_x000D_break</t></si>
        <si><t>한글 &amp; &lt;태그&gt;</t></si>
        </sst>
        """
        let styles = """
        <styleSheet xmlns="\(spreadsheetNS)">
        <numFmts count="4"><numFmt numFmtId="164" formatCode="yyyy-mm-dd hh:mm"/>
        <numFmt numFmtId="165" formatCode="0.00&quot;d&quot;"/><numFmt numFmtId="166" formatCode="[Red]#,##0.00"/>
        <numFmt numFmtId="167" formatCode="[$-412]yyyy&quot;년&quot; m&quot;월&quot; d&quot;일&quot;"/></numFmts>
        <cellStyleXfs count="1"><xf numFmtId="14"/></cellStyleXfs>
        <cellXfs count="7"><xf numFmtId="0"/><xf numFmtId="14" applyNumberFormat="1"/><xf numFmtId="164"/>
        <xf numFmtId="165"/><xf numFmtId="166"/><xf numFmtId="20"/><xf numFmtId="167"/></cellXfs>
        </styleSheet>
        """
        let first = """
        <worksheet xmlns="\(spreadsheetNS)"><sheetData>
        <row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c></row>
        <row r="3"><c r="A3" t="b"><v>1</v></c><c r="B3" t="b"><v>0</v></c><c r="C3" t="e"><v>#N/A</v></c>
        <c r="D3" t="str"><f>A1&amp;"x"</f><v>plainx</v></c></row>
        <row r="4"><c r="A4" t="inlineStr"><is><t>inline</t></is></c><c r="B4"><v>3.0</v></c>
        <c r="C4"><v>0.30000000000000004</v></c><c r="D4" s="3"><v>2.5</v></c><c r="E4" s="4"><v>1234.5</v></c>
        <c t="inlineStr"><is><t>noref</t></is></c></row>
        <row r="5"><c r="A5" s="1"><v>44927</v></c><c r="B5" s="2"><v>44927.5</v></c><c r="C5" s="5"><v>0.75</v></c>
        <c r="D5" s="6"><v>45000</v></c><c r="E5" t="s"><v>2</v></c><c r="F5" t="s"><v>3</v></c></row>
        <row r="6"><c r="A6" s="1"><v>60</v></c><c r="B6" s="1"><v>59</v></c><c r="C6" s="1"><v>61</v></c><c r="D6" s="1"><v>1</v></c></row>
        <row r="7"><c r="B7" s="3"/></row>
        <row r="9"><c r="C9" s="4"/><c r="D9" t="s"><v>99</v></c></row>
        </sheetData></worksheet>
        """
        let second = """
        <x:worksheet xmlns:x="\(spreadsheetNS)"><x:sheetData><x:row r="1"><x:c r="B1" t="inlineStr"><x:is>\
        <x:r><x:t>pre</x:t></x:r><x:r><x:t>fixed</x:t></x:r></x:is></x:c></x:row></x:sheetData></x:worksheet>
        """
        let zip = try handBuiltWorkbook(
            workbook: workbook,
            relationships: [
                ("rId1", "worksheet", "worksheets/sheet1.xml"),
                ("rId2", "worksheet", "/xl/worksheets/sheet2.xml"),
                ("rId3", "sharedStrings", "sharedStrings.xml"),
                ("rId4", "styles", "styles.xml"),
                ("rId5", "chartsheet", "chartsheets/sheet1.xml"),
            ],
            parts: [
                "xl/sharedStrings.xml": sharedStrings,
                "xl/styles.xml": styles,
                "xl/worksheets/sheet1.xml": first,
                "xl/worksheets/sheet2.xml": second,
            ]
        )
        let sheets = try XLSXReader.sheets(in: zip)
        #expect(sheets.map(\.name) == ["Second", "First"], "차트 시트는 건너뛴다")
        #expect(sheets.first?.rows == [["", "prefixed"]])
        #expect(sheets.last?.rows == [
            ["plain", "", "Rich text"],
            [],
            ["TRUE", "FALSE", "#N/A", "plainx"],
            ["inline", "3", "0.3", "2.5", "1234.5", "noref"],
            ["2023-01-01", "2023-01-01 12:00", "18:00", "2023-03-15", "line\rbreak", "한글 & <태그>"],
            ["1900-02-29", "1900-02-28", "1900-03-01", "1900-01-01"],
        ])
    }

    @Test func xlsxReaderUsesDate1904AndConventionalPaths() throws {
        let workbook = """
        <workbook xmlns="\(spreadsheetNS)" xmlns:r="\(relationshipNS)"><workbookPr date1904="1"/>
        <sheets><sheet name="Mac" sheetId="1" r:id="rId1"/></sheets></workbook>
        """
        let styles = "<styleSheet xmlns=\"\(spreadsheetNS)\"><cellXfs count=\"2\"><xf numFmtId=\"0\"/><xf numFmtId=\"14\"/></cellXfs></styleSheet>"
        let sheet = """
        <worksheet xmlns="\(spreadsheetNS)"><sheetData><row r="1"><c r="A1" s="1"><v>0</v></c>\
        <c r="B1" s="1"><v>1462</v></c><c r="C1"><v>1462</v></c></row></sheetData></worksheet>
        """
        // workbook.xml.rels 가 없으면 관례 경로
        let zip = try handBuiltWorkbook(workbook: workbook, relationships: nil, parts: [
            "xl/styles.xml": styles, "xl/worksheets/sheet1.xml": sheet,
        ])
        #expect(try XLSXReader.sheets(in: zip) == [XLSXWriter.Sheet(name: "Mac", rows: [["1904-01-01", "1908-01-02", "1462"]])])

        // 통합 문서가 없으면 분명한 오류
        var writer = ZipWriter()
        writer.addFile("hello.txt", data: Data("hi".utf8))
        #expect(throws: ContainerFormatError.notSpreadsheet) { try XLSXReader.sheets(in: try ZipReader(data: try writer.archiveData())) }
    }

    @Test func xlsxDateFormatRules() {
        typealias F = XLSXReader.DateFormat
        #expect(XLSXReader.dateFormat(code: "yyyy-mm-dd hh:mm") == F(hasDate: true, hasTime: true, hasSeconds: false))
        #expect(XLSXReader.dateFormat(code: "m/d/yyyy") == F(hasDate: true, hasTime: false, hasSeconds: false))
        #expect(XLSXReader.dateFormat(code: "h:mm:ss") == F(hasDate: false, hasTime: true, hasSeconds: true))
        #expect(XLSXReader.dateFormat(code: "mm:ss") == F(hasDate: false, hasTime: true, hasSeconds: true))
        #expect(XLSXReader.dateFormat(code: "h:mm AM/PM") == F(hasDate: false, hasTime: true, hasSeconds: false))
        #expect(XLSXReader.dateFormat(code: "[h]:mm:ss") == F(hasDate: false, hasTime: true, hasSeconds: true, elapsedHours: true))
        #expect(XLSXReader.dateFormat(code: "[$-F800]dddd, mmmm dd, yyyy")?.hasDate == true)
        #expect(XLSXReader.dateFormat(code: "yyyy\"年\"m\"月\"d\"日\"")?.hasDate == true)
        #expect(XLSXReader.dateFormat(code: "YYYY-MM-DD")?.hasDate == true)
        for code in ["General", "0.00\"d\"", "[Red]0.00", "#,##0_);(#,##0)", "@", "0%", "0.00E+00", "\\d0", "_-* #,##0_-;-* #,##0_-"] {
            #expect(XLSXReader.dateFormat(code: code) == nil, "\(code)")
        }
        #expect(XLSXReader.dateFormat(numFmtID: 14, formatCode: nil)?.hasDate == true)
        #expect(XLSXReader.dateFormat(numFmtID: 2, formatCode: nil) == nil)
        #expect(XLSXReader.dateFormat(numFmtID: 14, formatCode: "0.00") == nil, "같은 번호의 사용자 형식이 우선")

        let elapsed = F(hasDate: false, hasTime: true, hasSeconds: true, elapsedHours: true)
        #expect(XLSXReader.formatSerial(1.5, format: elapsed, date1904: false) == "36:00:00")
        let dateTime = F(hasDate: true, hasTime: true, hasSeconds: true)
        #expect(XLSXReader.formatSerial(44927.999999999, format: dateTime, date1904: false) == "2023-01-02 00:00:00")
        #expect(XLSXReader.formatSerial(2_958_465, format: dateTime, date1904: false) == "9999-12-31 00:00:00")
        #expect(XLSXReader.formatSerial(-1, format: dateTime, date1904: false) == nil)
        let asian = F(hasDate: true, hasTime: false, hasSeconds: false, timeFromValue: true)
        #expect(XLSXReader.formatSerial(44927, format: asian, date1904: false) == "2023-01-01")
        #expect(XLSXReader.formatSerial(44927.25, format: asian, date1904: false) == "2023-01-01 06:00")

        #expect(XLSXReader.normalizedNumber("3.0") == "3")
        #expect(XLSXReader.normalizedNumber("-0.000") == "0")
        #expect(XLSXReader.normalizedNumber("1.50") == "1.50")
        #expect(XLSXReader.normalizedNumber("1e3") == "1e3")
        #expect(XLSXReader.normalizedNumber("0.1000000000000000055511151231257827") == "0.1")
        #expect(XLSXReader.decodeEscapes("a_x000D__x005F_x0041_b") == "a\r_x0041_b")
    }

    // MARK: - PPTX

    @Test func pptxPackageHasEveryPart() throws {
        let png = try imageData(width: 400, height: 300, type: .png)
        let jpeg = try imageData(width: 300, height: 600, type: .jpeg)
        let data = try PPTXWriter.data(slides: [
            PPTXWriter.Slide(imageData: png, kind: .png, notes: "첫 쪽 노트\n둘째 줄 & <기호>"),
            PPTXWriter.Slide(imageData: jpeg, kind: .png, notes: "  "),
        ], slideSize: CGSize(width: 960, height: 540))
        let zip = try ZipReader(data: data)
        let expected = [
            "[Content_Types].xml", "_rels/.rels", "docProps/app.xml", "docProps/core.xml",
            "ppt/presentation.xml", "ppt/_rels/presentation.xml.rels", "ppt/presProps.xml", "ppt/viewProps.xml",
            "ppt/tableStyles.xml", "ppt/theme/theme1.xml", "ppt/theme/theme2.xml",
            "ppt/slideMasters/slideMaster1.xml", "ppt/slideMasters/_rels/slideMaster1.xml.rels",
            "ppt/slideLayouts/slideLayout1.xml", "ppt/slideLayouts/_rels/slideLayout1.xml.rels",
            "ppt/notesMasters/notesMaster1.xml", "ppt/notesMasters/_rels/notesMaster1.xml.rels",
            "ppt/slides/slide1.xml", "ppt/slides/_rels/slide1.xml.rels", "ppt/media/image1.png",
            "ppt/notesSlides/notesSlide1.xml", "ppt/notesSlides/_rels/notesSlide1.xml.rels",
            "ppt/slides/slide2.xml", "ppt/slides/_rels/slide2.xml.rels", "ppt/media/image2.jpeg",
        ]
        #expect(Set(zip.entries.map(\.path)) == Set(expected))
        #expect(zip.entries.first?.path == "[Content_Types].xml")

        // 모든 XML 이 well-formed, 모든 관계 대상이 패키지 안에 있다
        for entry in zip.entries where entry.path.hasSuffix(".xml") || entry.path.hasSuffix(".rels") {
            #expect(isWellFormedXML(try zip.data(for: entry.path)), "\(entry.path)")
        }
        for entry in zip.entries where entry.path.hasSuffix(".rels") {
            let source = entry.path.replacingOccurrences(of: "_rels/", with: "").replacingOccurrences(of: ".rels", with: "")
            for (id, relationship) in try OOXMLPackage.readRelationships(for: source, in: zip) {
                #expect(zip.contains(relationship.target), "\(entry.path) \(id) → \(relationship.target)")
            }
        }

        // 콘텐츠 형식: XML 부품마다 Override, 그림은 Default
        let types = try text(zip, "[Content_Types].xml")
        for entry in zip.entries where entry.path.hasSuffix(".xml") && entry.path != "[Content_Types].xml" {
            #expect(types.contains("PartName=\"/\(entry.path)\""), "\(entry.path) Override 없음")
        }
        #expect(types.contains("<Default Extension=\"png\" ContentType=\"image/png\"/>"))
        #expect(types.contains("<Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/>"))

        let presentation = try text(zip, "ppt/presentation.xml")
        #expect(presentation.contains("<p:sldSz cx=\"12192000\" cy=\"6858000\"/>"))
        #expect(presentation.contains("<p:sldIdLst><p:sldId id=\"256\" r:id=\"rId2\"/><p:sldId id=\"257\" r:id=\"rId3\"/></p:sldIdLst>"))
        #expect(presentation.contains("<p:notesMasterIdLst>"))

        // 400×300 → 720×540pt 가운데, 300×600 → 270×540pt 가운데 (EMU)
        #expect(try text(zip, "ppt/slides/slide1.xml").contains("<a:off x=\"1524000\" y=\"0\"/><a:ext cx=\"9144000\" cy=\"6858000\"/>"))
        #expect(try text(zip, "ppt/slides/slide2.xml").contains("<a:off x=\"4381500\" y=\"0\"/><a:ext cx=\"3429000\" cy=\"6858000\"/>"))
        #expect(try zip.data(for: "ppt/media/image1.png") == png)
        #expect(zip.entries.first { $0.path == "ppt/media/image1.png" }?.compressedSize == png.count, "그림은 저장만")

        let notes = try text(zip, "ppt/notesSlides/notesSlide1.xml")
        #expect(notes.contains("<a:p><a:r><a:t>첫 쪽 노트</a:t></a:r></a:p><a:p><a:r><a:t>둘째 줄 &amp; &lt;기호&gt;</a:t></a:r></a:p>"))
        #expect(!(try text(zip, "ppt/slides/_rels/slide2.xml.rels")).contains("notesSlide"), "공백뿐인 노트는 없는 것")
    }

    @Test func pptxWithoutNotesAndBadImages() throws {
        let png = try imageData(width: 64, height: 64, type: .png)
        let zip = try ZipReader(data: try PPTXWriter.data(slides: [PPTXWriter.Slide(imageData: png, kind: .png, notes: nil)],
                                                           slideSize: CGSize(width: 612, height: 792)))
        #expect(!zip.contains("ppt/notesMasters/notesMaster1.xml"))
        #expect(!zip.contains("ppt/theme/theme2.xml"))
        let presentation = try text(zip, "ppt/presentation.xml")
        #expect(!presentation.contains("notesMaster"))
        #expect(presentation.contains("<p:sldSz cx=\"7772400\" cy=\"10058400\"/>"))

        let tiff = try imageData(width: 10, height: 10, type: .tiff)
        #expect(throws: ContainerFormatError.unreadableImage(slide: 2)) {
            try PPTXWriter.data(slides: [
                PPTXWriter.Slide(imageData: png, kind: .png, notes: nil),
                PPTXWriter.Slide(imageData: tiff, kind: .png, notes: nil),
            ], slideSize: CGSize(width: 960, height: 540))
        }
        #expect(throws: ContainerFormatError.unreadableImage(slide: 1)) {
            try PPTXWriter.data(slides: [PPTXWriter.Slide(imageData: Data("nope".utf8), kind: .jpeg, notes: nil)], slideSize: .zero)
        }
        // 슬라이드가 없어도 올바른 빈 발표
        let empty = try ZipReader(data: try PPTXWriter.data(slides: [], slideSize: CGSize(width: 960, height: 540)))
        #expect(!(try text(empty, "ppt/presentation.xml")).contains("sldIdLst"))
    }

    @Test func pptxFitMath() {
        #expect(PPTXWriter.fit(CGSize(width: 1_000, height: 100), into: CGSize(width: 500, height: 500))
            == CGRect(x: 0, y: 225, width: 500, height: 50))
        #expect(PPTXWriter.fit(CGSize(width: 100, height: 100), into: CGSize(width: 400, height: 200))
            == CGRect(x: 100, y: 0, width: 200, height: 200))
        #expect(PPTXWriter.fit(.zero, into: CGSize(width: 4, height: 3)) == CGRect(x: 0, y: 0, width: 4, height: 3))
        let normal = PPTXWriter.slideSizeEMU(CGSize(width: 960, height: 540))
        #expect(normal.cx == 12_192_000 && normal.cy == 6_858_000)
        let fallback = PPTXWriter.slideSizeEMU(.zero)
        #expect(fallback.cx == 12_192_000 && fallback.cy == 6_858_000, "잘못된 크기는 16:9")
        let huge = PPTXWriter.slideSizeEMU(CGSize(width: 8_064, height: 4_032))
        #expect(huge.cx == 51_206_400 && huge.cy == 25_603_200, "56인치로 줄인다 (비율 유지)")
        let tiny = PPTXWriter.slideSizeEMU(CGSize(width: 36, height: 72))
        #expect(tiny.cx == 914_400 && tiny.cy == 1_828_800, "1인치로 키운다 (비율 유지)")
    }

    // MARK: - EPUB

    @Test func epubPackageLayout() throws {
        let data = try EPUBWriter.data(title: "톡톡 & 책", author: "홍길동", language: "ko", chapters: [
            EPUBWriter.Chapter(title: "하나", xhtmlBody: "<h1>하나</h1><p>첫 장</p>"),
            EPUBWriter.Chapter(title: "둘", xhtmlBody: "<h1>둘</h1><p>둘째&nbsp;장 <br/>줄</p>"),
            EPUBWriter.Chapter(title: "", xhtmlBody: "<p>닫히지 않은 <b>태그</p>"),
        ], css: "body { line-height: 1.6 }")

        // OCF: 첫 로컬 헤더가 무압축 "mimetype", 확장 필드 없음
        #expect(u32(data, 0) == 0x0403_4B50)
        #expect(u16(data, 8) == 0)
        #expect(u16(data, 28) == 0)
        #expect(String(decoding: data[30..<38], as: UTF8.self) == "mimetype")
        #expect(String(decoding: data[38..<58], as: UTF8.self) == "application/epub+zip")

        let zip = try ZipReader(data: data)
        #expect(zip.entries.map(\.path) == [
            "mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/nav.xhtml", "OEBPS/toc.ncx",
            "OEBPS/style.css", "OEBPS/chapter1.xhtml", "OEBPS/chapter2.xhtml", "OEBPS/chapter3.xhtml",
        ])
        for entry in zip.entries where [".xml", ".opf", ".xhtml", ".ncx"].contains(where: entry.path.hasSuffix) {
            #expect(isWellFormedXML(try zip.data(for: entry.path)), "\(entry.path)")
        }

        let opf = try ContainerXML.elements(in: try zip.data(for: "OEBPS/content.opf"), part: "content.opf")
        #expect(opf.filter { $0.name == "itemref" }.compactMap { $0.attribute("idref") } == ["chapter1", "chapter2", "chapter3"])
        #expect(opf.first { $0.name == "title" }?.text == "톡톡 & 책")
        #expect(opf.first { $0.name == "creator" }?.text == "홍길동")
        #expect(opf.first { $0.name == "language" }?.text == "ko")
        #expect(opf.first { $0.name == "identifier" }?.text.hasPrefix("urn:uuid:") == true)
        let modified = opf.first { $0.name == "meta" && $0.attribute("property") == "dcterms:modified" }?.text ?? ""
        #expect(modified.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$"#, options: .regularExpression) != nil, "\(modified)")
        #expect(opf.contains { $0.name == "item" && $0.attribute("properties") == "nav" })
        #expect(opf.first { $0.name == "spine" }?.attribute("toc") == "ncx")

        let nav = try text(zip, "OEBPS/nav.xhtml")
        #expect(nav.contains("<a href=\"chapter3.xhtml\">톡톡 &amp; 책 3</a>"), "빈 장 제목은 책 제목 + 번호")
        let chapter2 = try text(zip, "OEBPS/chapter2.xhtml")
        #expect(chapter2.contains("둘째&#160;장"))
        #expect(chapter2.contains("<link rel=\"stylesheet\" type=\"text/css\" href=\"style.css\"/>"))
        #expect(try text(zip, "OEBPS/chapter3.xhtml").contains("태그"), "깨진 조각은 다듬어 고친다")
        #expect(try text(zip, "OEBPS/toc.ncx").contains("<content src=\"chapter2.xhtml\"/>"))

        // 장이 없으면 책 제목의 빈 장 하나
        let empty = try ZipReader(data: try EPUBWriter.data(title: "", author: nil, language: "", chapters: []))
        let emptyOPF = try text(empty, "OEBPS/content.opf")
        #expect(emptyOPF.contains("<dc:title>제목 없음</dc:title>"))
        #expect(emptyOPF.contains("<dc:language>und</dc:language>"))
        #expect(!emptyOPF.contains("dc:creator"))
        #expect(empty.contains("OEBPS/chapter1.xhtml") && !empty.contains("OEBPS/style.css"))
    }

    @Test func epubPassesUnzipChecks() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let url = directory.appending(path: "book.epub")
        try EPUBWriter.data(title: "책", author: nil, language: "ko", chapters: [
            EPUBWriter.Chapter(title: "하나", xhtmlBody: "<p>" + String(repeating: "본문 ", count: 500) + "</p>"),
        ]).write(to: url)
        let test = try runTool("/usr/bin/unzip", ["-t", url.path])
        #expect(test.status == 0, "\(test.output)")
        let names = try runTool("/usr/bin/unzip", ["-Z1", url.path]).output.split(separator: "\n").map(String.init)
        #expect(names.first == "mimetype")
        let verbose = try runTool("/usr/bin/unzip", ["-lv", url.path]).output
        let mimetypeLine = verbose.split(separator: "\n").first { $0.hasSuffix(" mimetype") }
        #expect(mimetypeLine?.contains("Stored") == true, "\(verbose)")
    }

    @Test func epubReaderRoundTripsWriterOutput() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let url = directory.appending(path: "round.epub")
        try EPUBWriter.data(title: "책 제목", author: "지은이", language: "ko", chapters: [
            EPUBWriter.Chapter(title: "하나", xhtmlBody: "<h1>하나</h1><p>첫 <b>장</b></p>"),
            EPUBWriter.Chapter(title: "둘", xhtmlBody: """
            <h1>둘</h1><p>둘째 장</p><p><a href="chapter1.xhtml">앞 장으로</a> <a href="https://example.com">바깥</a></p>
            """),
        ], css: "p { margin: 0 }").write(to: url)

        let book = try EPUBReader.read(at: url)
        #expect(book.title == "책 제목")
        #expect(book.author == "지은이")
        #expect(book.html.hasPrefix("<!DOCTYPE html>\n<html lang=\"ko\">"))
        #expect(book.html.contains("<meta charset=\"utf-8\">"))
        #expect(book.html.contains("<title>책 제목</title>"))
        #expect(book.html.contains("<p>첫 <b>장</b></p>"))
        let first = book.html.range(of: "<h1>하나</h1>")
        let second = book.html.range(of: "<h1>둘</h1>")
        #expect(first != nil && second != nil && first!.lowerBound < second!.lowerBound)
        #expect(book.html.contains("<p>앞 장으로 <a href=\"https://example.com\">바깥</a></p>"))
        #expect(!book.html.contains("chapter1.xhtml"))
        #expect(!book.html.contains("<nav"), "목차 문서는 spine 에 없다")
        #expect(!book.html.contains("<link"))
    }

    /// 손으로 만든 EPUB: OPF 가 하위 폴더, 퍼센트 인코딩 href, "..", 없는 항목, 그림 항목, linear="no"
    private func handBuiltEPUB(spine: String, encryption: String? = nil) throws -> ZipReader {
        var writer = ZipWriter()
        writer.addFile("mimetype", data: Data("application/epub+zip".utf8), compress: false)
        writer.addFile("META-INF/container.xml", data: Data("""
        <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """.utf8))
        if let encryption { writer.addFile("META-INF/encryption.xml", data: Data(encryption.utf8)) }
        writer.addFile("OPS/package.opf", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
        <dc:title>  수제   책 </dc:title><dc:creator opf:role="aut">작가</dc:creator><dc:language>en</dc:language>
        <dc:identifier id="id">x</dc:identifier></metadata>
        <manifest>
        <item id="c1" href="Text/chap%201.xhtml" media-type="application/xhtml+xml"/>
        <item id="c2" href="Text/../Text/chap2.xhtml#start" media-type="application/xhtml+xml"/>
        <item id="notes" href="Text/notes.xhtml" media-type="application/xhtml+xml"/>
        <item id="gone" href="Text/missing.xhtml" media-type="application/xhtml+xml"/>
        <item id="img" href="Images/cover.png" media-type="image/png"/>
        <item id="css" href="Styles/s.css" media-type="text/css"/>
        </manifest>
        \(spine)
        </package>
        """.utf8))
        writer.addFile("OPS/Text/chap 1.xhtml", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>c1</title><link rel="stylesheet" href="../Styles/s.css"/><style>p{color:red}</style></head>
        <body><section epub:type="chapter" xml:lang="ko"><h1>첫째</h1><p>가&nbsp;나 <img src="../Images/cover.png" alt="표지"/><a href="chap2.xhtml#x">다음</a></p>
        <script>alert(1)</script><p onclick="evil()">클릭</p></section></body></html>
        """.utf8))
        writer.addFile("OPS/Text/chap2.xhtml", data: Data("""
        <html xmlns="http://www.w3.org/1999/xhtml"><body><h2 id="x">둘째</h2><p>끝<br/>줄</p></body></html>
        """.utf8))
        writer.addFile("OPS/Text/notes.xhtml", data: Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>주석</p></body></html>".utf8))
        writer.addFile("OPS/Images/cover.png", data: try imageData(width: 4, height: 4, type: .png), compress: false)
        return try ZipReader(data: try writer.archiveData())
    }

    @Test func epubReaderFollowsPackageRules() throws {
        let zip = try handBuiltEPUB(spine: """
        <spine><itemref idref="c1"/><itemref idref="gone"/><itemref idref="img"/><itemref idref="c2"/><itemref idref="notes" linear="no"/></spine>
        """)
        let book = try EPUBReader.read(zip, fallbackTitle: "파일 이름")
        #expect(book.title == "수제 책")
        #expect(book.author == "작가")
        let html = book.html
        #expect(html.contains("<html lang=\"en\">"))
        #expect(html.contains("<title>수제 책</title>"))
        #expect(html.contains("<section lang=\"ko\"><h1>첫째</h1>"))
        #expect(html.contains("가\u{00A0}나"), "HTML 이름 엔티티도 글자로")
        #expect(html.contains("다음</p>"))
        #expect(html.contains("<p>클릭</p>"))
        #expect(html.contains("<h2 id=\"x\">둘째</h2><p>끝<br>줄</p>"))
        for dropped in ["<img", "표지", "<script", "alert", "<style", "color:red", "<link", "onclick", "chap2.xhtml", "epub:type", "주석"] {
            #expect(!html.contains(dropped), "\(dropped) 가 남았다")
        }
        let first = html.range(of: "첫째"), second = html.range(of: "둘째")
        #expect(first != nil && second != nil && first!.lowerBound < second!.lowerBound)
    }

    @Test func epubReaderErrors() throws {
        let unreadable = try handBuiltEPUB(spine: "<spine><itemref idref=\"gone\"/><itemref idref=\"img\"/></spine>")
        #expect(throws: ContainerFormatError.noReadableContent) { try EPUBReader.read(unreadable, fallbackTitle: "x") }

        let protected = try handBuiltEPUB(spine: "<spine><itemref idref=\"c1\"/></spine>", encryption: """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
        <enc:EncryptedData><enc:CipherData><enc:CipherReference URI="OPS/Text/chap%201.xhtml"/></enc:CipherData></enc:EncryptedData>
        </encryption>
        """)
        #expect(throws: ContainerFormatError.drmProtected) { try EPUBReader.read(protected, fallbackTitle: "x") }

        var writer = ZipWriter()
        writer.addFile("readme.txt", data: Data("no package".utf8))
        #expect(throws: ContainerFormatError.notEPUB) { try EPUBReader.read(try ZipReader(data: try writer.archiveData()), fallbackTitle: "x") }
    }

    // MARK: - HTML → 장

    @Test func chaptersFromHTMLSplitAtH1() {
        let html = """
        <html><head><title>t</title><style>p{}</style></head><body>
        <p>머리말</p>
        <div class="wrap"><h1>첫 장</h1><p>하나<br>둘</p><script>bad()</script><img src="a.png"></div>
        <h1>둘째 <em>장</em></h1><p>내용 &amp; 기호&nbsp;끝</p><h2>소제목</h2><p onclick="x()">계속</p>
        <form><input name="q"></form><iframe src="x"></iframe><a href="javascript:alert(1)">링크</a>
        </body></html>
        """
        let chapters = EPUBWriter.chapters(fromHTML: html, fallbackTitle: "문서")
        #expect(chapters.map(\.title) == ["문서", "첫 장", "둘째 장"])
        #expect(chapters.first?.xhtmlBody.contains("머리말") == true)
        #expect(chapters[1].xhtmlBody.hasPrefix("<h1>첫 장"))
        #expect(chapters[1].xhtmlBody.contains("하나<br/>둘"))
        #expect(chapters[2].xhtmlBody.contains("<h2>소제목"))
        #expect(chapters[2].xhtmlBody.contains("내용 &amp; 기호\u{00A0}끝"))
        #expect(chapters[2].xhtmlBody.contains("<p>계속"))
        #expect(chapters[2].xhtmlBody.contains("<a>링크</a>"))
        for chapter in chapters {
            for dropped in ["script", "bad()", "<img", "<form", "<input", "<iframe", "<style", "onclick", "javascript:", "class=\"wrap\""] {
                #expect(!chapter.xhtmlBody.contains(dropped), "\(chapter.title): \(dropped)")
            }
            #expect(EPUBWriter.isWellFormed(chapter.xhtmlBody), "\(chapter.title)")
        }
    }

    @Test func chaptersFromHTMLFallbacks() {
        let h2 = EPUBWriter.chapters(fromHTML: "<p>intro</p><h2>A</h2><p>a</p><h2>B</h2><p>b</p>", fallbackTitle: "문서")
        #expect(h2.map(\.title) == ["문서", "A", "B"])

        // 첫 제목 앞이 비면 그 장은 없다, 글자 없는 제목은 fallbackTitle (HTML 다듬기는 완전히 빈 <h1> 은 지운다)
        let blankIntro = EPUBWriter.chapters(fromHTML: "  <br>  <h1>A</h1><p>a</p><h1><br></h1><p>b</p>", fallbackTitle: "문서")
        #expect(blankIntro.map(\.title) == ["A", "문서"])

        let none = EPUBWriter.chapters(fromHTML: "<p>그냥 글</p><p>둘</p>", fallbackTitle: "문서")
        #expect(none.count == 1)
        #expect(none.first?.title == "문서")
        #expect(none.first?.xhtmlBody.contains("<p>그냥 글") == true)

        #expect(EPUBWriter.chapters(fromHTML: "", fallbackTitle: "빈") == [EPUBWriter.Chapter(title: "빈", xhtmlBody: "")])
        let plain = EPUBWriter.chapters(fromHTML: "plain text only", fallbackTitle: "글")
        #expect(plain.map(\.title) == ["글"])
        #expect(plain.first?.xhtmlBody.contains("plain text only") == true)
        #expect(EPUBWriter.isWellFormed(plain.first?.xhtmlBody ?? "<"))
    }

    // MARK: - 공용 도우미

    @Test func sharedHelpers() {
        #expect(PackagePath.resolve("../media/a%20b.png#x", relativeTo: "ppt/slides/slide1.xml") == "ppt/media/a b.png")
        #expect(PackagePath.resolve("/xl/worksheets/sheet1.xml", relativeTo: "xl/workbook.xml") == "xl/worksheets/sheet1.xml")
        #expect(PackagePath.resolve("worksheets/sheet1.xml", relativeTo: "xl/workbook.xml") == "xl/worksheets/sheet1.xml")
        #expect(PackagePath.resolve("../../../../etc/passwd", relativeTo: "a/b.xml") == "etc/passwd")
        #expect(PackagePath.relationshipsPath(for: "xl/workbook.xml") == "xl/_rels/workbook.xml.rels")
        #expect(PackagePath.relationshipsPath(for: "") == "_rels/.rels")
        #expect(ContainerXML.escapeText("a<b>&c\u{0}\u{1F600}") == "a&lt;b&gt;&amp;c\u{1F600}")
        #expect(ContainerXML.escapeAttribute("\"x\"\n") == "&quot;x&quot;&#10;")
        #expect(ContainerXML.replacingHTMLEntities("&nbsp;&amp;&copy;&unknown;&") == "&#160;&amp;&#169;&unknown;&")
    }
}
