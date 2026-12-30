import Foundation

/// 한글 문서를 쪽에 그렸을 때 보이는 글 (`rhwp export-text`). DocLang 에 없는 자동 번호를 여기서 찾고, 빠진 글과 숨은 글을 견줘 본다.
public struct RenderedDocumentText {
    private struct Line {
        /// 보이는 그대로
        let row: String
        /// 빈칸을 뺀 글
        let text: [Character]
        /// 번호로 볼 수 있는 앞부분의 길이들 (번호 없음 = 0)
        let labels: [Int]
        /// 이미 문단과 짝지었다
        var isUsed = false
        /// 번호 없는 문단의 줄이다
        var isPlain = false
    }

    private typealias Place = (line: Int, label: Int)

    private var lines: [Line]
    /// 번호 뒤 첫 글자 → 그 글자로 시작하는 줄들. 번호 없는 문단의 줄은 따로 둔다: 섞어 두면 찾을 때마다 모두 건너뛰어야 한다.
    private var starts: [Character: ArraySlice<Place>]
    private var plainStarts: [Character: ArraySlice<Place>] = [:]
    /// 손으로 번호를 적은 문단 → 그렇게 보이는 줄들. 자동 번호가 붙은 줄도 똑같이 보일 때만.
    private var typed: [String: [Int]] = [:]
    /// 본문에서 마지막으로 번호를 찾은 줄의 다음
    private var position = 0
    /// 견줄 줄들과 이어 붙인 전체. 글자만 남긴다: 숫자와 기호는 두 쪽에서 달리 적힌다 (각주 번호, 쪽 번호, 글머리표).
    private let letters: [String]
    private let allLetters: Data
    /// `allLetters` 에서 줄이 바뀌는 자리들과 쪽마다의 끝
    private let lineBreaks: Set<Int>
    private let pageEnds: [Int]
    private let allDigits: String

    private static let longestLabel = 12
    /// 여러 쪽에 되풀이되는 줄은 머리말·꼬리말이다
    public init(pages: [String]) {
        let rows = pages.map { $0.split(whereSeparator: \.isNewline) }
        lines = rows.joined().map { row in
            let text = row.filter { !$0.isWhitespace }
            return Line(row: String(row), text: Array(text), labels: Self.labels(of: text))
        }
        var starts: [Character: [Place]] = [:]
        for (index, line) in lines.enumerated() where !line.text.isEmpty {
            for label in line.labels { starts[line.text[label], default: []].append((index, label)) }
        }
        self.starts = starts.mapValues { $0[...] }
        let spelled = rows.map { $0.map { Self.letters($0) } }
        let pagesWithLine = spelled.reduce(into: [String: Int]()) { counts, page in for line in Set(page) { counts[line, default: 0] += 1 } }
        // 로마자 쪽 번호("- ii -")는 쪽마다 다르다
        letters = spelled.joined().filter { $0.count > 1 && pagesWithLine[$0] == 1 && !$0.allSatisfy(Self.romanDigits.contains) }
        allLetters = Data(spelled.joined().joined().utf8)
        let ends = { (lengths: [Int]) in lengths.reduce(into: [0]) { ends, length in ends.append(ends[ends.count - 1] + length) } }
        lineBreaks = Set(ends(spelled.joined().map(\.utf8.count)))
        pageEnds = Array(ends(spelled.map { $0.reduce(0) { $0 + $1.utf8.count } }).dropFirst())
        allDigits = rows.joined().map(Self.digits).joined()
    }

    private static func labels(of text: String) -> [Int] {
        (0...min(longestLabel, max(text.count - 1, 0))).filter { $0 == 0 || isLabel(text.prefix($0)) }
    }

    // MARK: - 자동 번호

