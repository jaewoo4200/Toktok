import Foundation

/// 작은 Markdown → HTML 렌더러 (문서 변환 F-31 용). textutil 이 Markdown 을 읽지 못하므로 HTML 로 먼저 바꾼다.
///
/// 지원: 제목(# … ######), 문단, 줄 끝 두 칸 줄바꿈, **굵게**, *기울임*, ~~취소선~~, `코드`, ``` 코드 블록,
/// -/*/+ 목록, 1. 번호 목록(들여쓴 하위 목록 포함), [글](주소) 링크, ![설명](주소) 이미지, <주소> 자동 링크, > 인용, 가로줄, \ 이스케이프.
/// 표·각주 같은 확장 문법은 문단 텍스트로 남는다.
enum MarkdownHTML {
    /// 완성된 HTML 문서. `includeStyle` 이 참이면 읽기 좋은 기본 스타일을 넣는다 (textutil 로 넘길 때는 뺀다).
    static func render(_ markdown: String, title: String, includeStyle: Bool = true) -> String {
        let body = renderBody(markdown)
        let style = includeStyle ? "\n<style>\(stylesheet)</style>" : ""
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>\(escape(title))</title>\(style)
        </head><body>
        \(body)</body></html>

        """
    }

    /// 본문 HTML 만
    static func renderBody(_ markdown: String) -> String {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\t", with: "    ") }
        return renderBlocks(lines)
    }

    private static let stylesheet = """
    body{font-family:-apple-system,"Apple SD Gothic Neo",sans-serif;max-width:46em;margin:2em auto;padding:0 1em;line-height:1.6;color:#222}\
    pre{background:#f5f5f7;padding:.8em 1em;border-radius:6px;overflow:auto}\
    code{font-family:Menlo,monospace;font-size:.92em}\
    blockquote{border-left:4px solid #ddd;margin:1em 0;padding:0 1em;color:#555}\
    img{max-width:100%}
    """

    // MARK: - 블록

    private static func renderBlocks(_ lines: [String]) -> String {
        var html = ""
        var paragraph: [String] = []
        var i = 0

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let joined = paragraph.enumerated().map { index, line -> String in
                // 줄 끝 두 칸 이상 = 줄바꿈
                let isLast = index == paragraph.count - 1
                if !isLast, line.hasSuffix("  ") {
                    return inline(line.trimmingCharacters(in: .whitespaces)) + "<br>"
                }
                return inline(line.trimmingCharacters(in: .whitespaces))
            }.joined(separator: "\n")
            html += "<p>\(joined)</p>\n"
            paragraph.removeAll()
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // 코드 블록 ``` / ~~~
            if let fence = fenceMarker(trimmed) {
                flushParagraph()
                let language = trimmed.dropFirst(fence.count).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i])
                    i += 1
                }
                i += 1 // 닫는 줄
                let classAttribute = language.isEmpty ? "" : " class=\"language-\(escape(String(language.prefix(while: { !$0.isWhitespace }))))\""
                html += "<pre><code\(classAttribute)>\(escape(code.joined(separator: "\n")))</code></pre>\n"
                continue
            }

            // 제목
            if let (level, text) = heading(trimmed) {
                flushParagraph()
                html += "<h\(level)>\(inline(text))</h\(level)>\n"
                i += 1
                continue
            }

            // 가로줄 (목록보다 먼저: "* * *")
            if isHorizontalRule(trimmed) {
                flushParagraph()
                html += "<hr>\n"
                i += 1
                continue
            }

            // 인용
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoted: [String] = []
                while i < lines.count {
                    let current = lines[i].trimmingCharacters(in: .whitespaces)
                    guard current.hasPrefix(">") else { break }
                    var content = current.dropFirst()
                    if content.hasPrefix(" ") { content = content.dropFirst() }
                    quoted.append(String(content))
                    i += 1
                }
                html += "<blockquote>\n\(renderBlocks(quoted))</blockquote>\n"
                continue
            }

            // 목록
            if let marker = listMarker(line), marker.indent < 4 {
                flushParagraph()
                let (listHTML, next) = renderList(lines, from: i, ordered: marker.ordered)
                html += listHTML
                i = next
                continue
            }

            paragraph.append(line)
            i += 1
        }
        flushParagraph()
        return html
    }

    /// 같은 종류의 목록 항목이 이어지는 동안 모아 <ul>/<ol> 로. 항목 아래 들여쓴 줄은 그 항목의 내용(하위 목록 등)이다.
    private static func renderList(_ lines: [String], from start: Int, ordered: Bool) -> (String, Int) {
        var items: [[String]] = []
        var i = start
        var startNumber: Int?
        let baseIndent = listMarker(lines[start])?.indent ?? 0

        while i < lines.count {
            let line = lines[i]
            if let marker = listMarker(line), marker.indent <= baseIndent + 1 {
                guard marker.ordered == ordered else { break }
                if ordered, startNumber == nil { startNumber = marker.number }
                items.append([marker.content])
                i += 1
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                // 빈 줄 다음에 들여쓴 내용이나 다음 항목이 오면 목록이 이어진다
                var next = i + 1
                while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).isEmpty { next += 1 }
                if next < lines.count, !items.isEmpty,
                   indentation(of: lines[next]) > baseIndent + 1 || listMarker(lines[next]).map({ $0.ordered == ordered && $0.indent <= baseIndent + 1 }) == true {
                    items[items.count - 1].append("")
                    i += 1
                    continue
                }
                break
            }
            // 들여쓴 줄은 현재 항목의 내용, 들여쓰지 않은 줄은 이어 쓴 문단(게으른 연속)
            guard !items.isEmpty else { break }
            if indentation(of: line) > baseIndent {
                items[items.count - 1].append(String(line.dropFirst(min(indentation(of: line), baseIndent + contentOffset(ordered)))))
            } else if fenceMarker(trimmed) == nil, heading(trimmed) == nil, !trimmed.hasPrefix(">"), !isHorizontalRule(trimmed) {
                items[items.count - 1].append(trimmed)
            } else {
                break
            }
            i += 1
        }

        let tag = ordered ? "ol" : "ul"
        let startAttribute = ordered && (startNumber ?? 1) != 1 ? " start=\"\(startNumber ?? 1)\"" : ""
        var html = "<\(tag)\(startAttribute)>\n"
        for item in items {
            let hasBlocks = item.dropFirst().contains { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return t.isEmpty || listMarker(line) != nil || fenceMarker(t) != nil || t.hasPrefix(">")
            }
            if hasBlocks {
                // 첫 줄은 문단 태그 없이, 나머지는 블록으로
                var rest = Array(item.dropFirst())
                var firstLines = [item[0]]
                while let line = rest.first, !line.trimmingCharacters(in: .whitespaces).isEmpty, listMarker(line) == nil,
                      fenceMarker(line.trimmingCharacters(in: .whitespaces)) == nil {
                    firstLines.append(line)
                    rest.removeFirst()
                }
                let first = firstLines.map { inline($0.trimmingCharacters(in: .whitespaces)) }.joined(separator: "\n")
                html += "<li>\(first)\n\(renderBlocks(rest))</li>\n"
            } else {
                let text = item.map { inline($0.trimmingCharacters(in: .whitespaces)) }.joined(separator: "\n")
                html += "<li>\(text)</li>\n"
            }
        }
        html += "</\(tag)>\n"
        return (html, i)
    }

    private static func contentOffset(_ ordered: Bool) -> Int { ordered ? 3 : 2 }

    private static func indentation(of line: String) -> Int {
        line.prefix(while: { $0 == " " }).count
    }

    private static func fenceMarker(_ trimmed: String) -> String? {
        if trimmed.hasPrefix("```") { return "```" }
        if trimmed.hasPrefix("~~~") { return "~~~" }
        return nil
    }

    private static func heading(_ trimmed: String) -> (Int, String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // 닫는 # 들 ("## 제목 ##")
        while text.hasSuffix("#") { text.removeLast() }
        return (hashes, text.trimmingCharacters(in: .whitespaces))
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private struct ListMarker {
        var indent: Int
        var ordered: Bool
        var number: Int
        var content: String
    }

    private static func listMarker(_ line: String) -> ListMarker? {
        let indent = indentation(of: line)
        let rest = line.dropFirst(indent)
        if let first = rest.first, "-*+".contains(first) {
            let after = rest.dropFirst()
            guard after.first == " " else { return nil }
            return ListMarker(indent: indent, ordered: false, number: 0, content: after.trimmingCharacters(in: .whitespaces))
        }
        let digits = rest.prefix(while: \.isASCIIDigit)
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let after = rest.dropFirst(digits.count)
        guard let delimiter = after.first, delimiter == "." || delimiter == ")", after.dropFirst().first == " " else { return nil }
        return ListMarker(indent: indent, ordered: true, number: Int(digits) ?? 1, content: after.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }

    // MARK: - 인라인

    /// 인라인 문법을 HTML 로. 코드 조각과 \ 이스케이프는 자리표시자로 빼 두었다가 마지막에 되돌린다.
    static func inline(_ text: String) -> String {
        var placeholders: [String] = []
        func hold(_ html: String) -> String {
            placeholders.append(html)
            return "\u{0}\(placeholders.count - 1)\u{0}"
        }

        // 1) 코드 조각
        var working = ""
        var chars = Array(text)
        var index = 0
        while index < chars.count {
            if chars[index] == "\\", index + 1 < chars.count, "\\`*_{}[]()#+-.!>~|<".contains(chars[index + 1]) {
                working += hold(escape(String(chars[index + 1])))
                index += 2
                continue
            }
            if chars[index] == "`" {
                var run = 0
                while index + run < chars.count, chars[index + run] == "`" { run += 1 }
                if let close = findBacktickRun(chars, from: index + run, length: run) {
                    var code = String(chars[(index + run)..<close])
                    if code.hasPrefix(" "), code.hasSuffix(" "), code.count >= 2 { code = String(code.dropFirst().dropLast()) }
                    working += hold("<code>\(escape(code))</code>")
                    index = close + run
                    continue
                }
                working += String(repeating: "`", count: run)
                index += run
                continue
            }
            working.append(chars[index])
            index += 1
        }
        chars = []

        // 2) 나머지는 이스케이프한 뒤 문법을 바꾼다
        var html = escape(working)
        html = replace(html, #"!\[([^\]]*)\]\(([^)\s]+)(?:\s+&quot;[^)]*&quot;)?\)"#, "<img src=\"$2\" alt=\"$1\">")
        html = replace(html, #"\[([^\]]+)\]\(([^)\s]+)(?:\s+&quot;[^)]*&quot;)?\)"#, "<a href=\"$2\">$1</a>")
        html = replace(html, #"&lt;((?:https?|mailto):[^\s&]+)&gt;"#, "<a href=\"$1\">$1</a>")
        html = replace(html, #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#, "<strong>$1</strong>")
        html = replace(html, #"(?<![\w_])__(?=\S)(.+?)(?<=\S)__(?![\w_])"#, "<strong>$1</strong>")
        html = replace(html, #"(?<![\*\w])\*(?=[^\s\*])(.+?)(?<=[^\s\*])\*(?![\*\w])"#, "<em>$1</em>")
        html = replace(html, #"(?<![_\w])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![_\w])"#, "<em>$1</em>")
        html = replace(html, #"~~(?=\S)(.+?)(?<=\S)~~"#, "<del>$1</del>")

        // 3) 자리표시자 되돌리기
        for (number, value) in placeholders.enumerated() {
            html = html.replacingOccurrences(of: "\u{0}\(number)\u{0}", with: value)
        }
        return html
    }

    private static func findBacktickRun(_ chars: [Character], from start: Int, length: Int) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == "`" {
                var run = 0
                while i + run < chars.count, chars[i + run] == "`" { run += 1 }
                if run == length { return i }
                i += run
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func replace(_ text: String, _ pattern: String, _ template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(character)
            }
        }
        return out
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
