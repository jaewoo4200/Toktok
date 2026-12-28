import Foundation

/// ZIP 기반 문서 컨테이너(ZIP·XLSX·PPTX·EPUB)를 읽고 쓰다 난 오류. 메시지는 사용자에게 그대로 보인다.
enum ContainerFormatError: LocalizedError, Equatable, Sendable {
    /// ZIP 구조(끝 레코드·중앙 디렉터리·로컬 헤더)가 깨졌다
    case corruptArchive
    /// ZIP64 (4GB 넘는 파일, 65,535개 넘는 항목) 는 지원하지 않는다
    case zip64Unsupported
    /// 암호가 걸린 항목
    case encryptedEntry(String)
    /// stored(0)·deflate(8) 외 압축 방식
    case unsupportedCompression(path: String, method: Int)
    /// 압축이 풀리지 않거나 풀린 크기가 다르다
    case corruptEntry(String)
    /// 풀린 내용의 CRC-32 가 기록과 다르다
    case checksumMismatch(String)
    /// 찾는 항목이 없다
    case missingEntry(String)
    /// 쓰려는 ZIP 이 ZIP64 없이 담을 수 있는 한도(4GB, 항목 65,535개)를 넘는다
    case archiveTooLarge
    /// XML 부품을 해석할 수 없다 (부품 경로)
    case malformedXML(String)
    /// XLSX 통합 문서(workbook)가 없다
    case notSpreadsheet
    /// 시트가 Excel 한도(1,048,576행 × 16,384열)를 넘는다 (시트 이름)
    case sheetTooLarge(String)
    /// 슬라이드 이미지를 읽을 수 없다 (1부터 센 슬라이드 번호)
    case unreadableImage(slide: Int)
    /// EPUB 패키지 문서(OPF)가 없다
    case notEPUB
    /// 본문이 DRM 으로 암호화돼 있다
    case drmProtected
    /// 읽을 수 있는 본문이 하나도 없다
    case noReadableContent

    var errorDescription: String? {
        switch self {
        case .corruptArchive: return "ZIP 파일이 손상되었습니다"
        case .zip64Unsupported: return "4GB 가 넘거나 항목이 너무 많은 ZIP(ZIP64)은 지원하지 않습니다"
        case .encryptedEntry(let path): return "암호가 걸린 ZIP 항목은 열 수 없습니다: \(path)"
        case .unsupportedCompression(let path, let method): return "지원하지 않는 압축 방식(\(method))입니다: \(path)"
        case .corruptEntry(let path): return "ZIP 안의 파일이 손상되었습니다: \(path)"
        case .checksumMismatch(let path): return "ZIP 안의 파일이 손상되었습니다 (CRC 불일치): \(path)"
        case .missingEntry(let path): return "ZIP 안에 \(path) 이(가) 없습니다"
        case .archiveTooLarge: return "ZIP 으로 묶기에 너무 큽니다 (4GB, 항목 65,535개까지)"
        case .malformedXML(let part): return "문서 안의 XML 을 읽을 수 없습니다: \(part)"
        case .notSpreadsheet: return "XLSX 통합 문서가 아닙니다"
        case .sheetTooLarge(let name): return "시트가 너무 큽니다: \(name) (최대 1,048,576행 × 16,384열)"
        case .unreadableImage(let slide): return "\(slide)번째 슬라이드 이미지를 읽을 수 없습니다 (PNG·JPEG 만 됩니다)"
        case .notEPUB: return "EPUB 패키지 문서(OPF)를 찾을 수 없습니다"
        case .drmProtected: return "DRM 으로 보호된 EPUB 입니다"
        case .noReadableContent: return "EPUB 에서 읽을 수 있는 본문을 찾지 못했습니다"
        }
    }
}

// MARK: - XML 도우미

/// 컨테이너 형식 공용 XML 쓰기·읽기 도우미.
enum ContainerXML {
    static let declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"

