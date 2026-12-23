import Foundation

/// 연락처 상세 카드 (SPEC F-07 카드). 검색 결과의 연락처에서 ↩ 를 누르면 런처 안에 뜨는 카드의 데이터.
///
/// - 항목(`Field`)은 종류 순서(이메일 → 전화 → 주소 → 생일 → URL → 소셜)로 정렬되고, 같은 종류 안에서는 넣은 순서를 지킨다.
/// - 항목 ID 는 "종류:순번" 으로 카드 안에서 안정적이다 (걸러내기 중에도 같은 항목을 가리킨다).
/// - 값이 빈 항목은 버린다. 라벨 문자열(집·회사 …)은 앱이 지역화해서 넘긴다.
/// - 각 항목의 기본 액션(↩)은 종류로 정해진다. 전화번호만 설정(`PhonePreference`)에 따라 복사 또는 전화 걸기.
public struct ContactCard: Sendable, Hashable {
    /// 항목 종류. `allCases` 의 순서가 카드에 보이는 순서다.
    public enum FieldKind: String, Sendable, Hashable, CaseIterable, Codable {
        case email
        case phone
        case address
        case birthday
        case url
        case social

        /// 카드 안 묶음 순서 (0 부터)
        public var order: Int { Self.allCases.firstIndex(of: self) ?? Self.allCases.count }
    }

    /// 항목에 ↩ 했을 때 하는 일
    public enum FieldAction: String, Sendable, Hashable, CaseIterable {
        /// 기본 메일 앱으로 새 메일 (`mailto:`)
        case composeEmail
        /// 전화 걸기 (`tel:`, 연속성 설정에 따라 FaceTime/iPhone)
        case call
        /// 값을 클립보드에 복사
        case copy
        /// 지도 앱에서 주소 찾기
        case openInMaps
        /// 브라우저로 열기
        case openURL
    }

    /// 전화번호 항목의 ↩ (설정값). 기본은 복사.
    public enum PhonePreference: String, Sendable, Hashable, CaseIterable {
        case copy
        case call
    }

    public struct Field: Sendable, Hashable, Identifiable {
        /// "종류:순번" (카드가 정한다). 카드에 넣기 전에는 빈 문자열.
        public internal(set) var id: String
        public var kind: FieldKind
        /// 지역화된 라벨 (집, 회사, iCloud …). 없으면 빈 문자열.
        public var label: String
        /// 보이는 값. 주소는 여러 줄일 수 있다.
        public var value: String
        /// 액션에 쓰는 값 (이메일 주소, 전화 정규화 번호, 주소 한 줄, URL). 보이는 값과 같으면 생략.
        public var actionValue: String
        /// 걸러내기에 추가로 맞춰 볼 문자열 (전화번호의 숫자열 등)
        public var searchKeys: [String]

        public init(kind: FieldKind, label: String, value: String, actionValue: String? = nil, searchKeys: [String] = []) {
            self.id = ""
            self.kind = kind
            self.label = label
            self.value = value
            self.actionValue = actionValue ?? value
            self.searchKeys = searchKeys
        }

        /// 값의 줄 수 (최소 1). 카드의 줄 높이 계산용.
        public var lineCount: Int {
            max(1, value.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count)
        }

        /// 종류별 기본 액션. 전화는 설정을 따른다. 소셜은 웹 주소가 있을 때만 열고 없으면 복사.
        public func defaultAction(phone: PhonePreference) -> FieldAction {
            switch kind {
            case .email: return .composeEmail
            case .phone: return phone == .call ? .call : .copy
            case .address: return .openInMaps
            case .birthday: return .copy
            case .url: return .openURL
            case .social: return ContactCard.isWebURL(actionValue) ? .openURL : .copy
            }
        }
    }

    public var name: String
    /// 이름 아래 한 줄 (소속 · 직함). 없으면 nil.
    public var detail: String?
    /// 사진 데이터 (있을 때만). 그리는 쪽이 해석한다.
    public var photo: Data?
    /// 종류 순서로 정렬된 항목들 (ID 부여됨)
    public private(set) var fields: [Field]

    public init(name: String, detail: String? = nil, photo: Data? = nil, fields: [Field]) {
        self.name = name
        self.detail = detail.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        self.photo = photo
        let kept = fields.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        // 안정 정렬: 종류 순서가 같으면 원래 순서
        let sorted = kept.enumerated().sorted { a, b in
            a.element.kind.order != b.element.kind.order ? a.element.kind.order < b.element.kind.order : a.offset < b.offset
        }.map(\.element)
        var counts: [FieldKind: Int] = [:]
        self.fields = sorted.map { field in
            var field = field
            let index = counts[field.kind, default: 0]
            counts[field.kind] = index + 1
            field.id = "\(field.kind.rawValue):\(index)"
            return field
        }
    }

