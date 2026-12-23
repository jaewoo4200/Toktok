import Foundation

/// OpenSearch 자동 감지 (커스텀 검색의 "찾기"). 사이트 첫 화면 HTML 에서 검색 설명 문서 링크를 찾고, 그 XML 에서 검색 주소 템플릿을 읽는다. 순수 함수.
///
/// - HTML: `<link rel="search" type="application/opensearchdescription+xml" href="…">` (속성 순서·따옴표 종류·대소문자 무관). 상대 주소는 `baseURL` 기준.
/// - XML: `<ShortName>` 과 `type="text/html"` 인 `<Url template="…">`. 템플릿의 `{searchTerms}` 는 `{query}` 로, 선택 매개변수(`{name?}`)는 빈 값으로 바꾼다.
///   그 밖의 필수 매개변수(`{count}` 등)가 남으면 쓸 수 없는 템플릿으로 보고 nil.
public enum OpenSearchDescription {
    public struct Result: Equatable, Sendable {
        public var title: String?
        public var template: String

        public init(title: String?, template: String) {
            self.title = title
            self.template = template
        }
    }

    /// HTML 안의 검색 설명 문서 주소
    public static func descriptionURL(inHTML html: String, baseURL: URL) -> URL? {
        for tag in linkTags(in: html) {
            let attributes = parseAttributes(tag)
            let rel = attributes["rel"]?.lowercased().split(separator: " ") ?? []
            guard rel.contains("search"),
                  attributes["type"]?.lowercased() == "application/opensearchdescription+xml",
                  let href = attributes["href"], !href.isEmpty,
                  let url = URL(string: decodeEntities(href), relativeTo: baseURL)?.absoluteURL
            else { continue }
            return url
        }
        return nil
    }

    /// 검색 설명 XML → 이름 + 톡톡 템플릿. 쓸 수 있는 text/html 템플릿이 없으면 nil.
    public static func parse(_ xml: Data) -> Result? {
        let collector = Collector()
        let parser = XMLParser(data: xml)
        parser.delegate = collector
        parser.shouldProcessNamespaces = false
        _ = parser.parse()
        guard let raw = collector.template, let template = toktokTemplate(raw) else { return nil }
        let title = collector.shortName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(title: title?.isEmpty == false ? title : nil, template: template)
    }

    /// OpenSearch 템플릿 → 톡톡 템플릿 (`{searchTerms}` → `{query}`, `{name?}` → 빈 값)
    public static func toktokTemplate(_ template: String) -> String? {
        guard template.contains("{searchTerms}") else { return nil }
        var output = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            output += rest[..<open]
            let name = rest[rest.index(after: open)..<close]
            if name == "searchTerms" {
                output += "{query}"
            } else if !name.hasSuffix("?") {
                return nil
            }
            rest = rest[rest.index(after: close)...]
        }
        return output + rest
    }

    // MARK: - HTML

    /// `<link …>` 태그 원문들
    private static func linkTags(in html: String) -> [Substring] {
        var tags: [Substring] = []
        var searchStart = html.startIndex
        while let open = html.range(of: "<link", options: .caseInsensitive, range: searchStart..<html.endIndex) {
            guard let close = html.range(of: ">", range: open.upperBound..<html.endIndex) else { break }
            tags.append(html[open.upperBound..<close.lowerBound])
            searchStart = close.upperBound
        }
        return tags
    }

    /// `name="value"`, `name='value'`, `name=value` 꼴 속성 (이름은 소문자)
    static func parseAttributes(_ tag: Substring) -> [String: String] {
        var attributes: [String: String] = [:]
        let characters = Array(tag)
        var index = 0
        func skipSpaces() { while index < characters.count, characters[index].isWhitespace || characters[index] == "/" { index += 1 } }
        while index < characters.count {
            skipSpaces()
            var name = ""
            while index < characters.count, !characters[index].isWhitespace, characters[index] != "=", characters[index] != "/" {
                name.append(characters[index])
                index += 1
            }
            guard !name.isEmpty else { break }
            while index < characters.count, characters[index].isWhitespace { index += 1 }
            var value = ""
            if index < characters.count, characters[index] == "=" {
                index += 1
                while index < characters.count, characters[index].isWhitespace { index += 1 }
                if index < characters.count, characters[index] == "\"" || characters[index] == "'" {
                    let quote = characters[index]
                    index += 1
                    while index < characters.count, characters[index] != quote {
                        value.append(characters[index])
                        index += 1
                    }
                    index += 1
                } else {
                    while index < characters.count, !characters[index].isWhitespace {
                        value.append(characters[index])
                        index += 1
                    }
                }
            }
            attributes[name.lowercased()] = value
        }
        return attributes
    }

    private static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    // MARK: - XML

    private final class Collector: NSObject, XMLParserDelegate {
        var shortName: String?
        var template: String?
        private var inShortName = false
        private var shortNameBuffer = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            switch local {
            case "ShortName":
                inShortName = shortName == nil
                shortNameBuffer = ""
            case "Url":
                let type = attributes["type"]?.lowercased() ?? ""
                if template == nil, type == "text/html", let value = attributes["template"], !value.isEmpty {
                    template = value
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inShortName { shortNameBuffer += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            if local == "ShortName", inShortName {
                shortName = shortNameBuffer
                inShortName = false
            }
        }
    }
}
