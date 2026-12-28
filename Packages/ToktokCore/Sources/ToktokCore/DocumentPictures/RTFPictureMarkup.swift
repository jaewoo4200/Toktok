import Foundation

/// RTF 의 그림 자리에 표식을 끼우고 그림 바이트를 뺀다.
///
/// - AppKit 은 `\pict` 를 버릴 뿐 아니라, `\bin` 으로 든 그림의 중괄호를 묶음으로 세어 뒤 본문까지 잃는다. 그림 묶음을 `{}` 로 바꿔 넘기면 둘 다 풀린다.
/// - AppKit 은 `\*` 묶음과 `\object` 안의 글도 버린다. 표식은 그런 묶음의 바깥 앞에 둔다.
/// - 같은 그림을 두 번 적는 일이 흔하다 (`\shppict` + `\nonshppict`, 도형의 `pib` + `fillBlip`, `\shpinst` + `\shprslt`). 그릴 수 있는 첫 것만 쓴다.
/// - 떠 있는 그림의 크기·자르기·회전·뒤집기는 그림이 아니라 도형(`\shp`)의 속성이고, 그림보다 뒤에 적히기도 한다. 도형이 닫힐 때 적용한다.
/// - 머리글·바닥글·각주, 배경, 숨기거나 지운 글자의 그림은 목록에도 넣지 않는다.
public enum RTFPictureMarkup {
    /// RTF 가 아니거나 묶음이 닫히지 않으면 nil (그림 없이 원래대로 읽으면 된다)
    public static func extract(from rtf: Data, marker: PictureMarker = PictureMarker()) -> PictureMarkup? {
        var parser = Parser(marker: marker, bytes: [UInt8](rtf))
        return parser.run()
    }

    private struct Group {
        var start: Int
        var destination: String?
        /// `\*` 로 시작한다 (모르는 프로그램은 통째로 버려도 되는 묶음)
        var isIgnorable = false
        /// `\v`·`\deleted` 글자 속성. 안쪽 묶음이 물려받는다.
        var isHidden = false
        var isDeleted = false
        /// 도형(`\shp`, `\shpgrp`)의 자리(트윕)와 속성(`\sp`)
        var numbers: [String: Int] = [:]
        var properties: [String: Double] = [:]
        /// 도형 자신의 그림(하나뿐이다)의 번호와, 그릴 수 없는 그림이 있었는지
        var picture: Int?
        var hasUnusablePicture = false
        /// 묶음(`\shpgrp`)에 든 도형들의 그림 번호
        var groupedPictures: [Int] = []
        /// 글상자의 글이나 묶인 도형까지 통틀어 그림이 있었는지. 있으면 `\shprslt` 의 것은 같은 그림이다.
        var containsPicture = false

        var isShape: Bool { destination == "shp" || destination == "shpgrp" }
    }

    private struct Picture {
        var depth: Int
        var numbers: [String: Int] = [:]
        /// `\picprop` 의 속성
        var properties: [String: Double] = [:]
        var isBitmap = false
        var hex: [UInt8] = []
        var binary = Data()
    }

    /// 그림을 담는 `\*` 묶음. 그 밖의 `\*` 묶음(배경, 목록 그림, 서식 파일 정보)의 그림은 본문 것이 아니다.
    private static let pictureDestinations: Set<String> = ["shppict", "shpinst", "do"]
    private static let skippedDestinations: Set<String> = [
        "nonshppict", "header", "headerl", "headerr", "headerf", "footer", "footerl", "footerr", "footerf", "footnote", "background",
        "info",
    ]

    private struct Parser {
        let marker: PictureMarker
        let bytes: [UInt8]
        var index = 0
        var groups: [Group] = []
        var picture: Picture?
        /// 지금 읽는 `\sn`·`\sv` 의 글자와 마지막 `\sn` 의 이름
        var propertyText: [UInt8] = []
        var propertyName = ""
        var pictures: [EmbeddedPicture] = []
        var edits = ByteEdits()

