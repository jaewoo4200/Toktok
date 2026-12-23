import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 연락처 확장 (features-10 이메일, alfred-7 iMessage, features-12 필드별 ↩·워크플로, features-13 표시·열 앱).
/// 실제 연락처는 읽지 않는다: 키워드 판단·직접 입력 줄·액션은 합성 항목으로 본다.
@Suite("연락처 연동")
@MainActor
struct ContactIntegrationTests {
    private func contact(_ payload: [String: String]) -> SearchItem {
        SearchItem(id: "contact:x", title: "홍길동", kind: .contact, payload: [ContactPayload.contactID: "ABC", ContactPayload.name: "홍길동"].merging(payload) { $1 })
    }

    @Test func keywordPurposes() {
        let settings = makeIntegrationSettings()
        #expect(ContactsProvider.purpose(for: nil, integrations: settings) == .search)
        #expect(ContactsProvider.purpose(for: "call", integrations: settings) == .phone("call"))
        #expect(ContactsProvider.purpose(for: "email", integrations: settings) == .email)
        #expect(ContactsProvider.purpose(for: "im", integrations: settings) == .iMessage)
        settings.emailKeyword = "mail, m"
        #expect(ContactsProvider.purpose(for: "m", integrations: settings) == .email)
        settings.iMessageEnabled = false
        #expect(ContactsProvider.purpose(for: "im", integrations: settings) == .search)
        let provider = ContactsProvider(settings: TestSupport.makeSettings(), integrations: settings)
        #expect(provider.keywords == ["call", "sms", "mail", "m"])
    }

    @Test func directEmailLineOnlyForUnknownAddress() throws {
        let direct = try #require(ContactsProvider.directEmailItem(" a@b.co ", matched: []))
        #expect(direct.title == "새 메일: a@b.co")
        #expect(direct.payload[ContactPayload.email] == "a@b.co")
        #expect(direct.payload[ActionRegistry.defaultActionPayloadKey] == ComposeEmailAction.actionID)
        #expect(ContactsProvider.directEmailItem("A@B.co", matched: [contact([ContactPayload.email: "a@b.co"])]) == nil)
        #expect(ContactsProvider.directEmailItem("홍길동", matched: []) == nil)
    }

    @Test func directMessageLineForNumberOrAddress() throws {
        let number = try #require(ContactsProvider.directMessageItem("010-1234-5678", matched: []))
        #expect(number.payload[ContactPayload.dial] == PhoneNumber.dialString("010-1234-5678"))
        #expect(number.payload[ActionRegistry.defaultActionPayloadKey] == IMessageAction.actionID)
        let address = try #require(ContactsProvider.directMessageItem("me@icloud.com", matched: []))
        #expect(address.payload[ContactPayload.email] == "me@icloud.com")
        #expect(ContactsProvider.directMessageItem("010", matched: []) == nil) // 너무 짧다
        #expect(ContactsProvider.directMessageItem("홍길동", matched: []) == nil)
    }

    @Test func resultActionMapping() {
        #expect(ContactsProvider.resultActionID(.card) == nil)
        #expect(ContactsProvider.resultActionID(.call) == "call")
        #expect(ContactsProvider.resultActionID(.message) == "sms")
        #expect(ContactsProvider.resultActionID(.iMessage) == IMessageAction.actionID)
        #expect(ContactsProvider.resultActionID(.copyNumber) == "copyNumber")
        // 레지스트리에 그 ID 의 액션이 있어야 ↩ 가 바뀐다
        let registry = ActionRegistry.makeDefault()
        let item = contact([ContactPayload.phone: "010-1234-5678", ContactPayload.dial: "01012345678"])
        for action in ContactResultAction.allCases {
            guard let id = ContactsProvider.resultActionID(action) else { continue }
            var routed = item
            routed.payload[ActionRegistry.defaultActionPayloadKey] = id
            #expect(registry.defaultAction(for: routed)?.id == id, "\(action)")
        }
    }

