import Foundation

/// 문서가 담지 않고 주소로 가리키기만 하는 그림을 센다 (DOCX·DOC·RTF, 그리고 DOCX 에 끼운 HTML).
///
/// LibreOffice 는 변환하면서 그 주소의 파일을 읽거나 서버에서 받아 결과에 넣는다. 받은 문서가 이 Mac 의 다른 파일을 가리키면 그 내용이 결과에
/// 실려 나가므로 앱은 LibreOffice 가 그것을 읽지 못하게 띄운다. 여기서는 그래서 빠지는 그림의 수를 알려 줄 뿐이고, 잘못 세어도 새지는 않는다.
public enum LinkedPictures {
    private static let command = "INCLUDEPICTURE"

    // MARK: - RTF

    /// 그림을 가리키는 필드(`INCLUDEPICTURE`) 가운데 문서에 저장된 그림이 없는 것의 수
    public static func count(inRTF rtf: Data) -> Int {
        guard rtf.range(of: Data("\\fldinst".utf8)) != nil else { return 0 }
        var counter = RTFCounter(bytes: [UInt8](rtf))
        return counter.run()
    }

    private struct RTFCounter {
        private struct Group {
            var isPicture = false
            /// 이 필드의 명령이 그림을 가리킨다
            var hasLink = false
            /// 저장된 그림이 있거나 안쪽 필드에서 이미 센 그림이다. 바깥 묶음들도 언제나 함께 켠다.
            var hasPicture = false
        }

        let bytes: [UInt8]
        private var index = 0
        private var groups: [Group] = []
        /// 열려 있는 `\field` 묶음의 자리
        private var fields: [Int] = []
        /// 지금 읽는 명령(`\fldinst`)이 든 묶음의 깊이와 명령의 첫 낱말 (대문자로)
        private var instructionDepth: Int?
        private var word = ""
        private var isWordComplete = false
        private var count = 0

        init(bytes: [UInt8]) {
            self.bytes = bytes
        }

        mutating func run() -> Int {
            while index < bytes.count {
                switch bytes[index] {
                case UInt8(ascii: "{"):
                    groups.append(Group())
                    index += 1
                case UInt8(ascii: "}"):
                    closeGroup()
                    index += 1
                case UInt8(ascii: "\\"):
                    index += 1
                    readControl()
                default:
                    readText(bytes[index])
                    index += 1
                }
            }
            return count
        }

        private mutating func readText(_ byte: UInt8) {
            if instructionDepth != nil {
                appendToInstruction(byte)
            } else if groups.last?.isPicture == true, RTFByte.hexValue(byte) != nil {
                markPicture()
            }
        }

        private mutating func appendToInstruction(_ byte: UInt8) {
            guard !isWordComplete, byte != 0x0A, byte != 0x0D else { return }
            if RTFByte.isLetter(byte) {
                word.unicodeScalars.append(Unicode.Scalar(byte & 0xDF))
            } else if !word.isEmpty {
                isWordComplete = true
            }
        }

        /// `\` 다음의 제어 낱말이나 기호
        private mutating func readControl() {
            let start = index
            while index < bytes.count, RTFByte.isLetter(bytes[index]) { index += 1 }
            guard index > start else { return readSymbol() }
            let word = bytes[start..<index]
            let numberStart = index
            if index < bytes.count, bytes[index] == UInt8(ascii: "-") { index += 1 }
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1 }
            let number = Int(String(decoding: bytes[numberStart..<index], as: UTF8.self))
            if index < bytes.count, bytes[index] == 0x20 { index += 1 }
            handle(word, number)
        }

        private mutating func readSymbol() {
            guard index < bytes.count else { return }
            let isHex = bytes[index] == UInt8(ascii: "'")
            index += 1
            guard isHex, index + 1 < bytes.count, let high = RTFByte.hexValue(bytes[index]), let low = RTFByte.hexValue(bytes[index + 1]) else { return }
            index += 2
            if instructionDepth != nil { appendToInstruction(high << 4 | low) }
        }

        private mutating func handle(_ word: ArraySlice<UInt8>, _ number: Int?) {
            if word.elementsEqual("bin".utf8) {
                // 이진 데이터의 중괄호는 묶음이 아니다. 32비트를 넘는 길이는 LibreOffice 처럼 없는 것으로 본다.
                guard let number, number > 0, number <= Int(Int32.max) else { return }
                index += min(number, bytes.count - index)
                if groups.last?.isPicture == true { markPicture() }
                return
            }
            guard let last = groups.indices.last else { return }
            if word.elementsEqual("fldinst".utf8) {
                guard instructionDepth == nil else { return }
                (instructionDepth, self.word, isWordComplete) = (groups.count, "", false)
            } else if word.elementsEqual("field".utf8) {
                if fields.last != last { fields.append(last) }
            } else if word.elementsEqual("pict".utf8) {
                groups[last].isPicture = true
            }
        }

        private mutating func markPicture() {
            for index in groups.indices.reversed() {
                guard !groups[index].hasPicture else { return }
                groups[index].hasPicture = true
            }
        }

