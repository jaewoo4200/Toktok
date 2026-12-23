import Foundation

// 스니펫 동적 자리 표시자 (Alfred 의 Dynamic Placeholders 대응). 순수 함수: 시각·시간대·로캘·클립보드 기록·다른 스니펫·난수는 모두 주입한다.
// 앱 계층(스니펫 붙여넣기, 전역 자동 확장)은 `expand` 로 평문을, `replacements` 로 서식 있는 텍스트(RTF)의 바꿀 자리를 얻는다.
//
// 계약 (공용 API — 바꾸려면 오케스트레이터에 알린다):
// - `expand(_:context:)` 는 치환한 글자와 `{cursor}` 자리(결과 끝에서부터 센 Character 수)를 돌려준다. `{cursor}` 는 글자로 남지 않는다.
// - `replacements(in:context:)` 는 원문의 바꿀 자리(앞에서 뒤 순서, 서로 겹치지 않음)와 바꿀 글자. `{cursor}` 자리는 replacement "" 이고,
//   첫 번째 `{cursor}` 만 isCursor true (나머지 `{cursor}` 는 isCursor false 로 지우기만 한다).
//   `expand` 의 결과는 원문에 `replacements` 를 차례로 적용한 것과 같다.
// - 모르는 자리 표시자, 문법이 틀린 자리 표시자, 닫히지 않은 `{` 는 그대로 둔다.
//
// 문법 (이름 → 날짜 연산 → `:인자` → `.수식어` 순서, 이름·형식 이름·수식어는 대소문자 무시):
// - 날짜: `{date}` `{time}` `{datetime}` — 형식이 없으면 톡톡 기본값 yyyy-MM-dd / HH:mm / yyyy-MM-dd HH:mm.
//   `:short|medium|long|full` 은 DateFormatter 스타일(datetime 은 날짜·시각 둘 다), 그 밖의 `:형식` 은 Unicode 날짜 패턴.
//   그레고리력, `context.locale`·`context.timeZone`.
// - ISO: `{isodate}` 2026-11-14, `{isotime}` 15:30:45, `{isodatetime}` 2026-11-14T15:30:45+09:00 (UTC 면 …Z).
//   로캘은 en_US_POSIX 고정, `:형식` 도 받는다.
// - 날짜 연산: 이름 뒤에 `±숫자단위` 항을 여러 개 (`{time -10m -30s:long}`). 단위 Y 년, M 달, D 일, h 시, m 분, s 초
//   (M/m 만 대소문자를 가린다). 적힌 순서대로 하나씩 더한다 — 1월 31일 +1M 은 2월 말일, DST 는 시간대 규칙을 따른다.
// - 클립보드: `{clipboard}` = `{clipboard:0}` 지금 클립보드, `{clipboard:N}` N번째 이전 클립. 없으면 빈 글자.
// - 커서: `{cursor}` 확장 뒤 캐럿 자리. 인자·수식어를 받지 않는다.
// - 난수: `{random:UUID}`, `{random:1..5}` (양 끝 포함 정수), `{random:가,나,다}` (쉼표 목록, 항목 앞뒤 공백 제거).
// - 다른 스니펫: `{snippet:키워드}` 그 스니펫 원문을 같은 맥락으로 다시 치환한다. 키워드는 적힌 그대로 `context.snippet` 에 넘긴다.
//   · 따라 들어가는 깊이는 `maxSnippetDepth` 까지. 더 깊거나, 지금 펼치는 중인 키워드를 다시 부르면(순환) 그 `{snippet:…}` 은 원문 그대로 둔다.
//   · 평가 하나에서 펼치는 총 횟수는 `maxSnippetExpansions` 까지. 그 뒤의 `{snippet:…}` 도 원문 그대로 둔다.
//   · 없는 키워드도 원문 그대로 둔다 (오타를 알아보게).
//   · 끼워 넣은 스니펫 안의 `{cursor}` 는 지운다. 캐럿은 바깥 원문의 `{cursor}` 만 정한다.
// - 변환 수식어: `.lowercase` `.uppercase` `.capitals`(`.capitalcase`) `.trim` `.reverse` `.stripdiacritics` `.stripnonalphanumeric`.
//   `{cursor}` 를 뺀 모든 자리 표시자 값에 붙고, 적힌 순서대로 적용한다 (`{clipboard:1.trim.uppercase}`).
//   끝에서부터 아는 수식어 이름일 때만 떼어 내므로 `{date:yyyy.MM.dd}` 의 점은 형식으로 남는다.

/// 자리 표시자 치환에 필요한 바깥 값
public struct SnippetPlaceholderContext: Sendable {
    /// 지금 시각 (테스트는 고정 시각)
    public var date: Date
    public var timeZone: TimeZone
    /// 날짜 형식 로캘 (short/medium/long/full 과 사용자 패턴의 요일·월 이름)
    public var locale: Locale
    /// 클립보드 기록: 0 = 지금 클립보드, N = N번째 이전 클립 (`{clipboard}` = `{clipboard:0}`). 없으면 nil (빈 문자열로 바뀐다).
    public var clipboard: @Sendable (Int) -> String?
    /// 키워드 → 다른 스니펫의 원문 (`{snippet:키워드}`). 그 원문도 자리 표시자를 치환한다 (깊이 제한 `maxSnippetDepth`).
    public var snippet: @Sendable (String) -> String?
    /// 0..<upperBound 의 난수 (`{random:…}`). 테스트는 고정 값을 돌려준다.
    public var randomIndex: @Sendable (Int) -> Int
    /// `{random:UUID}` 에 쓸 UUID
    public var uuid: @Sendable () -> UUID

