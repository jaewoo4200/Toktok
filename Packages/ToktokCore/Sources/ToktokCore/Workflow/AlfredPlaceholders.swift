import Foundation

/// 동적 자리 표시자가 쓰는 바깥 값. 시각·시간대·로캘·클립보드·스니펫·상수·난수원을 모두 밖에서 넣어 결과가 결정적이다.
///
/// 클로저는 치환 한 번 동안 같은 스레드에서 동기적으로 불린다 (그래서 Sendable 을 요구하지 않는다).
/// 앱은 클립보드 기록·스니펫 저장소·워크플로 환경 값을 여기에 연결한다.
public struct AlfredPlaceholderContext {
    public var now: Date
    public var timeZone: TimeZone
    /// `{date}`·`{time}`·`{datetime}` 의 로캘. `iso…` 는 이 값과 상관없이 `en_US_POSIX`.
    public var locale: Locale
    /// 클립보드 기록: 0 = 지금 클립보드, 1, 2… = 그 이전 항목. 없으면 nil → 빈 문자열로 치환.
    public var clipboard: (Int) -> String?
    /// 스니펫 키워드(모음 접두어 포함, 예: `!sig`) → 본문. 없으면 nil → 자리 표시자 원문을 남긴다.
    /// 넣은 본문은 다시 훑지 않는다 (Alfred 처럼 `{snippet:}` 은 재귀하지 않는다).
    public var snippet: (String) -> String?
    /// `{const:name}` 값. 보통 `alfred_workflow_bundleid` 같은 스크립트 환경 변수 (도움말 Script Environment Variables).
    public var constants: [String: String]
    /// true 면 `{cursor}` 를 `AlfredPlaceholders.cursorMarker` 로 남긴다 (붙여넣은 뒤 커서를 옮길 수 있는 출력: 스니펫, 클립보드+붙여넣기).
    /// false 면 `{cursor}` 는 빈 문자열이 된다 (`[가정]` URL·스크립트 같은 곳에 표식이 새지 않게).
    public var marksCursor: Bool
    /// 닫힌 범위 안의 정수 하나 (`{random:1..5}`, 낱말 목록에서 고르기)
    public var randomInt: (ClosedRange<Int>) -> Int
    /// `{random:UUID}` 의 UUID
    public var makeUUID: () -> UUID

    public init(
        now: Date = Date(),
        timeZone: TimeZone = .current,
        locale: Locale = .current,
        clipboard: @escaping (Int) -> String? = { _ in nil },
        snippet: @escaping (String) -> String? = { _ in nil },
        constants: [String: String] = [:],
        marksCursor: Bool = false,
        randomInt: @escaping (ClosedRange<Int>) -> Int = { Int.random(in: $0) },
        makeUUID: @escaping () -> UUID = { UUID() }
    ) {
        self.now = now
        self.timeZone = timeZone
        self.locale = locale
        self.clipboard = clipboard
        self.snippet = snippet
        self.constants = constants
        self.marksCursor = marksCursor
        self.randomInt = randomInt
        self.makeUUID = makeUUID
    }
}

/// 치환 결과와 `{cursor}` 위치
public struct AlfredExpandedText: Sendable, Equatable {
    /// 커서 표식을 지운 글
    public let text: String
    /// 첫 `{cursor}` 앞의 글자(자소 묶음) 수. 없으면 nil.
    public let cursorOffset: Int?

    public init(text: String, cursorOffset: Int? = nil) {
        self.text = text
        self.cursorOffset = cursorOffset
    }

    /// 붙여넣은 뒤 ← 를 몇 번 누르면 커서가 제자리에 가는지 (커서 뒤의 글자 수)
    public var charactersAfterCursor: Int? { cursorOffset.map { text.count - $0 } }
}

/// Alfred 동적 자리 표시자 (workflows-13). 순수: 모든 바깥 값은 `AlfredPlaceholderContext` 로 들어온다.
///
/// `AlfredTemplate.substitute(…, dynamic: placeholders.resolve)` 로 쓴다. `{query}`·`{var:}` (와 그 변환자) 는 AlfredTemplate 이 맡고,
/// 여기서는 그 밖의 이름을 푼다. 모르는 이름·틀린 문법은 nil 을 돌려 원문이 남는다.
///
/// | 자리 표시자 | 값 |
/// |---|---|
/// | `{clipboard}`, `{clipboard:N}` (+변환자) | 클립보드 기록 N 번째 (없으면 빈 문자열) |
/// | `{date…}` `{time…}` `{datetime…}` `{isodate…}` `{isotime…}` `{isodatetime…}` | `AlfredDatePlaceholder` 참고 |
/// | `{random:UUID}`, `{random:1..5}`, `{random:..5}`, `{random:a,b,c}` | UUID / 범위 안 정수 (빈 쪽은 Int 최소·최대) / 낱말 하나 |
/// | `{cursor}` | `cursorMarker` 또는 빈 문자열 (`marksCursor`) |
/// | `{snippet:keyword}` | 스니펫 본문 (없으면 원문 유지) |
/// | `{const:name}` | `constants[name]`. 없는 `alfred_*` 는 빈 문자열, 그 밖은 원문 유지 |
///
/// 종류 이름(`date`, `clipboard` …)은 대소문자를 가리지 않는다. 날짜 패턴·키워드·상수 이름은 적힌 그대로.
public struct AlfredPlaceholders {
    /// `{cursor}` 자리에 남는 표식. U+FDD0 은 유니코드 비문자(내부용으로 영구 예약)라 실제 글에 나오지 않는다.
    /// 앱은 `locateCursor(in:)` 로 위치를 얻고 표식을 지운다. (Swift 문자열 리터럴은 비문자를 받지 않아 UTF-8 바이트로 만든다.)
    public static let cursorMarker = String(decoding: [0xEF, 0xB7, 0x90] as [UInt8], as: UTF8.self)

