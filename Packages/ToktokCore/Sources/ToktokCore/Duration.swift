import Foundation

/// 시간 길이 문자열 파싱·표시 (SPEC F-08 `caf 1h`, `caf 30m`). 순수 함수.
///
/// 받아들이는 형식 (대소문자 무시, 토큰 사이 공백 허용):
/// - 단위 붙은 수의 나열: `1h`, `30m`, `1h30m`, `1h 30m`, `1.5h`, `90s`, `2시간`, `30분`, `1시간30분`, `2hr`, `10min`
/// - `시:분` 형식: `1:30` → 1시간 30분
/// - 단위 없는 수: 분으로 본다 (`caf 30` → 30분)
/// 0 이하, 빈 문자열, 알 수 없는 단위는 nil.
public enum DurationParser {
    /// 초 단위 길이. 해석할 수 없으면 nil.
    public static func parse(_ text: String) -> TimeInterval? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }

        if let clock = parseClock(trimmed) { return clock }

        var total: TimeInterval = 0
        var sawUnit = false
        var sawBare = false
        var scanner = Scanner(string: trimmed)
        scanner.charactersToBeSkipped = .whitespaces
        while !scanner.isAtEnd {
            guard let number = scanner.scanDouble(), number >= 0 else { return nil }
            let unitText = scanner.scanCharacters(from: unitCharacters) ?? ""
            if unitText.isEmpty {
                // 단위 없는 수는 마지막 토큰일 때만 분으로 받는다 ("1h 30" → 1시간 30분)
                total += number * 60
                sawBare = true
                guard scanner.isAtEnd else { return nil }
            } else {
                guard let seconds = unitSeconds[unitText] else { return nil }
                total += number * seconds
                sawUnit = true
            }
        }
        guard sawUnit || sawBare, total > 0, total.isFinite else { return nil }
        return total
    }

    /// "1:30" → 5400. 시와 분 모두 정수여야 한다.
    private static func parseClock(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let hours = Int(parts[0]), hours >= 0,
              let minutes = Int(parts[1]), (0..<60).contains(minutes),
              hours > 0 || minutes > 0
        else { return nil }
        return TimeInterval(hours * 3600 + minutes * 60)
    }

    private static let unitCharacters = CharacterSet.letters.union(CharacterSet(charactersIn: "시간분초"))

    private static let unitSeconds: [String: TimeInterval] = [
        "h": 3600, "hr": 3600, "hrs": 3600, "hour": 3600, "hours": 3600, "시간": 3600, "시": 3600,
        "m": 60, "min": 60, "mins": 60, "minute": 60, "minutes": 60, "분": 60,
        "s": 1, "sec": 1, "secs": 1, "second": 1, "seconds": 1, "초": 1,
    ]
}

public enum DurationFormatter {
    /// 한국어 짧은 표시: 5400 → "1시간 30분", 1800 → "30분", 45 → "45초", 3600 → "1시간". 0 이하는 "0초".
    /// 1분 이상이면 초는 버린다 (남은 시간 표시용).
    public static func korean(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)초" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        switch (hours, minutes) {
        case (0, _): return "\(minutes)분"
        case (_, 0): return "\(hours)시간"
        default: return "\(hours)시간 \(minutes)분"
        }
    }
}