        mutating func run() -> PictureMarkup? {
            // 앞에 빈 줄이 있는 파일도 AppKit 은 읽는다
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
            guard bytes[index...].starts(with: "{\\rtf".utf8) else { return nil }
            while index < bytes.count {
                switch bytes[index] {
                case UInt8(ascii: "{"):
                    // 묶음의 목적지는 첫 낱말뿐이다. 안쪽 묶음 뒤에 오는 낱말은 목적지가 아니다.
                    if let last = groups.indices.last, groups[last].destination == nil { groups[last].destination = "" }
                    groups.append(Group(start: index, isHidden: groups.last?.isHidden ?? false, isDeleted: groups.last?.isDeleted ?? false))
                    index += 1
                case UInt8(ascii: "}"):
                    index += 1
                    closeGroup()
                    // 마지막 묶음 뒤의 바이트(널, 줄바꿈)는 문서가 아니다
                    if groups.isEmpty { return PictureMarkup(data: edits.applied(to: bytes), pictures: pictures, marker: marker) }
                case UInt8(ascii: "\\"):
                    guard readControl() else { return nil }
                default:
                    readText(bytes[index])
                    index += 1
                }
            }
            return nil
        }

        /// 그림의 16진수나 속성의 글자. 수 MB 가 한 바이트씩 지나므로 그림을 지역 변수로 꺼내지 않는다 (꺼내면 바이트마다 전체가 복사된다).
        private mutating func readText(_ byte: UInt8) {
            if picture?.depth == groups.count {
                if let digit = Self.hexValue(byte) { picture?.hex.append(digit) }
            } else if byte != 0x0A, byte != 0x0D, groups[groups.count - 1].destination == "sn" || groups[groups.count - 1].destination == "sv" {
                propertyText.append(byte)
            }
        }

        /// 제어 낱말·기호 하나. 데이터가 모자라면 거짓.
        private mutating func readControl() -> Bool {
            index += 1
            guard index < bytes.count else { return false }
            guard Self.isLetter(bytes[index]) else {
                if bytes[index] == UInt8(ascii: "*"), groups[groups.count - 1].destination == nil { groups[groups.count - 1].isIgnorable = true }
                index += bytes[index] == UInt8(ascii: "'") ? 3 : 1
                return true
            }
            let wordStart = index
            while index < bytes.count, Self.isLetter(bytes[index]) { index += 1 }
            let word = String(decoding: bytes[wordStart..<index], as: UTF8.self)
            let numberStart = index
            if index < bytes.count, bytes[index] == UInt8(ascii: "-") { index += 1 }
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1 }
            let number = Int(String(decoding: bytes[numberStart..<index], as: UTF8.self))
            if index < bytes.count, bytes[index] == 0x20 { index += 1 }

            if word == "bin" {
                guard let count = number, count >= 0 else { return true }
                guard count <= bytes.count - index else { return false }
                if picture?.depth == groups.count { picture?.binary.append(contentsOf: bytes[index..<(index + count)]) }
                index += count
                return true
            }
            handle(word, number)
            return true
        }

        private mutating func handle(_ word: String, _ number: Int?) {
            let last = groups.count - 1
            if groups[last].destination == nil {
                groups[last].destination = word
                switch word {
                case "pict" where picture == nil:
                    picture = Picture(depth: groups.count)
                    return
                case "sn", "sv":
                    propertyText.removeAll(keepingCapacity: true)
                    return
                default: break
                }
            }
            if picture?.depth == groups.count {
                if word == "pngblip" || word == "jpegblip" { picture?.isBitmap = true }
                if let number { picture?.numbers[word] = number }
                return
            }
            switch word {
            case "v": groups[last].isHidden = number != 0
            case "deleted": groups[last].isDeleted = number != 0
            case "plain": groups[last].isHidden = false
            case "shpleft", "shptop", "shpright", "shpbottom":
                guard let shape = enclosingShape, let number else { return }
                groups[shape].numbers[word] = number
            default: break
            }
        }

        private mutating func closeGroup() {
            defer { groups.removeLast() }
            let last = groups.count - 1
            switch groups[last].destination {
            case "pict":
                if let closed = picture, closed.depth == groups.count { finishPicture(closed) }
            case "sn":
                propertyName = String(decoding: propertyText, as: UTF8.self)
            case "sv":
                guard !propertyName.isEmpty, let value = Double(String(decoding: propertyText, as: UTF8.self)) else { return }
                if picture != nil {
                    picture?.properties[propertyName] = value
                } else if let shape = enclosingShape {
                    groups[shape].properties[propertyName] = value
                }
            case "shp", "shpgrp":
                finishShape(last)
            default: break
            }
        }

