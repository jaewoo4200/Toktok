import Foundation

/// `caf` 키워드 뒤 인자의 해석 (SPEC F-08). 순수 함수.
///
/// - 빈 문자열 → `.indefinite` (무기한)
/// - `off`, `stop`, `end`, `cancel`, `0`, `끄기`, `해제`, `종료`, `중지` → `.off`
/// - `DurationParser` 가 읽을 수 있는 길이 → `.timed(초)`
/// - 조건부 (SPEC F-08 확장): `until <앱 이름>`, `until pid <n>`, `until <숫자>` (pid), `while …` 도 같다 → `.untilProcess`
/// - 그 밖은 nil (도움말 표시용). `until` 뒤가 비면 nil (런처는 `conditionQuery` 로 실행 중인 앱 목록을 보인다).
public enum CaffeinateCommand: Sendable, Equatable, Hashable {
    case indefinite
    case timed(TimeInterval)
    case off
    /// 그 프로세스가 끝나면 스스로 꺼진다
    case untilProcess(CaffeinateProcessTarget)

    public static func parse(_ text: String) -> CaffeinateCommand? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        if lowered.isEmpty { return .indefinite }
        if offWords.contains(lowered) { return .off }
        if let rest = conditionQuery(trimmed) {
            return CaffeinateProcessTarget.parse(rest).map { .untilProcess($0) }
        }
        if let seconds = DurationParser.parse(lowered) { return .timed(seconds) }
        return nil
    }

    /// `until …`/`while …` 로 시작하면 그 뒤 글자 (앞뒤 공백 제거, 빈 문자열 가능). 아니면 nil.
    /// "until" 만 쳐도 "" 를 돌려준다 (런처가 실행 중인 앱을 고르게 보인다).
    public static func conditionQuery(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        for word in conditionWords where lowered.hasPrefix(word) {
            let rest = trimmed.dropFirst(word.count)
            // "untilx" 처럼 낱말이 이어지면 아니다
            guard rest.isEmpty || rest.first?.isWhitespace == true else { continue }
            return rest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// 사용자에게 보여줄 설명: "무기한", "1시간 30분 동안", "끄기", "Xcode 종료까지"
    public var description: String {
        switch self {
        case .indefinite: return "무기한"
        case .timed(let seconds): return "\(DurationFormatter.korean(seconds)) 동안"
        case .off: return "끄기"
        case .untilProcess(let target): return "\(target.displayName) 종료까지"
        }
    }

    private static let offWords: Set<String> = ["off", "stop", "end", "cancel", "0", "끄기", "해제", "종료", "중지", "꺼"]
    private static let conditionWords = ["until", "while"]
}

/// 조건부 잠자기 방지가 기다리는 프로세스: 앱 이름 또는 pid.
public enum CaffeinateProcessTarget: Sendable, Equatable, Hashable {
    /// 실행 중인 앱의 이름 (실제로 고르는 규칙은 `CaffeinateAppMatcher`)
    case app(String)
    case pid(Int32)

    /// `pid 123`, `123` → `.pid`, 그 밖의 비지 않은 글자 → `.app`. 빈 글자, 0 이하 pid, `pid` 뒤가 숫자가 아닌 것은 nil.
    public static func parse(_ text: String) -> CaffeinateProcessTarget? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        if lowered == "pid" || lowered.hasPrefix("pid ") {
            let digits = lowered.dropFirst(3).trimmingCharacters(in: .whitespaces)
            return pidTarget(digits)
        }
        if lowered.allSatisfy(\.isASCIIDigitCharacter) { return pidTarget(lowered) }
        return .app(trimmed)
    }

    private static func pidTarget(_ digits: String) -> CaffeinateProcessTarget? {
        guard !digits.isEmpty, digits.allSatisfy(\.isASCIIDigitCharacter), let pid = Int32(digits), pid > 0 else { return nil }
        return .pid(pid)
    }

    public var displayName: String {
        switch self {
        case .app(let name): return name
        case .pid(let pid): return "pid \(pid)"
        }
    }
}

/// 실행 중인 앱 가운데 조건부 잠자기 방지 대상 고르기. 순수 함수 (앱 목록은 넘겨받는다).
///
/// 순서: 이름이 정확히 같은 것(대소문자 무시) → 이름이 그 글자로 시작하는 것 → 낱말이 그 글자로 시작하는 것. 같은 단계 안에서는 넘겨준 순서.
public enum CaffeinateAppMatcher {
    public struct Candidate: Sendable, Equatable, Hashable {
        public var pid: Int32
        public var name: String

        public init(pid: Int32, name: String) {
            self.pid = pid
            self.name = name
        }
    }

    /// 맞는 앱들 (좋은 것부터). 빈 질의는 모두.
    public static func matches(_ query: String, in candidates: [Candidate]) -> [Candidate] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return candidates }
        var exact: [Candidate] = []
        var prefix: [Candidate] = []
        var word: [Candidate] = []
        for candidate in candidates {
            let name = candidate.name.lowercased()
            if name == needle {
                exact.append(candidate)
            } else if name.hasPrefix(needle) {
                prefix.append(candidate)
            } else if name.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "." }).contains(where: { $0.hasPrefix(needle) }) {
                word.append(candidate)
            }
        }
        return exact + prefix + word
    }
}

extension Character {
    /// 0–9 (전각·다른 문자 체계 숫자는 아니다)
    var isASCIIDigitCharacter: Bool { isASCII && isNumber }
}
