import Foundation

/// 자막 큐 하나. 시간은 초 단위.
public struct SubtitleCue: Sendable, Hashable {
    public var start: Double
    public var end: Double
    /// 줄은 "\n" 으로 잇는다
    public var text: String
    /// VTT 큐 식별자. SRT 의 번호는 다시 매기므로 보관하지 않는다.
    public var identifier: String?

    public init(start: Double, end: Double, text: String, identifier: String? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.identifier = identifier
    }
}

/// SRT/WebVTT 자막 읽기·쓰기와 대본 추출, 시간 밀기. 값 입력 → 값 출력.
public enum Subtitles {
    // MARK: - 읽기

    /// 관대한 SRT 파서.
    /// - BOM, CRLF/CR 줄 끝, 빠지거나 망가진 번호 줄, 밀리초 앞의 "," 또는 ".", 1–3 자리 밀리초, 여분의 빈 줄을 견딘다.
    /// - 시간 줄의 끝 시각 뒤에 붙은 위치 태그("X1:40 X2:600 …")는 무시한다.
    /// - 큐 글은 시간 줄 다음(바로 뒤 빈 줄은 건너뜀)부터 빈 줄 또는 다음 시간 줄까지. 빈 줄 없이 다음 큐가 이어지면 시간 줄 바로 앞의 숫자 줄은 번호로 보고 뺀다.
    /// - 글이 없는 큐는 건너뛴다. 각 줄의 앞뒤 공백은 지운다.
    public static func parseSRT(_ text: String) -> [SubtitleCue] {
        let lines = normalizedLines(text)
        var cues: [SubtitleCue] = []
        var index = 0
        while index < lines.count {
            guard let timing = parseTimingLine(lines[index]) else {
                index += 1
                continue
            }
            index += 1
            while index < lines.count, isBlank(lines[index]) { index += 1 }

            var textLines: [String] = []
            var stoppedAtTiming = false
            while index < lines.count {
                let line = lines[index]
                if isBlank(line) { break }
                if parseTimingLine(line) != nil {
                    stoppedAtTiming = true
                    break
                }
                textLines.append(line.trimmingCharacters(in: .whitespaces))
                index += 1
            }
            if stoppedAtTiming, let last = textLines.last, isIndexLine(last) {
                textLines.removeLast()
            }
            let body = textLines.joined(separator: "\n")
            if !isBlank(body) {
                cues.append(SubtitleCue(start: timing.start, end: timing.end, text: body))
            }
        }
        return cues
    }

    /// WebVTT 파서.
    /// - "WEBVTT" 머리 줄(뒤에 글이 붙어도 됨)과 그 머리 블록("Kind: …", "Language: …")은 건너뛴다. 머리 줄이 없어도 큐는 읽는다.
    /// - NOTE / STYLE / REGION 블록은 건너뛴다.
    /// - 시간 줄 바로 앞 줄이 있으면 큐 식별자다. 시각은 시 없이(mm:ss.ttt) 써도 되고, 끝 시각 뒤의 큐 설정("align:start …")은 무시한다.
    /// - 글이 없는 큐는 건너뛴다 (SRT 와 같은 규칙).
    public static func parseVTT(_ text: String) -> [SubtitleCue] {
        let lines = normalizedLines(text)
        var cues: [SubtitleCue] = []
        var blockStart = 0
        var isFirstBlock = true
        while blockStart < lines.count {
            // 빈 줄로 나뉜 블록 하나
            while blockStart < lines.count, isBlank(lines[blockStart]) { blockStart += 1 }
            guard blockStart < lines.count else { break }
            var blockEnd = blockStart
            while blockEnd < lines.count, !isBlank(lines[blockEnd]) { blockEnd += 1 }
            let block = Array(lines[blockStart..<blockEnd])
            cues += vttCues(in: block, isFirstBlock: isFirstBlock)
            isFirstBlock = false
            blockStart = blockEnd
        }
        return cues
    }

    /// "00:01:02,500" / "01:02.5" / "1:02:03.25" → 초. 형식이 틀리면 nil.
    /// `[시:]분:초[(,|.)소수]`. 첫 칸은 자릿수 제한이 없고, 뒤 칸은 1–2 자리이며 60 미만이어야 한다. 소수 부분은 십진 소수로 읽는다 ("1,5" → 1.5초).
    public static func parseTimestamp(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        var fields = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 2 || fields.count == 3, var last = fields.popLast() else { return nil }

        var fraction = 0.0
        if let separator = last.firstIndex(where: { $0 == "," || $0 == "." }) {
            let digits = last[last.index(after: separator)...]
            guard !digits.isEmpty, digits.count <= 9, digits.allSatisfy(isASCIIDigit),
                  let value = Double("0." + digits)
            else { return nil }
            fraction = value
            last = String(last[..<separator])
        }
        fields.append(last)

        var total = 0.0
        for (position, field) in fields.enumerated() {
            guard !field.isEmpty, field.allSatisfy(isASCIIDigit) else { return nil }
            if position == 0 {
                guard field.count <= 9, let value = Int(field) else { return nil }
                total = Double(value)
            } else {
                guard field.count <= 2, let value = Int(field), value < 60 else { return nil }
                total = total * 60 + Double(value)
            }
        }
        return total + fraction
    }

