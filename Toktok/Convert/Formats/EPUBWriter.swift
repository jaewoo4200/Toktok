import Foundation

/// 장(XHTML 조각) → EPUB 3 패키지. MD/HTML → EPUB 변환에 쓴다. 목차는 nav.xhtml 과 toc.ncx 를 함께 넣어 EPUB 2 리더도 읽는다.
///
/// 규칙
/// - "mimetype" 이 맨 앞, 무압축·확장 필드 없음. META-INF/container.xml → OEBPS/content.opf.
/// - OPF: dc:identifier(urn:uuid), dc:title(비면 "제목 없음"), dc:creator(있을 때), dc:language(비면 "und"), dcterms:modified.
/// - 장이 없으면 책 제목을 이름으로 한 빈 장 하나. 장 제목이 비면 책 제목(여러 장이면 "책 제목 N").
/// - 장 본문은 well-formed XHTML 조각이어야 한다. 아니면(&nbsp; 같은 HTML 엔티티, 닫히지 않은 태그) HTML 로 다듬어 고친다.
enum EPUBWriter {
    struct Chapter: Sendable, Equatable {
        var title: String
        /// well-formed XHTML 조각 (<body> 안쪽)
        var xhtmlBody: String
    }

    static func data(title: String, author: String?, language: String, chapters: [Chapter], css: String? = nil) throws -> Data {
        let bookTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "제목 없음" : title
        let language = language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "und" : language
        let author = author.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        var chapters = chapters.isEmpty ? [Chapter(title: bookTitle, xhtmlBody: "")] : chapters
        for index in chapters.indices where chapters[index].title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chapters[index].title = chapters.count == 1 ? bookTitle : "\(bookTitle) \(index + 1)"
        }
        let identifier = "urn:uuid:" + UUID().uuidString.lowercased()
        let modified = ISO8601DateFormatter().string(from: Date())
        let hasStyle = css.map { !$0.isEmpty } ?? false
        let now = Date()