        private mutating func finishPicture(_ closed: Picture) {
            picture = nil
            let start = groups[groups.count - 1].start
            defer { edits.replace(start..<index, with: "{}") }
            // 데이터가 없는 \pict 는 그림이 아니다 (LibreOffice 는 묶은 그림의 pib 를 비워 둔다)
            guard !isSkipped, !(closed.hex.isEmpty && closed.binary.isEmpty) else { return }
            var embedded = embeddedPicture(closed)
            Self.apply(closed.properties, to: &embedded)
            if embedded.source == .unsupported, let shape = enclosingShape {
                // 같은 도형에 그릴 수 있는 것이 뒤따를 수 있다: 도형이 닫힐 때 센다
                groups[shape].hasUnusablePicture = true
                return
            }
            // 기호 글꼴(Symbol) 구간에서는 영문이 그리스 글자가 된다: \plain 으로 글자 모양을 되돌린다
            edits.insert("{\\plain \(marker.text(pictures.count))}", at: insertionPoint(or: start))
            if let shape = enclosingShape { groups[shape].picture = pictures.count }
            add(embedded)
        }

        private mutating func add(_ picture: EmbeddedPicture) {
            pictures.append(picture)
            for index in groups.indices where groups[index].isShape { groups[index].containsPicture = true }
        }

        private mutating func finishShape(_ shape: Int) {
            var members = groups[shape].groupedPictures
            for index in members {
                pictures[index].orientation = Self.orientation(groups[shape].properties, over: PictureOrientation()).applied(to: pictures[index].orientation)
            }
            if let index = groups[shape].picture {
                if let size = size(ofShape: shape) { (pictures[index].width, pictures[index].height) = size }
                Self.apply(groups[shape].properties, to: &pictures[index])
                members.append(index)
            } else if groups[shape].hasUnusablePicture {
                add(EmbeddedPicture(source: .unsupported))
            }
            // 바깥 묶음이 닫힐 때 그 방향도 따른다
            if !members.isEmpty, let parent = groups[..<shape].lastIndex(where: { $0.isShape || $0.destination == "shptxt" }), groups[parent].destination == "shpgrp" {
                groups[parent].groupedPictures += members
            }
        }

        // MARK: 자리와 조건

        private func insertionPoint(or start: Int) -> Int {
            groups.first { $0.isIgnorable || $0.destination == "object" }?.start ?? start
        }

        /// 지금 자리를 감싼 도형. 도형 안 글상자(`\shptxt`)의 글과 그림은 본문과 같으므로 거기서 멈춘다.
        private var enclosingShape: Int? {
            groups.lastIndex { $0.isShape || $0.destination == "shptxt" }.flatMap { groups[$0].isShape ? $0 : nil }
        }

        private var isSkipped: Bool {
            if groups[groups.count - 1].isHidden || groups[groups.count - 1].isDeleted { return true }
            if let shape = enclosingShape, groups[shape].picture != nil { return true }
            if let result = groups.lastIndex(where: { $0.destination == "shprslt" }),
               let shape = groups[..<result].lastIndex(where: \.isShape), groups[shape].containsPicture { return true }
            return groups.contains { group in
                let destination = group.destination ?? ""
                return RTFPictureMarkup.skippedDestinations.contains(destination)
                    || group.isIgnorable && !RTFPictureMarkup.pictureDestinations.contains(destination)
            }
        }

        // MARK: 크기와 모양

        /// 도형의 크기 (포인트). 묶음 안 도형은 묶음 좌표(`rel…`)를 바깥 묶음의 크기로 환산한다.
        private func size(ofShape shape: Int) -> (Double, Double)? {
            var current = shape
            var share = (width: 1.0, height: 1.0)
            while true {
                let numbers = groups[current].numbers
                if let left = numbers["shpleft"], let right = numbers["shpright"], let top = numbers["shptop"], let bottom = numbers["shpbottom"] {
                    guard right > left, bottom > top else { return nil }
                    return ((Double(right) - Double(left)) / 20 * share.width, (Double(bottom) - Double(top)) / 20 * share.height)
                }
                let inner = groups[current].properties
                guard let width = Self.span(inner, "relLeft", "relRight"), let height = Self.span(inner, "relTop", "relBottom"),
                      let parent = groups[..<current].lastIndex(where: { $0.destination == "shpgrp" }) else { return nil }
                let outer = groups[parent].properties
                guard let outerWidth = Self.span(outer, "groupLeft", "groupRight"), let outerHeight = Self.span(outer, "groupTop", "groupBottom") else { return nil }
                share = (share.width * width / outerWidth, share.height * height / outerHeight)
                current = parent
            }
        }

