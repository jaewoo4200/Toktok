import Foundation

/// .xlsx → 시트별 글자 표. XLSX → CSV 변환에 쓴다. 시트·공유 문자열은 XMLParser 로 흘려 읽는다.
///
/// 규칙
/// - 시트는 workbook.xml 순서. 대상은 workbook.xml.rels 로 찾는다 ("/xl/…" 절대·상대 모두). 차트 시트는 건너뛰고,
///   부품이 없는 시트는 빈 시트로 둔다. 관계 파일이 없으면 관례 경로(xl/worksheets/sheetN.xml)를 쓴다.
/// - 칸 글자: 공유 문자열(서식 있는 글자는 <r><t> 를 이어 붙이고 윗주 <rPh> 는 뺀다), inlineStr, 수식 결과 t="str",
///   논리값 "TRUE"/"FALSE", 오류는 쓰인 그대로(#N/A). `_xHHHH_` 이스케이프는 푼다.
/// - 숫자는 <v> 에 쓰인 그대로. 단 "3.0" 처럼 정수 값이면 "3", 유효 숫자가 15자리를 넘으면(0.30000000000000004)
///   Excel 이 보여 주는 15자리로 줄인다.
/// - 날짜: 칸 스타일(styles.xml cellXfs → numFmtId)이 내장 날짜·시각 형식(14–22, 45–47, 동아시아 27–36·50–58)이거나
///   따옴표·[대괄호] 밖에 y/m/d/h/s 가 있는 사용자 형식이면 일련번호를 "yyyy-MM-dd" 로 (시각이 있는 형식은 " HH:mm",
///   초가 있으면 " HH:mm:ss"). 시각만 있는 형식은 "HH:mm(:ss)" 만. 1900 체계(1900-02-29 버그 포함)와 date1904 를 따른다.
/// - 빈 칸(A1, C1 → B1 = "")과 빈 행은 채우고, 행은 마지막 값 있는 칸까지, 끝의 빈 행은 버린다.
enum XLSXReader {
    static func sheets(at url: URL) throws -> [XLSXWriter.Sheet] {
        try sheets(in: try ZipReader(url: url))
    }

    static func sheets(in zip: ZipReader) throws -> [XLSXWriter.Sheet] {
        let workbookPath = try OOXMLPackage.mainDocumentPath(in: zip) ?? "xl/workbook.xml"
        guard zip.contains(workbookPath) else { throw ContainerFormatError.notSpreadsheet }
        let workbook = try ContainerXML.elements(in: try zip.data(for: workbookPath), part: workbookPath)
        let date1904 = workbook.first { $0.name == "workbookPr" }?.attribute("date1904").map(isTrue) ?? false
        let relationships = try OOXMLPackage.readRelationships(for: workbookPath, in: zip)
        let directory = PackagePath.directory(of: workbookPath)

        func part(ofType suffix: String, fallback: String) -> String? {
            let target = relationships.values.first { $0.type.hasSuffix(suffix) }?.target
                ?? PackagePath.normalize(directory + "/" + fallback)
            return zip.contains(target) ? target : nil
        }
        let sharedStrings = try part(ofType: "/sharedStrings", fallback: "sharedStrings.xml")
            .map { try parseSharedStrings(try zip.data(for: $0), part: $0) } ?? []
        let dateStyles = try part(ofType: "/styles", fallback: "styles.xml")
            .map { try parseDateStyles(try zip.data(for: $0), part: $0) } ?? [:]

        var result: [XLSXWriter.Sheet] = []
        let sheetElements = workbook.filter { $0.name == "sheet" && $0.parent == "sheets" }
        for (index, element) in sheetElements.enumerated() {
            let name = element.attribute("name") ?? "Sheet\(index + 1)"
            let relationship = element.prefixedAttribute("id").flatMap { relationships[$0] }
            if let type = relationship?.type, type.hasSuffix("/chartsheet") || type.hasSuffix("/dialogsheet") { continue }
            let path = relationship?.target ?? PackagePath.normalize(directory + "/worksheets/sheet\(index + 1).xml")
            guard zip.contains(path) else {
                result.append(XLSXWriter.Sheet(name: name, rows: []))
                continue
            }
            let rows = try parseWorksheet(
                try zip.data(for: path), part: path,
                sharedStrings: sharedStrings, dateStyles: dateStyles, date1904: date1904
            )
            result.append(XLSXWriter.Sheet(name: name, rows: rows))
        }
        return result
    }