    /// 번호 없는 문단들의 줄을 표시해 둔다: 제목 "직원 채용" 의 번호를 "2026년 직원 채용" 에서 찾으면 "2026년" 이 번호가 된다.
    /// 같은 글이 문단보다 많이 보이면 나머지는 번호 붙은 줄일 수 있다. 쪽마다 되풀이되는 머리말·꼬리말(`running`)은 모두 표시한다.
    mutating func markPlain(_ paragraphs: [String], running: [String]) {
        let running = Set(running.map(Self.withoutSpaces)), sorted = paragraphs.map(Self.withoutSpaces).sorted()
        var unseen = Dictionary(sorted.map { ($0, 1) }, uniquingKeysWith: +)
        /// 줄에 보이는 그대로, 끝의 각주 표시를 뺀 것, 글머리표를 뺀 것
        let looks = lines.map { line in
            let text = String(line.text)
            return [text, text.replacing(/\d+\)$/, with: ""), Self.hasBullet(text) ? String(text.dropFirst()) : text]
        }
        for index in lines.indices {
            let text = looks[index][0]
            if running.contains(text) {
                lines[index].isPlain = true
            } else if let known = looks[index].first(where: { unseen[$0, default: 0] > 0 }) {
                unseen[known, default: 0] -= 1
                lines[index].isPlain = true
            } else if index + 1 < lines.count {
                // 긴 문단은 다음 줄로 이어진다
                lines[index].isPlain = Set(looks[index]).contains { start in
                    let opening = start + String(lines[index + 1].text), next = sorted.partitioningIndex { $0 >= opening }
                    return next < sorted.count && sorted[next].hasPrefix(opening)
                }
            }
        }
        // 자동 번호가 붙은 줄도 손으로 적은 "가. 추진 배경" 과 똑같이 보이면, 어느 줄이 어느 쪽인지는 차례로만 가릴 수 있다 (`pass`)
        typed = Dictionary(grouping: lines.indices.filter { !running.contains(looks[$0][0]) }) { looks[$0].first { unseen[$0] != nil } ?? "" }.filter { text, places in
            text.contains(where: \.isLetter) && Self.labels(of: text).count > 1 && places.contains { !lines[$0].isPlain }
        }
        for index in typed.values.joined() { lines[index].isPlain = false }
        plainStarts = starts.mapValues { $0.filter { lines[$0.line].isPlain }[...] }
        starts = starts.mapValues { $0.filter { !lines[$0.line].isPlain }[...] }
    }

    /// 손으로 번호를 적은 문단의 줄을 지나간다. 그런 줄이 없으면 false.
    mutating func pass(_ text: String) -> Bool {
        guard let places = typed[Self.withoutSpaces(text)] else { return false }
        if let line = places[places.partitioningIndex { $0 >= position }...].first(where: { !lines[$0].isUsed }) {
            lines[line].isUsed = true
            position = line + 1
        }
        return true
    }

    /// 빈칸을 뺀 글. 한글의 네모 숫자(U+F02B1 …)는 그린 문서에 ① 로 보인다.
    private static func withoutSpaces(_ text: String) -> String {
        let boxed: ClosedRange<UInt32> = 0xF02B1...0xF02C4
        let shown = text.filter { !$0.isWhitespace }.unicodeScalars.map { boxed.contains($0.value) ? Unicode.Scalar($0.value - boxed.lowerBound + 0x2460) ?? $0 : $0 }
        return String(String.UnicodeScalarView(shown))
    }

    /// 목록의 글머리표는 문단의 글에 없다
    private static func hasBullet(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return "oOㅇㅁ".contains(first) || !first.isLetter && !isLabel(String(first))
    }

    /// `text` 문단에 붙은 번호 ("제1조", "가."). 번호 없이 보이면 "", 찾지 못하면 nil. 한 번 찾은 줄은 다시 쓰지 않는다.
    /// 문단 전체가 이어지는 줄을 먼저 찾고(`expected` 번호가 붙은 줄부터), 없으면 앞부분만 같은 줄을 본다. 번호 없는 문단의 줄은 맨 나중이다.
    /// 문서는 차례대로 이어진다: 본문에서는 마지막으로 찾은 줄의 뒤를 먼저 본다. `goesOn` 이면 같은 줄에 수식이 이어진다.
    mutating func label(for text: String, expecting expected: String? = nil, onlyWhole: Bool = false, goesOn: Bool = false) -> String? {
        guard let place = place(of: text, expecting: expected, onlyWhole: onlyWhole, goesOn: goesOn) else { return nil }
        use(place)
        if !onlyWhole, place.label > 0 { position = place.line + 1 }
        return label(at: place)
    }

    /// 차례로 쓰이는 줄을 매번 다시 훑지 않게 앞에서 다 쓴 곳은 버린다
    private mutating func use(_ place: Place) {
        let line = lines[place.line]
        lines[place.line].isUsed = true
        while let first = starts[line.text[place.label]]?.first, lines[first.line].isUsed { starts[line.text[place.label]]?.removeFirst() }
    }

    private func place(of text: String, expecting expected: String?, onlyWhole: Bool, goesOn: Bool) -> Place? {
        let wanted = Array(Self.withoutSpaces(text))
        guard let first = wanted.first else { return nil }
        let places = starts[first] ?? [], next = onlyWhole ? places.startIndex : places.partitioningIndex { $0.line >= position }
        let likely = [places[next...], places[..<next]].joined().lazy.filter { !lines[$0.line].isUsed }
        let plain = (plainStarts[first] ?? []).lazy.filter { !lines[$0.line].isUsed }
        let isWhole = { (place: Place) in continues(wanted, at: place, goesOn: goesOn) }
        let isStart = { (place: Place) in Self.isStart(lines[place.line].text.dropFirst(place.label), of: wanted) }
        let whole = expected.flatMap { expected in likely.first { label(at: $0) == expected && isWhole($0) } } ?? likely.first(where: isWhole)
        if onlyWhole || whole != nil { return whole }
        return likely.first(where: isStart) ?? plain.first { $0.label == 0 && isWhole($0) } ?? plain.first(where: isStart)
    }

    /// "제 1 장" 은 붙여 적고 "Article 1." 은 보이는 그대로
    private func label(at place: Place) -> String {
        let line = lines[place.line], label = line.text.prefix(place.label)
        guard label.count > 1, label[1].isLetter, label.allSatisfy(\.isASCII) else { return String(label) }
        var left = label.count
        return String(line.row.drop(while: \.isWhitespace).prefix { character in
            defer { if !character.isWhitespace { left -= 1 } }
            return left > 0
        })
    }

    /// `text` 가 이 줄에서 시작해 다음 줄들로 이어지고, 문단이 끝나는 곳에서 줄도 끝나는가. 이만큼 같으면 나머지는 보지 않는다: 쪽이 넘어갈 수 있다.
    private func continues(_ text: [Character], at place: Place, goesOn: Bool) -> Bool {
        let enough = 20, shortest = 4
        var matched = 0, label = place.label
        for line in lines[place.line...] {
            var part = line.text.dropFirst(label)
            label = 0
            while let character = part.first {
                if matched < text.count, character == text[matched] {
                    matched += 1
                    part = part.dropFirst()
                } else if goesOn, matched == text.count, matched >= shortest {
                    return true
                } else if let mark = Self.noteMarkLength(part) {
                    part = part.dropFirst(mark)
                } else {
                    return false
                }
            }
            if matched >= min(text.count, enough) { return true }
        }
        return false
    }

    /// 본문에 붙은 각주 표시 ("1)", "a)") 의 길이
    private static func noteMarkLength(_ text: ArraySlice<Character>) -> Int? {
        let mark = text.prefix(4).prefix { $0.isNumber || ($0.isASCII && $0.isLetter) }
        return (1...3).contains(mark.count) && text.dropFirst(mark.count).first == ")" ? mark.count + 1 : nil
    }

    /// 표의 칸처럼 한 줄에 다른 것이 이어지면 줄이 문단보다 길다
    private static func isStart(_ line: ArraySlice<Character>, of text: [Character]) -> Bool {
        let shortest = 4
        if line.count > text.count { return text.count >= shortest && line.starts(with: text) }
        return line.count >= min(shortest, text.count) && text.starts(with: line)
    }

    private static let romanDigits = "ivxlcdmIVXLCDM"
    /// ㈀ 부터 ㈞, ⒜ 부터 ⓩ, ㉠ 부터 ㉻
    private static let enclosedLetters: [ClosedRange<UInt32>] = [0x3200...0x321E, 0x249C...0x24E9, 0x3260...0x327B]

    /// 숫자나 ①·Ⅳ 가 든 짧은 글, ㉮ 같은 글자, 또는 "가." "(a)" "iv)" 처럼 기호가 붙은 글자
    static func isLabel(_ text: some StringProtocol) -> Bool {
        if text.unicodeScalars.contains(where: { $0.properties.numericType != nil }) {
            return text.filter(\.isLetter).count <= 4 || text.allSatisfy(\.isASCII)
        }
        if text.count == 1, let scalar = text.unicodeScalars.first, enclosedLetters.contains(where: { $0.contains(scalar.value) }) { return true }
        guard let last = text.last, ".)]>〉》」』】:、".contains(last) else { return false }
        let core = text.drop { "([<〈《「『【".contains($0) }.dropLast()
        return core.count == 1 ? core.allSatisfy(\.isLetter) : !core.isEmpty && core.allSatisfy(romanDigits.contains)
    }

    /// 빈칸이 있던 자리에 번호가 든 줄 ("표   매출" → "표 1 매출"). 여러 줄로 나뉘어 있으면 잇는다.
    mutating func numbered(_ text: String) -> String? {
        let longestNumber = 6
        let words = text.split(whereSeparator: \.isWhitespace), wanted = Array(words.joined())
        guard let first = wanted.first, let places = starts[first] else { return nil }
        let gaps = words.reduce(into: [0]) { ends, word in ends.append(ends[ends.count - 1] + word.count) }.dropFirst()
        for place in places where place.label == 0 && !lines[place.line].isUsed {
            // 첫 줄은 빈칸까지 같고 거기서 번호가 나온다
            let opening = lines[place.line].text, same = zip(opening, wanted).prefix { $0 == $1 }.count
            guard gaps.contains(where: { $0 <= same && ($0 == opening.count || Self.isNumberPart(opening[$0])) }) else { continue }
            var joined: [Character] = [], end = place.line
            while joined.count <= wanted.count, end < lines.count {
                joined += lines[end].text
                end += 1
            }
            // 설명 끝에 붙은 각주 표시는 세지 않는다
            if joined.count > wanted.count, let mark = String(joined).firstMatch(of: /\D(\d+\))$/)?.1.count, joined.dropLast(mark).last == wanted.last { joined.removeLast(mark) }
            let extra = joined.count - wanted.count
            guard (1...longestNumber).contains(extra), gaps.contains(where: { gap in
                joined.starts(with: wanted[..<gap]) && joined[(gap + extra)...].elementsEqual(wanted[gap...]) && joined[gap..<(gap + extra)].allSatisfy(Self.isNumberPart)
            }) else { continue }
            use(place)
            return lines[place.line..<end].map(\.row).joined().trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func isNumberPart(_ character: Character) -> Bool { character.isNumber || "-.IVXivx".contains(character) }

    // MARK: - 견주기

    /// 숨은 글이 우연히 보이는 글과 겹치는 것보다 긴 조각
    private static let shortestPiece = 8
    /// 찾지 못한 글을 이만큼 세면 멈춘다: 하나마다 문서 전체를 훑는다
    private static let enough = 200

    /// 그린 문서에는 있는데 `text` 에는 없는 줄의 수 (그림 설명, 묶은 도형의 글).
    /// 수식은 두 쪽이 적는 말이 달라, 수식이 있는 문서에서는 로마자가 든 줄을 세지 않는다.
    func linesMissing(from text: String, hasFormulas: Bool) -> Int {
        var finder = Finder(Data(Self.letters(text).utf8)), missing = 0
        for line in letters where missing < Self.enough {
            if hasFormulas, line.unicodeScalars.contains(where: \.isASCII) { continue }
            if finder.contains(line) { continue }
            // 글머리표로 쓴 글자는 옮긴 글에 없다
            let mayHaveBullet = line.count > 2 || line.first.map("oOㅇㅁ".contains) == true
            if !mayHaveBullet || !finder.contains(String(line.dropFirst())) { missing += 1 }
        }
        return missing
    }

    /// `paragraphs` 가운데 그린 문서에 없는 것의 수 (숨은 설명). 쪽이 문단 가운데서 넘어갈 수 있어 조각으로 나누어 찾는다.
    func paragraphsMissing(_ paragraphs: [String]) -> Int {
        let shortestNumber = 5
        var finder = Finder(allLetters), missing = 0
        for paragraph in paragraphs where missing < Self.enough {
            var rest = Array(Self.letters(paragraph))
            if rest.count < 2 {
                let digits = Self.digits(paragraph)
                if digits.count >= shortestNumber, !allDigits.contains(digits) { missing += 1 }
                continue
            }
            while !rest.isEmpty {
                var found = finder.longestStart(of: rest)
                if found < min(Self.shortestPiece, rest.count) {
                    // 쪽을 넘어가는 표의 칸은 앞쪽에 짧은 줄 하나만 남기기도 한다
                    found = (0...found).last { $0 > 0 && isSplit(rest, at: $0, in: finder) } ?? 0
                }
                guard found > 0 else {
                    missing += 1
                    break
                }
                rest.removeFirst(found)
            }
        }
        return missing
    }

    /// `text` 의 앞 `length` 글자가 어느 쪽의 줄 끝에서 끝나고 나머지가 다음 쪽의 줄 머리에서 이어지는가
    private func isSplit(_ text: [Character], at length: Int, in finder: Finder) -> Bool {
        let rest = text.dropFirst(length)
        return finder.contains(String(text.prefix(length)), in: 0..<allLetters.count) { found in
            let page = pageEnds.partitioningIndex { $0 >= found.upperBound }
            guard lineBreaks.contains(found.upperBound), page + 1 < pageEnds.count else { return false }
            return finder.contains(String(rest.prefix(Self.shortestPiece)), in: pageEnds[page]..<pageEnds[page + 1]) {
                lineBreaks.contains($0.lowerBound) && (rest.count > Self.shortestPiece || lineBreaks.contains($0.upperBound))
            }
        }
    }

    /// 닫는 괄호 바로 앞의 글자 하나는 뺀다: 각주 표시("a)")는 한쪽에만 있다
    private static func letters(_ text: some StringProtocol) -> String {
        var result = "", isAfterLetter = false
        for scalar in text.unicodeScalars {
            if scalar == ")", isAfterLetter { result.unicodeScalars.removeLast() }
            isAfterLetter = scalar.properties.isAlphabetic
            if isAfterLetter { result.unicodeScalars.append(scalar) }
        }
        return result
    }

    private static func digits(_ text: some StringProtocol) -> String { String(text.filter { $0.isASCII && $0.isNumber }) }

    /// 두 글은 거의 같은 차례로 이어진다: 앞에서 찾은 자리부터 본다
    private struct Finder {
        private let text: Data
        private var position: Data.Index

        init(_ text: Data) {
            self.text = text
            position = text.startIndex
        }

        mutating func contains(_ part: String) -> Bool {
            let wanted = Data(part.utf8)
            guard let found = text.range(of: wanted, in: position..<text.endIndex) ?? text.range(of: wanted) else { return false }
            position = found.lowerBound
            return true
        }

        func contains(_ part: String, in range: Range<Data.Index>, where isRight: (Range<Data.Index>) -> Bool) -> Bool {
            let wanted = Data(part.utf8)
            var start = range.lowerBound
            while let found = text.range(of: wanted, in: start..<range.upperBound) {
                if isRight(found) { return true }
                start = found.upperBound
            }
            return false
        }

        /// `part` 의 앞부분 가운데 어딘가에 있는 가장 긴 것의 길이
        mutating func longestStart(of part: [Character]) -> Int {
            if contains(String(part)) { return part.count }
            return (1..<max(part.count, 1)).partitioningIndex { !contains(String(part.prefix($0))) } - 1
        }
    }
}

private extension RandomAccessCollection where Index == Int {
    /// 앞은 모두 거짓이고 뒤는 모두 참일 때, `isAfter` 가 처음 참이 되는 자리
    func partitioningIndex(where isAfter: (Element) -> Bool) -> Int {
        var low = startIndex, high = endIndex
        while low < high {
            let middle = (low + high) / 2
            if isAfter(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
