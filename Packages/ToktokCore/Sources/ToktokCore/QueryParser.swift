import Foundation

/// 입력 문자열이 어떤 모드의 검색인지.
public enum QueryMode: Sendable, Equatable, Hashable {
    /// 기본: 앱 + 기본 결과 유형(폴더/이미지/텍스트) 검색
    case `default`
    /// 모든 파일 유형 검색 (앞에 공백, 또는 `open `/`find `/`in `/`tags ` 키워드)
    case files
    /// 등록된 키워드 명령 (예: "caf", "n", "g"). 연관값은 소문자 키워드.
    case keyword(String)
}

/// `.files` 모드에서 파일을 무엇으로 찾는지 (Alfred 관례). `.default`/`.keyword` 모드에서는 늘 `.wordPrefix`.
public enum FileMatch: Sendable, Equatable, Hashable {
    /// 이름의 단어 시작 (앞 공백, `open `/`find `)
    case wordPrefix
    /// 이름 어디든 부분 일치 (앞에 `'`)
    case substring
    /// 파일 내용 (`in ` 키워드)
    case contents
    /// Finder 태그 (`tags ` 키워드, kMDItemUserTags)
    case tags
}

/// `.files` 모드에서 찾은 항목의 ↩ 기본 동작 (Alfred 관례). `find ` 만 `.reveal`, 그 밖에는 늘 `.open`.
public enum FileIntent: Sendable, Equatable, Hashable {
    /// 기본 앱으로 연다
    case open
    /// Finder 에서 보여준다 (`find `)
    case reveal
}

public struct ParsedQuery: Sendable, Equatable, Hashable {
    /// 사용자가 입력한 원문
    public var raw: String
    public var mode: QueryMode
    /// 실제 검색어 (키워드/접두 공백 제거, 앞뒤 공백 제거)
    public var text: String
    /// 파일을 이름의 단어 시작, 이름 부분 일치, 내용, 태그 중 무엇으로 찾는지
    public var fileMatch: FileMatch
    /// 찾은 항목의 ↩ 기본 동작 (`find ` 는 Finder 에서 보기)
    public var fileIntent: FileIntent

    public init(raw: String, mode: QueryMode, text: String, fileMatch: FileMatch = .wordPrefix, fileIntent: FileIntent = .open) {
        self.raw = raw
        self.mode = mode
        self.text = text
        self.fileMatch = fileMatch
        self.fileIntent = fileIntent
    }

    public var isEmpty: Bool { text.isEmpty }

    /// `.keyword` 모드면 그 키워드, 아니면 nil
    public var keyword: String? {
        if case .keyword(let keyword) = mode { return keyword }
        return nil
    }
}

/// 원문 → ParsedQuery. 순수 함수.
///
/// 규칙 (SPEC F-04, Alfred 관례):
/// 1. 원문이 공백으로 시작하면 `.files` (예: " 보고서" → text "보고서", " " → text "": 모드만 들어간 상태).
/// 1-1. 원문이 `'` 로 시작하면 `.files` + `.substring` (이름 어디든 부분 일치). 예: "'최종" → text "최종", "'" → text "".
/// 2. 첫 토큰이 `open` 또는 `find` 이고 뒤에 공백이 오면 `.files` (예: "open 보고서", "open " → text ""). `open` 만 치면 일반 검색.
///    `find` 는 `fileIntent` 가 `.reveal` (↩ 가 Finder 에서 보기), 나머지 파일 모드는 `.open`.
/// 2-1. 첫 토큰이 `in` 이고 뒤에 공백이 오면 `.files` + `.contents` (내용 검색). 예: "in 드론" → text "드론". `in` 만 치면 일반 검색.
///      `in` 은 open/find 처럼 예약어라 같은 이름의 등록 키워드보다 먼저다.
/// 2-2. 첫 토큰이 `tags` 이고 뒤에 공백이 오면 `.files` + `.tags` (Finder 태그 검색). 예: "tags 업무" → text "업무". 예약어다.
/// 검색어 안의 `*` 는 그대로 남긴다 (와일드카드: 술어와 이름 거르기가 해석한다, `WildcardPattern`).
/// 3. 첫 토큰(소문자)이 `keywords` 에 있고, 원문이 그 토큰과 같거나 토큰 뒤에 공백이 오면 `.keyword(토큰)`, text 는 나머지.
///    (예: "caf 1h" → .keyword("caf"), text "1h" / "caf" → .keyword("caf"), text "")
/// 3b. 글자·숫자가 없는 기호 키워드(`>`, `=`)는 뒤에 공백이 없어도 된다. 원문이 그 기호로 시작하면 `.keyword(기호)`, text 는 나머지.
///    여러 개가 맞으면 가장 긴 것. (예: ">ls -la" → .keyword(">"), text "ls -la" / "=1+2" → .keyword("="), text "1+2")
/// 4. 그 외 `.default`, text 는 앞뒤 공백 제거한 원문. 빈 문자열 → `.default`, text "".
public enum QueryParser {
    /// 모든 파일 유형 검색으로 바꾸는 예약 키워드 (대소문자 무시)
    private static let fileSearchKeywords: Set<String> = ["open", "find"]
    /// 파일 내용 검색 키워드 (대소문자 무시)
    private static let contentSearchKeyword = "in"
    /// Finder 태그 검색 키워드 (대소문자 무시)
    private static let tagSearchKeyword = "tags"
    /// 찾은 파일을 Finder 에서 보여주는 키워드
    private static let revealKeyword = "find"
    /// 뒤에 공백이 오면 파일 검색 모드가 되는 예약어 (`open`, `find`, `in`, `tags`). 같은 이름의 등록 키워드보다 먼저라,
    /// 이 이름의 키워드에 "키워드 " 를 채워 주면 키워드에 닿지 못한다 (워크플로 키워드 접두 안내 줄이 빼고,
    /// 클립보드 뷰어의 사용자 키워드 칸도 이 이름을 받지 않는다).
    public static let reservedKeywords: Set<String> = fileSearchKeywords.union([contentSearchKeyword, tagSearchKeyword])