    /// SRT 는 `millisecondSeparator` 에 ",", VTT 는 "." 를 준다: 항상 시를 써서 "HH:MM:SS,mmm".
    /// 가장 가까운 밀리초로 반올림하고, 음수·NaN 은 0 으로 본다. 100 시간 이상이면 시 칸이 세 자리가 된다.
    public static func timestamp(_ seconds: Double, millisecondSeparator: Character) -> String {
        let clamped = seconds.isFinite ? max(0, seconds) : 0
        let totalMilliseconds = Int(min(clamped * 1000, 9e15).rounded())
        let milliseconds = totalMilliseconds % 1000
        let totalSeconds = totalMilliseconds / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds / 60) % 60
        let secs = totalSeconds % 60
        return "\(padded(hours, 2)):\(padded(minutes, 2)):\(padded(secs, 2))\(millisecondSeparator)\(padded(milliseconds, 3))"
    }

    // MARK: - 쓰기

    /// SRT 로 쓴다: 1 부터 차례로 번호, 큐 사이에 빈 줄 하나, "\n" 으로 끝난다. 큐가 없으면 "".
    /// 큐 글 안의 빈 줄은 큐를 끊으므로 뺀다.
    public static func serializeSRT(_ cues: [SubtitleCue]) -> String {
        cues.enumerated().map { offset, cue in
            let timing = "\(timestamp(cue.start, millisecondSeparator: ",")) --> \(timestamp(cue.end, millisecondSeparator: ","))"
            return "\(offset + 1)\n\(timing)\n\(cueBody(cue.text))\n"
        }.joined(separator: "\n")
    }

    /// WebVTT 로 쓴다: "WEBVTT\n\n" 다음에 큐들 (식별자가 있으면 식별자 줄부터), 큐 사이에 빈 줄, "\n" 으로 끝난다.
    /// 큐 글 안의 빈 줄은 빼고, VTT 에서 금지된 "-->" 는 "->" 로 바꾼다.
    public static func serializeVTT(_ cues: [SubtitleCue]) -> String {
        let body = cues.map { cue in
            var block = ""
            if let identifier = cue.identifier {
                let line = identifier
                    .components(separatedBy: .newlines)
                    .joined(separator: " ")
                    .replacingOccurrences(of: "-->", with: "->")
                    .trimmingCharacters(in: .whitespaces)
                if !line.isEmpty { block += line + "\n" }
            }
            block += "\(timestamp(cue.start, millisecondSeparator: ".")) --> \(timestamp(cue.end, millisecondSeparator: "."))\n"
            block += cueBody(cue.text).replacingOccurrences(of: "-->", with: "->") + "\n"
            return block
        }.joined(separator: "\n")
        return "WEBVTT\n\n" + body
    }

    // MARK: - 변형

    /// 순수 대본: 꾸밈 표시(<i> <b> <u> <font …>, VTT <c.class> <v 화자>, 줄 안 시각 <00:00:01.000>, ASS 의 {\an8} 같은 지시)를 지우고
    /// &amp; &lt; &gt; &nbsp; (그리고 &quot; &#39; &apos;)를 풀고, 큐 하나의 줄들은 공백으로 이어 한 줄로, 큐마다 한 줄씩 쓴다.
    /// 연달아 같은 줄은 한 번만 쓰고, 지우고 나서 빈 큐는 건너뛴다. "\n" 으로 끝나며, 남는 줄이 없으면 "".
    public static func plainText(_ cues: [SubtitleCue]) -> String {
        var lines: [String] = []
        for cue in cues {
            let joined = normalizedLines(cue.text)
                .map { decodeEntities(stripMarkup($0)) }
                .joined(separator: " ")
            let line = joined
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !line.isEmpty, line != lines.last else { continue }
            lines.append(line)
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// 모든 큐를 `seconds` 만큼 민다 (음수면 앞으로). 시각은 0 아래로 내려가지 않고, 끝이 0 이하가 된 큐는 뺀다.
    public static func shifted(_ cues: [SubtitleCue], by seconds: Double) -> [SubtitleCue] {
        guard seconds.isFinite else { return cues }
        return cues.compactMap { cue in
            var moved = cue
            moved.start = max(0, cue.start + seconds)
            moved.end = max(0, cue.end + seconds)
            return moved.end > 0 ? moved : nil
        }
    }

    // MARK: - 내부

    /// BOM 을 버리고 CRLF/CR 을 LF 로 바꾼 뒤 줄로 나눈다
    static func normalizedLines(_ text: String) -> [String] {
        var normalized = text
        if normalized.unicodeScalars.first == "\u{FEFF}" {
            normalized.unicodeScalars.removeFirst()
        }
        normalized = normalized
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// "시작 --> 끝 [설정…]". 끝 시각 뒤의 SRT 위치 태그나 VTT 큐 설정은 무시한다.
    static func parseTimingLine(_ line: String) -> (start: Double, end: Double)? {
        guard let arrow = line.range(of: "-->") else { return nil }
        let left = line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
        let right = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let endToken = right.split(whereSeparator: { $0 == " " || $0 == "\t" }).first,
              let start = parseTimestamp(left),
              let end = parseTimestamp(String(endToken))
        else { return nil }
        return (start, end)
    }

    private static func vttCues(in block: [String], isFirstBlock: Bool) -> [SubtitleCue] {
        guard let first = block.first?.trimmingCharacters(in: .whitespaces) else { return [] }
        if ["NOTE", "STYLE", "REGION"].contains(where: { startsBlock(first, keyword: $0) }) { return [] }
        let isHeader = isFirstBlock && first.hasPrefix("WEBVTT")

        var cues: [SubtitleCue] = []
        var index = 0
        var isFirstTiming = true
        while index < block.count {
            guard let timing = parseTimingLine(block[index]) else {
                index += 1
                continue
            }
            // 블록 첫 시간 줄의 바로 앞 줄이 식별자. 빈 줄 없이 머리 블록에 붙은 큐라면 앞 줄은 머리 줄이다.
            var identifier: String?
            if isFirstTiming, index >= 1, !isHeader {
                let candidate = block[index - 1].trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty { identifier = candidate }
            }
            isFirstTiming = false
            index += 1
            var textLines: [String] = []
            while index < block.count, parseTimingLine(block[index]) == nil {
                textLines.append(block[index].trimmingCharacters(in: .whitespaces))
                index += 1
            }
            let body = textLines.joined(separator: "\n")
            if !isBlank(body) {
                cues.append(SubtitleCue(start: timing.start, end: timing.end, text: body, identifier: identifier))
            }
        }
        return cues
    }

    private static func startsBlock(_ line: String, keyword: String) -> Bool {
        guard line.hasPrefix(keyword) else { return false }
        let rest = line.dropFirst(keyword.count)
        return rest.isEmpty || rest.first == " " || rest.first == "\t"
    }

    /// 큐 글을 줄 단위로 다듬는다: 빈 줄 제거, 줄 끝 정리
    private static func cueBody(_ text: String) -> String {
        normalizedLines(text)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func isBlank(_ line: String) -> Bool {
        line.allSatisfy(\.isWhitespace)
    }

    private static func isIndexLine(_ line: String) -> Bool {
        !line.isEmpty && line.allSatisfy(isASCIIDigit)
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        ("0"..."9").contains(character)
    }

    private static func padded(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return digits.count >= width ? digits : String(repeating: "0", count: width - digits.count) + digits
    }

    /// 태그(<i>, </font>, <c.yellow>, <v 화자>, <00:00:01.000>)와 ASS 지시({\an8})를 지운다.
    /// "<" 다음이 글자·"/"·시각이 아니면("1 < 2", "<3") 그대로 둔다.
    private static func stripMarkup(_ line: String) -> String {
        let characters = Array(line)
        var output = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "<",
               let close = characters[(index + 1)...].firstIndex(where: { $0 == ">" || $0 == "<" }),
               characters[close] == ">",
               isTag(characters[(index + 1)..<close]) {
                index = close + 1
                continue
            }
            if character == "{", index + 1 < characters.count, characters[index + 1] == "\\",
               let close = characters[(index + 2)...].firstIndex(of: "}") {
                index = close + 1
                continue
            }
            output.append(character)
            index += 1
        }
        return output
    }

    private static func isTag(_ content: ArraySlice<Character>) -> Bool {
        guard let first = content.first else { return false }
        if first == "/" { return true }
        if first.isASCII, first.isLetter { return true }
        // 줄 안 시각: <00:00:01.000>, <01.500>
        return isASCIIDigit(first) && content.allSatisfy { isASCIIDigit($0) || $0 == ":" || $0 == "." || $0 == "," }
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        // &amp; 를 마지막에 풀어야 "&amp;lt;" 가 "<" 가 되지 않고 "&lt;" 로 남는다
        return text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
