import Foundation

/// HTML → GitHub 풍 Markdown (내장 변환, F-31). DOCX → HTML(textutil) → Markdown 경로에도 쓴다.
///
/// 파싱은 Foundation 의 `XMLDocument(xmlString:options: [.documentTidyHTML])` (libtidy) 로 한다.
/// tidy 는 닫히지 않은 태그·엔티티를 고쳐 주지만 HTML5 태그(section, article, mark …)를 모르고 지워 버리므로,
/// 넘기기 전에 블록 태그는 div, 글자 태그는 span 으로 바꾼다. svg·math·template 은 통째로 뺀다.
///
/// 규칙
/// - 블록: h1–h6 → "#"…, p, hr → "---", pre → ``` 울타리(내용은 그대로, `class="language-x"` 는 정보 문자열),
///   blockquote → 줄마다 "> "(중첩 가능), ul/ol/li → "- " / "1. "(하위 목록은 표시 너비만큼 2·3칸 들여쓰기, ol 은 start·value 반영),
///   table → GFM 파이프 표(첫 행이 머리글, 셀 안 | 는 \|, 줄바꿈은 <br>, colspan 은 빈 칸으로 채움),
///   dl → **용어** + 두 칸 들여 쓴 설명. div·section 같은 그릇은 투명하다.
/// - 글자: strong/b → **, em/i → *, del/s → ~~, code → `(안에 ` 가 있으면 더 긴 울타리), a → [글](주소)
///   (글이 주소와 같으면 주소만), img → ![대체 글](주소), br → 줄 끝 두 칸 줄바꿈.
/// - 버림: script, style, head, noscript, template, 입력 양식, iframe·object·video 같은 내장물.
/// - 공백: pre 밖에서는 브라우저처럼 연속 공백·줄바꿈을 공백 하나로. 엔티티는 풀린 글자로.
/// - 이스케이프는 최소한: * _(단어 안은 제외) ` [ ] 와 태그·엔티티처럼 보이는 < &, 줄 머리의 # > - + "1." "1)".
/// - 빈 줄은 한 번에 하나까지(코드 블록 안은 그대로), 끝은 줄바꿈 하나. 내용이 없으면 빈 문자열.
enum HTMLToMarkdown {
    static func convert(_ html: String) -> String {
        let prepared = prepare(html)
        guard !prepared.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        guard let document = try? XMLDocument(xmlString: prepared, options: [.documentTidyHTML, .nodePreserveWhitespace]),
              let root = document.rootElement() else {
            return fallback(prepared)
        }
        let body = (root.children ?? []).first { tagName($0) == "body" } ?? root
        return finish(join(blocks(body.children ?? []), tightLists: false))
    }

    // MARK: - 준비

