import AppKit
import Contacts
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 연락처 카드 (SPEC F-07 카드): ↩ 로 카드 진입, 글자 걸러내기, ⌫·Esc 복귀, 항목별 ↩·⌘C·⌘L·⌘↩·→, 높이·안내 줄.
/// 상세는 컨트롤러 대신 가짜 카드를 `showContactCard(_:for:)` 로 넘긴다. 복사는 이름 붙은 보드만 쓴다.
@Suite("LauncherViewModel 연락처 카드")
@MainActor
final class ContactCardViewModelTests {
    private let directory: URL
    private let fast = FakeProvider(id: "fast") { _ in [] }
    private let settings: SettingsStore
    /// 카드 항목 ↩ 설정 (테스트 전용 도메인: 실제 앱 설정이 결과를 바꾸지 않게)
    private let integrations: IntegrationSettings
    private let viewModel: LauncherViewModel

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        settings = TestSupport.makeSettings()
        let coordinator = SearchCoordinator(
            providers: [fast],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
        integrations = makeIntegrationSettings()
        viewModel = LauncherViewModel(coordinator: coordinator, registry: .makeDefault(), settings: settings, integrations: integrations)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private let contact = SearchItem(
        id: "contact:42:01012345678", title: "홍길동", kind: .contact,
        payload: [ContactPayload.contactID: "42", ContactPayload.name: "홍길동", ContactPayload.phone: "010-1234-5678", ContactPayload.dial: "01012345678"],
        kindPriority: 70
    )
    private let file = TestSupport.fileItem("홍길동.txt")

    /// 가짜 상세: 이메일 셋, 전화 둘, 주소(두 줄), 생일, 웹, 소셜 → 카드 순서로 9개
    nonisolated static func sampleCard() -> ContactCard {
        typealias Field = ContactCard.Field
        return ContactCard(
            name: "홍길동",
            detail: "활빈당 · 대표",
            fields: [
                Field(kind: .email, label: "집", value: "gildong@example.com"),
                Field(kind: .email, label: "iCloud", value: "gil.dong@icloud.com"),
                Field(kind: .email, label: "회사", value: "work@example.org"),
                Field(kind: .phone, label: "휴대전화", value: "010-1234-5678", actionValue: "01012345678",
                      searchKeys: PhoneNumber.searchKeys(for: "010-1234-5678")),
                Field(kind: .phone, label: "회사", value: "02-123-4567", actionValue: "021234567",
                      searchKeys: PhoneNumber.searchKeys(for: "02-123-4567")),
                Field(kind: .address, label: "집", value: "서울특별시 강남구 테헤란로 1\n대한민국", actionValue: "서울특별시 강남구 테헤란로 1 대한민국"),
                Field(kind: .birthday, label: "생일", value: "1990년 5월 17일"),
                Field(kind: .url, label: "홈페이지", value: "example.com", actionValue: "https://example.com"),
                Field(kind: .social, label: "Twitter", value: "@gildong", actionValue: "https://twitter.com/gildong"),
            ]
        )
    }

    /// "홍길" 을 쳐서 연락처(1위)와 파일이 나올 때까지 기다린다
    private func search() async {
        fast.respond = { _ in [self.contact, self.file] }
        viewModel.setQuery("홍길")
        await TestSupport.waitUntil("검색 완료") { viewModel.coordinator.pendingProviders == 0 && viewModel.results.count == 2 }
    }

    /// 검색 → 연락처에 ↩ → 가짜 카드 전달
    private func openCard(_ card: ContactCard = sampleCard()) async {
        await search()
        _ = viewModel.handle(.submit(.plain))
        viewModel.showContactCard(card, for: contact)
    }

    private var selectedFieldID: String? { viewModel.contactCardState?.selectedField?.id }

    // MARK: - 진입과 복귀

    @Test func enterOnContactRequestsCardAndShowsItWithFirstEmailSelected() async throws {
        await search()
        #expect(viewModel.selectedResult?.id == contact.id)
        let effect = viewModel.handle(.submit(.plain))
        guard case .openContactCard(let item) = effect else {
            Issue.record("연락처 ↩ 는 카드 요청이어야 한다: \(effect)")
            return
        }
        #expect(item.id == contact.id)
        #expect(!viewModel.mode.isContactCard, "상세를 읽어 오기 전에는 결과 목록 그대로")

        viewModel.showContactCard(Self.sampleCard(), for: contact)
        #expect(viewModel.mode.isContactCard)
        let state = try #require(viewModel.contactCardState)
        #expect(state.selectedField?.id == "email:0")
        #expect(state.visibleFields.count == 9)
        #expect(viewModel.fieldText == "", "검색 필드는 걸러내기용으로 비워진다")
        #expect(viewModel.query == "홍길", "검색어는 남는다")
        #expect(viewModel.fieldPlaceholder == "글자를 쳐서 항목 고르기")
        #expect(viewModel.contactCardHint == "↩ 이메일 보내기 · ⌘C 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱")
        #expect(viewModel.selectedRowHint == nil)
    }

    @Test func cardForAnotherItemOrAfterNewQueryIsDropped() async {
        await search()
        _ = viewModel.handle(.submit(.plain))
        viewModel.showContactCard(Self.sampleCard(), for: file)
        #expect(!viewModel.mode.isContactCard, "요청한 항목과 다른 카드")

        viewModel.setQuery("홍길동")
        viewModel.showContactCard(Self.sampleCard(), for: contact)
        #expect(!viewModel.mode.isContactCard, "질의가 바뀐 뒤 늦게 온 카드")

        // 요청 없이 온 카드
        await search()
        viewModel.showContactCard(Self.sampleCard(), for: contact)
        #expect(!viewModel.mode.isContactCard)
    }

    @Test func enterOnFileStillOpensFile() async {
        await search()
        _ = viewModel.handle(.moveDown)
        let effect = viewModel.handle(.submit(.plain))
        #expect(effect.performed?.actionID == "open")
        #expect(effect.performed?.itemID == file.id)
    }

    @Test func typingFiltersFieldsAndKeepsQueryAndResults() async {
        await openCard()
        let searches = fast.received.count
        viewModel.fieldTextChanged("회사")
        #expect(viewModel.contactCardState?.visibleFields.map(\.id) == ["email:2", "phone:1"])
        #expect(viewModel.fieldText == "회사")
        #expect(viewModel.query == "홍길")
        #expect(viewModel.results.map(\.id) == [contact.id, file.id], "결과 목록은 그대로")
        #expect(fast.received.count == searches, "걸러내기는 검색이 아니다")

        viewModel.fieldTextChanged("없는글자")
        #expect(viewModel.contactCardState?.visibleFields.isEmpty == true)
        #expect(viewModel.contactCardHint == "맞는 항목이 없습니다 · ⌫ 로 지우기")
        #expect(viewModel.handle(.submit(.plain)).isHandled)
        #expect(viewModel.errorMessage != nil)
        #expect(viewModel.handle(.moveDown).isHandled)
        #expect(viewModel.handle(.pageDown).isIgnored)

        viewModel.fieldTextChanged("")
        #expect(viewModel.contactCardState?.visibleFields.count == 9)
        #expect(viewModel.mode.isContactCard)
    }

    @Test func backspaceOnEmptyFilterReturnsToResultsKeepingQuery() async {
        await openCard()
        viewModel.fieldTextChanged("ic")
        #expect(viewModel.handle(.deleteBackward).isIgnored, "글자가 있으면 필드가 지운다")
        #expect(viewModel.mode.isContactCard)

        viewModel.fieldTextChanged("")
        #expect(viewModel.handle(.deleteBackward).isHandled)
        #expect(!viewModel.mode.isContactCard)
        #expect(viewModel.fieldText == "홍길")
        #expect(viewModel.query == "홍길")
        #expect(viewModel.fieldPlaceholder == "톡톡")
        #expect(viewModel.selectedResult?.id == contact.id)
        #expect(viewModel.handle(.deleteBackward).isIgnored, "결과 목록에서는 필드의 몫")
    }

    @Test func escapeClosesCardThenHidesPanel() async {
        await openCard()
        #expect(viewModel.handle(.cancel).isHandled)
        #expect(!viewModel.mode.isContactCard)
        #expect(viewModel.query == "홍길")
        #expect(viewModel.results.count == 2)
        #expect(viewModel.handle(.cancel).isHide)
    }

    @Test func newQueryAndResetLeaveCard() async {
        await openCard()
        viewModel.setQuery("홍길동")
        #expect(!viewModel.mode.isContactCard)
        #expect(viewModel.fieldText == "홍길동")

        await openCard()
        viewModel.reset()
        #expect(!viewModel.mode.isContactCard)
        #expect(viewModel.fieldText == "")
        #expect(viewModel.preferredHeight == Theme.searchBarHeight)
    }

    // MARK: - 항목 액션

    @Test func enterRunsFieldDefaultActionByKind() async {
        await openCard()
        let expectations: [(id: String, action: String, hint: String)] = [
            ("email:0", "contactField.composeEmail", "↩ 이메일 보내기 · ⌘C 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱"),
            ("phone:0", "contactField.copy", "↩ 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱"),
            ("address:0", "contactField.openInMaps", "↩ 지도에서 보기 · ⌘C 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱"),
            ("birthday:0", "contactField.copy", "↩ 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱"),
            ("url:0", "contactField.openURL", "↩ 열기 · ⌘C 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱"),
            ("social:0", "contactField.openURL", "↩ 열기 · ⌘C 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱"),
        ]
        for expected in expectations {
            while selectedFieldID != expected.id {
                guard viewModel.handle(.moveDown).isHandled, selectedFieldID != nil else {
                    Issue.record("\(expected.id) 까지 내려갈 수 없다")
                    return
                }
            }
            #expect(viewModel.contactCardHint == expected.hint, Comment(rawValue: expected.id))
            let effect = viewModel.handle(.submit(.plain))
            #expect(effect.performed?.actionID == expected.action, Comment(rawValue: expected.id))
            #expect(effect.performed?.itemID == contact.id, "학습·통계는 연락처 항목으로")
            #expect(viewModel.mode.isContactCard, "실행 뒤 닫는 것은 컨트롤러의 몫")
        }
    }

    @Test func phoneEnterFollowsSetting() async {
        integrations.contactPhoneFieldAction = .call
        await openCard()
        for _ in 0..<3 { _ = viewModel.handle(.moveDown) }
        #expect(selectedFieldID == "phone:0")
        #expect(viewModel.handle(.submit(.plain)).performed?.actionID == "contactField.call")
        #expect(viewModel.contactCardHint == "↩ 전화 걸기 · ⌘C 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱")
        integrations.contactPhoneFieldAction = .copy
        _ = viewModel.handle(.cancel)
        await openCard()
        for _ in 0..<3 { _ = viewModel.handle(.moveDown) }
        #expect(viewModel.handle(.submit(.plain)).performed?.actionID == "contactField.copy")
    }

    /// 설정 › 연락처의 카드 ↩ (이메일·주소 복사, 전화 문자)가 카드의 ↩·안내 줄·액션 목록 맨 앞에 그대로 쓰인다
    @Test func fieldPreferencesChangeCardEnter() async {
        integrations.contactEmailAction = .copy
        integrations.contactAddressAction = .copy
        integrations.contactPhoneFieldAction = .message
        await openCard()
        #expect(selectedFieldID == "email:0")
        #expect(viewModel.contactCardHint == "↩ 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱")
        #expect(viewModel.handle(.submit(.plain)).performed?.actionID == "contactField.copy")
        for _ in 0..<3 { _ = viewModel.handle(.moveDown) }
        #expect(selectedFieldID == "phone:0")
        #expect(viewModel.contactCardHint == "↩ 문자 보내기 · ⌘C 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱")
        #expect(viewModel.handle(.submit(.plain)).performed?.actionID == "contactField.message")
        for _ in 0..<2 { _ = viewModel.handle(.moveDown) }
        #expect(selectedFieldID == "address:0")
        #expect(viewModel.handle(.submit(.plain)).performed?.actionID == "contactField.copy")
    }

    @Test func commandCAndOptionReturnCopySelectedValue() async {
        await openCard()
        // ⌘C 는 결과 줄과 같이 패널을 닫지 않는 복사 (이어서 다른 항목도 복사할 수 있게). 학습에는 남지 않는다.
        let effect = viewModel.handle(.copy)
        guard case .copyText(let text) = effect else {
            Issue.record("카드의 ⌘C 는 닫지 않는 복사여야 한다: \(effect)")
            return
        }
        #expect(text == "gildong@example.com")
        #expect(viewModel.mode.isContactCard)

        _ = viewModel.handle(.moveDown)
        let second = viewModel.handle(.copy)
        if case .copyText(let value) = second { #expect(value == "gil.dong@icloud.com") } else { Issue.record("두 번째 ⌘C") }
        // ⌥↩ 는 액션이라 전처럼 실행 뒤 닫힌다 (선택은 email:1 그대로)
        let option = viewModel.handle(.submit(.option_))
        #expect(option.performed?.actionID == "contactField.copy")
        if case .perform(let action, _) = option, let copy = action as? ContactFieldAction {
            #expect(copy.field.id == "email:1")
            #expect(copy.shortcutHint == "⌥↩")
        }

        // 결과 목록에서 ⌘C 는 선택한 결과(연락처 번호) 복사
        _ = viewModel.handle(.cancel)
        if case .copyText(let text) = viewModel.handle(.copy) {
            #expect(text == "010-1234-5678")
        } else {
            Issue.record("결과 목록의 ⌘C 는 결과 복사여야 한다")
        }
    }

    @Test func commandReturnOpensContactsAppAndShiftFallsBackToDefault() async {
        await openCard()
        let effect = viewModel.handle(.submit(.command_))
        #expect(effect.performed?.actionID == ShowInContactsAction.actionID)
        #expect(effect.performed?.itemID == contact.id)
        #expect(viewModel.handle(.submit(ActionTrigger(shift: true))).performed?.actionID == "contactField.composeEmail")
    }

    @Test func commandLShowsSelectedValueLarge() async {
        await openCard()
        _ = viewModel.handle(.moveToLast)
        #expect(selectedFieldID == "social:0")
        let effect = viewModel.handle(.largeType)
        guard case .perform(let action, let item) = effect else {
            Issue.record("⌘L 은 큰 글자여야 한다: \(effect)")
            return
        }
        #expect(action.id == LargeTypeAction.actionID)
        #expect(LargeTypeAction.text(for: item) == "@gildong")

        viewModel.fieldTextChanged("없는글자")
        #expect(viewModel.handle(.largeType).isHandled)
    }

    @Test func rightArrowOpensActionListAndReturnsToCard() async {
        await openCard()
        viewModel.fieldTextChanged("ic")
        #expect(viewModel.handle(.openActions).isHandled)
        guard case .actions(let ranked, let list, let selected) = viewModel.mode else {
            Issue.record("→ 는 액션 목록을 연다")
            return
        }
        #expect(ranked.id == contact.id)
        #expect(selected == 0)
        // 고른 항목(iCloud 이메일)의 동작이 맨 앞, 그 뒤 연락처 항목의 액션들
        #expect(list.map(\.id) == [
            "contactField.composeEmail", "contactField.copy",
            ShowContactCardAction.actionID, "call", "sms", "copyNumber", ShowInContactsAction.actionID, IMessageAction.actionID, LargeTypeAction.actionID,
        ])
        #expect(ranked.item.subtitle == "iCloud gil.dong@icloud.com", "머리의 부제도 고른 항목")

        // ← 는 카드로 (걸러내기 유지)
        #expect(viewModel.handle(.closeActions).isHandled)
        #expect(viewModel.mode.isContactCard)
        #expect(viewModel.contactCardState?.filter == "ic")
        #expect(viewModel.fieldText == "ic")

        // Esc 도 카드로
        _ = viewModel.handle(.openActions)
        #expect(viewModel.handle(.cancel).isHandled)
        #expect(viewModel.mode.isContactCard)

        // 액션 목록의 "연락처 보기" 는 다시 읽지 않고 카드로 돌아온다
        _ = viewModel.handle(.openActions)
        #expect(viewModel.handle(.activateAction(2)).isHandled)
        #expect(viewModel.mode.isContactCard)

        // 첫 줄(이메일 보내기) ↩ 는 고른 주소로, 연락처 앱에서 보기, ⌘↩ 문자
        _ = viewModel.handle(.openActions)
        let mail = viewModel.handle(.submit(.plain))
        #expect(mail.performed?.actionID == "contactField.composeEmail")
        if case .perform(let action, _) = mail, let field = action as? ContactFieldAction {
            #expect(field.field.actionValue == "gil.dong@icloud.com")
        }
        #expect(viewModel.handle(.activateAction(6)).performed?.actionID == ShowInContactsAction.actionID)
        #expect(viewModel.handle(.submit(.command_)).performed?.actionID == "sms")
    }

