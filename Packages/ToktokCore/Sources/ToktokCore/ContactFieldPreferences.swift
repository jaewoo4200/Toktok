import Foundation

/// 연락처 항목(필드)마다 ↩ 로 할 일 (SPEC F-07 확장, Alfred Contacts 의 사용자 정의 액션 대응). 순수 값.
public enum ContactFieldChoice: String, Codable, Sendable, CaseIterable {
    case copy
    case call
    /// 문자 (`sms:`)
    case message
    /// iMessage (`imessage://`)
    case iMessage
    case composeEmail
    case openInMaps
    case openURL

    public var title: String {
        switch self {
        case .copy: return "복사"
        case .call: return "전화 걸기"
        case .message: return "문자 보내기"
        case .iMessage: return "iMessage 보내기"
        case .composeEmail: return "이메일 보내기"
        case .openInMaps: return "지도에서 보기"
        case .openURL: return "열기"
        }
    }

    /// 카드 액션으로 표현할 수 있으면 그것 (문자·iMessage 는 카드 액션 종류에 없다)
    public var cardAction: ContactCard.FieldAction? {
        switch self {
        case .copy: return .copy
        case .call: return .call
        case .composeEmail: return .composeEmail
        case .openInMaps: return .openInMaps
        case .openURL: return .openURL
        case .message, .iMessage: return nil
        }
    }
}

/// 필드 종류별 ↩ 설정. 바꿀 수 있는 것은 전화·이메일·주소 세 가지이고, 나머지는 카드의 기본 규칙(`Field.defaultAction`)을 따른다.
public struct ContactFieldPreferences: Sendable, Hashable, Codable {
    public var phone: ContactFieldChoice
    public var email: ContactFieldChoice
    public var address: ContactFieldChoice

    public init(phone: ContactFieldChoice = .copy, email: ContactFieldChoice = .composeEmail, address: ContactFieldChoice = .openInMaps) {
        self.phone = Self.choices(for: .phone).contains(phone) ? phone : .copy
        self.email = Self.choices(for: .email).contains(email) ? email : .composeEmail
        self.address = Self.choices(for: .address).contains(address) ? address : .openInMaps
    }

    /// 종류별로 고를 수 있는 것 (첫 번째가 기본값). 바꿀 수 없는 종류는 빈 배열.
    public static func choices(for kind: ContactCard.FieldKind) -> [ContactFieldChoice] {
        switch kind {
        case .phone: return [.copy, .call, .message, .iMessage]
        case .email: return [.composeEmail, .copy, .iMessage]
        case .address: return [.openInMaps, .copy]
        case .birthday, .url, .social: return []
        }
    }

    /// 이 항목의 ↩
    public func choice(for field: ContactCard.Field) -> ContactFieldChoice {
        switch field.kind {
        case .phone: return phone
        case .email: return email
        case .address: return address
        case .birthday: return .copy
        case .url: return .openURL
        case .social: return ContactCard.isWebURL(field.actionValue) ? .openURL : .copy
        }
    }
}

/// 검색 결과의 연락처 줄(전화번호마다 한 줄)에서 ↩ 로 할 일. 기본은 카드 열기.
public enum ContactResultAction: String, Codable, Sendable, CaseIterable {
    case card
    case call
    case message
    case iMessage
    case copyNumber

    public var title: String {
        switch self {
        case .card: return "연락처 카드 열기"
        case .call: return "전화 걸기"
        case .message: return "문자 보내기"
        case .iMessage: return "iMessage 보내기"
        case .copyNumber: return "번호 복사"
        }
    }
}

/// 연락처 표시 이름 옵션 (Alfred Contacts 고급 설정의 이름 순서·호칭 대응). 기본은 `PersonName.display` 규칙.
public struct ContactNameStyle: Sendable, Hashable, Codable {
    /// 한글이 아닌 이름도 성을 먼저 ("Gildong Hong" → "Hong Gildong"). 한글 이름은 원래 성이 먼저다.
    public var familyNameFirst: Bool
    /// 호칭(Dr., Prof. …)을 이름 앞에 붙인다
    public var showsPrefix: Bool

    public init(familyNameFirst: Bool = false, showsPrefix: Bool = false) {
        self.familyNameFirst = familyNameFirst
        self.showsPrefix = showsPrefix
    }

    public func display(family: String, given: String, prefix: String = "", nickname: String = "", organization: String = "") -> String {
        let familyText = family.trimmingCharacters(in: .whitespacesAndNewlines)
        let givenText = given.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = PersonName.display(family: familyText, given: givenText, nickname: nickname, organization: organization)
        if familyNameFirst, !familyText.isEmpty, !givenText.isEmpty, name == givenText + " " + familyText {
            name = familyText + " " + givenText
        }
        let prefixText = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if showsPrefix, !prefixText.isEmpty, !familyText.isEmpty || !givenText.isEmpty {
            name = prefixText + " " + name
        }
        return name
    }

    /// 결과 줄 부제의 소속 부분: 직함을 보이면 "직함 · 소속", 아니면 소속. 이름과 같은 소속은 뺀다.
    public static func detail(name: String, organization: String, jobTitle: String, showsJobTitle: Bool) -> String {
        let organization = organization.trimmingCharacters(in: .whitespacesAndNewlines)
        let jobTitle = showsJobTitle ? jobTitle.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let parts = [jobTitle, organization == name ? "" : organization].filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }
}
