import AppKit
import Contacts
import ToktokCore

/// 연락처 카드 데이터 읽기 (SPEC F-07 카드). 검색 때는 이름·전화번호만 메모리에 두고(`ContactsProvider`), 카드를 열 때 이 로더가
/// `CNContactStore` 에서 이메일·전화·주소·생일·URL·소셜·사진을 다시 가져온다 (검색 속도를 지키려고 검색 때는 읽지 않는다).
/// 권한이 없거나 연락처가 사라졌으면 nil → 컨트롤러가 예전 동작(연락처 앱에서 보기)으로 대신한다.
enum ContactCardLoader {
    private static let keys: [CNKeyDescriptor] = [
        CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey, CNContactJobTitleKey,
        CNContactEmailAddressesKey, CNContactPhoneNumbersKey, CNContactPostalAddressesKey, CNContactBirthdayKey,
        CNContactUrlAddressesKey, CNContactSocialProfilesKey,
        CNContactImageDataAvailableKey, CNContactImageDataKey, CNContactThumbnailImageDataKey,
    ].map { $0 as CNKeyDescriptor }

    /// 연락처 하나의 카드. 메인 스레드 밖에서 읽는다.
    static func load(identifier: String) async -> ContactCard? {
        guard !identifier.isEmpty, ContactsAccess.isAuthorized else { return nil }
        return await Task.detached(priority: .userInitiated) { fetch(identifier: identifier) }.value
    }

    nonisolated private static func fetch(identifier: String) -> ContactCard? {
        let store = CNContactStore()
        do {
            let contact = try store.unifiedContact(withIdentifier: identifier, keysToFetch: keys)
            return card(for: contact)
        } catch {
            DebugLog.log("contact card fetch failed for \(identifier): \(error.localizedDescription)")
            return nil
        }
    }

    /// CNContact → 카드. 라벨은 시스템 지역화 문자열(집·회사·iCloud …), 전화는 하이픈 표기, 주소는 우편 형식 여러 줄, 생일은 날짜 형식.
    /// (테스트는 CNMutableContact 를 만들어 권한 없이 부른다.)
    nonisolated static func card(for contact: CNContact, locale: Locale = .current) -> ContactCard {
        let name = PersonName.display(
            family: contact.familyName, given: contact.givenName, nickname: contact.nickname, organization: contact.organizationName
        )
        let organization = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let jobTitle = contact.jobTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = [organization == name ? "" : organization, jobTitle].filter { !$0.isEmpty }.joined(separator: " · ")

        var fields: [ContactCard.Field] = []
        for email in contact.emailAddresses {
            fields.append(.init(kind: .email, label: label(email.label), value: String(email.value)))
        }
        var seenDial = Set<String>()
        for phone in contact.phoneNumbers {
            let raw = phone.value.stringValue
            guard let dial = PhoneNumber.dialString(raw), seenDial.insert(dial).inserted else { continue }
            fields.append(.init(
                kind: .phone, label: label(phone.label), value: PhoneNumber.formatted(raw), actionValue: dial,
                searchKeys: PhoneNumber.searchKeys(for: raw)
            ))
        }
        for address in contact.postalAddresses {
            let lines = CNPostalAddressFormatter.string(from: address.value, style: .mailingAddress)
                .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            fields.append(.init(
                kind: .address, label: label(address.label), value: lines.joined(separator: "\n"), actionValue: lines.joined(separator: " ")
            ))
        }
        if let birthday = contact.birthday, let text = birthdayText(birthday, locale: locale) {
            fields.append(.init(kind: .birthday, label: "생일", value: text))
        }
        for url in contact.urlAddresses {
            let raw = String(url.value)
            fields.append(.init(kind: .url, label: label(url.label), value: raw, actionValue: ContactCard.webURLString(raw) ?? raw))
        }
        for profile in contact.socialProfiles {
            let service = profile.value.service
            let serviceName = service.isEmpty ? label(profile.label) : CNSocialProfile.localizedString(forService: service)
            let username = profile.value.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let urlString = profile.value.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            fields.append(.init(kind: .social, label: serviceName, value: username.isEmpty ? urlString : username, actionValue: urlString))
        }

        var photo: Data?
        if contact.isKeyAvailable(CNContactImageDataKey), let data = contact.imageData {
            photo = data
        } else if contact.isKeyAvailable(CNContactThumbnailImageDataKey) {
            photo = contact.thumbnailImageData
        }
        return ContactCard(name: name, detail: detail, photo: photo, fields: fields)
    }

    /// 연락처 라벨(_$!<Home>!$_ 등)을 시스템 지역화 문자열로. 없으면 빈 문자열.
    nonisolated private static func label(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        return CNLabeledValue<NSString>.localizedString(forLabel: raw)
    }

    /// 생일 표시: 연도가 있으면 긴 날짜("2002년 4월 20일"), 없으면 월·일만. 월·일이 없으면 nil.
    nonisolated static func birthdayText(_ components: DateComponents, locale: Locale = .current) -> String? {
        guard let month = components.month, let day = components.day else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        if let year = components.year, let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) {
            formatter.dateStyle = .long
            formatter.timeStyle = .none
            return formatter.string(from: date)
        }
        // 연도 없는 생일: 윤년(2000)에 놓고 월·일만 찍는다
        guard let date = calendar.date(from: DateComponents(year: 2000, month: month, day: day)) else { return nil }
        formatter.setLocalizedDateFormatFromTemplate("MMMMd")
        return formatter.string(from: date)
    }
}
