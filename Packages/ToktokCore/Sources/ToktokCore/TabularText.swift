import Foundation

/// CSV/TSV 텍스트 표 (RFC 4180). CSV↔TSV↔XLSX↔HTML 변환의 공통 바탕이다. 값 입력 → 값 출력.
///
/// 글자 단위가 아니라 유니코드 스칼라 단위로 읽는다. Swift 의 `Character` 는 "\r\n" 을 한 글자로 묶고,
/// 따옴표 뒤에 결합 문자가 오면 따옴표가 다른 글자가 되어 버리기 때문이다.
public enum TabularText {
    /// RFC 4180 파서.
    /// - 따옴표로 감싼 칸 안에서는 `""` 가 따옴표 하나, 구분자와 줄바꿈은 글자 그대로다.
    /// - 줄 끝은 CRLF, LF, CR 모두 받는다. 맨 앞 UTF-8 BOM 은 버린다.
    /// - 마지막 줄바꿈 하나는 빈 행을 만들지 않는다. 가운데 빈 줄은 빈 칸 하나짜리 행 `[""]` 으로 남는다.
    /// - 빈 입력(또는 BOM 만) → `[]`.
    /// - 닫히지 않은 따옴표는 끝까지를 그 칸으로 본다. 칸 중간의 따옴표, 닫는 따옴표 뒤의 글자는 그대로 붙인다 (관대하게).
    public static func parse(_ text: String, delimiter: Character) -> [[String]] {
        guard let separator = delimiter.unicodeScalars.first else { return [] }
        let view = text.unicodeScalars
        var index = view.startIndex
        if index != view.endIndex, view[index] == "\u{FEFF}" { index = view.index(after: index) }

        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false
        var fieldWasQuoted = false
        // 마지막 줄바꿈 뒤에 아무것도 없으면 빈 행을 만들지 않기 위한 표시
        var rowStarted = false

        func endField() {
            row.append(String(field))
            field = String.UnicodeScalarView()
            fieldWasQuoted = false
        }

        while index != view.endIndex {
            let scalar = view[index]
            index = view.index(after: index)

            if inQuotes {
                if scalar == "\"" {
                    if index != view.endIndex, view[index] == "\"" {
                        field.append("\"")
                        index = view.index(after: index)
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(scalar)
                }
                continue
            }

            if scalar == "\"", field.isEmpty, !fieldWasQuoted {
                inQuotes = true
                fieldWasQuoted = true
                rowStarted = true
            } else if scalar == separator {
                endField()
                rowStarted = true
            } else if scalar == "\r" || scalar == "\n" {
                if scalar == "\r", index != view.endIndex, view[index] == "\n" {
                    index = view.index(after: index)
                }
                endField()
                rows.append(row)
                row = []
                rowStarted = false
            } else {
                field.append(scalar)
                rowStarted = true
            }
        }
        if rowStarted {
            endField()
            rows.append(row)
        }
        return rows
    }

    /// 구분자 추측: 따옴표 밖에서 센 "," "\t" ";" 의 개수를 앞쪽 비어 있지 않은 최대 10줄에서 본다.
    /// 줄마다 개수가 같은(최빈값과 같은 줄이 가장 많은) 후보가 이기고, 같으면 최빈 개수가 큰 쪽, 그래도 같으면 "," → "\t" → ";" 순.
    /// 어느 후보도 나오지 않으면 ",".
    public static func detectDelimiter(_ text: String) -> Character {
        let candidates: [(scalar: Unicode.Scalar, character: Character)] = [(",", ","), ("\t", "\t"), (";", ";")]
        var lines: [[Int]] = []
        var counts = Array(repeating: 0, count: candidates.count)
        var inQuotes = false
        var lineHasContent = false

        func endLine() {
            if lineHasContent { lines.append(counts) }
            counts = Array(repeating: 0, count: candidates.count)
            lineHasContent = false
        }

        for scalar in text.unicodeScalars {
            if lines.count >= sampleLineLimit { break }
            if scalar == "\"" {
                inQuotes.toggle()
                lineHasContent = true
                continue
            }
            if inQuotes { continue }
            if scalar == "\r" || scalar == "\n" {
                endLine()
                continue
            }
            if let slot = candidates.firstIndex(where: { $0.scalar == scalar }) {
                counts[slot] += 1
            }
            if scalar != " ", scalar != "\u{FEFF}" { lineHasContent = true }
        }
        if lines.count < sampleLineLimit { endLine() }

        var best: (character: Character, consistency: Int, mode: Int)?
        for (slot, candidate) in candidates.enumerated() {
            let values = lines.map { $0[slot] }
            guard let mode = modalNonZero(values) else { continue }
            let consistency = values.filter { $0 == mode }.count
            if let current = best,
               (consistency, mode) <= (current.consistency, current.mode) {
                continue
            }
            best = (candidate.character, consistency, mode)
        }
        return best?.character ?? ","
    }

    /// 직렬화. 구분자·따옴표·CR·LF 가 들어 있거나 앞뒤에 공백이 있는 칸은 따옴표로 감싸고, 안의 따옴표는 두 번 쓴다.
    /// 행은 `lineEnding` 으로 잇고, 행이 하나라도 있으면 `lineEnding` 으로 끝난다. 빈 표 → "".
    public static func serialize(_ rows: [[String]], delimiter: Character, lineEnding: String = "\r\n") -> String {
        guard !rows.isEmpty else { return "" }
        let separator = String(delimiter)
        var output = ""
        for row in rows {
            output += row.map { quotedIfNeeded($0, delimiter: delimiter) }.joined(separator: separator)
            output += lineEnding
        }
        return output
    }

    /// 들쭉날쭉한 행을 가장 긴 행의 칸 수에 맞춰 "" 로 채운다.
    public static func rectangular(_ rows: [[String]]) -> [[String]] {
        let width = rows.map(\.count).max() ?? 0
        return rows.map { row in
            row.count < width ? row + Array(repeating: "", count: width - row.count) : row
        }
    }

    /// 표 하나짜리 독립 HTML5 문서 (`<!doctype html>`, `<meta charset="utf-8">`, `<title>`, 작은 인라인 `<style>`).
    /// `headerRow` 면 첫 행을 `<thead>` 의 `<th>` 로 쓴다. 모든 글자는 & < > " ' 를 이스케이프하고,
    /// 칸 안의 줄바꿈은 `white-space: pre-wrap` 으로 보이게 두고, 칸은 24em 까지 글에 맞춰 넓힌다. 들쭉날쭉한 행은 빈 칸으로 채운다.
    public static func htmlTable(_ rows: [[String]], title: String, headerRow: Bool = true) -> String {
        let table = rectangular(rows)
        var html = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <title>\(escapeHTML(title))</title>
        <style>
        body { font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; font-size: 14px; margin: 16px; }
        table { border-collapse: collapse; width: max-content; }
        tr { break-inside: avoid; }
        th, td { border: 1px solid #c8c8c8; padding: 4px 8px; text-align: left; vertical-align: top; white-space: pre-wrap; max-width: 24em; overflow-wrap: anywhere; }
        th { background: #f2f2f2; font-weight: 600; }
        </style>
        </head>
        <body>
        <table>

        """
        var body = table[...]
        if headerRow, let header = body.first {
            html += "<thead>\n" + htmlRow(header, cellTag: "th") + "</thead>\n"
            body = body.dropFirst()
        }
        if !body.isEmpty {
            html += "<tbody>\n"
            for row in body { html += htmlRow(row, cellTag: "td") }
            html += "</tbody>\n"
        }
        html += "</table>\n</body>\n</html>\n"
        return html
    }

    /// GitHub 식 Markdown 표. 첫 행이 머리글이고, 칸 안의 `|` 는 `\|`, 줄바꿈(CRLF/LF/CR)은 `<br>` 로 바꾼다.
    /// 들쭉날쭉한 행은 빈 칸으로 채운다. 행이 없거나 칸이 하나도 없으면 "". 결과는 "\n" 으로 끝난다.
    public static func markdownTable(_ rows: [[String]]) -> String {
        let table = rectangular(rows)
        guard let header = table.first, !header.isEmpty else { return "" }
        func line(_ cells: [String]) -> String {
            "| " + cells.map(escapeMarkdownCell).joined(separator: " | ") + " |\n"
        }
        var output = line(header)
        output += "|" + Array(repeating: " --- |", count: header.count).joined() + "\n"
        for row in table.dropFirst() { output += line(row) }
        return output
    }

    // MARK: - 내부

    private static let sampleLineLimit = 10

    /// 0 이 아닌 값 중 가장 자주 나온 값. 횟수가 같으면 큰 값.
    private static func modalNonZero(_ values: [Int]) -> Int? {
        var frequency: [Int: Int] = [:]
        for value in values where value > 0 { frequency[value, default: 0] += 1 }
        return frequency.max { lhs, rhs in
            (lhs.value, lhs.key) < (rhs.value, rhs.key)
        }?.key
    }

    private static func quotedIfNeeded(_ field: String, delimiter: Character) -> String {
        let scalars = field.unicodeScalars
        var needsQuotes = scalars.contains { $0 == "\"" || $0 == "\r" || $0 == "\n" }
        if !needsQuotes {
            let delimiterScalars = delimiter.unicodeScalars
            needsQuotes = delimiterScalars.count == 1
                ? delimiterScalars.first.map { scalars.contains($0) } ?? false
                : field.contains(String(delimiter))
        }
        if !needsQuotes, let first = scalars.first, let last = scalars.last {
            needsQuotes = CharacterSet.whitespacesAndNewlines.contains(first)
                || CharacterSet.whitespacesAndNewlines.contains(last)
        }
        guard needsQuotes else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func htmlRow(_ cells: [String], cellTag: String) -> String {
        "<tr>" + cells.map { "<\(cellTag)>\(escapeHTML($0))</\(cellTag)>" }.joined() + "</tr>\n"
    }

    /// & < > " ' 이스케이프 (속성값과 본문 모두에 안전)
    static func escapeHTML(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\"": output += "&quot;"
            case "'": output += "&#39;"
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    private static func escapeMarkdownCell(_ text: String) -> String {
        var output = ""
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            switch scalar {
            case "|":
                output += "\\|"
            case "\r":
                output += "<br>"
                if index + 1 < scalars.count, scalars[index + 1] == "\n" { index += 1 }
            case "\n":
                output += "<br>"
            default:
                output.unicodeScalars.append(scalar)
            }
            index += 1
        }
        return output
    }
}
