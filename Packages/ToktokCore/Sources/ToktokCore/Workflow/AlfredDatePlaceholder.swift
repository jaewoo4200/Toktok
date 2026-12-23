import Foundation

/// 날짜·시각 자리 표시자 하나 (`{date}`, `{time -3h -20m:long}`, `{isodate -7d:dd/MM/yy}` …). workflows-13.
///
/// 문법 (공개 도움말 Dynamic Placeholders):
/// - 종류: `date`, `time`, `datetime` 은 사용자 로캘로, `isodate`, `isotime`, `isodatetime` 은 `en_US_POSIX` 로 고정.
/// - 날짜 계산: 종류 뒤에 공백으로 `+1D`, `-3h` 를 몇 개든 붙인다. 단위 `Y` 년, `M` 월(대문자만), `D` 일, `h` 시, `m` 분(소문자만), `s` 초.
///   `[가정]` 도움말 예시에 `-7d` 가 있어 `d` 도 일로 받고, 같은 이치로 `y`·`H`·`S` 도 받는다 (M/m 만 대소문자로 갈린다).
/// - 서식: `:` 뒤에 `short`/`medium`/`long`/`full` 또는 Unicode 날짜 패턴. 첫 `:` 만 나누므로 `{isodate:K:mm a}` 처럼 패턴 안의 `:` 는 그대로.
/// - 서식이 없으면 `date`/`time`/`datetime` 은 medium 스타일, `iso…` 는 ISO 8601 (`[가정]` 아래 `isoDefaultPattern`).
struct AlfredDatePlaceholder: Equatable {
    enum Kind: String {
        case date, time, datetime, isodate, isotime, isodatetime

        var isISO: Bool { self == .isodate || self == .isotime || self == .isodatetime }

        /// 서식이 없을 때 iso 종류의 패턴. `[가정]` 도움말은 `{isodatetime}` 이 ISO 8601 이라고만 한다.
        var isoDefaultPattern: String {
            switch self {
            case .isodate, .date: return "yyyy-MM-dd"
            case .isotime, .time: return "HH:mm:ss"
            case .isodatetime, .datetime: return "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
            }
        }

        func styles(_ style: DateFormatter.Style) -> (date: DateFormatter.Style, time: DateFormatter.Style) {
            switch self {
            case .date, .isodate: return (style, .none)
            case .time, .isotime: return (.none, style)
            case .datetime, .isodatetime: return (style, style)
            }
        }
    }

    enum Format: Equatable {
        case style(DateFormatter.Style)
        case pattern(String)
    }

    struct Offset: Equatable {
        let component: Calendar.Component
        let value: Int
    }

    static let isoLocale = Locale(identifier: "en_US_POSIX")

    let kind: Kind
    let offsets: [Offset]
    let format: Format?

    /// 자리 표시자 이름(중괄호 안) → 값. 날짜 자리 표시자가 아니거나 문법이 틀리면 nil.
    init?(_ name: String) {
        let colon = name.firstIndex(of: ":")
        let head = colon.map { name[..<$0] } ?? name[...]
        let tokens = head.split(whereSeparator: \.isWhitespace)
        guard let first = tokens.first, let kind = Kind(rawValue: first.lowercased()) else { return nil }
        var offsets: [Offset] = []
        for token in tokens.dropFirst() {
            guard let offset = Self.offset(token) else { return nil }
            offsets.append(offset)
        }
        if let colon {
            let text = String(name[name.index(after: colon)...])
            guard !text.isEmpty else { return nil }
            format = Self.style(named: text).map(Format.style) ?? .pattern(text)
        } else {
            format = nil
        }
        self.kind = kind
        self.offsets = offsets
    }

    /// 계산·서식을 적용한 문자열. 날짜 계산이 범위를 벗어나면 nil.
    func string(now: Date, timeZone: TimeZone, locale: Locale) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let shifted = offsets.reduce(Optional(now)) { date, offset in
            date.flatMap { calendar.date(byAdding: offset.component, value: offset.value, to: $0) }
        }
        guard let shifted else { return nil }
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.locale = kind.isISO ? Self.isoLocale : locale
        if kind.isISO { formatter.calendar = calendar }
        switch format {
        case .pattern(let pattern):
            formatter.dateFormat = pattern
        case .style(let style):
            (formatter.dateStyle, formatter.timeStyle) = kind.styles(style)
        case nil where kind.isISO:
            formatter.dateFormat = kind.isoDefaultPattern
        case nil:
            (formatter.dateStyle, formatter.timeStyle) = kind.styles(.medium)
        }
        return formatter.string(from: shifted)
    }

    private static func style(named text: String) -> DateFormatter.Style? {
        switch text {
        case "short": return .short
        case "medium": return .medium
        case "long": return .long
        case "full": return .full
        default: return nil
        }
    }

    /// `+1D`, `-20m` → 단위와 부호 있는 값. 부호·숫자·단위 중 하나라도 빠지면 nil.
    private static func offset(_ token: Substring) -> Offset? {
        guard token.count >= 3, let sign = token.first, sign == "+" || sign == "-", let unit = token.last,
              let component = component(for: unit) else { return nil }
        let digits = token.dropFirst().dropLast()
        guard digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber), let magnitude = Int(digits) else { return nil }
        return Offset(component: component, value: sign == "-" ? -magnitude : magnitude)
    }

    private static func component(for unit: Character) -> Calendar.Component? {
        switch unit {
        case "Y", "y": return .year
        case "M": return .month
        case "D", "d": return .day
        case "h", "H": return .hour
        case "m": return .minute
        case "s", "S": return .second
        default: return nil
        }
    }
}