    @Test func composeEmailUsesConfiguredComposer() async throws {
        let settings = makeIntegrationSettings()
        let opener = FakeURLOpener()
        let action = ComposeEmailAction(settings: settings, opener: opener)
        let item = contact([ContactPayload.email: "a+b@ex.com"])
        #expect(action.canHandle(item))
        #expect(!action.canHandle(contact([:])))
        try await action.perform(item)
        settings.emailComposer = .gmail
        try await action.perform(item)
        #expect(opener.opened.map(\.url.absoluteString) == ["mailto:a+b@ex.com", "https://mail.google.com/mail/?view=cm&fs=1&to=a%2Bb@ex.com"])
    }

    @Test func iMessagePrefersNumberAndFallsBackToSMS() async throws {
        let opener = FakeURLOpener()
        let action = IMessageAction(opener: opener)
        try await action.perform(contact([ContactPayload.dial: "01012345678", ContactPayload.email: "a@b.co"]))
        try await action.perform(contact([ContactPayload.email: "a@b.co"]))
        opener.failingSchemes = ["imessage"]
        try await action.perform(contact([ContactPayload.dial: "01012345678"]))
        #expect(opener.opened.map(\.url.absoluteString) == ["imessage://01012345678", "imessage://a@b.co", "sms:01012345678"])
        #expect(!action.canHandle(contact([:])))
    }

    @Test func fieldActionsFollowChoiceAndMaps() async throws {
        let settings = makeIntegrationSettings()
        settings.mapsProvider = .kakao
        let opener = FakeURLOpener()
        let address = ContactCard.Field(kind: .address, label: "집", value: "판교역로 1", actionValue: "판교역로 1")
        let maps = ContactFieldAction(field: address, choice: .openInMaps, settings: settings, opener: opener)
        try await maps.perform(contact([:]))
        #expect(opener.lastURL?.hasPrefix("https://map.kakao.com/?q=") == true)
        let phone = ContactCard.Field(kind: .phone, label: "휴대전화", value: "010-1234-5678", actionValue: "01012345678")
        try await ContactFieldAction(field: phone, choice: .message, settings: settings, opener: opener).perform(contact([:]))
        try await ContactFieldAction(field: phone, choice: .iMessage, settings: settings, opener: opener).perform(contact([:]))
        #expect(opener.opened.suffix(2).map(\.url.absoluteString) == ["sms:01012345678", "imessage://01012345678"])
        let email = ContactCard.Field(kind: .email, label: "", value: "a@b.co")
        try await ContactFieldAction(field: email, choice: .composeEmail, settings: settings, opener: opener).perform(contact([:]))
        #expect(opener.lastURL == "mailto:a@b.co")
        // 카드의 ID·이름은 예전과 같다 (점 표기 .copy 는 선택 쪽 생성자로)
        let copy = ContactFieldAction(field: email, action: .copy, shortcutHint: nil)
        #expect(copy.id == "contactField.copy")
        #expect(copy.title == "복사")
        #expect(ContactFieldAction(field: email, action: ContactCard.FieldAction.composeEmail).id == ContactFieldAction.actionID(for: ContactCard.FieldAction.composeEmail))
    }

    @Test func cardPreferencesChangeTheEnterAction() {
        let settings = makeIntegrationSettings()
        settings.contactEmailAction = .copy
        settings.contactAddressAction = .copy
        settings.contactPhoneFieldAction = .call
        let prefs = settings.contactFieldPreferences
        #expect(prefs.choice(for: ContactCard.Field(kind: .email, label: "", value: "a@b.co")) == .copy)
        #expect(prefs.choice(for: ContactCard.Field(kind: .address, label: "", value: "서울")) == .copy)
        #expect(prefs.choice(for: ContactCard.Field(kind: .phone, label: "", value: "010")) == .call)
    }

    @Test func showInContactsUsesChosenApp() async throws {
        let settings = makeIntegrationSettings()
        let opener = FakeURLOpener()
        let action = ShowInContactsAction(settings: settings, opener: opener)
        try await action.perform(contact([:]))
        settings.contactOpenerBundleID = "com.example.contacts"
        try await action.perform(contact([:]))
        #expect(opener.opened.map(\.url.absoluteString) == ["addressbook:ABC", "addressbook:ABC"])
        #expect(opener.opened.map(\.bundleID) == [nil, "com.example.contacts"])
    }