    /// XML 1.0 에 쓸 수 있는 문자인지 (#x9 | #xA | #xD | [#x20-#xD7FF] | [#xE000-#xFFFD] | [#x10000-#x10FFFF])
    @inline(__always)
    static func isLegal(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x9, 0xA, 0xD: return true
        case 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: return true
        default: return false
        }
    }

    /// XML 에 쓸 수 없는 문자(탭·줄바꿈·CR 외 제어 문자, U+FFFE·U+FFFF)를 뺀다
    static func legal(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { !isLegal($0) }) else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.lazy.filter(isLegal))
        return String(scalars)
    }

    /// 요소 내용용: & < > 를 바꾸고 쓸 수 없는 문자를 뺀다
    static func escapeText(_ text: String) -> String {
        escape(text, attribute: false)
    }

    /// 속성 값용 (큰따옴표로 감싼다고 본다): & < > " 와 탭·줄바꿈·CR 도 문자 참조로 (속성 값 정규화로 사라지지 않게)
    static func escapeAttribute(_ text: String) -> String {
        escape(text, attribute: true)
    }

    private static func escape(_ text: String, attribute: Bool) -> String {
        let needsWork = text.unicodeScalars.contains { scalar in
            switch scalar {
            case "&", "<", ">": return true
            case "\"", "\t", "\n", "\r": return attribute
            default: return !isLegal(scalar)
            }
        }
        guard needsWork else { return text }
        var result = ""
        result.reserveCapacity(text.utf8.count + 16)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"" where attribute: result += "&quot;"
            case "\t" where attribute: result += "&#9;"
            case "\n" where attribute: result += "&#10;"
            case "\r" where attribute: result += "&#13;"
            default:
                if isLegal(scalar) { result.unicodeScalars.append(scalar) }
            }
        }
        return result
    }

    /// 작은 XML 부품(관계, 통합 문서, 스타일, container.xml, OPF)을 요소 목록으로 읽는다 (문서 순서).
    /// 접두어는 떼고 지역 이름만 쓴다. 외부 엔티티는 읽지 않는다.
    static func elements(in data: Data, part: String) throws -> [ContainerXMLElement] {
        let collector = ElementCollector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { throw ContainerFormatError.malformedXML(part) }
        return collector.elements
    }

    /// "x:sheet" → "sheet"
    static func localName(_ qualifiedName: String) -> String {
        guard let colon = qualifiedName.lastIndex(of: ":") else { return qualifiedName }
        return String(qualifiedName[qualifiedName.index(after: colon)...])
    }

    /// 자주 쓰는 HTML 이름 엔티티를 숫자 참조로 바꾼다. XML 파서는 모르는 엔티티(&nbsp; 등)를 조용히 버리거나 실패한다.
    /// XML 기본 엔티티(amp, lt, gt, quot, apos)와 모르는 이름은 그대로 둔다.
    static func replacingHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var index = text.startIndex
        while let amp = text[index...].firstIndex(of: "&") {
            result += text[index..<amp]
            let nameStart = text.index(after: amp)
            var cursor = nameStart
            var length = 0
            while cursor < text.endIndex, length <= 10, let ascii = text[cursor].asciiValue,
                  (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122) || (ascii >= 48 && ascii <= 57) {
                cursor = text.index(after: cursor)
                length += 1
            }
            if length > 0, cursor < text.endIndex, text[cursor] == ";",
               let code = htmlEntities[String(text[nameStart..<cursor])] {
                result += "&#\(code);"
                index = text.index(after: cursor)
            } else {
                result += "&"
                index = nameStart
            }
        }
        result += text[index...]
        return result
    }

    /// HTML 이름 엔티티 → 코드 포인트. Latin-1 (160–255) 전부와 흔한 문장 부호·기호.
    private static let htmlEntities: [String: UInt32] = {
        let latin1 = [
            "nbsp", "iexcl", "cent", "pound", "curren", "yen", "brvbar", "sect", "uml", "copy", "ordf", "laquo",
            "not", "shy", "reg", "macr", "deg", "plusmn", "sup2", "sup3", "acute", "micro", "para", "middot",
            "cedil", "sup1", "ordm", "raquo", "frac14", "frac12", "frac34", "iquest", "Agrave", "Aacute", "Acirc",
            "Atilde", "Auml", "Aring", "AElig", "Ccedil", "Egrave", "Eacute", "Ecirc", "Euml", "Igrave", "Iacute",
            "Icirc", "Iuml", "ETH", "Ntilde", "Ograve", "Oacute", "Ocirc", "Otilde", "Ouml", "times", "Oslash",
            "Ugrave", "Uacute", "Ucirc", "Uuml", "Yacute", "THORN", "szlig", "agrave", "aacute", "acirc", "atilde",
            "auml", "aring", "aelig", "ccedil", "egrave", "eacute", "ecirc", "euml", "igrave", "iacute", "icirc",
            "iuml", "eth", "ntilde", "ograve", "oacute", "ocirc", "otilde", "ouml", "divide", "oslash", "ugrave",
            "uacute", "ucirc", "uuml", "yacute", "thorn", "yuml",
        ]
        var table: [String: UInt32] = [:]
        for (offset, name) in latin1.enumerated() { table[name] = 160 + UInt32(offset) }
        let others: [String: UInt32] = [
            "ensp": 0x2002, "emsp": 0x2003, "thinsp": 0x2009, "zwnj": 0x200C, "zwj": 0x200D, "lrm": 0x200E, "rlm": 0x200F,
            "ndash": 0x2013, "mdash": 0x2014, "lsquo": 0x2018, "rsquo": 0x2019, "sbquo": 0x201A, "ldquo": 0x201C,
            "rdquo": 0x201D, "bdquo": 0x201E, "dagger": 0x2020, "Dagger": 0x2021, "bull": 0x2022, "hellip": 0x2026,
            "permil": 0x2030, "prime": 0x2032, "Prime": 0x2033, "lsaquo": 0x2039, "rsaquo": 0x203A, "oline": 0x203E,
            "euro": 0x20AC, "trade": 0x2122, "larr": 0x2190, "uarr": 0x2191, "rarr": 0x2192, "darr": 0x2193,
            "harr": 0x2194, "minus": 0x2212, "infin": 0x221E, "ne": 0x2260, "le": 0x2264, "ge": 0x2265,
            "OElig": 0x152, "oelig": 0x153, "Scaron": 0x160, "scaron": 0x161, "Yuml": 0x178, "fnof": 0x192,
            "circ": 0x2C6, "tilde": 0x2DC, "loz": 0x25CA, "spades": 0x2660, "clubs": 0x2663, "hearts": 0x2665, "diams": 0x2666,
        ]
        table.merge(others) { first, _ in first }
        return table
    }()
}