    public var isEmpty: Bool { fields.isEmpty }

    /// 연락처에 적힌 웹 주소를 열 수 있는 URL 문자열로. 스킴이 없으면 https:// 를 붙이고, 빈 값은 nil.
    public static func webURLString(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return text.contains("://") ? text : "https://" + text
    }

    /// `http(s)://` 로 시작하는 웹 주소인지
    public static func isWebURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }
}

/// 카드의 화면 상태: 걸러내기 글자와 선택. 값 타입이라 뷰 모델이 통째로 들고 바꾼다.
///
/// - 걸러내기: 라벨·값·검색 키에 대소문자 없이 부분 일치. 숫자 입력은 숫자열끼리(공백·하이픈 무시), 초성만 치면 초성열에 맞춘다.
/// - 선택은 항상 보이는 항목 범위 안이다. 걸러내기가 바뀌어도 고른 항목이 남아 있으면 그대로, 사라졌으면 첫 항목.
public struct ContactCardState: Sendable, Hashable {
    public let card: ContactCard
    public var phonePreference: ContactCard.PhonePreference
    public private(set) var filter = ""
    public private(set) var visibleFields: [ContactCard.Field]
    public private(set) var selectedIndex = 0

    public init(card: ContactCard, phonePreference: ContactCard.PhonePreference = .copy) {
        self.card = card
        self.phonePreference = phonePreference
        self.visibleFields = card.fields
    }

    public var isFilterEmpty: Bool { filter.isEmpty }

    public var selectedField: ContactCard.Field? {
        visibleFields.indices.contains(selectedIndex) ? visibleFields[selectedIndex] : nil
    }

    /// 선택된 항목의 ↩ 액션
    public var selectedAction: ContactCard.FieldAction? {
        selectedField?.defaultAction(phone: phonePreference)
    }

    /// 보이는 항목을 종류별 연속 묶음으로 (묶음 사이에 간격을 둘 때 쓴다)
    public var visibleGroups: [[ContactCard.Field]] {
        var groups: [[ContactCard.Field]] = []
        for field in visibleFields {
            if let last = groups.last?.last, last.kind == field.kind {
                groups[groups.count - 1].append(field)
            } else {
                groups.append([field])
            }
        }
        return groups
    }

    /// 걸러내기 글자를 바꾼다. 선택은 같은 항목을 따라가고, 사라졌으면 첫 항목.
    public mutating func setFilter(_ text: String) {
        guard text != filter else { return }
        let previous = selectedField?.id
        filter = text
        visibleFields = card.fields.filter { Self.matches($0, filter: text) }
        if let previous, let index = visibleFields.firstIndex(where: { $0.id == previous }) {
            selectedIndex = index
        } else {
            selectedIndex = 0
        }
    }

    public mutating func select(_ index: Int) {
        guard !visibleFields.isEmpty else {
            selectedIndex = 0
            return
        }
        selectedIndex = min(max(index, 0), visibleFields.count - 1)
    }

    /// ID 로 선택. 보이는 항목에 없으면 false 이고 선택은 그대로.
    @discardableResult
    public mutating func select(id: String) -> Bool {
        guard let index = visibleFields.firstIndex(where: { $0.id == id }) else { return false }
        selectedIndex = index
        return true
    }

    /// delta 만큼 옮기되 범위 안에서 멈춘다 (아주 큰 delta 는 끝으로).
    public mutating func moveSelection(by delta: Int) {
        let (sum, overflow) = selectedIndex.addingReportingOverflow(delta)
        select(overflow ? (delta > 0 ? .max : .min) : sum)
    }

    /// 항목이 걸러내기 글자에 맞는지. 빈 글자는 모두 맞는다.
    public static func matches(_ field: ContactCard.Field, filter: String) -> Bool {
        let needle = normalized(filter)
        guard !needle.isEmpty else { return true }
        let texts = [field.label, field.value, field.actionValue] + field.searchKeys
        let haystacks = texts.map(normalized)
        if haystacks.contains(where: { $0.contains(needle) }) { return true }
        if PhoneNumber.isNumericQuery(needle) {
            let digits = PhoneNumber.localDigits(needle)
            if !digits.isEmpty, haystacks.contains(where: { PhoneNumber.localDigits($0).contains(digits) }) { return true }
        }
        if Hangul.isChosungOnly(needle) {
            let compact = needle.filter { !$0.isWhitespace }
            if haystacks.contains(where: { Hangul.chosungString(of: $0).contains(compact) }) { return true }
        }
        return false
    }

    /// 줄바꿈은 공백으로, 앞뒤 공백 제거, 소문자, 정규화
    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .precomposedStringWithCanonicalMapping
    }
}