        private static func span(_ values: [String: Double], _ from: String, _ to: String) -> Double? {
            guard let start = values[from], let end = values[to], end > start else { return nil }
            return end - start
        }

        private func embeddedPicture(_ picture: Picture) -> EmbeddedPicture {
            let data = picture.binary.isEmpty ? Self.data(fromHex: picture.hex) : picture.binary
            let horizontal = side(picture.numbers, goal: "picwgoal", pixels: "picw", scale: "picscalex", crops: ("piccropl", "piccropr"))
            let vertical = side(picture.numbers, goal: "pichgoal", pixels: "pich", scale: "picscaley", crops: ("piccropt", "piccropb"))
            let insets = PictureInsets(left: horizontal.crops.0, top: vertical.crops.0, right: horizontal.crops.1, bottom: vertical.crops.1)
            return EmbeddedPicture(
                source: picture.isBitmap && !data.isEmpty ? .data(data) : .unsupported,
                width: horizontal.length, height: vertical.length, crop: insets.isZero ? .none : .fraction(insets)
            )
        }

        /// 한 방향의 놓인 길이(포인트)와 양 끝을 자른 비율. 값은 트윕(1/20pt)이고, 목표 크기가 없으면 픽셀 수를 96dpi 로 본다.
        private func side(
            _ numbers: [String: Int], goal: String, pixels: String, scale: String, crops: (String, String)
        ) -> (length: Double?, crops: (Double, Double)) {
            let scale = Double(numbers[scale] ?? 100) / 100
            guard let goal = numbers[goal].map(Double.init), goal > 0 else {
                return (numbers[pixels].map { Double($0) * 0.75 * scale }, (0, 0))
            }
            let cut = (Double(numbers[crops.0] ?? 0), Double(numbers[crops.1] ?? 0))
            return ((goal - max(0, cut.0) - max(0, cut.1)) / 20 * scale, (cut.0 / goal, cut.1 / goal))
        }

        /// 도형 속성: 자르기와 회전은 1/65536 단위
        private static func apply(_ properties: [String: Double], to picture: inout EmbeddedPicture) {
            let insets = PictureInsets(
                left: (properties["cropFromLeft"] ?? 0) / 65_536, top: (properties["cropFromTop"] ?? 0) / 65_536,
                right: (properties["cropFromRight"] ?? 0) / 65_536, bottom: (properties["cropFromBottom"] ?? 0) / 65_536
            )
            if !insets.isZero { picture.crop = .fraction(insets) }
            picture.orientation = orientation(properties, over: picture.orientation)
        }

        /// 적힌 것만 바꾼 방향
        private static func orientation(_ properties: [String: Double], over known: PictureOrientation) -> PictureOrientation {
            PictureOrientation(
                quarterTurns: properties["rotation"].map { quarterTurns(degrees: $0 / 65_536) } ?? known.quarterTurns,
                flipsHorizontally: properties["fFlipH"].map { $0 != 0 } ?? known.flipsHorizontally,
                flipsVertically: properties["fFlipV"].map { $0 != 0 } ?? known.flipsVertically
            )
        }

        private static func data(fromHex digits: [UInt8]) -> Data {
            var data = Data(capacity: digits.count / 2)
            var index = 0
            while index + 1 < digits.count {
                data.append(digits[index] << 4 | digits[index + 1])
                index += 2
            }
            return data
        }

        private static func hexValue(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: return byte - 0x30
            case 0x41...0x46: return byte - 0x37
            case 0x61...0x66: return byte - 0x57
            default: return nil
            }
        }

        private static func isLetter(_ byte: UInt8) -> Bool {
            (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
        }
    }
}