/// `ContainerXML.elements` 가 돌려주는 요소 하나
struct ContainerXMLElement: Sendable {
    /// 접두어를 뗀 지역 이름
    var name: String
    /// 속성 (키는 쓰인 그대로의 정규화 이름, 예: "r:id")
    var attributes: [String: String]
    /// 조상 요소의 지역 이름 (뿌리부터 부모까지)
    var ancestors: [String]
    /// 바로 아래 텍스트 (자손 요소 안의 텍스트는 들어가지 않는다)
    var text: String

    var parent: String? { ancestors.last }

    /// 정확히 같은 이름의 속성, 없으면 지역 이름이 같은 속성
    func attribute(_ name: String) -> String? {
        if let value = attributes[name] { return value }
        return attributes.first { ContainerXML.localName($0.key) == name }?.value
    }

    /// 접두어가 붙은 속성 중 지역 이름이 같은 것 (예: `<sheet r:id="…">` 의 "id")
    func prefixedAttribute(_ localName: String) -> String? {
        attributes.first { $0.key.contains(":") && ContainerXML.localName($0.key) == localName }?.value
    }
}

private final class ElementCollector: NSObject, XMLParserDelegate {
    var elements: [ContainerXMLElement] = []
    private var stack: [Int] = []
    private var names: [String] = []

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        let name = ContainerXML.localName(elementName)
        elements.append(ContainerXMLElement(name: name, attributes: attributeDict, ancestors: names, text: ""))
        stack.append(elements.count - 1)
        names.append(name)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if !stack.isEmpty { stack.removeLast() }
        if !names.isEmpty { names.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let index = stack.last else { return }
        elements[index].text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let index = stack.last else { return }
        elements[index].text += String(decoding: CDATABlock, as: UTF8.self)
    }
}