        private mutating func closeGroup() {
            guard let last = groups.indices.last else { return }
            if instructionDepth == groups.count {
                instructionDepth = nil
                if word == LinkedPictures.command {
                    if let field = fields.last { groups[field].hasLink = true } else { count += 1 }
                }
            }
            let group = groups.removeLast()
            guard fields.last == last else { return }
            fields.removeLast()
            // 바깥 필드의 결과가 안쪽 필드일 수 있다 (같은 그림): 한 번만 센다
            guard group.hasLink, !group.hasPicture else { return }
            count += 1
            markPicture()
        }
    }

    // MARK: - HTML

    /// `src` 가 있고 그림을 `data:` 나 `cid:` 로 담지 않은 `<img>`. 메일 형식(MHT)은 `=` 를 `=3D` 로 적는다.
    /// `<` 에서 멈추고 `?+` 로 되돌아가지 않아, 닫히지 않은 태그가 이어져도 느려지지 않는다.
    private static let linkedImage = try? NSRegularExpression(
        pattern: #"<img(?=\s)[^<>]*?\ssrc\s*=\s*(?:3D)?+(?:["']\s*)?+(?!data:|cid:|["'\s>])"#, options: .caseInsensitive
    )

    public static func count(inHTML html: Data) -> Int {
        let text = String(decoding: html, as: UTF8.self)
        return linkedImage?.numberOfMatches(in: text, range: NSRange(location: 0, length: text.utf16.count)) ?? 0
    }

    // MARK: - Word

    /// DOCX 부품 하나(본문, 머리글 …)에서 문서 밖만 가리키는 그림의 수. `ids`: 문서 밖 그림을 가리키는 관계 ID
    public static func count(inWordPart xml: Data, outside ids: Set<String>) -> Int {
        guard !ids.isEmpty else { return 0 }
        var scanner = XMLTagScanner([UInt8](xml))
        var depth = 0, count = 0
        // `a:blip` 안에는 같은 그림의 다른 형식(SVG)이, `mc:Fallback` 안에는 `mc:Choice` 와 같은 그림이 있다
        var skippedDepth: Int?
        while let tag = scanner.next() {
            if tag.kind == .close {
                depth -= 1
                if skippedDepth == depth { skippedDepth = nil }
                continue
            }
            if skippedDepth == nil, tag.name != "Fallback" {
                let attributes = scanner.attributes(of: tag)
                let references = ["embed", "id", "link", "href", "pict"].compactMap { attributes[$0] }
                let stored = (attributes["embed"] ?? attributes["id"]).map { !$0.isEmpty && !ids.contains($0) } ?? false
                if !stored, references.contains(where: ids.contains) { count += 1 }
            }
            guard tag.kind == .open else { continue }
            if skippedDepth == nil, tag.name == "Fallback" || tag.name == "blip" { skippedDepth = depth }
            depth += 1
        }
        return count
    }

    /// 구버전 Word 문서(.doc)에서 가리키기만 하는 그림의 수. Word 는 그림을 담지 않은 필드에 `\d` 스위치를 적는다.
    public static func count(inLegacyWord document: Data) -> Int {
        let bytes = [UInt8](document)
        // 글은 조각마다 한 바이트(CP1252)나 두 바이트(UTF-16)로 적혀 있다
        return [1, 2].reduce(0) { $0 + linkedFields(in: bytes, stride: $1) }
    }

    private static func linkedFields(in bytes: [UInt8], stride: Int) -> Int {
        let name = Array(command.utf8)
        let length = name.count * stride
        guard bytes.count >= length else { return 0 }
        var count = 0, index = 0
        while index <= bytes.count - length {
            guard bytes[index] & 0xDF == name[0], name.indices.allSatisfy({ offset in
                let position = index + offset * stride
                return bytes[position] & 0xDF == name[offset] && (stride == 1 || bytes[position + 1] == 0)
            }) else {
                index += 1
                continue
            }
            index += length
            var switches: [UInt8] = []
            // 명령은 구분 글자(0x14)나 필드의 끝(0x15)까지다
            while index <= bytes.count - stride, switches.count < maximumInstruction {
                let isWide = stride == 2 && bytes[index + 1] != 0
                if !isWide, bytes[index] == 0x13 || bytes[index] == 0x14 || bytes[index] == 0x15 { break }
                switches.append(isWide ? UInt8(ascii: "?") : bytes[index])
                index += stride
            }
            if hasNoCopySwitch(switches) { count += 1 }
        }
        return count
    }

    private static let maximumInstruction = 4096

    /// 따옴표 안과 `\\` 는 경로다
    private static func hasNoCopySwitch(_ instruction: [UInt8]) -> Bool {
        var isQuoted = false, index = 0
        while index < instruction.count {
            if instruction[index] == UInt8(ascii: "\"") {
                isQuoted.toggle()
            } else if instruction[index] == UInt8(ascii: "\\"), index + 1 < instruction.count {
                if !isQuoted, instruction[index + 1] & 0xDF == UInt8(ascii: "D") { return true }
                index += 1
            }
            index += 1
        }
        return false
    }
}