    private static func isTrue(_ value: String) -> Bool {
        value == "1" || value.lowercased() == "true"
    }

    // MARK: - 공유 문자열

    static func parseSharedStrings(_ data: Data, part: String) throws -> [String] {
        let delegate = SharedStringsParser()
        try run(delegate, on: data, part: part)
        return delegate.strings
    }

    // MARK: - 날짜 스타일

    /// 날짜·시각 형식이 무엇을 보여 주는지
    struct DateFormat: Sendable, Equatable {
        var hasDate: Bool
        var hasTime: Bool
        var hasSeconds: Bool
        /// 시각 표시를 값으로 정한다 (뜻이 지역마다 다른 동아시아 내장 형식)
        var timeFromValue: Bool = false
        /// [h] 경과 시간 (24시를 넘겨 센다)
        var elapsedHours: Bool = false
    }

    /// cellXfs 순서 번호 → 날짜 형식 (날짜가 아닌 스타일은 없다)
    static func parseDateStyles(_ data: Data, part: String) throws -> [Int: DateFormat] {
        let elements = try ContainerXML.elements(in: data, part: part)
        var codes: [Int: String] = [:]
        for element in elements where element.name == "numFmt" {
            if let id = element.attribute("numFmtId").flatMap({ Int($0) }), let code = element.attribute("formatCode") {
                codes[id] = code
            }
        }
        var result: [Int: DateFormat] = [:]
        let formats = elements.filter { $0.name == "xf" && $0.parent == "cellXfs" }
        for (index, xf) in formats.enumerated() {
            let id = xf.attribute("numFmtId").flatMap { Int($0) } ?? 0
            if let format = dateFormat(numFmtID: id, formatCode: codes[id]) { result[index] = format }
        }
        return result
    }

    /// 사용자 형식 코드가 있으면 그것으로, 없으면 내장 번호로 판정
    static func dateFormat(numFmtID: Int, formatCode: String?) -> DateFormat? {
        if let formatCode { return dateFormat(code: formatCode) }
        switch numFmtID {
        case 14...17: return DateFormat(hasDate: true, hasTime: false, hasSeconds: false)
        case 18, 20: return DateFormat(hasDate: false, hasTime: true, hasSeconds: false)
        case 19, 21, 45, 47: return DateFormat(hasDate: false, hasTime: true, hasSeconds: true)
        case 46: return DateFormat(hasDate: false, hasTime: true, hasSeconds: true, elapsedHours: true)
        case 22: return DateFormat(hasDate: true, hasTime: true, hasSeconds: false)
        case 27...36, 50...58: return DateFormat(hasDate: true, hasTime: false, hasSeconds: false, timeFromValue: true)
        default: return nil
        }
    }