    @Test func workflowMenuListsContactTriggers() async throws {
        var ran: [(String, String)] = []
        let triggers = [
            ContactWorkflowTrigger(workflowID: "w1", workflowName: "전화 기록", objectUID: "U1"),
            ContactWorkflowTrigger(workflowID: "w2", workflowName: "메모", objectUID: "U2"),
        ]
        let menu = ContactWorkflowMenuAction(triggers: { triggers }, run: { trigger, argument in ran.append((trigger.objectUID, argument)) })
        let item = contact([ContactPayload.phone: "01012345678", ContactPayload.dial: "01012345678"])
        #expect(menu.canHandle(item))
        let children = menu.childActions(for: item)
        #expect(children.map(\.title) == ["전화 기록", "메모"])
        try await children[1].perform(item)
        #expect(ran.map(\.0) == ["U2"])
        #expect(ran.map(\.1) == [PhoneNumber.formatted("01012345678")])
        await #expect(throws: ActionError.self) { try await menu.perform(item) } // 둘 이상이면 고르게
        let none = ContactWorkflowMenuAction(triggers: { [] }, run: { _, _ in })
        #expect(!none.canHandle(item))
        #expect(ContactWorkflowMenuAction.argument(for: contact([ContactPayload.email: "a@b.co"])) == "a@b.co")
    }
}

/// ContactsProvider.search 의 email·im·결과 줄 ↩ 경로 (합성 색인, 실제 연락처·권한 없음)
@Suite("연락처 프로바이더 email·im (합성 색인)")
@MainActor
struct ContactsProviderSearchTests {
    final class LoadLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _options: [ContactLoadOptions] = []
        var options: [ContactLoadOptions] { lock.withLock { _options } }
        func record(_ value: ContactLoadOptions) { lock.withLock { _options.append(value) } }
    }

    nonisolated static func index() -> ContactIndex {
        let base: [String: String] = [ContactPayload.contactID: "1", ContactPayload.name: "홍길동", ContactPayload.email: "gildong@ex.com"]
        let phoneItem = SearchItem(
            id: "contact:1:01012345678", title: "홍길동", subtitle: "휴대전화 010-1234-5678", kind: .contact, matchKeys: ["홍길동"],
            payload: base.merging([ContactPayload.phone: "010-1234-5678", ContactPayload.dial: "01012345678"]) { $1 }, kindPriority: 70
        )
        let emailItem = SearchItem(
            id: "contact:1:email:gildong@ex.com", title: "홍길동", subtitle: "집 gildong@ex.com", kind: .contact,
            matchKeys: ["홍길동", "gildong@ex.com"], payload: base, kindPriority: 70
        )
        var index = ContactIndex()
        index.phoneEntries = [ContactEntry(item: phoneItem, nameKeys: ["홍길동"], phoneKeys: ["01012345678"])]
        index.emailEntries = [ContactEntry(item: emailItem, nameKeys: ["홍길동", "gildong@ex.com"], phoneKeys: [])]
        return index
    }

    private func make(contactsEnabled: Bool = true, log: LoadLog = LoadLog()) async -> (ContactsProvider, IntegrationSettings) {
        let settings = TestSupport.makeSettings()
        settings.contactsEnabled = contactsEnabled
        let integrations = makeIntegrationSettings()
        let provider = ContactsProvider(settings: settings, integrations: integrations,
                                        loadIndex: { options in log.record(options); return Self.index() }, accessGranted: { true })
        await provider.warmUp()
        return (provider, integrations)
    }

    private func search(_ provider: ContactsProvider, _ text: String) async -> [SearchItem] {
        await provider.search(QueryParser.parse(text, keywords: provider.keywords), limit: 20)
    }

    @Test func emailKeyword() async {
        let (provider, _) = await make()
        let byName = await search(provider, "email 홍")
        #expect(byName.map(\.id) == ["contact:1:email:gildong@ex.com"])
        #expect(byName[0].payload[ActionRegistry.defaultActionPayloadKey] == ComposeEmailAction.actionID)
        #expect(await search(provider, "email new@ex.com").map(\.id) == ["contact:direct:email:new@ex.com"])
        // 연락처에 있는 주소면 직접 줄을 따로 내지 않는다
        #expect(await search(provider, "email gildong@ex.com").map(\.id) == ["contact:1:email:gildong@ex.com"])
        #expect(await search(provider, "email zzz").map(\.id) == ["contact:none"])
    }

    @Test func iMessageKeyword() async {
        let (provider, _) = await make()
        let items = await search(provider, "im 홍")
        #expect(items.map(\.id) == ["contact:1:01012345678", "contact:1:email:gildong@ex.com"])
        #expect(items.allSatisfy { $0.payload[ActionRegistry.defaultActionPayloadKey] == IMessageAction.actionID })
        #expect(await search(provider, "im 010-9999-8888").first?.id == "contact:direct:im:010-9999-8888")
        #expect(await search(provider, "im zzz").map(\.id) == ["contact:none"])
    }

    @Test func plainSearchUsesResultActionAndBareKeywordHint() async {
        let (provider, integrations) = await make()
        integrations.contactResultAction = .call
        let rows = await provider.search(ParsedQuery(raw: "홍길", mode: .default, text: "홍길"), limit: 20)
        #expect(rows.map(\.id) == ["contact:1:01012345678"])
        #expect(rows[0].payload[ActionRegistry.defaultActionPayloadKey] == "call")
        // `im` 만 친 보통 질의: 안내 줄 (그 뒤에 보통 이름 검색)
        #expect(provider.searchesBareKeywordAsPlainQuery)
        let bare = await provider.search(ParsedQuery(raw: "im", mode: .default, text: "im"), limit: 20)
        #expect(bare.first?.id == "contact:hint:im")
        #expect(bare.first?.payload[LauncherViewModel.autocompletePayloadKey] == "im ")
    }

    /// 연락처 검색을 꺼도 주소·번호를 그대로 친 줄은 나온다 (N-05)
    @Test func directLinesWorkWithoutContacts() async {
        let (provider, _) = await make(contactsEnabled: false)
        #expect(await search(provider, "email a@b.co").map(\.id) == ["contact:direct:email:a@b.co"])
        #expect(await search(provider, "im 010-1234-5678").map(\.id) == ["contact:direct:im:010-1234-5678"])
        #expect(await search(provider, "email 홍").map(\.id) == ["contact:unavailable"])
        #expect(await provider.search(ParsedQuery(raw: "홍길", mode: .default, text: "홍길"), limit: 20).isEmpty)
    }

    @Test func displayOptionChangeReloads() async throws {
        let log = LoadLog()
        let (provider, integrations) = await make(log: log)
        #expect(log.options.map(\.showsJobTitle) == [false])
        integrations.contactShowsJobTitle = true
        _ = await search(provider, "email 홍")
        await TestSupport.waitUntil(timeout: .seconds(10), "표시 옵션이 바뀐 뒤 다시 읽기") { log.options.count >= 2 }
        #expect(log.options.map(\.showsJobTitle) == [false, true])
    }
}

