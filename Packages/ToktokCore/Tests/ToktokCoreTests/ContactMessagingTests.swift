import Foundation
import Testing
@testable import ToktokCore

/// 메일·메시지·지도 주소, 연락처 ↩ 설정과 이름 표시
@Suite("연락처 메일·메시지·표시")
struct ContactMessagingTests {
    // MARK: - 메일·메시지·지도

    @Test(arguments: ["a@b.co", "first.last+tag@example.com"])
    func emailAddressesAccepted(text: String) {
        #expect(EmailCompose.isAddress(text))
    }

    @Test(arguments: ["a@b", "@b.com", "a b@c.com", "홍길동", "a@.com", "a@b."])
    func emailAddressesRejected(text: String) {
        #expect(!EmailCompose.isAddress(text))
    }

    @Test func mailtoAndGmailURLs() {
        #expect(EmailCompose.urlString(to: " a+b@ex.com ", composer: .mailApp) == "mailto:a+b@ex.com")
        #expect(EmailCompose.urlString(to: "a?b@ex.com", composer: .mailApp) == "mailto:a%3Fb@ex.com")
        #expect(EmailCompose.urlString(to: "a@ex.com", composer: .gmail) == "https://mail.google.com/mail/?view=cm&fs=1&to=a@ex.com")
        // Gmail 은 쿼리의 + 를 공백으로 읽으므로 plus 주소의 + 는 %2B 로
        #expect(EmailCompose.urlString(to: "a+b@ex.com", composer: .gmail) == "https://mail.google.com/mail/?view=cm&fs=1&to=a%2Bb@ex.com")
        #expect(MapsProvider.google.urlString(for: "1+2 Rd & Co")?.hasSuffix("query=1%2B2%20Rd%20%26%20Co") == true)
        #expect(EmailCompose.urlString(to: "", composer: .mailApp) == nil)
    }

    @Test func messagesURLs() {
        #expect(MessagesURL.iMessage("+821012345678") == "imessage://+821012345678")
        #expect(MessagesURL.iMessage("a@b.com") == "imessage://a@b.com")
        #expect(MessagesURL.sms("01012345678") == "sms:01012345678")
        #expect(MessagesURL.iMessage(" ") == nil)
    }

    @Test func mapsURLs() {
        #expect(MapsProvider.apple.urlString(for: "서울 중구\n세종대로 110") == "maps://?q=%EC%84%9C%EC%9A%B8%20%EC%A4%91%EA%B5%AC%20%EC%84%B8%EC%A2%85%EB%8C%80%EB%A1%9C%20110")
        #expect(MapsProvider.google.urlString(for: "A St")?.hasPrefix("https://www.google.com/maps/search/?api=1&query=A%20St") == true)
        #expect(MapsProvider.kakao.urlString(for: "판교")?.hasPrefix("https://map.kakao.com/?q=") == true)
        #expect(MapsProvider.naver.urlString(for: "a/b") == "https://map.naver.com/p/search/a%2Fb")
        #expect(MapsProvider.apple.urlString(for: "  ") == nil)
    }

    // MARK: - 연락처 ↩ 설정·표시

    @Test func fieldPreferencesDefaultsAndChoices() {
        let defaults = ContactFieldPreferences()
        #expect(defaults.choice(for: .init(kind: .phone, label: "", value: "010")) == .copy)
        #expect(defaults.choice(for: .init(kind: .email, label: "", value: "a@b.co")) == .composeEmail)
        #expect(defaults.choice(for: .init(kind: .address, label: "", value: "서울")) == .openInMaps)
        #expect(defaults.choice(for: .init(kind: .url, label: "", value: "x.com")) == .openURL)
        #expect(defaults.choice(for: .init(kind: .social, label: "", value: "id", actionValue: "")) == .copy)
        let custom = ContactFieldPreferences(phone: .message, email: .copy, address: .copy)
        #expect(custom.choice(for: .init(kind: .phone, label: "", value: "010")) == .message)
        #expect(custom.choice(for: .init(kind: .email, label: "", value: "a@b.co")) == .copy)
        // 그 종류에 없는 선택은 기본값으로
        #expect(ContactFieldPreferences(phone: .openInMaps, email: .call, address: .iMessage) == ContactFieldPreferences())
        #expect(ContactFieldPreferences.choices(for: .birthday).isEmpty)
        #expect(ContactFieldChoice.message.cardAction == nil)
        #expect(ContactFieldChoice.call.cardAction == .call)
    }

    @Test func nameStyle() {
        let standard = ContactNameStyle()
        #expect(standard.display(family: "Hong", given: "Gildong") == "Gildong Hong")
        #expect(standard.display(family: "홍", given: "길동", prefix: "Dr.") == "홍길동")
        let familyFirst = ContactNameStyle(familyNameFirst: true, showsPrefix: true)
        #expect(familyFirst.display(family: "Hong", given: "Gildong", prefix: "Dr.") == "Dr. Hong Gildong")
        #expect(familyFirst.display(family: "홍", given: "길동") == "홍길동")
        // 이름이 없어 소속으로 대신한 경우 호칭을 붙이지 않는다
        #expect(familyFirst.display(family: "", given: "", prefix: "Dr.", organization: "회사") == "회사")
    }

    @Test func detailWithJobTitle() {
        #expect(ContactNameStyle.detail(name: "홍길동", organization: "톡톡", jobTitle: "개발자", showsJobTitle: true) == "개발자 · 톡톡")
        #expect(ContactNameStyle.detail(name: "홍길동", organization: "톡톡", jobTitle: "개발자", showsJobTitle: false) == "톡톡")
        #expect(ContactNameStyle.detail(name: "톡톡", organization: "톡톡", jobTitle: "", showsJobTitle: true) == "")
    }
}