    /// 형식 코드 분석: 따옴표 안, [대괄호] 안, \ 다음, _·* 다음 글자와 AM/PM 은 무시한다.
    /// m 은 h 바로 뒤나 s 바로 앞이면 분, 아니면 월.
    static func dateFormat(code: String) -> DateFormat? {
        var runs: [(letter: Character, count: Int)] = []
        var elapsed = false
        var characters = Array(code)
        // 첫 구역(양수)만 본다
        if let semicolon = firstUnquotedSemicolon(characters) { characters = Array(characters[..<semicolon]) }
        var index = 0
        var lastWasLetter = false
        while index < characters.count {
            let character = characters[index]
            switch character {
            case "\"":
                index += 1
                while index < characters.count, characters[index] != "\"" { index += 1 }
                lastWasLetter = false
            case "[":
                let start = index + 1
                while index < characters.count, characters[index] != "]" { index += 1 }
                let inside = String(characters[min(start, characters.count)..<min(index, characters.count)]).lowercased()
                if !inside.isEmpty, inside.allSatisfy({ $0 == "h" || $0 == "m" || $0 == "s" }) {
                    elapsed = true
                    runs.append((inside.first ?? "h", inside.count))
                }
                lastWasLetter = false
            case "\\", "_", "*":
                index += 1
                lastWasLetter = false
            default:
                let rest = String(characters[index...]).lowercased()
                if rest.hasPrefix("am/pm") {
                    index += 4
                    lastWasLetter = false
                } else if rest.hasPrefix("a/p") {
                    index += 2
                    lastWasLetter = false
                } else {
                    let lower = Character(character.lowercased())
                    if "ymdhs".contains(lower) {
                        if lastWasLetter, let previous = runs.last, previous.letter == lower {
                            runs[runs.count - 1].count += 1
                        } else {
                            runs.append((lower, 1))
                        }
                        lastWasLetter = true
                    } else {
                        lastWasLetter = false
                    }
                }
            }
            index += 1
        }
        guard !runs.isEmpty else { return nil }
        var hasDate = false
        var hasTime = false
        var hasSeconds = false
        for (position, run) in runs.enumerated() {
            switch run.letter {
            case "y", "d": hasDate = true
            case "h": hasTime = true
            case "s": hasTime = true; hasSeconds = true
            case "m":
                let afterHour = position > 0 && runs[position - 1].letter == "h"
                let beforeSecond = position + 1 < runs.count && runs[position + 1].letter == "s"
                if afterHour || beforeSecond { hasTime = true } else { hasDate = true }
            default: break
            }
        }
        return DateFormat(hasDate: hasDate, hasTime: hasTime, hasSeconds: hasSeconds, elapsedHours: elapsed && !hasDate)
    }

    private static func firstUnquotedSemicolon(_ characters: [Character]) -> Int? {
        var quoted = false
        var bracketed = false
        var index = 0
        while index < characters.count {
            switch characters[index] {
            case "\"" where !bracketed: quoted.toggle()
            case "[" where !quoted: bracketed = true
            case "]" where !quoted: bracketed = false
            case "\\" where !quoted: index += 1
            case ";" where !quoted && !bracketed: return index
            default: break
            }
            index += 1
        }
        return nil
    }

    /// 일련번호 → 날짜 글자. 음수·9999-12-31 너머는 nil (숫자 그대로 둔다).
    static func formatSerial(_ serial: Double, format: DateFormat, date1904: Bool) -> String? {
        guard serial.isFinite, serial >= 0, serial < 2_958_466 else { return nil }
        // 초 단위로 반올림해 0.9999999 같은 부동소수 오차가 59.999초로 보이지 않게
        let totalSeconds = Int((serial * 86_400).rounded())
        let days = totalSeconds / 86_400
        let seconds = totalSeconds % 86_400
        let hour = seconds / 3_600, minute = seconds % 3_600 / 60, second = seconds % 60

        let showTime = format.hasTime || (format.timeFromValue && seconds != 0)
        let showSeconds = format.hasSeconds || (format.timeFromValue && second != 0)
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        let time = showSeconds ? "\(two(hour)):\(two(minute)):\(two(second))" : "\(two(hour)):\(two(minute))"

        if !format.hasDate && !format.timeFromValue {
            guard format.elapsedHours else { return time }
            let hours = days * 24 + hour
            return format.hasSeconds ? "\(hours):\(two(minute)):\(two(second))" : "\(hours):\(two(minute))"
        }
        let date: String
        if date1904 {
            date = civilDate(daysFromEpoch: daysFromCivil(1904, 1, 1) + days)
        } else if days == 60 {
            date = "1900-02-29"  // Excel 이 윤년으로 잘못 아는 날 (Lotus 호환)
        } else if days < 60 {
            date = civilDate(daysFromEpoch: daysFromCivil(1899, 12, 31) + days)
        } else {
            date = civilDate(daysFromEpoch: daysFromCivil(1899, 12, 30) + days)
        }
        return showTime ? "\(date) \(time)" : date
    }

