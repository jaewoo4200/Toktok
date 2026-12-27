import Foundation

/// XML 태그 하나와 그 바이트 위치
struct XMLTag {
    enum Kind { case open, close, empty }

    var kind: Kind
    /// "w:drawing" 의 "w" (없으면 "")
    var prefix: String
    /// 접두어를 뗀 이름
    var name: String
    var range: Range<Int>
    fileprivate var attributeRange: Range<Int>
}

/// XML 을 태그 단위로 훑는다. XMLParser 와 달리 바이트 위치를 알려 주어, 문서의 나머지를 한 글자도 바꾸지 않고 필요한 자리에만 끼워 넣을 수 있다.
/// UTF-8 만 다룬다 (Word·LibreOffice·pandoc 이 쓰는 형식). 주석·CDATA·처리 명령·DOCTYPE 은 건너뛴다.
struct XMLTagScanner {
    let bytes: [UInt8]
    private var cursor = 0
    /// 닫히지 않은 태그·주석·따옴표를 만났다
    private(set) var isBroken = false

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func next() -> XMLTag? {
        while let start = index(of: UInt8(ascii: "<"), from: cursor) {
            if hasPrefix("<!--", at: start) {
                guard skip(past: "-->", from: start + 4) else { return nil }
            } else if hasPrefix("<![CDATA[", at: start) {
                guard skip(past: "]]>", from: start + 9) else { return nil }
            } else if hasPrefix("<?", at: start) {
                guard skip(past: "?>", from: start + 2) else { return nil }
            } else if hasPrefix("<!", at: start) {
                guard skip(past: ">", from: start + 2) else { return nil }
            } else {
                return tag(at: start)
            }
        }
        cursor = bytes.count
        return nil
    }

    private mutating func tag(at start: Int) -> XMLTag? {
        var end = start + 1
        var quote: UInt8?
        while end < bytes.count {
            let byte = bytes[end]
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                quote = byte
            } else if byte == UInt8(ascii: ">") {
                break
            }
            end += 1
        }
        guard end < bytes.count else { return fail() }
        cursor = end + 1

        let isClose = bytes[start + 1] == UInt8(ascii: "/")
        let isEmpty = !isClose && bytes[end - 1] == UInt8(ascii: "/")
        let nameStart = isClose ? start + 2 : start + 1
        let bodyEnd = isEmpty ? end - 1 : end
        var nameEnd = nameStart
        while nameEnd < bodyEnd, !Self.isSpace(bytes[nameEnd]) { nameEnd += 1 }
        guard nameEnd > nameStart else { return fail() }
        let qualified = String(decoding: bytes[nameStart..<nameEnd], as: UTF8.self)
        let colon = qualified.firstIndex(of: ":")
        return XMLTag(
            kind: isClose ? .close : isEmpty ? .empty : .open,
            prefix: colon.map { String(qualified[..<$0]) } ?? "",
            name: colon.map { String(qualified[qualified.index(after: $0)...]) } ?? qualified,
            range: start..<(end + 1),
            attributeRange: nameEnd..<bodyEnd
        )
    }

    /// 태그의 속성. 키는 접두어를 뗀 이름이고, 겹치면 먼저 적힌 것을 쓴다.
    func attributes(of tag: XMLTag) -> [String: String] {
        var result: [String: String] = [:]
        var index = tag.attributeRange.lowerBound
        let end = tag.attributeRange.upperBound
        while index < end {
            while index < end, Self.isSpace(bytes[index]) { index += 1 }
            let nameStart = index
            while index < end, bytes[index] != UInt8(ascii: "="), !Self.isSpace(bytes[index]) { index += 1 }
            let name = String(decoding: bytes[nameStart..<index], as: UTF8.self)
            while index < end, bytes[index] != UInt8(ascii: "\""), bytes[index] != UInt8(ascii: "'") { index += 1 }
            guard index < end else { break }
            let quote = bytes[index]
            let valueStart = index + 1
            index = valueStart
            while index < end, bytes[index] != quote { index += 1 }
            let key = name.split(separator: ":").last.map(String.init) ?? name
            if result[key] == nil {
                result[key] = Self.decodingEntities(String(decoding: bytes[valueStart..<index], as: UTF8.self))
            }
            index += 1
        }
        return result
    }

    private mutating func fail() -> XMLTag? {
        isBroken = true
        cursor = bytes.count
        return nil
    }

    private mutating func skip(past terminator: String, from start: Int) -> Bool {
        let pattern = Array(terminator.utf8)
        var index = start
        while index + pattern.count <= bytes.count {
            if hasPrefix(terminator, at: index) {
                cursor = index + pattern.count
                return true
            }
            index += 1
        }
        _ = fail()
        return false
    }

    private func index(of byte: UInt8, from start: Int) -> Int? {
        guard start < bytes.count else { return nil }
        return bytes[start...].firstIndex(of: byte)
    }

    private func hasPrefix(_ text: String, at start: Int) -> Bool {
        let count = text.utf8.count
        return start + count <= bytes.count && bytes[start..<(start + count)].elementsEqual(text.utf8)
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    /// XML 기본 엔티티와 숫자 참조
    static func decodingEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            rest = rest[rest.index(after: amp)...]
            guard let end = rest.prefix(12).firstIndex(of: ";"), let character = character(forEntity: rest[..<end]) else {
                result += "&"
                continue
            }
            result.append(character)
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }

    private static func character(forEntity name: Substring) -> Character? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default:
            guard name.first == "#" else { return nil }
            let digits = name.dropFirst()
            let isHex = digits.first == "x" || digits.first == "X"
            return UInt32(isHex ? digits.dropFirst() : digits, radix: isHex ? 16 : 10).flatMap(Unicode.Scalar.init).map(Character.init)
        }
    }
}

/// 열려 있는 요소
struct XMLElement {
    var prefix: String
    /// 접두어를 뗀 이름
    var name: String
    var start: Int
}

/// 문서 XML 을 한 번 훑으며 그림 자리에 표식을 끼우는 해석기의 공통 뼈대 (DOCX·ODT)
protocol XMLPictureParser {
    var marker: PictureMarker { get }
    var scanner: XMLTagScanner { get set }
    /// 열려 있는 요소들 (뿌리부터)
    var path: [XMLElement] { get set }
    var pictures: [EmbeddedPicture] { get set }
    var edits: ByteEdits { get set }

    /// 여는 태그. 아직 `path` 에 넣기 전이라 `path.last` 가 부모다.
    mutating func open(_ tag: XMLTag)
    /// 닫힌 요소. `path` 에서 뺀 뒤라 `path.last` 가 부모고, `path.count` 는 그 요소를 열 때와 같다.
    mutating func close(_ element: XMLElement)
}

extension XMLPictureParser {
    /// 올바른 XML 이 아니면 nil
    mutating func run() -> PictureMarkup? {
        var sawElement = false
        while let tag = scanner.next() {
            if tag.kind == .close {
                guard path.last?.name == tag.name else { return nil }
            } else {
                sawElement = true
                open(tag)
                path.append(XMLElement(prefix: tag.prefix, name: tag.name, start: tag.range.lowerBound))
            }
            if tag.kind != .open { close(path.removeLast()) }
        }
        guard sawElement, path.isEmpty, !scanner.isBroken else { return nil }
        return PictureMarkup(data: edits.applied(to: scanner.bytes), pictures: pictures, marker: marker)
    }

    /// `offset` 번째 조상의 이름 (0 이 부모)
    func ancestor(_ offset: Int) -> String? {
        path.count > offset ? path[path.count - 1 - offset].name : nil
    }
}
