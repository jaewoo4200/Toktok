import Foundation

/// 사용 통계 카테고리 (SPEC F-54, Alfred 의 Usage 탭에 대응). rawValue 가 JSON 키이므로 바꾸지 않는다.
public enum UsageCategory: String, Codable, CaseIterable, Sendable, Hashable {
    /// 더블 탭으로 패널 호출
    case panelDoubleTap = "panel.doubleTap"
    /// 메뉴 막대에서 호출
    case panelMenu = "panel.menu"
    /// 개발 훅/자동화로 호출
    case panelHook = "panel.hook"
    /// 클립보드 뷰어 핫키로 패널 호출 (JSON 키가 문자열이라 이 값을 모르는 이전 버전은 `.other` 로 센다)
    case panelClipboardHotkey = "panel.clipboardHotkey"
    /// 런처 호출 핫키(키 조합, 예 ⌥Space)로 패널 호출
    case panelLauncherHotkey = "panel.hotkey"
    /// 스니펫 뷰어 핫키로 패널 호출
    case panelSnippetHotkey = "panel.snippetHotkey"
    /// 워크플로가 연 런처 ('Show Alfred' 핫키·유틸리티, 이어지는 입력 객체, Browse in Alfred)
    case panelWorkflow = "panel.workflow"
    /// 선택 항목 액션 핫키(Universal Actions, 기본 ⌥⌘\)로 연 런처
    case panelUniversalActionsHotkey = "panel.universalActionsHotkey"
    /// 검색 실행 (입력 시작 단위)
    case search = "search"
    /// 앱/환경설정 패널 열기
    case openApp = "action.app"
    /// 파일·폴더 액션
    case openFile = "action.file"
    /// 연락처 액션
    case contact = "action.contact"
    /// 웹 검색
    case webSearch = "action.web"
    /// 명령 (caf 등)
    case command = "action.command"
    /// 클립보드 (지금은 기록 지점 없음)
    case clipboard = "clipboard"
    case other = "action.other"

    /// 표시 이름 (한국어)
    public var displayName: String {
        switch self {
        case .panelDoubleTap: return "더블 탭 호출"
        case .panelMenu: return "메뉴 호출"
        case .panelHook: return "훅 호출"
        case .panelClipboardHotkey: return "클립보드 핫키 호출"
        case .panelLauncherHotkey: return "키 조합 호출"
        case .panelSnippetHotkey: return "스니펫 핫키 호출"
        case .panelWorkflow: return "워크플로 호출"
        case .panelUniversalActionsHotkey: return "선택 항목 액션 핫키 호출"
        case .search: return "검색"
        case .openApp: return "앱 열기"
        case .openFile: return "파일 액션"
        case .contact: return "연락처"
        case .webSearch: return "웹 검색"
        case .command: return "명령"
        case .clipboard: return "클립보드"
        case .other: return "기타"
        }
    }

    /// 액션 대상 항목의 종류로 카테고리를 정한다.
    public static func forAction(on kind: ItemKind) -> UsageCategory {
        // default 없이 모두 나열해 ItemKind 가 늘면 컴파일러가 알려 주게 한다.
        switch kind {
        case .application, .preferencePane: return .openApp
        case .folder, .file, .image, .textFile, .document: return .openFile
        case .contact: return .contact
        case .webSearch: return .webSearch
        case .command: return .command
        case .clipboard: return .clipboard
        case .calculation, .other: return .other
        }
    }

    /// JSON 키 → 집계용 카테고리. 모르는 키(다른 버전이 쓴 것)는 `.other` 로 센다.
    static func aggregating(_ key: String) -> UsageCategory {
        UsageCategory(rawValue: key) ?? .other
    }

    /// `allCases` 안의 순서. 같은 횟수끼리 정렬을 결정적으로 만든다.
    var sortIndex: Int {
        Self.allCases.firstIndex(of: self) ?? Self.allCases.count
    }
}

/// 일별·카테고리별 사용 횟수. 순수 값 타입이고 JSON 저장은 앱 쪽(UsageStatistics)이 담당한다.
///
/// - `days["YYYY-MM-DD"][category.rawValue] = count`. 날짜 키는 주어진 달력의 시간대 기준 그레고리력 숫자로 고정한다 (로케일·달력 종류 무관).
/// - 모르는 카테고리 키도 그대로 보존해 JSON 왕복에서 잃지 않는다. 집계(`total(for:)`, `totals()`, `dailySeries`)에서는 `.other` 로 센다.
///   그래서 카테고리별 합계의 합은 언제나 `totalCount` 와 같다.
public struct UsageStatisticsLedger: Codable, Sendable, Equatable {
    /// 기본 보존 기간 (일)
    public static let defaultRetentionDays = 400
    /// 그래프와 보고서의 "최근 N일"
    public static let recentDays = 28