    /// 1970-01-01 부터의 날 수 (그레고리력, Howard Hinnant 의 days_from_civil)
    static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// 1970-01-01 부터의 날 수 → "yyyy-MM-dd"
    static func civilDate(daysFromEpoch: Int) -> String {
        let z = daysFromEpoch + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let mp = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        let yearText = String(year)
        let paddedYear = String(repeating: "0", count: max(0, 4 - yearText.count)) + yearText
        return "\(paddedYear)-\(month < 10 ? "0" : "")\(month)-\(day < 10 ? "0" : "")\(day)"
    }

    // MARK: - 숫자·글자

    /// "3.0" → "3", 유효 숫자 15자리 넘는 값은 15자리로 (Excel 표시와 같게)
    static func normalizedNumber(_ text: String) -> String {
        var text = text
        let digits = text.drop { $0 == "-" }.prefix { $0 != "e" && $0 != "E" }.filter(\.isNumber)
        if digits.drop(while: { $0 == "0" }).count > 15, let value = Double(text), value.isFinite {
            text = String(format: "%.15g", value)
        }
        if let dot = text.firstIndex(of: "."), !text.contains("e"), !text.contains("E"),
           text[text.index(after: dot)...].allSatisfy({ $0 == "0" }) {
            text = String(text[..<dot])
            if text == "-0" { text = "0" }
        }
        return text
    }

    /// `_xHHHH_` → 글자 (`_x005F_` 는 "_")
    static func decodeEscapes(_ text: String) -> String {
        guard text.contains("_x") else { return text }
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            if scalars[index] == "_", index + 6 < scalars.count, scalars[index + 1] == "x", scalars[index + 6] == "_",
               let code = UInt32(String(String.UnicodeScalarView(scalars[(index + 2)...(index + 5)])), radix: 16),
               let scalar = Unicode.Scalar(code) {
                result.append(scalar)
                index += 7
            } else {
                result.append(scalars[index])
                index += 1
            }
        }
        return String(result)
    }

    // MARK: - 시트

    static func parseWorksheet(
        _ data: Data, part: String, sharedStrings: [String], dateStyles: [Int: DateFormat], date1904: Bool
    ) throws -> [[String]] {
        let delegate = WorksheetParser(sharedStrings: sharedStrings, dateStyles: dateStyles, date1904: date1904)
        try run(delegate, on: data, part: part)
        guard let lastRow = delegate.rows.keys.max() else { return [] }
        return (1...lastRow).map { delegate.rows[$0] ?? [] }
    }

    /// "B12" → (열 1, 행 12). 행이 없으면 nil 행.
    static func parseReference(_ reference: String) -> (column: Int, row: Int?)? {
        var column = 0
        var row = 0
        var hasRow = false
        var sawLetter = false
        for scalar in reference.unicodeScalars {
            switch scalar.value {
            case 65...90, 97...122:
                guard !hasRow else { return nil }
                column = column * 26 + Int((scalar.value & 0xDF) - 64)
                sawLetter = true
                if column > XLSXWriter.maxColumns { return nil }
            case 48...57:
                row = row * 10 + Int(scalar.value - 48)
                hasRow = true
                if row > XLSXWriter.maxRows { return nil }
            case 36: continue  // "$A$1"
            default: return nil
            }
        }
        guard sawLetter else { return nil }
        return (column - 1, hasRow ? row : nil)
    }

    private static func run(_ delegate: XMLParserDelegate, on data: Data, part: String) throws {
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { throw ContainerFormatError.malformedXML(part) }
    }
}

// MARK: - 파서