    public var context: AlfredPlaceholderContext

    public init(context: AlfredPlaceholderContext = AlfredPlaceholderContext()) {
        self.context = context
    }

    /// 자리 표시자 이름(중괄호 안) → 값. 모르면 nil. `AlfredTemplate.substitute` 의 `dynamic` 훅 모양.
    public func resolve(_ name: String) -> String? {
        switch Self.kind(of: name) {
        case "clipboard": return clipboard(name)
        case "date", "time", "datetime", "isodate", "isotime", "isodatetime":
            return AlfredDatePlaceholder(name)?.string(now: context.now, timeZone: context.timeZone, locale: context.locale)
        case "random": return Self.variation(of: name).flatMap(random)
        case "cursor":
            guard name.lowercased() == "cursor" else { return nil }
            return context.marksCursor ? Self.cursorMarker : ""
        case "snippet":
            guard let keyword = Self.variation(of: name) else { return nil }
            return context.snippet(keyword)
        case "const":
            guard let key = Self.variation(of: name) else { return nil }
            return context.constants[key] ?? (key.hasPrefix("alfred_") ? "" : nil)
        default: return nil
        }
    }

    /// `{query}`·`{var:}` 와 동적 자리 표시자를 모두 치환하고 커서 위치를 꺼낸다 (스니펫·클립보드 출력용 한 번에 부르기).
    public func expand(_ template: String, query: String = "", variables: [String: String] = [:]) -> AlfredExpandedText {
        Self.locateCursor(in: AlfredTemplate.substitute(template, query: query, variables: variables, dynamic: resolve))
    }

    /// 첫 커서 표식의 위치를 재고 표식을 모두 지운다. 표식이 여럿이면 첫 것만 쓴다.
    public static func locateCursor(in text: String) -> AlfredExpandedText {
        guard let marker = text.range(of: cursorMarker) else { return AlfredExpandedText(text: text) }
        let offset = text.distance(from: text.startIndex, to: marker.lowerBound)
        return AlfredExpandedText(text: text.replacingOccurrences(of: cursorMarker, with: ""), cursorOffset: offset)
    }

    // MARK: - 종류별

    private func clipboard(_ name: String) -> String? {
        let (base, modifiers) = AlfredTextModifier.split(name)
        guard let index = Self.clipboardIndex(base) else { return nil }
        return AlfredTextModifier.apply(modifiers, to: context.clipboard(index) ?? "")
    }

    private static func clipboardIndex(_ base: String) -> Int? {
        let prefix = "clipboard"
        guard base.lowercased().hasPrefix(prefix) else { return nil }
        let rest = base.dropFirst(prefix.count)
        if rest.isEmpty { return 0 }
        guard rest.first == ":", let index = Int(rest.dropFirst()), index >= 0 else { return nil }
        return index
    }

    private func random(_ variation: String) -> String? {
        if variation.lowercased() == "uuid" { return context.makeUUID().uuidString }
        if let dots = variation.range(of: ".."), let bounds = Self.integerBounds(variation[..<dots.lowerBound], variation[dots.upperBound...]) {
            guard bounds.lower <= bounds.upper else { return nil }
            return String(context.randomInt(bounds.lower...bounds.upper))
        }
        // [가정] 낱말 앞뒤 공백은 떼고 빈 낱말은 뺀다
        let words = variation.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        return words[context.randomInt(0...(words.count - 1))]
    }

    /// `1..5` 의 양쪽. 빈 쪽은 Int 의 최소·최대. 숫자가 아니면 nil (그때는 낱말 목록으로 본다).
    private static func integerBounds(_ lowerText: Substring, _ upperText: Substring) -> (lower: Int, upper: Int)? {
        let lowerTrimmed = lowerText.trimmingCharacters(in: .whitespaces)
        let upperTrimmed = upperText.trimmingCharacters(in: .whitespaces)
        guard let lower = lowerTrimmed.isEmpty ? Int.min : Int(lowerTrimmed),
              let upper = upperTrimmed.isEmpty ? Int.max : Int(upperTrimmed) else { return nil }
        return (lower, upper)
    }

    // MARK: - 이름 나누기

    /// 이름의 종류: 처음 나오는 `:`·`.`·공백 앞까지를 소문자로
    private static func kind(of name: String) -> String {
        let end = name.firstIndex { $0 == ":" || $0 == "." || $0.isWhitespace } ?? name.endIndex
        return name[..<end].lowercased()
    }

    /// 첫 `:` 뒤 (변형). 없거나 비었으면 nil.
    private static func variation(of name: String) -> String? {
        guard let colon = name.firstIndex(of: ":") else { return nil }
        let rest = name[name.index(after: colon)...]
        return rest.isEmpty ? nil : String(rest)
    }
}
