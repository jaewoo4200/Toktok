import Foundation

/// 표 → 최소 SpreadsheetML 패키지(.xlsx). CSV → XLSX 변환에 쓴다.
///
/// 규칙
/// - 부품: [Content_Types].xml, _rels/.rels, docProps/app.xml·core.xml, xl/workbook.xml, xl/_rels/workbook.xml.rels,
///   xl/styles.xml, xl/worksheets/sheetN.xml. 공유 문자열 없이 칸 안에 글자를 넣는다(inlineStr).
/// - 숫자 칸: 평범한 십진수만 ("12", "-3.5", "0.25", "1e3"). "007"·"1,234"·"+1"·".5"·"1."·"-0"·빈 칸은 글자로,
///   유효 숫자가 15자리를 넘는 값(주민번호·카드번호 같은 긴 숫자)도 Excel 이 자릿수를 잃으므로 글자로 둔다.
/// - 글자 칸: 앞뒤 공백이 있으면 xml:space="preserve". CRLF·CR 은 LF 로, 줄바꿈이 있는 칸은 줄 바꿈 스타일.
///   Excel 의 `_xHHHH_` 이스케이프와 겹치는 글자는 `_x005F_` 로 감싼다. 32,767자 넘는 칸은 자른다 (Excel 한도).
/// - headerRow 면 첫 행을 굵게 하고 틀 고정. 빈 칸은 쓰지 않는다 (읽을 때 행 끝의 빈 칸은 사라진다).
/// - 열 너비는 가장 긴 줄의 표시 폭(한글·CJK 는 2칸)으로 8…60 사이.
/// - 시트 이름: []:*?/\ 와 제어 문자를 빼고, 앞뒤 작은따옴표를 떼고, 31자로 자르고, 대소문자 무시 중복은 " (2)" 를 붙인다.
///   비면 "SheetN" (N = 순서). 시트가 없으면 빈 "Sheet1" 하나.
enum XLSXWriter {
    struct Sheet: Sendable, Equatable {
        var name: String
        var rows: [[String]]
    }

    static let maxRows = 1_048_576
    static let maxColumns = 16_384
    static let maxCellLength = 32_767
    static let maxSheetNameLength = 31