    public private(set) var days: [String: [String: Int]]

    public init(days: [String: [String: Int]] = [:]) {
        self.days = days
    }

    private enum CodingKeys: String, CodingKey { case days }

    // `{}` 처럼 days 가 없는 JSON 도 빈 기록으로 읽는다.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        days = try c.decodeIfPresent([String: [String: Int]].self, forKey: .days) ?? [:]
    }

    // MARK: - 날짜 키

    /// "2026-10-21". `calendar` 의 시간대 기준이고, 달력 종류·로케일과 무관하게 그레고리력 숫자로 고정한다.
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = gregorian(matching: calendar).dateComponents([.year, .month, .day], from: date)
        return "\(pad(parts.year ?? 0, 4))-\(pad(parts.month ?? 0, 2))-\(pad(parts.day ?? 0, 2))"
    }

    /// 날짜 키 → 그날 0시 (`calendar` 의 시간대). 형식이 "YYYY-MM-DD" 가 아니거나 없는 날짜(2026-02-30 등)면 nil.
    public static func date(fromDayKey key: String, calendar: Calendar = .current) -> Date? {
        let fields = key.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3,
              fields[0].utf8.count == 4, fields[1].utf8.count == 2, fields[2].utf8.count == 2,
              fields.allSatisfy({ $0.utf8.allSatisfy { (0x30...0x39).contains($0) } }),
              let year = Int(fields[0]), let month = Int(fields[1]), let day = Int(fields[2])
        else { return nil }
        let cal = gregorian(matching: calendar)
        // 범위를 벗어난 값(13월, 30일 등)은 다음 달로 넘어가므로 다시 키로 바꿔 같은지 확인한다.
        guard let date = cal.date(from: DateComponents(year: year, month: month, day: day)),
              dayKey(date, calendar: cal) == key
        else { return nil }
        return cal.startOfDay(for: date)
    }

    // MARK: - 기록

    /// `date` 가 속한 날(달력 시간대 기준)의 카테고리 횟수를 `count` 만큼 늘린다. `count` 가 0 이하면 무시.
    public mutating func record(_ category: UsageCategory, at date: Date, calendar: Calendar = .current, count: Int = 1) {
        guard count > 0 else { return }
        days[Self.dayKey(date, calendar: calendar), default: [:]][category.rawValue, default: 0] += count
    }

    /// 이보다 오래된 날짜 키를 지운다. 오늘을 포함해 최근 `keepingDays` 일을 남긴다 (기본 400일).
    /// 미래 날짜(시계가 뒤로 간 경우)는 남기고, 날짜로 읽을 수 없는 키와 빈 날은 지운다. `keepingDays` 가 0 이하면 모두 지운다.
    public mutating func prune(keepingDays: Int = 400, now: Date, calendar: Calendar = .current) {
        guard keepingDays > 0 else {
            days.removeAll()
            return
        }
        let cal = Self.gregorian(matching: calendar)
        guard let cutoffDate = cal.date(byAdding: .day, value: -(keepingDays - 1), to: cal.startOfDay(for: now)) else { return }
        // 날짜 키는 고정 폭이라 문자열 비교가 곧 날짜 비교다.
        let cutoff = Self.dayKey(cutoffDate, calendar: cal)
        days = days.filter { key, counts in
            !counts.isEmpty && key >= cutoff && Self.date(fromDayKey: key, calendar: cal) != nil
        }
    }

    // MARK: - 집계

    /// 모든 날, 모든 키(모르는 카테고리 포함)의 합
    public var totalCount: Int {
        days.values.reduce(0) { $0 + $1.values.reduce(0, +) }
    }

    public func total(for category: UsageCategory) -> Int {
        var sum = 0
        for counts in days.values {
            for (key, count) in counts where UsageCategory.aggregating(key) == category {
                sum += count
            }
        }
        return sum
    }

    /// 카테고리별 합계. 0 인 카테고리는 뺀다.
    public func totals() -> [UsageCategory: Int] {
        var result: [UsageCategory: Int] = [:]
        for counts in days.values {
            for (key, count) in counts {
                result[UsageCategory.aggregating(key), default: 0] += count
            }
        }
        return result.filter { $0.value != 0 }
    }

    public struct CategoryTotal: Sendable, Equatable, Identifiable {
        public var id: UsageCategory { category }
        public var category: UsageCategory
        public var count: Int

        public init(category: UsageCategory, count: Int) {
            self.category = category
            self.count = count
        }
    }

    /// 카테고리별 합계를 많은 순으로. 같은 횟수면 `UsageCategory.allCases` 순서.
    public func rankedTotals() -> [CategoryTotal] {
        totals()
            .map { CategoryTotal(category: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.category.sortIndex < $1.category.sortIndex }
    }

    public struct Summary: Sendable, Equatable {
        /// 기록이 있는 가장 이른 날 (없으면 nil)
        public var firstDay: String?
        public var totalCount: Int
        /// 첫 기록일부터 now 까지의 달력 일수 (양 끝 포함, 최소 1). 기록이 없으면 0.
        public var dayCount: Int
        public var averagePerDay: Double

        public init(firstDay: String?, totalCount: Int, dayCount: Int, averagePerDay: Double) {
            self.firstDay = firstDay
            self.totalCount = totalCount
            self.dayCount = dayCount
            self.averagePerDay = averagePerDay
        }

        /// "2026-10-01 부터 123회 사용, 하루 평균 5.6회". 기록이 없으면 "아직 기록이 없습니다."
        public var text: String {
            guard let firstDay else { return "아직 기록이 없습니다." }
            // String(format:) 은 로케일 없이 쓰므로 소수점이 항상 "." 이다.
            return "\(firstDay) 부터 \(totalCount)회 사용, 하루 평균 \(String(format: "%.1f", averagePerDay))회"
        }
    }

    public func summary(now: Date, calendar: Calendar = .current) -> Summary {
        let cal = Self.gregorian(matching: calendar)
        let total = totalCount
        let firstDay = days
            .filter { key, counts in counts.values.reduce(0, +) > 0 && Self.date(fromDayKey: key, calendar: cal) != nil }
            .keys
            .min()
        guard let firstDay, let firstDate = Self.date(fromDayKey: firstDay, calendar: cal) else {
            return Summary(firstDay: nil, totalCount: total, dayCount: 0, averagePerDay: 0)
        }
        // 두 날의 0시끼리 비교해야 서머타임으로 23·25시간인 날이 끼어도 달력 일수가 맞는다.
        let elapsed = cal.dateComponents([.day], from: firstDate, to: cal.startOfDay(for: now)).day ?? 0
        let dayCount = max(1, elapsed + 1)
        return Summary(firstDay: firstDay, totalCount: total, dayCount: dayCount, averagePerDay: Double(total) / Double(dayCount))
    }

    public struct DailyCount: Sendable, Equatable, Identifiable {
        public var id: String { day }
        /// 날짜 키 "YYYY-MM-DD"
        public var day: String
        /// 그날 0시 (달력 시간대)
        public var date: Date
        /// 0 인 카테고리는 뺀다
        public var counts: [UsageCategory: Int]
        public var total: Int

        public init(day: String, date: Date, counts: [UsageCategory: Int], total: Int) {
            self.day = day
            self.date = date
            self.counts = counts
            self.total = total
        }
    }

    /// 끝나는 날(포함)까지 `days` 일치의 연속 시리즈 (오래된 날부터). 기록 없는 날도 0 으로 채운다 (그래프 x축이 비지 않게).
    public func dailySeries(days length: Int, endingOn end: Date, calendar: Calendar = .current) -> [DailyCount] {
        guard length > 0 else { return [] }
        let cal = Self.gregorian(matching: calendar)
        let lastDay = cal.startOfDay(for: end)
        return (0..<length).compactMap { index in
            guard let shifted = cal.date(byAdding: .day, value: index - (length - 1), to: lastDay) else { return nil }
            let date = cal.startOfDay(for: shifted)
            let key = Self.dayKey(date, calendar: cal)
            let raw = self.days[key] ?? [:]
            var counts: [UsageCategory: Int] = [:]
            for (category, count) in raw {
                counts[UsageCategory.aggregating(category), default: 0] += count
            }
            return DailyCount(day: key, date: date, counts: counts.filter { $0.value != 0 }, total: raw.values.reduce(0, +))
        }
    }

    // MARK: - 보고서

    /// "통계 복사" 용 텍스트 보고서: 요약 줄, 빈 줄, 카테고리별 합계(표시 이름\t횟수, 많은 순), 빈 줄, 최근 28일 일별 합계(day\t총합).
    /// 기록이 없으면 "아직 기록이 없습니다."
    public func report(now: Date, calendar: Calendar = .current) -> String {
        let summary = self.summary(now: now, calendar: calendar)
        guard summary.firstDay != nil else { return summary.text }
        var lines = [summary.text, ""]
        lines += rankedTotals().map { "\($0.category.displayName)\t\($0.count)" }
        lines.append("")
        lines += dailySeries(days: Self.recentDays, endingOn: now, calendar: calendar).map { "\($0.day)\t\($0.total)" }
        return lines.joined(separator: "\n")
    }

    // MARK: - 내부

    /// 날짜 키는 그레고리력으로 고정한다. 다른 달력(불기, 일본 연호 등)이면 같은 시간대의 그레고리력으로 바꾼다.
    private static func gregorian(matching calendar: Calendar) -> Calendar {
        if calendar.identifier == .gregorian { return calendar }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    /// 앞을 0 으로 채운 십진수 (로케일 무관)
    private static func pad(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}