/// 워크플로 Contact Action 트리거 찾기: 켜진 워크플로의 `alfred.workflow.trigger.contact` 객체만 (임시 폴더의 WorkflowStore)
@Suite("Contact Action 트리거 찾기")
@MainActor
struct ContactWorkflowTriggerTests {
    @Test func findsOnlyEnabledContactTriggers() throws {
        let env = try WorkflowTestEnvironment()
        defer { env.cleanup() }
        let fixture = WorkflowFixture(dirName: "user.workflow.CONTACT", info: WorkflowPlist.workflow(
            bundleID: env.bundleID("contact"), name: "전화 기록",
            objects: [
                WorkflowPlist.object("C1", ContactWorkflowMenuAction.triggerType),
                WorkflowPlist.keyword("K1", keyword: "kw", argument: 0, text: "kw", subtext: ""),
            ]
        ))
        try env.write(fixture)
        let store = env.makeStore()
        let installed = try #require(store.workflows.first { $0.name == "전화 기록" })
        #expect(ContactWorkflowMenuAction.enabledTriggers(in: store).isEmpty) // 아직 꺼져 있다
        store.setEnabled(true, for: installed)
        #expect(ContactWorkflowMenuAction.enabledTriggers(in: store) == [
            ContactWorkflowTrigger(workflowID: installed.id, workflowName: "전화 기록", objectUID: "C1"),
        ])
    }
}