// MARK: - 패키지 경로

/// ZIP 안 부품 경로 계산 (OOXML 관계 대상, EPUB href)
enum PackagePath {
    /// "a/./b/../c" → "a/c". 앞쪽 "/" 와 빈 칸, 뿌리 밖으로 나가는 ".." 는 버린다.
    static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for component in path.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(component)
        }
        return parts.joined(separator: "/")
    }

    /// 부품이 든 폴더 ("xl/workbook.xml" → "xl", "a.opf" → "")
    static func directory(of partPath: String) -> String {
        let normalized = normalize(partPath)
        guard let slash = normalized.lastIndex(of: "/") else { return "" }
        return String(normalized[..<slash])
    }

    /// 부품 기준 상대 참조를 패키지 경로로. "/" 로 시작하면 패키지 뿌리 기준.
    /// `#조각` 과 `?질의` 는 떼고, 퍼센트 인코딩은 푼다 (풀 수 없으면 그대로).
    static func resolve(_ reference: String, relativeTo partPath: String) -> String {
        var reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = reference.firstIndex(of: "#") { reference = String(reference[..<hash]) }
        if let query = reference.firstIndex(of: "?") { reference = String(reference[..<query]) }
        reference = reference.removingPercentEncoding ?? reference
        if reference.hasPrefix("/") { return normalize(reference) }
        let base = directory(of: partPath)
        return normalize(base.isEmpty ? reference : base + "/" + reference)
    }

    /// 부품의 관계 파일 경로 ("xl/workbook.xml" → "xl/_rels/workbook.xml.rels")
    static func relationshipsPath(for partPath: String) -> String {
        let normalized = normalize(partPath)
        let directory = directory(of: normalized)
        let fileName = normalized.split(separator: "/").last.map(String.init) ?? normalized
        return (directory.isEmpty ? "" : directory + "/") + "_rels/" + fileName + ".rels"
    }
}

// MARK: - OOXML 패키지 공용

/// XLSX·PPTX 가 함께 쓰는 OPC 부품 (관계, 콘텐츠 형식, 문서 속성)
enum OOXMLPackage {
    struct Relationship: Sendable {
        var id: String
        var type: String
        var target: String
    }

    static let relationshipNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let officeDocumentType = relationshipNamespace + "/officeDocument"
    static let corePropertiesType = "http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties"
    static let extendedPropertiesType = relationshipNamespace + "/extended-properties"
    static let corePropertiesContentType = "application/vnd.openxmlformats-package.core-properties+xml"
    static let extendedPropertiesContentType = "application/vnd.openxmlformats-officedocument.extended-properties+xml"