        var zip = ZipWriter()
        zip.addFile("mimetype", data: Data("application/epub+zip".utf8), compress: false, modified: now)
        zip.addFile("META-INF/container.xml", data: Data(containerXML.utf8), modified: now)
        zip.addFile("OEBPS/content.opf", data: Data(packageXML(
            title: bookTitle, author: author, language: language, identifier: identifier, modified: modified,
            chapterCount: chapters.count, hasStyle: hasStyle
        ).utf8), modified: now)
        zip.addFile("OEBPS/nav.xhtml", data: Data(navigationXML(title: bookTitle, language: language, chapters: chapters, hasStyle: hasStyle).utf8), modified: now)
        zip.addFile("OEBPS/toc.ncx", data: Data(ncxXML(title: bookTitle, language: language, identifier: identifier, chapters: chapters).utf8), modified: now)
        if let css, hasStyle {
            zip.addFile("OEBPS/style.css", data: Data(css.utf8), modified: now)
        }
        for (index, chapter) in chapters.enumerated() {
            let xhtml = chapterXML(chapter, language: language, hasStyle: hasStyle)
            zip.addFile("OEBPS/chapter\(index + 1).xhtml", data: Data(xhtml.utf8), modified: now)
        }
        return try zip.archiveData()
    }

    // MARK: - HTML → 장

    /// 임의의 HTML(조각이나 문서) → 장.
    /// - Foundation 의 HTML 다듬기(`.documentTidyHTML`)로 읽고 <body> 의 자식을 쓴다. 읽지 못하면 글자를 문단으로.
    /// - <script>·<style>·<img>·<iframe>·<form> 과 그 밖의 실행·삽입·입력 요소(object, embed, svg, input …)는 뺀다.
    /// - <h1> 마다 나눈다 (<h1> 이 없으면 <h2>). 제목이 div·section 같은 감싸개 안에 있으면 감싸개를 풀고 나눈다.
    ///   제목이 없으면 fallbackTitle 한 장. 첫 제목 앞의 내용은 글자가 있을 때만 fallbackTitle 장이 된다.
    /// - 각 장은 이름공간 없는 well-formed XHTML 조각 (빈 요소는 <br/>, 나머지는 여닫는 태그). on* 속성과 javascript: 주소는 뺀다.
    static func chapters(fromHTML html: String, fallbackTitle: String) -> [Chapter] {
        let serializer = HTMLFragmentSerializer(style: .xhtml)
        guard let body = HTMLTree.tidyBody(html) else {
            return [Chapter(title: fallbackTitle, xhtmlBody: HTMLFragmentSerializer.paragraphs(html))]
        }
        let children = body.children
        let level: String? = serializer.containsElement(named: "h1", in: children) ? "h1"
            : serializer.containsElement(named: "h2", in: children) ? "h2" : nil
        guard let level else {
            return [Chapter(title: fallbackTitle, xhtmlBody: trimmed(serializer.serialize(children)))]
        }

        var chapters: [Chapter] = []
        var title = fallbackTitle
        var nodes: [HTMLNode] = []
        var sawHeading = false
        func flush() {
            guard sawHeading || serializer.hasText(nodes) else { return }
            chapters.append(Chapter(title: title, xhtmlBody: trimmed(serializer.serialize(nodes))))
        }
        for node in serializer.flatten(children, splittingAt: level) {
            if node.elementName == level {
                flush()
                let heading = HTMLFragmentSerializer.collapsedText(node.textContent)
                title = heading.isEmpty ? fallbackTitle : heading
                nodes = [node]
                sawHeading = true
            } else {
                nodes.append(node)
            }
        }
        flush()
        return chapters.isEmpty ? [Chapter(title: fallbackTitle, xhtmlBody: "")] : chapters
    }

    // MARK: - 부품

    private static let containerXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
    <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>

    """

    private static func packageXML(
        title: String, author: String?, language: String, identifier: String, modified: String,
        chapterCount: Int, hasStyle: Bool
    ) -> String {
        let e = ContainerXML.escapeText
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        xml += "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"bookid\" "
        xml += "xml:lang=\"\(ContainerXML.escapeAttribute(language))\">\n"
        xml += "<metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\n"
        xml += "<dc:identifier id=\"bookid\">\(identifier)</dc:identifier>\n"
        xml += "<dc:title>\(e(title))</dc:title>\n"
        if let author { xml += "<dc:creator>\(e(author))</dc:creator>\n" }
        xml += "<dc:language>\(e(language))</dc:language>\n"
        xml += "<meta property=\"dcterms:modified\">\(modified)</meta>\n"
        xml += "</metadata>\n<manifest>\n"
        xml += "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\n"
        xml += "<item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>\n"
        if hasStyle { xml += "<item id=\"css\" href=\"style.css\" media-type=\"text/css\"/>\n" }
        for index in 1...max(chapterCount, 1) {
            xml += "<item id=\"chapter\(index)\" href=\"chapter\(index).xhtml\" media-type=\"application/xhtml+xml\"/>\n"
        }
        xml += "</manifest>\n<spine toc=\"ncx\">\n"
        for index in 1...max(chapterCount, 1) {
            xml += "<itemref idref=\"chapter\(index)\"/>\n"
        }
        xml += "</spine>\n</package>\n"
        return xml
    }

    private static func xhtmlHead(title: String, language: String, hasStyle: Bool) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n"
        let lang = ContainerXML.escapeAttribute(language)
        xml += "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\" xml:lang=\"\(lang)\" lang=\"\(lang)\">\n"
        xml += "<head>\n<meta charset=\"utf-8\"/>\n<title>\(ContainerXML.escapeText(title))</title>\n"
        if hasStyle { xml += "<link rel=\"stylesheet\" type=\"text/css\" href=\"style.css\"/>\n" }
        xml += "</head>\n"
        return xml
    }

    private static func navigationXML(title: String, language: String, chapters: [Chapter], hasStyle: Bool) -> String {
        var xml = xhtmlHead(title: title, language: language, hasStyle: hasStyle)
        xml += "<body>\n<nav epub:type=\"toc\" id=\"toc\">\n<h1>\(ContainerXML.escapeText(title))</h1>\n<ol>\n"
        for (index, chapter) in chapters.enumerated() {
            xml += "<li><a href=\"chapter\(index + 1).xhtml\">\(ContainerXML.escapeText(chapter.title))</a></li>\n"
        }
        xml += "</ol>\n</nav>\n</body>\n</html>\n"
        return xml
    }

    private static func ncxXML(title: String, language: String, identifier: String, chapters: [Chapter]) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        xml += "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\" xml:lang=\"\(ContainerXML.escapeAttribute(language))\">\n"
        xml += "<head>\n<meta name=\"dtb:uid\" content=\"\(identifier)\"/>\n<meta name=\"dtb:depth\" content=\"1\"/>\n"
        xml += "<meta name=\"dtb:totalPageCount\" content=\"0\"/>\n<meta name=\"dtb:maxPageNumber\" content=\"0\"/>\n</head>\n"
        xml += "<docTitle><text>\(ContainerXML.escapeText(title))</text></docTitle>\n<navMap>\n"
        for (index, chapter) in chapters.enumerated() {
            xml += "<navPoint id=\"navPoint\(index + 1)\" playOrder=\"\(index + 1)\">"
            xml += "<navLabel><text>\(ContainerXML.escapeText(chapter.title))</text></navLabel>"
            xml += "<content src=\"chapter\(index + 1).xhtml\"/></navPoint>\n"
        }
        xml += "</navMap>\n</ncx>\n"
        return xml
    }

    private static func chapterXML(_ chapter: Chapter, language: String, hasStyle: Bool) -> String {
        var xml = xhtmlHead(title: chapter.title, language: language, hasStyle: hasStyle)
        xml += "<body>\n\(wellFormedBody(chapter.xhtmlBody))\n</body>\n</html>\n"
        return xml
    }

    /// 조각이 XML 로 읽히면 그대로 (HTML 이름 엔티티만 숫자 참조로), 아니면 HTML 로 다듬어 다시 쓴다
    static func wellFormedBody(_ fragment: String) -> String {
        let fragment = ContainerXML.legal(ContainerXML.replacingHTMLEntities(fragment))
        if isWellFormed(fragment) { return fragment }
        if let body = HTMLTree.tidyBody(fragment) {
            return trimmed(HTMLFragmentSerializer(style: .xhtml).serialize(body.children))
        }
        return HTMLFragmentSerializer.paragraphs(fragment)
    }

    static func isWellFormed(_ fragment: String) -> Bool {
        let document = "<body xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">\(fragment)</body>"
        let parser = XMLParser(data: Data(document.utf8))
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        return parser.parse()
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - (X)HTML 노드 트리

/// 직렬화용 작은 (X)HTML 노드. XMLDocument 는 XML 모드에서 공백뿐인 글자 노드(`<b>a</b> <i>b</i>` 사이의 칸)를
/// 버리므로 XHTML 은 XMLParser 로 직접 읽어 이 트리를 만든다. HTML 다듬기 결과도 같은 트리로 옮긴다.
struct HTMLNode {
    enum Kind { case element, text }

    var kind: Kind
    /// 요소: 소문자 지역 이름
    var name = ""
    /// 요소: 접두어 (없으면 "")
    var prefix = ""
    /// 요소: 쓰인 그대로의 속성 이름과 값
    var attributes: [(name: String, value: String)] = []
    var children: [HTMLNode] = []
    /// 글자 노드의 글자
    var text = ""

    static func text(_ text: String) -> HTMLNode {
        HTMLNode(kind: .text, text: text)
    }

    /// 접두어 없는 요소의 이름 (글자 노드나 접두어 붙은 요소는 nil)
    var elementName: String? {
        kind == .element && prefix.isEmpty ? name : nil
    }

    /// 자손 글자를 모두 이은 것
    var textContent: String {
        kind == .text ? text : children.map(\.textContent).joined()
    }

    /// 깊이 우선으로 첫 번째 같은 이름의 (접두어 없는) 요소
    func firstElement(named name: String) -> HTMLNode? {
        if elementName == name { return self }
        for child in children {
            if let found = child.firstElement(named: name) { return found }
        }
        return nil
    }
}

/// (X)HTML → HTMLNode 트리
enum HTMLTree {
    /// HTML(조각이나 문서)을 Foundation 의 다듬기(`.documentTidyHTML`)로 읽어 <body> 를 찾는다 (빈 입력이나 실패는 nil)
    static func tidyBody(_ html: String) -> HTMLNode? {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let document = try? XMLDocument(
                  xmlString: html, options: [.documentTidyHTML, .nodePreserveWhitespace, .nodeLoadExternalEntitiesNever]
              ),
              let root = document.rootElement().flatMap(convert) else { return nil }
        return root.firstElement(named: "body")
    }

    /// XHTML 문서의 <body>. XML 로 먼저 읽고 (HTML 이름 엔티티는 숫자 참조로 바꿔서), 안 되면 HTML 다듬기로.
    static func body(ofDocument data: Data) -> HTMLNode? {
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(decoding: data, as: UTF8.self)
        if let root = parseXML(Data(ContainerXML.replacingHTMLEntities(text).utf8)),
           let body = root.firstElement(named: "body") {
            return body
        }
        return tidyBody(text)
    }

    /// XML 로 읽은 뿌리 요소 (well-formed 가 아니면 nil). 공백 글자 노드를 지키고, 이름공간 선언이 빠진 접두어도 받아 준다.
    static func parseXML(_ data: Data) -> HTMLNode? {
        let builder = TreeBuilder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return nil }
        return builder.root.children.first { $0.kind == .element }
    }

    /// XMLDocument 노드 → HTMLNode (주석·처리 명령은 버린다)
    static func convert(_ node: XMLNode) -> HTMLNode? {
        switch node.kind {
        case .text:
            return .text(node.stringValue ?? "")
        case .element:
            guard let element = node as? XMLElement else { return nil }
            let qualified = element.name ?? ""
            let attributes = (element.attributes ?? []).compactMap { attribute -> (name: String, value: String)? in
                attribute.name.map { ($0, attribute.stringValue ?? "") }
            }
            return HTMLNode(
                kind: .element,
                name: (element.localName ?? ContainerXML.localName(qualified)).lowercased(),
                prefix: element.prefix ?? "",
                attributes: attributes,
                children: (element.children ?? []).compactMap(convert)
            )
        default:
            return nil
        }
    }
}

private final class TreeBuilder: NSObject, XMLParserDelegate {
    private var stack = [HTMLNode(kind: .element, name: "#document")]

    var root: HTMLNode { stack.first ?? HTMLNode(kind: .element) }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        let prefix = elementName.contains(":") ? String(elementName.prefix { $0 != ":" }) : ""
        stack.append(HTMLNode(
            kind: .element,
            name: ContainerXML.localName(elementName).lowercased(),
            prefix: prefix,
            // 사전에는 순서가 없으므로 이름순으로 (결과가 늘 같게)
            attributes: attributeDict.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        ))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard stack.count > 1 else { return }
        let node = stack.removeLast()
        stack[stack.count - 1].children.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        appendText(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        appendText(String(decoding: CDATABlock, as: UTF8.self))
    }

    private func appendText(_ string: String) {
        let top = stack.count - 1
        if let last = stack[top].children.indices.last, stack[top].children[last].kind == .text {
            stack[top].children[last].text += string
        } else {
            stack[top].children.append(.text(string))
        }
    }
}

// MARK: - (X)HTML 조각 직렬화

/// HTMLNode → 이름공간 없는 (X)HTML 조각 (EPUBWriter·EPUBReader 공용).
/// - 지역 이름을 소문자로 쓴다. 접두어 붙은 요소(o:p, epub:switch 등)는 풀고 내용만 (epub:switch 는 epub:default 만).
/// - 빠지는 요소: script, style, img, iframe, form 과 noscript, object, embed, applet, svg, canvas, video, audio,
///   source, track, picture, input, button, select, textarea, link, meta, base, head, title, template, frame(set).
/// - 속성: on* 이벤트, 접두어 붙은 속성(epub:type 등), xmlns 는 뺀다. xml:lang 은 lang 으로. javascript:·vbscript:·data: 주소는 뺀다.
/// - 빈 요소(br, hr …)는 xhtml 이면 <br/>, html 이면 <br>. 나머지는 비어도 여닫는 태그로 쓴다.
/// - `unwrapInternalLinks` 면 주소 체계 없는(상대·#조각) <a href> 와 href 없는 앵커를 글자만 남긴다.
struct HTMLFragmentSerializer {
    enum Style { case xhtml, html }

    var style: Style
    var unwrapInternalLinks = false

    static let droppedElements: Set<String> = [
        "script", "style", "img", "iframe", "form", "noscript", "object", "embed", "applet", "svg", "canvas",
        "video", "audio", "source", "track", "picture", "input", "button", "select", "textarea", "link", "meta",
        "base", "head", "title", "template", "frame", "frameset",
    ]

    static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]

    /// 제목이 안에 있으면 풀어서 나누는 감싸개
    static let wrapperElements: Set<String> = [
        "div", "section", "article", "main", "header", "footer", "aside", "nav", "hgroup", "center", "body", "html", "span",
    ]

    /// 글자만 문단으로 (빈 줄로 문단을 나눈다)
    static func paragraphs(_ text: String) -> String {
        let normalized = ContainerXML.legal(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        return normalized.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { "<p>" + ContainerXML.escapeText($0).replacingOccurrences(of: "\n", with: "<br/>") + "</p>" }
            .joined(separator: "\n")
    }

    /// 공백을 한 칸으로 모으고 앞뒤를 자른다
    static func collapsedText(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    func containsElement(named name: String, in nodes: [HTMLNode]) -> Bool {
        nodes.contains { node in
            guard node.kind == .element else { return false }
            if let elementName = node.elementName, Self.droppedElements.contains(elementName) { return false }
            return node.elementName == name || containsElement(named: name, in: node.children)
        }
    }

    /// 나눌 제목을 품은 감싸개를 풀어 제목이 맨 위 단계에 오게 한다
    func flatten(_ nodes: [HTMLNode], splittingAt level: String) -> [HTMLNode] {
        nodes.flatMap { node -> [HTMLNode] in
            guard let name = node.elementName, name != level, Self.wrapperElements.contains(name),
                  containsElement(named: level, in: node.children) else { return [node] }
            return flatten(node.children, splittingAt: level)
        }
    }

    /// 빠지는 요소를 뺀 글자가 있는지
    func hasText(_ nodes: [HTMLNode]) -> Bool {
        nodes.contains { node in
            switch node.kind {
            case .text:
                return !node.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .element:
                if let name = node.elementName, Self.droppedElements.contains(name) { return false }
                return hasText(node.children)
            }
        }
    }

    func serialize(_ nodes: [HTMLNode]) -> String {
        var output = ""
        for node in nodes { append(node, to: &output) }
        return output
    }

    private func append(_ node: HTMLNode, to output: inout String) {
        switch node.kind {
        case .text:
            output += ContainerXML.escapeText(node.text)
        case .element:
            appendElement(node, to: &output)
        }
    }

    private func appendElement(_ element: HTMLNode, to output: inout String) {
        guard let name = element.elementName else {
            // 접두어 붙은 요소: epub:switch 는 대체 내용(epub:default)만, 나머지는 내용만
            if element.name == "switch", let fallback = element.children.first(where: { $0.kind == .element && $0.name == "default" }) {
                for child in fallback.children { append(child, to: &output) }
            } else {
                for child in element.children { append(child, to: &output) }
            }
            return
        }
        if Self.droppedElements.contains(name) { return }
        if name == "html" || name == "body" {
            for child in element.children { append(child, to: &output) }
            return
        }
        let attributes = attributeList(element)
        // 안쪽 링크(주소 체계 없음)와 href 없는 앵커는 글자만 남긴다. 바깥 주소(https:, mailto: …)는 둔다.
        if name == "a", unwrapInternalLinks, !attributes.contains(where: { $0.name == "href" && hasScheme($0.value) }) {
            for child in element.children { append(child, to: &output) }
            return
        }
        let rendered = attributes.map { " \($0.name)=\"\(ContainerXML.escapeAttribute($0.value))\"" }.joined()
        if Self.voidElements.contains(name) {
            output += style == .xhtml ? "<\(name)\(rendered)/>" : "<\(name)\(rendered)>"
            return
        }
        let mathNamespace = name == "math" ? " xmlns=\"http://www.w3.org/1998/Math/MathML\"" : ""
        output += "<\(name)\(mathNamespace)\(rendered)>"
        for child in element.children { append(child, to: &output) }
        output += "</\(name)>"
    }

    private func attributeList(_ element: HTMLNode) -> [(name: String, value: String)] {
        var result: [(name: String, value: String)] = []
        var hasLang = false
        for attribute in element.attributes {
            var name = attribute.name.lowercased()
            let value = attribute.value
            if name == "xml:lang" {
                name = "lang"
            } else if name.contains(":") || name == "xmlns" {
                continue
            }
            if name.hasPrefix("on") || !isValidAttributeName(name) { continue }
            if ["href", "src", "action", "formaction", "poster", "srcset", "cite", "background"].contains(name) {
                let scheme = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if scheme.hasPrefix("javascript:") || scheme.hasPrefix("vbscript:") || scheme.hasPrefix("data:") { continue }
            }
            if name == "lang" {
                if hasLang { continue }
                hasLang = true
            }
            result.append((name, value))
        }
        return result
    }

    private func isValidAttributeName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first.properties.isAlphabetic || first == "_" else { return false }
        return name.unicodeScalars.allSatisfy { $0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" || $0 == "." }
    }

    /// "https:", "mailto:" 같은 주소 체계가 있는지
    private func hasScheme(_ href: String) -> Bool {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return false }
        let scheme = trimmed[..<colon]
        guard let first = scheme.unicodeScalars.first, first.isASCII, first.properties.isAlphabetic else { return false }
        return scheme.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "+-.".unicodeScalars.contains($0))
        }
    }
}