private final class SharedStringsParser: NSObject, XMLParserDelegate {
    var strings: [String] = []
    private var current = ""
    private var inItem = false
    private var inText = false
    private var phoneticDepth = 0

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        switch ContainerXML.localName(elementName) {
        case "si": inItem = true; current = ""
        case "rPh": phoneticDepth += 1
        case "t": inText = inItem && phoneticDepth == 0
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch ContainerXML.localName(elementName) {
        case "si":
            strings.append(XLSXReader.decodeEscapes(current))
            inItem = false
        case "rPh": phoneticDepth = max(0, phoneticDepth - 1)
        case "t": inText = false
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { current += string }
    }
}

private final class WorksheetParser: NSObject, XMLParserDelegate {
    let sharedStrings: [String]
    let dateStyles: [Int: XLSXReader.DateFormat]
    let date1904: Bool
    /// 1부터 센 행 → 칸 글자 (마지막 값 있는 칸까지)
    var rows: [Int: [String]] = [:]

    private var currentRow = 0
    private var nextColumn = 0
    private var inCell = false
    private var cellRow = 0
    private var cellColumn = 0
    private var cellType = "n"
    private var cellStyle = 0
    private var value = ""
    private var inlineText = ""
    private var inValue = false
    private var inInlineString = false
    private var inText = false
    private var phoneticDepth = 0

    init(sharedStrings: [String], dateStyles: [Int: XLSXReader.DateFormat], date1904: Bool) {
        self.sharedStrings = sharedStrings
        self.dateStyles = dateStyles
        self.date1904 = date1904
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        switch ContainerXML.localName(elementName) {
        case "row":
            currentRow = attributeDict["r"].flatMap { Int($0) } ?? currentRow + 1
            nextColumn = 0
        case "c":
            inCell = true
            let reference = attributeDict["r"].flatMap(XLSXReader.parseReference)
            cellColumn = reference?.column ?? nextColumn
            cellRow = reference?.row ?? max(currentRow, 1)
            cellType = attributeDict["t"] ?? "n"
            cellStyle = attributeDict["s"].flatMap { Int($0) } ?? 0
            value = ""
            inlineText = ""
        case "v": inValue = inCell
        case "is": inInlineString = inCell
        case "rPh": phoneticDepth += 1
        case "t": inText = inInlineString && phoneticDepth == 0
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch ContainerXML.localName(elementName) {
        case "v": inValue = false
        case "t": inText = false
        case "is": inInlineString = false
        case "rPh": phoneticDepth = max(0, phoneticDepth - 1)
        case "c":
            guard inCell else { return }
            inCell = false
            nextColumn = cellColumn + 1
            let text = cellText()
            guard !text.isEmpty, cellRow >= 1, cellRow <= XLSXWriter.maxRows,
                  cellColumn >= 0, cellColumn < XLSXWriter.maxColumns else { return }
            var row = rows[cellRow] ?? []
            while row.count <= cellColumn { row.append("") }
            row[cellColumn] = text
            rows[cellRow] = row
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue { value += string } else if inText { inlineText += string }
    }

    private func cellText() -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch cellType {
        case "s":
            guard let index = Int(trimmed), sharedStrings.indices.contains(index) else { return "" }
            return sharedStrings[index]
        case "inlineStr":
            return XLSXReader.decodeEscapes(inlineText.isEmpty ? value : inlineText)
        case "str":
            return XLSXReader.decodeEscapes(value)
        case "b":
            if trimmed == "1" { return "TRUE" }
            if trimmed == "0" { return "FALSE" }
            return trimmed
        case "e", "d":
            return trimmed
        default:
            guard !trimmed.isEmpty else { return "" }
            if let format = dateStyles[cellStyle], let serial = Double(trimmed),
               let date = XLSXReader.formatSerial(serial, format: format, date1904: date1904) {
                return date
            }
            return XLSXReader.normalizedNumber(trimmed)
        }
    }
}