    public init(
        date: Date,
        timeZone: TimeZone = .current,
        locale: Locale = Locale(identifier: "ko_KR"),
        clipboard: @escaping @Sendable (Int) -> String? = { _ in nil },
        snippet: @escaping @Sendable (String) -> String? = { _ in nil },
        randomIndex: @escaping @Sendable (Int) -> Int = { Int.random(in: 0..<max($0, 1)) },
        uuid: @escaping @Sendable () -> UUID = { UUID() }
    ) {
        self.date = date
        self.timeZone = timeZone
        self.locale = locale
        self.clipboard = clipboard
        self.snippet = snippet
        self.randomIndex = randomIndex
        self.uuid = uuid
    }
}

/// 치환 결과
public struct SnippetPlaceholderResult: Sendable, Equatable {
    public var text: String
    /// `{cursor}` 가 있던 자리: 결과 끝에서부터 센 Character 수 (붙여넣은 뒤 ← 를 이만큼 보내 캐럿을 옮긴다). 없으면 nil.
    /// 여러 개면 첫 번째만 쓰고 나머지는 지운다.
    public var cursorOffsetFromEnd: Int?

    public init(text: String, cursorOffsetFromEnd: Int? = nil) {
        self.text = text
        self.cursorOffsetFromEnd = cursorOffsetFromEnd
    }
}

/// 원문의 바꿀 자리 하나
public struct SnippetPlaceholderReplacement: Sendable, Equatable {
    /// 원문(`template`) 안의 범위 (중괄호 포함)
    public var range: Range<String.Index>
    public var replacement: String
    /// 캐럿을 둘 `{cursor}` 자리 (replacement 는 ""). 원문에서 첫 번째 `{cursor}` 만 true.
    public var isCursor: Bool

    public init(range: Range<String.Index>, replacement: String, isCursor: Bool = false) {
        self.range = range
        self.replacement = replacement
        self.isCursor = isCursor
    }
}

public enum SnippetPlaceholders {
    /// `{snippet:…}` 를 따라 들어가는 최대 깊이 (서로 부르는 스니펫이 끝없이 돌지 않게)
    public static let maxSnippetDepth = 4

    /// 평가 하나(`expand`·`replacements` 한 번)에서 `{snippet:…}` 을 펼치는 총 횟수 상한. 가지가 많은 스니펫이
    /// 깊이 제한 안에서도 지수적으로 펼쳐지지 않게 한다. 넘은 자리는 원문 그대로 둔다 (펼치는 순서는 앞에서 뒤, 안쪽 먼저).
    public static let maxSnippetExpansions = 64

    /// 설정 창 안내·삽입 메뉴에 보일 예
    public static let examples: [String] = [
        "{date}", "{time}", "{datetime}", "{date:long}", "{date:yyyy.MM.dd (E)}", "{date +1D}", "{time -10m:short}",
        "{isodate}", "{isodatetime}", "{clipboard}", "{clipboard:1}", "{clipboard.trim}", "{cursor}",
        "{random:UUID}", "{random:1..6}", "{random:예,아니오}", "{snippet:키워드}",
    ]

    public static func expand(_ template: String, context: SnippetPlaceholderContext) -> SnippetPlaceholderResult {
        let applied = applying(replacements(in: template, context: context), to: template)
        return SnippetPlaceholderResult(
            text: applied.text,
            cursorOffsetFromEnd: applied.cursorPosition.map { applied.text.count - $0 }
        )
    }

    public static func replacements(in template: String, context: SnippetPlaceholderContext) -> [SnippetPlaceholderReplacement] {
        let found = SnippetPlaceholderEvaluator(context: context, snippetChain: []).replacements(in: template)
        let firstCursor = found.firstIndex(where: \.isCursor)
        return found.enumerated().map { position, replacement in
            guard replacement.isCursor, position != firstCursor else { return replacement }
            return SnippetPlaceholderReplacement(range: replacement.range, replacement: "", isCursor: false)
        }
    }

    /// 원문에 바꿀 자리들을 앞에서부터 적용한다. cursorPosition: 첫 isCursor 자리의 결과 앞에서부터 센 Character 수.
    static func applying(
        _ replacements: [SnippetPlaceholderReplacement],
        to template: String
    ) -> (text: String, cursorPosition: Int?) {
        guard !replacements.isEmpty else { return (template, nil) }
        var text = ""
        var cursorPosition: Int?
        var index = template.startIndex
        for replacement in replacements {
            text += template[index..<replacement.range.lowerBound]
            if replacement.isCursor, cursorPosition == nil { cursorPosition = text.count }
            text += replacement.replacement
            index = replacement.range.upperBound
        }
        text += template[index...]
        return (text, cursorPosition)
    }
}