    public static func parse(_ raw: String, keywords: Set<String> = []) -> ParsedQuery {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 규칙 1: 앞 공백. 내용이 없어도 파일 검색 모드다 — 빈 검색창에서 공백을 치면 바로 모드에 들어간다 (Alfred 관례).
        if raw.first?.isWhitespace == true {
            return ParsedQuery(raw: raw, mode: .files, text: trimmed)
        }
        // 규칙 1-1: 앞 작은따옴표 → 이름 부분 일치
        if raw.first == "'" {
            let rest = raw.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
            return ParsedQuery(raw: raw, mode: .files, text: rest, fileMatch: .substring)
        }
        guard !trimmed.isEmpty else {
            return ParsedQuery(raw: raw, mode: .default, text: "")
        }

        // 첫 토큰은 첫 공백 전까지. 토큰 뒤는 공백이거나 원문의 끝이다.
        let tokenEnd = raw.firstIndex(where: \.isWhitespace) ?? raw.endIndex
        let token = raw[..<tokenEnd].lowercased()
        let rest = raw[tokenEnd...].trimmingCharacters(in: .whitespacesAndNewlines)

        // 규칙 2: open / find 뒤에 공백이 오면 파일 검색 (내용이 아직 없어도 모드에는 들어간다)
        if fileSearchKeywords.contains(token), tokenEnd != raw.endIndex {
            return ParsedQuery(raw: raw, mode: .files, text: rest, fileIntent: token == revealKeyword ? .reveal : .open)
        }
        // 규칙 2-1: in 뒤에 공백이 오면 내용 검색
        if token == contentSearchKeyword, tokenEnd != raw.endIndex {
            return ParsedQuery(raw: raw, mode: .files, text: rest, fileMatch: .contents)
        }
        // 규칙 2-2: tags 뒤에 공백이 오면 태그 검색
        if token == tagSearchKeyword, tokenEnd != raw.endIndex {
            return ParsedQuery(raw: raw, mode: .files, text: rest, fileMatch: .tags)
        }

        // 규칙 3: 등록된 키워드
        if keywords.contains(token) || keywords.contains(where: { $0.lowercased() == token }) {
            return ParsedQuery(raw: raw, mode: .keyword(token), text: rest)
        }

        // 규칙 3b: 붙여 쓰는 기호 키워드
        if let symbol = keywords.filter(isSymbolKeyword).filter({ raw.hasPrefix($0) }).max(by: { $0.count < $1.count }) {
            let text = raw.dropFirst(symbol.count).trimmingCharacters(in: .whitespacesAndNewlines)
            return ParsedQuery(raw: raw, mode: .keyword(symbol), text: text)
        }

        // 규칙 4: 기본
        return ParsedQuery(raw: raw, mode: .default, text: trimmed)
    }

    /// 공백 없이 붙여 쓰는 기호 키워드인지 (글자·숫자·공백이 하나도 없는 키워드)
    public static func isSymbolKeyword(_ keyword: String) -> Bool {
        !keyword.isEmpty && !keyword.contains(where: { $0.isLetter || $0.isNumber || $0.isWhitespace })
    }
}
