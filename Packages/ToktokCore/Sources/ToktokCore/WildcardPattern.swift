import Foundation

/// 검색어 조각 안의 `*` 와일드카드: 모르는 부분을 건너뛰고 앞뒤 조각이 순서대로 들어 있으면 맞는다 (Alfred 파일 검색 관례).
/// 예: `re*rt` 는 "report", "final report v2" 와 맞고 "rest" 와는 맞지 않는다.
/// 비교는 NFC 로 맞춘 뒤 대소문자·발음 기호·전각 구분 없이 한다 (파일 이름은 NFD 로 저장돼 있을 수 있다).
public struct WildcardPattern: Sendable, Equatable {
    public static let wildcard: Character = "*"

    /// `*` 로 나눈 비어 있지 않은 조각 (NFC, 순서대로)
    public let pieces: [String]
    /// 패턴이 `*` 로 시작하는지 (앵커 매칭에서도 첫 조각이 이름 맨 앞이 아니어도 된다)
    public let startsWithWildcard: Bool

    /// `*` 가 없는 토큰이면 nil (보통 비교를 쓴다)
    public init?(_ token: String) {
        guard Self.containsWildcard(token) else { return nil }
        let normalized = token.precomposedStringWithCanonicalMapping
        pieces = normalized.split(separator: Self.wildcard, omittingEmptySubsequences: true).map(String.init)
        startsWithWildcard = normalized.first == Self.wildcard
    }

    public static func containsWildcard(_ text: String) -> Bool {
        text.contains(wildcard)
    }

    /// 점수 매기기(퍼지 매칭)용 글자: `*` 를 뺀다. 조각들이 순서대로 든 이름이면 이 글자는 늘 그 이름의 부분 수열이다.
    public static func strippingWildcards(_ text: String) -> String {
        containsWildcard(text) ? text.filter { $0 != wildcard } : text
    }

    /// 이름에 조각들이 순서대로 들어 있는지. `anchored` 면 첫 조각이 이름 맨 앞이어야 한다 (패턴이 `*` 로 시작하면 예외).
    public func matches(_ name: String, anchored: Bool) -> Bool {
        let target = name.precomposedStringWithCanonicalMapping
        var searchStart = target.startIndex
        for (index, piece) in pieces.enumerated() {
            var options = Self.compareOptions
            if index == 0, anchored, !startsWithWildcard { options.insert(.anchored) }
            guard let found = target.range(of: piece, options: options, range: searchStart..<target.endIndex) else { return false }
            searchStart = found.upperBound
        }
        return true
    }

    static let compareOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
}
