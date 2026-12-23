import Foundation

/// 보관 기간 (Alfred 의 URL 기록 선택지: 1주, 1달, 3달, 1년)
public enum URLHistoryRetention: String, Codable, Sendable, CaseIterable, Hashable {
    case week
    case month
    case threeMonths
    case year

    public var interval: TimeInterval {
        let day: TimeInterval = 24 * 60 * 60
        switch self {
        case .week: return 7 * day
        case .month: return 31 * day
        case .threeMonths: return 92 * day
        case .year: return 366 * day
        }
    }

    public var title: String {
        switch self {
        case .week: return "1주"
        case .month: return "1달"
        case .threeMonths: return "3달"
        case .year: return "1년"
        }
    }
}

/// 연 URL 하나의 기록
public struct URLHistoryEntry: Codable, Sendable, Equatable, Identifiable, Hashable {
    /// 연 주소 (absoluteString)
    public var url: String
    /// 마지막으로 연 시각
    public var lastOpened: Date
    /// 연 횟수
    public var count: Int

    public var id: String { url }

    public init(url: String, lastOpened: Date, count: Int = 1) {
        self.url = url
        self.lastOpened = lastOpened
        self.count = count
    }

    /// 표시·매칭용: scheme(`https://`)과 앞의 `www.` 를 뗀 주소 (예: "naver.com/abc")
    public var display: String { URLHistory.stripped(url) }
}

/// 검색창에 쳐서 연 URL 의 기록 (Alfred URL 기록 대응). 순수 값. 저장은 앱 계층(URLHistoryStore)이 JSON 으로 한다.
///
/// 규칙:
/// - `entries` 는 마지막으로 연 시각의 내림차순. 같은 주소를 다시 열면 시각을 갱신하고 횟수를 늘려 맨 앞으로 옮긴다.
/// - 최대 `maxEntries` 개. 넘치면 가장 오래된 것부터 버린다.
/// - `matches(_:)`: 검색어(앞의 scheme·`www.` 를 뗀 것)가 주소(같은 방식으로 뗀 것)의 앞부분과 맞는 기록 (대소문자 무시), 최근 순.
/// - 주소의 사용자 이름·비밀번호(`smb://user:pass@nas/…`)는 기록하지 않는다 (`withoutUserInfo`).
public struct URLHistory: Codable, Sendable, Equatable {
    public private(set) var entries: [URLHistoryEntry]

    public static let maxEntries = 500

    public init(entries: [URLHistoryEntry] = []) {
        self.entries = entries.sorted { $0.lastOpened > $1.lastOpened }
    }

    public mutating func record(_ url: String, at date: Date) {
        let trimmed = Self.withoutUserInfo(url.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !trimmed.isEmpty else { return }
        var entry = URLHistoryEntry(url: trimmed, lastOpened: date)
        if let index = entries.firstIndex(where: { $0.url == trimmed }) {
            entry.count = entries[index].count + 1
            entries.remove(at: index)
        }
        entries.insert(entry, at: 0)
        if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
    }

    /// 지운 것이 있으면 true
    @discardableResult
    public mutating func remove(_ url: String) -> Bool {
        let before = entries.count
        entries.removeAll { $0.url == url }
        return entries.count != before
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    /// `cutoff` 보다 전에 마지막으로 연 기록을 버린다. 버린 주소들 (없으면 빈 배열).
    @discardableResult
    public mutating func prune(olderThan cutoff: Date) -> [String] {
        let expired = entries.filter { $0.lastOpened < cutoff }.map(\.url)
        entries.removeAll { $0.lastOpened < cutoff }
        return expired
    }

    /// 주소에서 사용자 이름·비밀번호를 뗀다 (`https://user:pw@host/a` → `https://host/a`). 해석할 수 없으면 그대로.
    public static func withoutUserInfo(_ url: String) -> String {
        guard var components = URLComponents(string: url), components.user != nil || components.password != nil else { return url }
        components.user = nil
        components.password = nil
        return components.string ?? url
    }

    public func matches(_ text: String, limit: Int = 20) -> [URLHistoryEntry] {
        let needle = Self.stripped(text.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
        guard !needle.isEmpty, limit > 0 else { return [] }
        return Array(entries.lazy.filter { $0.display.lowercased().hasPrefix(needle) }.prefix(limit))
    }

    /// 앞의 `scheme://` 와 `www.` 를 뗀다
    public static func stripped(_ url: String) -> String {
        var rest = Substring(url)
        if let separator = rest.range(of: "://") { rest = rest[separator.upperBound...] }
        if rest.lowercased().hasPrefix("www.") { rest = rest.dropFirst(4) }
        return String(rest)
    }
}