    static func relationshipsXML(_ relationships: [Relationship]) -> Data {
        var xml = ContainerXML.declaration
        xml += "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for relationship in relationships {
            xml += "<Relationship Id=\"\(ContainerXML.escapeAttribute(relationship.id))\" "
            xml += "Type=\"\(ContainerXML.escapeAttribute(relationship.type))\" "
            xml += "Target=\"\(ContainerXML.escapeAttribute(relationship.target))\"/>"
        }
        xml += "</Relationships>"
        return Data(xml.utf8)
    }

    /// `defaults`: (확장자, 형식), `overrides`: (부품 이름 "/…", 형식)
    static func contentTypesXML(defaults: [(String, String)], overrides: [(String, String)]) -> Data {
        var xml = ContainerXML.declaration
        xml += "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
        for (fileExtension, type) in defaults {
            xml += "<Default Extension=\"\(fileExtension)\" ContentType=\"\(type)\"/>"
        }
        for (partName, type) in overrides {
            xml += "<Override PartName=\"\(ContainerXML.escapeAttribute(partName))\" ContentType=\"\(type)\"/>"
        }
        xml += "</Types>"
        return Data(xml.utf8)
    }

    /// docProps/core.xml (만든·고친 시각만)
    static func corePropertiesXML(date: Date) -> Data {
        let stamp = ISO8601DateFormatter().string(from: date)
        var xml = ContainerXML.declaration
        xml += "<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" "
        xml += "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:dcterms=\"http://purl.org/dc/terms/\" "
        xml += "xmlns:dcmitype=\"http://purl.org/dc/dcmitype/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\">"
        xml += "<dcterms:created xsi:type=\"dcterms:W3CDTF\">\(stamp)</dcterms:created>"
        xml += "<dcterms:modified xsi:type=\"dcterms:W3CDTF\">\(stamp)</dcterms:modified>"
        xml += "</cp:coreProperties>"
        return Data(xml.utf8)
    }

    /// docProps/app.xml. `extra` 는 Properties 안에 그대로 들어간다 (예: "<Slides>3</Slides>").
    static func appPropertiesXML(extra: String = "") -> Data {
        var xml = ContainerXML.declaration
        xml += "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\" "
        xml += "xmlns:vt=\"http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes\">"
        xml += "<Application>Toktok</Application>\(extra)</Properties>"
        return Data(xml.utf8)
    }

    /// 패키지 뿌리 관계(_rels/.rels): 본문 부품 + 문서 속성
    static func rootRelationshipsXML(mainPart: String) -> Data {
        relationshipsXML([
            Relationship(id: "rId1", type: officeDocumentType, target: mainPart),
            Relationship(id: "rId2", type: corePropertiesType, target: "docProps/core.xml"),
            Relationship(id: "rId3", type: extendedPropertiesType, target: "docProps/app.xml"),
        ])
    }

    /// 관계 파일 읽기: Id → (형식, 패키지 경로로 푼 대상). 외부 대상(TargetMode="External")은 뺀다. 파일이 없으면 빈 사전.
    static func readRelationships(for partPath: String, in zip: ZipReader) throws -> [String: (type: String, target: String)] {
        let path = PackagePath.relationshipsPath(for: partPath)
        guard zip.contains(path) else { return [:] }
        let elements = try ContainerXML.elements(in: try zip.data(for: path), part: path)
        var result: [String: (type: String, target: String)] = [:]
        for element in elements where element.name == "Relationship" {
            guard let id = element.attribute("Id"), let target = element.attribute("Target"),
                  element.attribute("TargetMode")?.lowercased() != "external" else { continue }
            result[id] = (element.attribute("Type") ?? "", PackagePath.resolve(target, relativeTo: partPath))
        }
        return result
    }

    /// 부품이 가리키는 문서 밖 그림의 관계 ID
    static func outsidePictureIDs(for partPath: String, in zip: ZipReader) throws -> Set<String> {
        let path = PackagePath.relationshipsPath(for: partPath)
        guard zip.contains(path) else { return [] }
        return Set(try ContainerXML.elements(in: try zip.data(for: path), part: path).compactMap { element in
            guard element.name == "Relationship", element.attribute("Type")?.hasSuffix("/image") == true,
                  element.attribute("TargetMode")?.lowercased() == "external" else { return nil }
            return element.attribute("Id")
        })
    }

    /// _rels/.rels 의 officeDocument 대상 (Transitional·Strict 모두 "…/officeDocument" 로 끝난다)
    static func mainDocumentPath(in zip: ZipReader) throws -> String? {
        let relationships = try readRelationships(for: "", in: zip)
        return relationships.values
            .sorted { $0.target < $1.target }
            .first { $0.type.hasSuffix("/officeDocument") }?.target
    }
}