    static func data(sheets: [Sheet], headerRow: Bool = true) throws -> Data {
        let sheets = sheets.isEmpty ? [Sheet(name: "Sheet1", rows: [])] : sheets
        let names = sanitizedSheetNames(sheets.map(\.name))
        let now = Date()
        var zip = ZipWriter()

        var overrides: [(String, String)] = [
            ("/xl/workbook.xml", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"),
            ("/xl/styles.xml", "application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"),
        ]
        for index in sheets.indices {
            overrides.append((
                "/xl/worksheets/sheet\(index + 1).xml",
                "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"
            ))
        }
        overrides.append(("/docProps/core.xml", OOXMLPackage.corePropertiesContentType))
        overrides.append(("/docProps/app.xml", OOXMLPackage.extendedPropertiesContentType))
        zip.addFile("[Content_Types].xml", data: OOXMLPackage.contentTypesXML(
            defaults: [
                ("rels", "application/vnd.openxmlformats-package.relationships+xml"),
                ("xml", "application/xml"),
            ],
            overrides: overrides
        ), modified: now)
        zip.addFile("_rels/.rels", data: OOXMLPackage.rootRelationshipsXML(mainPart: "xl/workbook.xml"), modified: now)
        zip.addFile("docProps/app.xml", data: OOXMLPackage.appPropertiesXML(), modified: now)
        zip.addFile("docProps/core.xml", data: OOXMLPackage.corePropertiesXML(date: now), modified: now)
        zip.addFile("xl/workbook.xml", data: workbookXML(names: names), modified: now)

        var relationships = sheets.indices.map { index in
            OOXMLPackage.Relationship(
                id: "rId\(index + 1)",
                type: OOXMLPackage.relationshipNamespace + "/worksheet",
                target: "worksheets/sheet\(index + 1).xml"
            )
        }
        relationships.append(OOXMLPackage.Relationship(
            id: "rId\(sheets.count + 1)", type: OOXMLPackage.relationshipNamespace + "/styles", target: "styles.xml"
        ))
        zip.addFile("xl/_rels/workbook.xml.rels", data: OOXMLPackage.relationshipsXML(relationships), modified: now)
        zip.addFile("xl/styles.xml", data: Data(stylesXML.utf8), modified: now)
        for (index, sheet) in sheets.enumerated() {
            let xml = try worksheetXML(sheet.rows, name: names[index], headerRow: headerRow, selected: index == 0)
            zip.addFile("xl/worksheets/sheet\(index + 1).xml", data: Data(xml.utf8), modified: now)
        }
        return try zip.archiveData()
    }

    // MARK: - 칸 규칙

    /// 숫자 칸으로 쓸지: -?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)? 이고, 유효 숫자 15자리 이하, 유한, 음의 0 아님
    static func isNumeric(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        let count = bytes.count
        guard count > 0, count <= 40 else { return false }
        func isDigit(_ index: Int) -> Bool { index < count && bytes[index] >= 48 && bytes[index] <= 57 }
        var index = 0
        if bytes[0] == UInt8(ascii: "-") { index = 1 }
        guard isDigit(index) else { return false }
        var mantissa: [UInt8] = []
        if bytes[index] == UInt8(ascii: "0") {
            mantissa.append(bytes[index])
            index += 1
            if isDigit(index) { return false }  // "007"
        } else {
            while isDigit(index) { mantissa.append(bytes[index]); index += 1 }
        }
        if index < count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            guard isDigit(index) else { return false }  // "1."
            while isDigit(index) { mantissa.append(bytes[index]); index += 1 }
        }
        if index < count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
            index += 1
            if index < count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
            guard isDigit(index) else { return false }
            while isDigit(index) { index += 1 }
        }
        guard index == count else { return false }
        let significant = mantissa.drop { $0 == UInt8(ascii: "0") }
        guard significant.count <= 15, let value = Double(text), value.isFinite else { return false }
        if value == 0 {
            // "-0" 은 Excel 에서 "0" 이 되고, "1e-400" 은 0 으로 무너진다
            return !text.hasPrefix("-") && significant.isEmpty
        }
        return true
    }

    /// 0 부터 센 열 번호 → "A", "Z", "AA" …
    static func columnName(_ index: Int) -> String {
        var number = index + 1
        var letters: [Character] = []
        while number > 0 {
            let remainder = (number - 1) % 26
            letters.append(Character(Unicode.Scalar(UInt8(65 + remainder))))
            number = (number - 1) / 26
        }
        return String(letters.reversed())
    }

    /// 칸 글자 정리: 줄바꿈 LF 로, XML 에 못 쓰는 문자 제거, 32,767자 제한
    static func normalizedCellText(_ text: String) -> String {
        var text = text
        if text.contains("\r") {
            text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        text = ContainerXML.legal(text)
        if text.utf16.count > maxCellLength {
            var truncated = ""
            var length = 0
            for character in text {
                let size = character.utf16.count
                if length + size > maxCellLength { break }
                truncated.append(character)
                length += size
            }
            text = truncated
        }
        return text
    }

    /// Excel 이 `_xHHHH_` 를 글자 참조로 풀기 때문에 그런 글자 자체는 `_x005F_xHHHH_` 로 쓴다
    static func escapeUnderscoreSequences(_ text: String) -> String {
        guard text.contains("_x") else { return text }
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            if scalars[index] == "_", index + 6 < scalars.count, scalars[index + 1] == "x",
               scalars[(index + 2)...(index + 5)].allSatisfy({ $0.properties.isASCIIHexDigit }), scalars[index + 6] == "_" {
                result.append(contentsOf: "_x005F".unicodeScalars)
            }
            result.append(scalars[index])
            index += 1
        }
        return String(result)
    }

    /// 표시 폭: 한글·CJK·전각·이모지는 2, 나머지 1
    static func displayWidth(_ text: Substring) -> Int {
        text.unicodeScalars.reduce(0) { width, scalar in
            switch scalar.value {
            case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F,
                 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD:
                return width + 2
            case 0x0300...0x036F, 0x200B...0x200F, 0xFE00...0xFE0F:
                return width
            default:
                return width + 1
            }
        }
    }

    /// 시트 이름 규칙 (위 설명)
    static func sanitizedSheetNames(_ names: [String]) -> [String] {
        let forbidden: Set<Character> = ["[", "]", ":", "*", "?", "/", "\\"]
        var used = Set<String>()
        var result: [String] = []
        for (index, raw) in names.enumerated() {
            var name = String(ContainerXML.legal(raw).filter { !forbidden.contains($0) && !$0.isNewline && $0 != "\t" })
            name = name.trimmingCharacters(in: .whitespaces)
            while name.hasPrefix("'") { name.removeFirst() }
            while name.hasSuffix("'") { name.removeLast() }
            name = truncated(name, to: maxSheetNameLength)
            if name.isEmpty { name = "Sheet\(index + 1)" }
            var candidate = name
            var number = 2
            // "History" 는 Excel 이 예약한 이름
            while used.contains(candidate.lowercased()) || candidate.lowercased() == "history" {
                let suffix = " (\(number))"
                candidate = truncated(name, to: maxSheetNameLength - suffix.utf16.count) + suffix
                number += 1
            }
            used.insert(candidate.lowercased())
            result.append(candidate)
        }
        return result
    }

    private static func truncated(_ text: String, to limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        var result = ""
        var length = 0
        for character in text {
            let size = character.utf16.count
            if length + size > limit { break }
            result.append(character)
            length += size
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - 부품

    private static func workbookXML(names: [String]) -> Data {
        var xml = ContainerXML.declaration
        xml += "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
        xml += "xmlns:r=\"\(OOXMLPackage.relationshipNamespace)\">"
        xml += "<bookViews><workbookView activeTab=\"0\"/></bookViews><sheets>"
        for (index, name) in names.enumerated() {
            xml += "<sheet name=\"\(ContainerXML.escapeAttribute(name))\" sheetId=\"\(index + 1)\" r:id=\"rId\(index + 1)\"/>"
        }
        xml += "</sheets></workbook>"
        return Data(xml.utf8)
    }

    /// 스타일 0 기본, 1 굵게, 2 줄 바꿈, 3 굵게 + 줄 바꿈
    private static let stylesXML = ContainerXML.declaration + """
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
    <fonts count="2"><font><sz val="11"/><name val="Calibri"/><family val="2"/></font>\
    <font><b/><sz val="11"/><name val="Calibri"/><family val="2"/></font></fonts>\
    <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>\
    <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>\
    <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>\
    <cellXfs count="4"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>\
    <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/>\
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment wrapText="1"/></xf>\
    <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment wrapText="1"/></xf>\
    </cellXfs>\
    <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>\
    </styleSheet>
    """

    private static func worksheetXML(_ rows: [[String]], name: String, headerRow: Bool, selected: Bool) throws -> String {
        guard rows.count <= maxRows, rows.allSatisfy({ $0.count <= maxColumns }) else {
            throw ContainerFormatError.sheetTooLarge(name)
        }
        var widths: [Int] = []
        var lastRow = 0
        var lastColumn = 0
        var data = ""
        data.reserveCapacity(rows.reduce(0) { $0 + $1.reduce(32) { $0 + $1.utf8.count + 40 } })

        for (rowIndex, row) in rows.enumerated() {
            var cells = ""
            let isHeader = headerRow && rowIndex == 0
            for (columnIndex, raw) in row.enumerated() {
                let text = normalizedCellText(raw)
                guard !text.isEmpty else { continue }
                let reference = columnName(columnIndex) + String(rowIndex + 1)
                let wraps = text.contains("\n")
                let style = isHeader ? (wraps ? 3 : 1) : (wraps ? 2 : 0)
                let styleAttribute = style == 0 ? "" : " s=\"\(style)\""
                if isNumeric(text) {
                    cells += "<c r=\"\(reference)\"\(styleAttribute)><v>\(text)</v></c>"
                } else {
                    let first = text.unicodeScalars.first, last = text.unicodeScalars.last
                    let preserve = [first, last].contains { $0.map { $0.properties.isWhitespace } ?? false }
                    let space = preserve ? " xml:space=\"preserve\"" : ""
                    let escaped = ContainerXML.escapeText(escapeUnderscoreSequences(text))
                    cells += "<c r=\"\(reference)\" t=\"inlineStr\"\(styleAttribute)><is><t\(space)>\(escaped)</t></is></c>"
                }
                while widths.count <= columnIndex { widths.append(0) }
                let widest = text.split(separator: "\n", omittingEmptySubsequences: false).map(displayWidth).max() ?? 0
                widths[columnIndex] = max(widths[columnIndex], widest + (isHeader ? 1 : 0))
                lastColumn = max(lastColumn, columnIndex + 1)
            }
            guard !cells.isEmpty else { continue }
            lastRow = rowIndex + 1
            data += "<row r=\"\(rowIndex + 1)\">\(cells)</row>"
        }

        var xml = ContainerXML.declaration
        xml += "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
        xml += "xmlns:r=\"\(OOXMLPackage.relationshipNamespace)\">"
        let dimension = lastRow == 0 ? "A1" : "A1:\(columnName(max(lastColumn, 1) - 1))\(lastRow)"
        xml += "<dimension ref=\"\(dimension)\"/>"
        let tab = selected ? " tabSelected=\"1\"" : ""
        if headerRow, lastRow > 1 {
            xml += "<sheetViews><sheetView\(tab) workbookViewId=\"0\">"
            xml += "<pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/>"
            xml += "<selection pane=\"bottomLeft\" activeCell=\"A2\" sqref=\"A2\"/></sheetView></sheetViews>"
        } else {
            xml += "<sheetViews><sheetView\(tab) workbookViewId=\"0\"/></sheetViews>"
        }
        xml += "<sheetFormatPr defaultRowHeight=\"15\"/>"
        if !widths.isEmpty {
            xml += "<cols>"
            for (index, width) in widths.enumerated() {
                let value = min(60, max(8, width + 2))
                xml += "<col min=\"\(index + 1)\" max=\"\(index + 1)\" width=\"\(value)\" customWidth=\"1\"/>"
            }
            xml += "</cols>"
        }
        xml += data.isEmpty ? "<sheetData/>" : "<sheetData>\(data)</sheetData>"
        xml += "</worksheet>"
        return xml
    }
}