    /// tidy 가 모르는 HTML5 태그 바꾸기, 버릴 덩어리 빼기, 문자 집합 선언 빼기(이미 풀린 문자열이므로 다시 해석하면 글자가 깨진다)
    private static func prepare(_ html: String) -> String {
        var text = html
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = replace(text, #"<\?xml[^>]*\?>"#, "")
        text = replace(text, #"<meta\b[^>]*charset[^>]*>"#, "")
        text = replace(text, #"<(svg|math|template)\b[\s\S]*?</\1\s*>"#, "")
        text = replace(
            text,
            #"<(/?)(section|article|header|footer|main|nav|aside|figure|figcaption|details|summary|hgroup|dialog|search)(?=[\s>/])"#,
            "<$1div"
        )
        text = replace(text, #"<(/?)(mark|time|data|bdi|output|meter|progress|picture)(?=[\s>/])"#, "<$1span")
        text = replace(text, #"</?wbr\s*/?>"#, "")
        return text
    }

    private static func replace(_ text: String, _ pattern: String, _ template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    // MARK: - 태그 분류

    private static let droppedTags: Set<String> = [
        "script", "style", "head", "noscript", "template", "title", "meta", "link", "base",
        "iframe", "frame", "object", "embed", "applet", "param", "canvas", "svg", "math",
        "select", "option", "optgroup", "datalist", "textarea", "button", "input",
        "video", "audio", "source", "track", "map", "area",
    ]

    private static let blockTags: Set<String> = [
        "html", "body", "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "listing", "xmp", "plaintext",
        "blockquote", "ul", "ol", "menu", "dir", "li", "dl", "dt", "dd", "table", "caption", "thead", "tbody",
        "tfoot", "tr", "td", "th", "hr", "center", "form", "fieldset", "legend", "address", "noframes", "frameset",
    ]

    private static func tagName(_ node: XMLNode) -> String {
        (node.localName ?? node.name ?? "").lowercased()
    }

    private static func attribute(_ node: XMLNode, _ name: String) -> String? {
        guard let element = node as? XMLElement else { return nil }
        if let value = element.attribute(forName: name)?.stringValue { return value }
        // 대문자 속성 이름 (tidy 는 보통 소문자로 바꾸지만 혹시)
        return element.attributes?.first { ($0.localName ?? $0.name ?? "").lowercased() == name }?.stringValue
    }

    // MARK: - 블록

    private struct Rendered {
        var text: String
        var isList = false
    }

    /// 형제 노드들 → 블록들. 이어지는 글자·인라인 요소는 모아서 문단 하나로.
    private static func blocks(_ nodes: [XMLNode]) -> [Rendered] {
        var result: [Rendered] = []
        var inline = ""
        func flush() {
            let text = finishInline(inline)
            inline = ""
            if !text.isEmpty { result.append(Rendered(text: escapeLineStarts(text))) }
        }
        for node in nodes {
            switch node.kind {
            case .text:
                inline += inlineText(node.stringValue ?? "")
            case .element:
                let name = tagName(node)
                if droppedTags.contains(name) { continue }
                if blockTags.contains(name) {
                    flush()
                    result += block(node, name: name)
                } else {
                    inline += inlineElement(node, name: name, state: InlineState())
                }
            default:
                continue
            }
        }
        flush()
        return result
    }

    /// 블록들을 잇는다. 목록 항목 안에서는(tightLists) 글 바로 다음의 하위 목록을 빈 줄 없이 붙인다.
    private static func join(_ blocks: [Rendered], tightLists: Bool) -> String {
        var text = ""
        for (index, block) in blocks.enumerated() where !block.text.isEmpty {
            if !text.isEmpty {
                text += tightLists && block.isList && index > 0 && !blocks[index - 1].isList ? "\n" : "\n\n"
            }
            text += block.text
        }
        return text
    }

    private static func block(_ node: XMLNode, name: String) -> [Rendered] {
        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(name.dropFirst()) ?? 1
            let text = finishInline(inlineChildren(node, state: InlineState()), lineBreak: " ")
            return text.isEmpty ? [] : [Rendered(text: String(repeating: "#", count: level) + " " + text)]
        case "pre", "listing", "xmp", "plaintext":
            return [Rendered(text: codeBlock(node))]
        case "blockquote":
            let inner = join(blocks(node.children ?? []), tightLists: false)
            guard !inner.isEmpty else { return [] }
            let quoted = inner.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }
            return [Rendered(text: quoted.joined(separator: "\n"))]
        case "ul", "menu", "dir":
            return list(node, ordered: false).map { [$0] } ?? []
        case "ol":
            return list(node, ordered: true).map { [$0] } ?? []
        case "li":
            // 목록 밖의 항목
            return [Rendered(text: listItem(marker: "-", content: blocks(node.children ?? [])), isList: true)]
        case "table":
            return table(node)
        case "dl":
            return definitionList(node)
        case "dt":
            let text = finishInline(inlineChildren(node, state: InlineState(strong: true)), lineBreak: " ")
            return text.isEmpty ? [] : [Rendered(text: "**" + text + "**")]
        case "hr":
            return [Rendered(text: "---")]
        default:
            // div, section, p, dd, form, 표 밖의 tr/td … 는 투명한 그릇
            return blocks(node.children ?? [])
        }
    }

    /// pre → 울타리 코드 블록. 글자는 그대로 두고 첫 줄바꿈과 끝 줄바꿈만 뺀다.
    private static func codeBlock(_ node: XMLNode) -> String {
        var code = rawText(node)
        if code.hasPrefix("\r\n") { code.removeFirst(2) } else if code.hasPrefix("\n") { code.removeFirst() }
        while let last = code.last, last == "\n" || last == "\r" { code.removeLast() }
        // 정보 문자열: <pre class="language-x"> 또는 <code class="language-x"> / "lang-x"
        var language = ""
        let codeChild = (node.children ?? []).first { tagName($0) == "code" }
        for candidate in [attribute(node, "class"), codeChild.flatMap { attribute($0, "class") }] {
            guard let classes = candidate else { continue }
            for name in classes.split(separator: " ") {
                if name.hasPrefix("language-") { language = String(name.dropFirst("language-".count)) }
                else if name.hasPrefix("lang-") { language = String(name.dropFirst("lang-".count)) }
            }
            if !language.isEmpty { break }
        }
        // 내용의 ``` 보다 긴 울타리
        var longest = 0
        for line in code.components(separatedBy: "\n") {
            let run = line.trimmingCharacters(in: .whitespaces).prefix(while: { $0 == "`" }).count
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return code.isEmpty ? fence + language + "\n" + fence : fence + language + "\n" + code + "\n" + fence
    }

    /// 목록: 항목마다 표시("- " / "n. ")를 붙이고, 둘째 줄부터는 표시 너비만큼 들여 쓴다.
    private static func list(_ node: XMLNode, ordered: Bool) -> Rendered? {
        var number = ordered ? (attribute(node, "start").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 1) : 0
        var items: [String] = []
        var lastMarkerWidth = 2
        for child in node.children ?? [] {
            let content: [Rendered]
            switch child.kind {
            case .text:
                let text = finishInline(inlineText(child.stringValue ?? ""))
                guard !text.isEmpty else { continue }
                content = [Rendered(text: escapeLineStarts(text))]
            case .element:
                let name = tagName(child)
                if droppedTags.contains(name) { continue }
                if ["ul", "ol", "menu", "dir"].contains(name), !items.isEmpty {
                    // 목록 안에 바로 들어온 목록 → 앞 항목의 하위 목록
                    if let nested = list(child, ordered: name == "ol") {
                        let indent = String(repeating: " ", count: lastMarkerWidth)
                        items[items.count - 1] += "\n" + nested.text.components(separatedBy: "\n")
                            .map { $0.isEmpty ? "" : indent + $0 }.joined(separator: "\n")
                    }
                    continue
                }
                if ordered, name == "li", let value = attribute(child, "value").flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) {
                    number = value
                }
                content = name == "li" ? blocks(child.children ?? []) : blocks([child])
            default:
                continue
            }
            let marker = ordered ? "\(number)." : "-"
            lastMarkerWidth = marker.count + 1
            items.append(listItem(marker: marker, content: content))
            number += 1
        }
        return items.isEmpty ? nil : Rendered(text: items.joined(separator: "\n"), isList: true)
    }

    private static func listItem(marker: String, content: [Rendered]) -> String {
        let body = join(content, tightLists: true)
        guard !body.isEmpty else { return marker }
        let indent = String(repeating: " ", count: marker.count + 1)
        let lines = body.components(separatedBy: "\n")
        return ([marker + " " + lines[0]] + lines.dropFirst().map { $0.isEmpty ? "" : indent + $0 }).joined(separator: "\n")
    }

    /// 표 → GFM 파이프 표. thead/tbody/tfoot 안의 tr 을 순서대로 모으고(안쪽 표는 셀 글자로), 첫 행을 머리글로 쓴다.
    /// 정렬은 첫 행 셀의 align 속성이나 style 의 text-align 으로.
    private static func table(_ node: XMLNode) -> [Rendered] {
        var rows: [[String]] = []
        var alignments: [String?] = []
        var caption = ""
        func collect(_ element: XMLNode) {
            for child in element.children ?? [] where child.kind == .element {
                switch tagName(child) {
                case "tr":
                    var cells: [String] = []
                    var aligns: [String?] = []
                    for cell in child.children ?? [] where ["td", "th"].contains(tagName(cell)) {
                        let text = finishInline(inlineChildren(cell, state: InlineState()), lineBreak: "<br>")
                            .replacingOccurrences(of: "|", with: "\\|")
                        let span = max(1, min(50, attribute(cell, "colspan").flatMap { Int($0) } ?? 1))
                        cells.append(text)
                        aligns.append(alignment(of: cell))
                        for _ in 1..<span {
                            cells.append("")
                            aligns.append(nil)
                        }
                    }
                    if rows.isEmpty { alignments = aligns }
                    rows.append(cells)
                case "thead", "tbody", "tfoot":
                    collect(child)
                case "caption":
                    caption = finishInline(inlineChildren(child, state: InlineState()), lineBreak: " ")
                default:
                    continue
                }
            }
        }
        collect(node)
        let columns = rows.map(\.count).max() ?? 0
        guard columns > 0 else { return caption.isEmpty ? [] : [Rendered(text: escapeLineStarts(caption))] }
        func line(_ cells: [String]) -> String {
            let padded = cells + Array(repeating: "", count: columns - cells.count)
            return "| " + padded.joined(separator: " | ") + " |"
        }
        let separator = (0..<columns).map { index -> String in
            switch index < alignments.count ? alignments[index] : nil {
            case "center": return ":---:"
            case "right": return "---:"
            case "left": return ":---"
            default: return "---"
            }
        }
        var lines = [line(rows[0]), "| " + separator.joined(separator: " | ") + " |"]
        lines += rows.dropFirst().map(line)
        var result: [Rendered] = []
        if !caption.isEmpty { result.append(Rendered(text: escapeLineStarts(caption))) }
        result.append(Rendered(text: lines.joined(separator: "\n")))
        return result
    }

    private static func alignment(of cell: XMLNode) -> String? {
        if let align = attribute(cell, "align")?.lowercased().trimmingCharacters(in: .whitespaces),
           ["left", "center", "right"].contains(align) {
            return align
        }
        guard let style = attribute(cell, "style")?.lowercased(),
              let range = style.range(of: #"text-align\s*:\s*(left|center|right)"#, options: .regularExpression) else { return nil }
        return ["left", "center", "right"].first { style[range].hasSuffix($0) }
    }

    /// dl → "**용어**" 다음 줄에 두 칸 들여 쓴 설명. 설명이 여럿이면 줄바꿈으로 잇는다. dl 안의 div 묶음도 풀어 본다.
    private static func definitionList(_ node: XMLNode) -> [Rendered] {
        var groups: [String] = []
        var current: String?
        func visit(_ element: XMLNode) {
            for child in element.children ?? [] where child.kind == .element {
                switch tagName(child) {
                case "dt":
                    if let group = current, !group.isEmpty { groups.append(group) }
                    let term = finishInline(inlineChildren(child, state: InlineState(strong: true)), lineBreak: " ")
                    current = term.isEmpty ? "" : "**" + term + "**"
                case "dd":
                    let body = join(blocks(child.children ?? []), tightLists: true)
                    guard !body.isEmpty else { continue }
                    let indented = body.components(separatedBy: "\n").map { $0.isEmpty ? "" : "  " + $0 }.joined(separator: "\n")
                    if let group = current, !group.isEmpty {
                        current = group + "  \n" + indented
                    } else {
                        current = indented
                    }
                case "div":
                    visit(child)
                default:
                    continue
                }
            }
        }
        visit(node)
        if let group = current, !group.isEmpty { groups.append(group) }
        return groups.map { Rendered(text: $0) }
    }

    // MARK: - 인라인

    /// 이미 강조 안에 있으면 같은 표시를 다시 두르지 않는다 (**** 가 되지 않게)
    private struct InlineState {
        var strong = false
        var emphasis = false
        var strike = false
        var link = false
    }

    /// 줄바꿈 자리표시 (공백 정리가 끝난 뒤 실제 줄바꿈으로 바꾼다)
    private static let lineBreakMark: Character = "\u{E000}"

    private static func inlineChildren(_ node: XMLNode, state: InlineState) -> String {
        var text = ""
        for child in node.children ?? [] {
            switch child.kind {
            case .text:
                text += inlineText(child.stringValue ?? "")
            case .element:
                let name = tagName(child)
                if droppedTags.contains(name) { continue }
                text += inlineElement(child, name: name, state: state)
            default:
                continue
            }
        }
        return text
    }

    private static func inlineElement(_ node: XMLNode, name: String, state: InlineState) -> String {
        switch name {
        case "br":
            return String(lineBreakMark)
        case "img":
            return image(node)
        case "strong", "b":
            var inner = state
            inner.strong = true
            let content = inlineChildren(node, state: inner)
            return state.strong ? content : wrap(content, "**")
        case "em", "i", "cite", "dfn", "var":
            var inner = state
            inner.emphasis = true
            let content = inlineChildren(node, state: inner)
            return state.emphasis ? content : wrap(content, "*")
        case "del", "s", "strike":
            var inner = state
            inner.strike = true
            let content = inlineChildren(node, state: inner)
            return state.strike ? content : wrap(content, "~~")
        case "code", "kbd", "samp", "tt":
            return codeSpan(collapse(plainText(node)))
        case "a":
            return link(node, state: state)
        case "q":
            return "“" + inlineChildren(node, state: state) + "”"
        default:
            let content = inlineChildren(node, state: state)
            // 글자 안에 들어온 블록(예: <a><div>…</div></a>)은 앞뒤를 띄운다
            return blockTags.contains(name) ? " " + content + " " : content
        }
    }

    private static func link(_ node: XMLNode, state: InlineState) -> String {
        var inner = state
        inner.link = true
        let content = inlineChildren(node, state: inner)
        let href = (attribute(node, "href") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !state.link, !href.isEmpty, !href.lowercased().hasPrefix("javascript:") else { return content }
        let (leading, core, trailing) = splitPadding(content)
        guard !core.isEmpty else { return leading + trailing }
        if collapse(plainText(node)).trimmingCharacters(in: .whitespaces) == href {
            return leading + href + trailing
        }
        return leading + "[" + core + "](" + destination(href) + title(node) + ")" + trailing
    }

    private static func image(_ node: XMLNode) -> String {
        let alt = escapeText(collapse(attribute(node, "alt") ?? "").trimmingCharacters(in: .whitespaces))
        guard let source = attribute(node, "src")?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else { return alt }
        return "![" + alt + "](" + destination(source) + title(node) + ")"
    }

    /// 링크 주소: 공백·괄호·꺾쇠는 퍼센트 인코딩 (어느 Markdown 해석기에서도 주소가 끊기지 않게)
    private static func destination(_ url: String) -> String {
        var result = ""
        for character in url {
            switch character {
            case " ": result += "%20"
            case "(": result += "%28"
            case ")": result += "%29"
            case "<": result += "%3C"
            case ">": result += "%3E"
            case "\n", "\r", "\t": continue
            default: result.append(character)
            }
        }
        return result
    }

    private static func title(_ node: XMLNode) -> String {
        guard let title = attribute(node, "title").map({ collapse($0).trimmingCharacters(in: .whitespaces) }), !title.isEmpty else {
            return ""
        }
        return " \"" + title.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// 인라인 코드: 안에 있는 가장 긴 ` 보다 하나 긴 울타리. ` 로 시작·끝나면 한 칸 띄운다.
    private static func codeSpan(_ text: String) -> String {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return text.isEmpty ? "" : " " }
        var longest = 0
        var run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: longest + 1)
        let pad = text.hasPrefix("`") || text.hasSuffix("`") ? " " : ""
        return fence + pad + text + pad + fence
    }

    /// 강조 표시를 두른다. 앞뒤 공백·줄바꿈은 표시 밖으로 뺀다 ("**글 **" 은 강조가 되지 않으므로).
    private static func wrap(_ content: String, _ marker: String) -> String {
        let (leading, core, trailing) = splitPadding(content)
        guard !core.isEmpty else { return content }
        return leading + marker + core + marker + trailing
    }

    private static func splitPadding(_ content: String) -> (String, String, String) {
        let isPadding: (Character) -> Bool = { $0 == " " || $0 == lineBreakMark }
        let leading = String(content.prefix(while: isPadding))
        let rest = content.dropFirst(leading.count)
        let trailingCount = rest.reversed().prefix(while: isPadding).count
        return (leading, String(rest.dropLast(trailingCount)), String(rest.suffix(trailingCount)))
    }

    /// 글자 노드 → 공백을 접고 이스케이프한 Markdown
    private static func inlineText(_ raw: String) -> String {
        escapeText(collapse(raw))
    }

    /// 연속 공백·탭·줄바꿈 → 공백 하나 (U+00A0 같은 줄바꿈 없는 공백은 그대로)
    private static func collapse(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var inSpace = false
        for character in text {
            if character == " " || character == "\t" || character == "\n" || character == "\r" || character == "\u{0C}" || character == "\r\n" {
                if !inSpace { result.append(" ") }
                inSpace = true
            } else {
                result.append(character)
                inSpace = false
            }
        }
        return result
    }

    /// 노드 아래 글자 전부 (코드용, 이스케이프 없음). br 은 줄바꿈.
    private static func plainText(_ node: XMLNode) -> String {
        var text = ""
        for child in node.children ?? [] {
            switch child.kind {
            case .text:
                text += child.stringValue ?? ""
            case .element:
                let name = tagName(child)
                if name == "br" { text += "\n"; continue }
                if droppedTags.contains(name) { continue }
                text += plainText(child)
            default:
                continue
            }
        }
        return text
    }

    /// pre 안의 글자 그대로 (br 은 줄바꿈, 버릴 태그는 뺀다)
    private static func rawText(_ node: XMLNode) -> String {
        plainText(node)
    }

    /// 모은 인라인 글을 문단으로: 공백 접기, 줄바꿈 앞뒤 공백 빼기, 앞뒤 자르기, 줄바꿈 표시를 `lineBreak` 로.
    private static func finishInline(_ text: String, lineBreak: String = "  \n") -> String {
        var result = ""
        var pendingSpace = false
        for character in text {
            if character == " " {
                pendingSpace = true
                continue
            }
            if character == lineBreakMark {
                pendingSpace = false
                result.append(character)
                continue
            }
            if pendingSpace, let last = result.last, last != lineBreakMark { result.append(" ") }
            pendingSpace = false
            result.append(character)
        }
        while let first = result.first, first == lineBreakMark { result.removeFirst() }
        while let last = result.last, last == lineBreakMark { result.removeLast() }
        return result.replacingOccurrences(of: String(lineBreakMark), with: lineBreak)
    }

    // MARK: - 이스케이프

    /// 글 안의 Markdown 특수 문자를 최소한으로 이스케이프: * ` [ ] ~~, 단어 경계의 _,
    /// 태그처럼 보이는 < (뒤에 글자·/·!·?), 엔티티처럼 보이는 & (&amp; &#169;), 문장 부호 앞의 \.
    static func escapeText(_ text: String) -> String {
        let characters = Array(text)
        var result = ""
        result.reserveCapacity(text.utf8.count)
        func isWord(_ index: Int) -> Bool {
            guard characters.indices.contains(index) else { return false }
            return characters[index].isLetter || characters[index].isNumber
        }
        for (index, character) in characters.enumerated() {
            switch character {
            case "*", "`", "[", "]":
                result += "\\" + String(character)
            case "_":
                result += isWord(index - 1) && isWord(index + 1) ? "_" : "\\_"
            case "~":
                let doubled = (index + 1 < characters.count && characters[index + 1] == "~") || (index > 0 && characters[index - 1] == "~")
                result += doubled ? "\\~" : "~"
            case "\\":
                let next = index + 1 < characters.count ? characters[index + 1] : " "
                result += next.isASCII && next.isPunctuation || next.isASCII && next.isSymbol ? "\\\\" : "\\"
            case "<":
                let next = index + 1 < characters.count ? characters[index + 1] : " "
                result += next.isLetter || next == "/" || next == "!" || next == "?" ? "\\<" : "<"
            case "&":
                let rest = String(characters[(index + 1)...].prefix(12))
                result += rest.range(of: #"^(#[0-9]+|#[xX][0-9a-fA-F]+|[A-Za-z][A-Za-z0-9]*);"#, options: .regularExpression) != nil ? "\\&" : "&"
            default:
                result.append(character)
            }
        }
        return result
    }

    /// 줄 머리에서 Markdown 구조로 읽힐 글자를 이스케이프: # > (제목·인용), "- " "+ " (목록), "1. " "1) " (번호 목록),
    /// "---" "===" 만 있는 줄(가로줄·제목 밑줄).
    static func escapeLineStart(_ line: String) -> String {
        guard let first = line.first else { return line }
        if first == "#" || first == ">" { return "\\" + line }
        if first == "-" || first == "+" || first == "=" {
            let second = line.dropFirst().first
            if second == nil || second?.isWhitespace == true || line.allSatisfy({ $0 == first || $0 == " " }) {
                return "\\" + line
            }
            return line
        }
        let digits = line.prefix(while: { $0.isASCII && $0.isNumber })
        if !digits.isEmpty, digits.count <= 9 {
            let rest = line.dropFirst(digits.count)
            if let delimiter = rest.first, delimiter == "." || delimiter == ")" {
                let after = rest.dropFirst().first
                if after == nil || after?.isWhitespace == true {
                    return String(digits) + "\\" + String(rest)
                }
            }
        }
        return line
    }

    /// 여러 줄 글의 줄마다 `escapeLineStart`
    static func escapeLineStarts(_ text: String) -> String {
        guard text.contains("\n") else { return escapeLineStart(text) }
        return text.components(separatedBy: "\n").map(escapeLineStart).joined(separator: "\n")
    }

    // MARK: - 마무리

    /// 빈 줄은 한 번에 하나까지 (울타리 코드 블록 안은 그대로), 공백뿐인 줄은 빈 줄로, 앞뒤 빈 줄 제거, 끝에 줄바꿈 하나.
    private static func finish(_ markdown: String) -> String {
        var output: [String] = []
        var fence: (character: Character, count: Int)?
        var blank = false
        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                output.append(line)
                let run = trimmed.prefix(while: { $0 == open.character }).count
                if run >= open.count, run == trimmed.count { fence = nil }
                continue
            }
            if let marker = trimmed.first, marker == "`" || marker == "~" {
                let run = trimmed.prefix(while: { $0 == marker }).count
                if run >= 3 {
                    fence = (marker, run)
                    blank = false
                    output.append(line)
                    continue
                }
            }
            if trimmed.isEmpty {
                if !blank, !output.isEmpty { output.append("") }
                blank = true
                continue
            }
            blank = false
            output.append(line)
        }
        while output.last?.isEmpty == true { output.removeLast() }
        return output.isEmpty ? "" : output.joined(separator: "\n") + "\n"
    }

    // MARK: - 파싱 실패 시

    /// tidy 로도 읽지 못한 HTML: 태그를 지우고 엔티티를 풀어 문단 글로만 남긴다
    private static func fallback(_ html: String) -> String {
        var text = replace(html, #"<(script|style|head)\b[\s\S]*?</\1\s*>"#, "")
        text = replace(text, #"<br\s*/?>"#, "\n")
        text = replace(text, #"</(p|div|h[1-6]|li|tr|blockquote|pre|table|ul|ol)\s*>"#, "\n\n")
        text = replace(text, #"<[^>]*>"#, "")
        text = decodeEntities(text)
        let paragraphs = text.components(separatedBy: "\n\n")
            .map { escapeLineStarts(escapeText(collapse($0).trimmingCharacters(in: .whitespaces))) }
            .filter { !$0.isEmpty }
        return finish(paragraphs.joined(separator: "\n\n"))
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "copy": "©", "reg": "®",
        "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "middot": "·",
    ]

    /// &amp; &#169; &#xA9; 같은 엔티티 풀기 (모르는 이름은 그대로)
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&"), let regex = try? NSRegularExpression(pattern: #"&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z][A-Za-z0-9]{1,31});"#) else {
            return text
        }
        let ns = text as NSString
        var result = ""
        var location = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: location, length: match.range.location - location))
            let name = ns.substring(with: match.range(at: 1))
            var replacement: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if name.hasPrefix("#") {
                replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = namedEntities[name]
            }
            result += replacement ?? ns.substring(with: match.range)
            location = NSMaxRange(match.range)
        }
        result += ns.substring(from: location)
        return result
    }
}