    /// 카드에서 전화 항목을 고르고 → : 전화·문자·번호 복사가 결과 줄의 번호가 아니라 고른 번호에 실행된다
    @Test func actionListFromCardTargetsSelectedPhoneNumber() async {
        await openCard()
        for _ in 0..<4 { _ = viewModel.handle(.moveDown) }
        #expect(selectedFieldID == "phone:1")
        #expect(viewModel.handle(.openActions).isHandled)
        guard case .actions(let target, let list, _) = viewModel.mode else {
            Issue.record("→ 는 액션 목록을 연다")
            return
        }
        #expect(target.id == contact.id)
        #expect(target.item.payload[ContactPayload.dial] == "021234567")
        #expect(target.item.payload[ContactPayload.phone] == "02-123-4567")
        #expect(target.item.subtitle == "회사 02-123-4567")
        #expect(list.map(\.id) == [ShowContactCardAction.actionID, "call", "sms", "copyNumber", ShowInContactsAction.actionID, IMessageAction.actionID, LargeTypeAction.actionID])

        let sms = viewModel.handle(.submit(.command_))
        #expect(sms.performed?.actionID == "sms")
        if case .perform(_, let item) = sms { #expect(item.payload[ContactPayload.dial] == "021234567") }
        let call = viewModel.handle(.activateAction(1))
        #expect(call.performed?.actionID == "call")
        if case .perform(_, let item) = call { #expect(item.payload[ContactPayload.dial] == "021234567") }
        let copy = viewModel.handle(.submit(.option_))
        #expect(copy.performed?.actionID == "copyNumber")
        if case .perform(_, let item) = copy { #expect(item.payload[ContactPayload.phone] == "02-123-4567") }
        // ⌘C 도 고른 번호
        if case .copyText(let text) = viewModel.handle(.copy) { #expect(text == "02-123-4567") } else { Issue.record("⌘C") }

        // ← 로 돌아온 카드와 결과 항목은 원래 그대로
        _ = viewModel.handle(.closeActions)
        #expect(viewModel.mode.isContactCard)
        #expect(viewModel.selectedResult?.item.payload[ContactPayload.dial] == "01012345678")
        #expect(selectedFieldID == "phone:1")
    }

    @Test func arrowsPageAndClickMoveSelection() async {
        await openCard()
        _ = viewModel.handle(.moveUp)
        #expect(selectedFieldID == "email:0")
        for _ in 0..<3 { _ = viewModel.handle(.moveDown) }
        #expect(selectedFieldID == "phone:0")
        #expect(viewModel.handle(.pageDown).isHandled)
        #expect(selectedFieldID == "social:0", "넘치면 끝에서 멈춘다")
        #expect(viewModel.handle(.moveToFirst).isHandled)
        #expect(selectedFieldID == "email:0")
        #expect(viewModel.handle(.moveToLast).isHandled)
        #expect(selectedFieldID == "social:0")
        _ = viewModel.handle(.autocomplete)
        #expect(selectedFieldID == "social:0", "Tab 은 ↓ 와 같다")

        // 줄 클릭/⌘N: 보이는 순번의 항목을 고르고 기본 액션
        let click = viewModel.handle(.activateRow(5))
        #expect(click.performed?.actionID == "contactField.openInMaps")
        #expect(selectedFieldID == "address:0")
        #expect(viewModel.handle(.activateRow(20)).isHandled)
        #expect(selectedFieldID == "address:0")
    }

    @Test func preferredHeightMatchesCardLayout() async throws {
        await openCard()
        let state = try #require(viewModel.contactCardState)
        let fields = Theme.contactCardFieldsHeight(state)
        // 한 줄 8개 + 두 줄(주소) 1개, 묶음 6개 → 간격 5개
        #expect(fields == 8 * Theme.contactCardRowHeight(lines: 1) + Theme.contactCardRowHeight(lines: 2) + 5 * Theme.contactCardGroupSpacing)
        #expect(fields < viewModel.contactCardMaxFieldsHeight)
        let chrome = Theme.searchBarHeight + Theme.dividerThickness + Theme.contactCardHeaderHeight + Theme.listVerticalPadding + Theme.contactCardFooterHeight
        #expect(viewModel.preferredHeight == chrome + fields)

        viewModel.fieldTextChanged("없는글자")
        #expect(viewModel.preferredHeight == chrome + Theme.contactCardRowHeight(lines: 1))

        // 항목이 아주 많으면 결과 목록 최대 높이에서 자른다
        let many = ContactCard(name: "x", fields: (0..<40).map { ContactCard.Field(kind: .email, label: "집", value: "m\($0)@example.com") })
        _ = viewModel.handle(.cancel)
        await openCard(many)
        #expect(viewModel.preferredHeight == chrome + viewModel.contactCardMaxFieldsHeight)
    }

    // MARK: - 액션 실행과 로더

    @Test func copyActionWritesValueToGivenPasteboard() async throws {
        let board = NSPasteboard(name: NSPasteboard.Name("com.jaewoolee.toktok.tests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let field = try #require(Self.sampleCard().fields.first { $0.id == "phone:0" })
        let action = ContactFieldAction(field: field, action: .copy, pasteboard: board)
        #expect(action.id == "contactField.copy")
        #expect(action.title == "복사")
        try await action.perform(contact)
        #expect(board.string(forType: .string) == "010-1234-5678")

        let address = try #require(Self.sampleCard().fields.first { $0.id == "address:0" })
        try await ContactFieldAction(field: address, action: .copy, pasteboard: board).perform(contact)
        #expect(board.string(forType: .string) == "서울특별시 강남구 테헤란로 1\n대한민국", "보이는 값 그대로")
    }

    @Test func loaderMapsCNContactToCard() throws {
        let raw = CNMutableContact()
        raw.givenName = "길동"
        raw.familyName = "홍"
        raw.organizationName = "활빈당"
        raw.jobTitle = "대표"
        raw.emailAddresses = [
            CNLabeledValue(label: CNLabelWork, value: "work@example.org"),
            CNLabeledValue(label: CNLabelHome, value: "home@example.com"),
        ]
        raw.phoneNumbers = [
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "+82 10-1234-5678")),
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "+82 10 1234 5678")),
            CNLabeledValue(label: nil, value: CNPhoneNumber(stringValue: "02-123-4567")),
        ]
        let address = CNMutablePostalAddress()
        address.street = "테헤란로 1"
        address.city = "강남구"
        address.state = "서울특별시"
        address.postalCode = "06000"
        address.country = "대한민국"
        address.isoCountryCode = "KR"
        raw.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: address)]
        raw.birthday = DateComponents(year: 1990, month: 5, day: 17)
        raw.urlAddresses = [CNLabeledValue(label: CNLabelURLAddressHomePage, value: "example.com")]
        raw.socialProfiles = [
            CNLabeledValue(label: nil, value: CNSocialProfile(urlString: "https://twitter.com/gildong", username: "gildong", userIdentifier: nil, service: CNSocialProfileServiceTwitter)),
        ]

        let card = ContactCardLoader.card(for: raw, locale: Locale(identifier: "ko_KR"))
        #expect(card.name == "홍길동")
        #expect(card.detail == "활빈당 · 대표")
        #expect(card.fields.map(\.kind) == [.email, .email, .phone, .phone, .address, .birthday, .url, .social])
        #expect(card.fields[0].label == CNLabeledValue<NSString>.localizedString(forLabel: CNLabelWork))
        #expect(card.fields[0].value == "work@example.org")
        #expect(card.fields[2].value == "010-1234-5678", "하이픈 표기")
        #expect(card.fields[2].actionValue == "+821012345678", "tel: 에는 정규화 번호")
        #expect(card.fields[3].label == "", "라벨 없는 번호")
        #expect(card.fields[3].value == "02-123-4567")
        let postal = card.fields[4]
        #expect(postal.value.contains("테헤란로 1"))
        #expect(postal.lineCount >= 2, "우편 형식 여러 줄")
        #expect(!postal.actionValue.contains("\n"))
        #expect(card.fields[5].value == "1990년 5월 17일")
        #expect(card.fields[6].value == "example.com")
        #expect(card.fields[6].actionValue == "https://example.com")
        #expect(card.fields[7].label == CNSocialProfile.localizedString(forService: CNSocialProfileServiceTwitter))
        #expect(card.fields[7].value == "gildong")
        #expect(card.fields[7].defaultAction(phone: .copy) == .openURL)
        #expect(card.photo == nil)

        // 같은 번호가 두 번 적혀 있으면 하나만 (검색 결과와 같은 규칙)
        #expect(card.fields.filter { $0.kind == .phone }.count == 2)
    }

    @Test func birthdayTextFollowsLocaleAndOptionalYear() {
        #expect(ContactCardLoader.birthdayText(DateComponents(year: 1990, month: 5, day: 17), locale: Locale(identifier: "ko_KR")) == "1990년 5월 17일")
        #expect(ContactCardLoader.birthdayText(DateComponents(month: 5, day: 17), locale: Locale(identifier: "ko_KR")) == "5월 17일")
        #expect(ContactCardLoader.birthdayText(DateComponents(year: 1990, month: 5, day: 17), locale: Locale(identifier: "en_US")) == "May 17, 1990")
        #expect(ContactCardLoader.birthdayText(DateComponents(year: 1990), locale: Locale(identifier: "ko_KR")) == nil)
    }

    @Test func organizationOnlyContactHasNoDuplicateDetail() {
        let raw = CNMutableContact()
        raw.organizationName = "활빈당"
        let card = ContactCardLoader.card(for: raw)
        #expect(card.name == "활빈당")
        #expect(card.detail == nil)
        #expect(card.isEmpty)
    }
}
