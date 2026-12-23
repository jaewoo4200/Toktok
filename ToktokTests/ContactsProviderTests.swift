import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 연락처 프로바이더(F-07)의 권한 분기, 이름·번호 검색 규칙, `call`/`sms` 키워드, 전화 액션의 이름표.
/// 실제 연락처는 읽지 않는다: 색인 읽기(`loadIndex`)는 합성 색인을 돌려주는 가짜, 권한 확인·요청도 가짜 (시스템 대화상자를 띄우지 않는다).
@Suite("연락처 프로바이더 권한·검색 규칙")
@MainActor
struct ContactsProviderTests {
    /// 색인 읽기 횟수 (분리된 작업에서 불리므로 잠근다)
    final class LoadCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var _count = 0
        var count: Int { lock.withLock { _count } }
        func record() { lock.withLock { _count += 1 } }
    }

    /// 연락처 권한 상태와 요청을 흉내 낸다. `request()` 는 대화상자 대신 `answer` 를 돌려주고, 실제처럼 그 뒤로는 '묻지 않음' 상태가 아니다.
    @MainActor
    final class FakeAccess {
        var granted: Bool
        var undetermined: Bool
        /// 요청에 돌려줄 답 (true 면 허용)
        var answer = false
        private(set) var requests = 0

        init(granted: Bool, undetermined: Bool = false) {
            self.granted = granted
            self.undetermined = undetermined
        }

        func request() async -> Bool {
            requests += 1
            undetermined = false
            if answer { granted = true }
            return answer
        }
    }

    /// 비동기 대기의 넉넉한 한도 (메인 액터 작업과 분리된 색인 읽기는 보통 몇 ms 안에 끝난다)
    private static let timeout: Duration = .seconds(10)

    private static let john = "contact:1:01012345678"
    private static let johanna = "contact:2"
    private static let kim = "contact:3:025550199"

    /// 합성 색인: 번호 있는 John, 번호 없는 Johanna, 서울 번호의 Kim. 항목 모양은 ContactLoader 와 같은 규칙으로 만든다.
    nonisolated static func index() -> ContactIndex {
        func entry(id: String, name: String, phone: String?) -> ContactEntry {
            var payload = [ContactPayload.contactID: id, ContactPayload.name: name]
            var itemID = "contact:\(id)"
            var phoneKeys: [String] = []
            if let phone, let dial = PhoneNumber.dialString(phone) {
                payload[ContactPayload.phone] = phone
                payload[ContactPayload.dial] = dial
                itemID += ":\(dial)"
                phoneKeys = PhoneNumber.searchKeys(for: phone).map(PhoneNumber.localDigits)
            }
            let item = SearchItem(
                id: itemID, title: name, subtitle: phone ?? "전화번호 없음", kind: .contact,
                matchKeys: [name], payload: payload, kindPriority: 70
            )
            return ContactEntry(item: item, nameKeys: [name], phoneKeys: phoneKeys)
        }
        var index = ContactIndex()
        index.phoneEntries = [
            entry(id: "1", name: "John Appleseed", phone: "010-1234-5678"),
            entry(id: "2", name: "Johanna Nophone", phone: nil),
            entry(id: "3", name: "Kim Minsu", phone: "02-555-0199"),
        ]
        return index
    }

    private func make(_ access: FakeAccess, counter: LoadCounter = LoadCounter()) -> ContactsProvider {
        let index = Self.index()
        return ContactsProvider(
            settings: TestSupport.makeSettings(),
            integrations: makeIntegrationSettings(),
            loadIndex: { _ in
                counter.record()
                return index
            },
            accessGranted: { access.granted },
            accessUndetermined: { access.undetermined },
            requestAccess: { await access.request() }
        )
    }

    /// 권한이 있고 색인을 다 읽은 프로바이더
    private func makeLoaded() async -> ContactsProvider {
        let provider = make(FakeAccess(granted: true))
        await provider.warmUp()
        return provider
    }

    private func search(_ provider: ContactsProvider, _ raw: String) async -> [SearchItem] {
        await provider.search(QueryParser.parse(raw, keywords: provider.keywords), limit: 20)
    }

    /// 비동기 조건이 참이 될 때까지 기다린다. 시간을 넘기면 실패로 기록한다.
    private func waitUntil(_ description: String, _ condition: () async -> Bool) async {
        let deadline = ContinuousClock.now + Self.timeout
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                Issue.record("\(description) 을(를) 기다리다 시간 초과")
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - 권한 (N-05)

    @Test func deniedAccessReturnsNothingAndNeverReadsContacts() async {
        let access = FakeAccess(granted: false)
        let counter = LoadCounter()
        let provider = make(access, counter: counter)

        // warmUp 이 색인을 읽었다면 이 await 가 읽기가 끝날 때까지 기다렸다
        await provider.warmUp()
        #expect(counter.count == 0, "권한이 없으면 미리 읽지 않는다")
        for raw in ["jo", "John", "010", "call jo", "sms 010"] {
            #expect(await search(provider, raw).isEmpty, "\(raw)")
        }
        // 거부 상태에서는 그 자리에서 '묻지 않음' 으로 정해진다. 혹시 요청 작업을 만들었다면 한 차례 양보하는 사이 먼저 돈다.
        await Task.yield()
        #expect(access.requests == 0, "이미 거부된 권한은 다시 묻지 않는다")
        #expect(counter.count == 0)
    }

    @Test func undeterminedAccessAsksOnceAndShowsNothingWhenDenied() async {
        let access = FakeAccess(granted: false, undetermined: true)
        let counter = LoadCounter()
        let provider = make(access, counter: counter)

        #expect(await search(provider, "jo").isEmpty, "묻는 동안에는 결과가 없다")
        #expect(await search(provider, "joh").isEmpty)
        // 두 검색은 기다림 없이 끝났다: 두 번째 검색도 요청 작업을 만들었다면 첫 요청 바로 뒤에 줄을 서 있어 함께 돈다
        await TestSupport.waitUntil(timeout: Self.timeout, "권한 요청") { access.requests >= 1 }
        #expect(access.requests == 1, "한 실행에서 대화상자는 한 번만")
        #expect(await search(provider, "jo").isEmpty, "거부되면 계속 결과가 없다")
        #expect(access.requests == 1)
        #expect(counter.count == 0, "거부되면 연락처를 읽지 않는다")
    }

    @Test func grantingAccessLoadsContactsForTheNextQuery() async {
        let access = FakeAccess(granted: false, undetermined: true)
        access.answer = true
        let counter = LoadCounter()
        let provider = make(access, counter: counter)

        #expect(await search(provider, "jo").isEmpty, "묻는 동안에는 결과가 없다")
        // 허용되면 (연락처 데몬이 새 권한을 반영할 짧은 대기 뒤) 프로바이더가 스스로 색인을 읽는다. 그 전에는 검색으로 읽기를 부추기지 않는다.
        await TestSupport.waitUntil(timeout: Self.timeout, "허용 뒤 색인 읽기") { counter.count >= 1 }
        await waitUntil("허용 뒤 검색 결과") {
            let rows = await search(provider, "jo")
            return !rows.isEmpty
        }
        #expect(Set(await search(provider, "jo").map(\.id)) == [Self.john, Self.johanna])
        #expect(access.requests == 1)
        #expect(counter.count == 1, "다음 입력은 색인을 다시 읽지 않는다")
    }

    // MARK: - 검색 규칙

    @Test func namesNeedWordStartOrBetter() async {
        let provider = await makeLoaded()
        #expect(Set(await search(provider, "jo").map(\.id)) == [Self.john, Self.johanna], "이름 앞부분")
        #expect(await search(provider, "apple").map(\.id) == [Self.john], "둘째 낱말의 시작")
        #expect(await search(provider, "ja").map(\.id) == [Self.john], "낱말 첫 글자들 (John Appleseed). Johanna 의 a 는 낱말 가운데라 아니다")
        #expect(await search(provider, "seed").isEmpty, "낱말 가운데부터 맞는 이름은 받지 않는다")
        #expect(await search(provider, "jhn").isEmpty, "띄엄띄엄 맞는(fuzzy) 이름은 소음이라 받지 않는다")
    }

    @Test func numericQueriesNeedThreeDigits() async {
        let provider = await makeLoaded()
        #expect(await search(provider, "12").isEmpty, "두 자리는 번호로 찾지 않는다 (John 의 번호에 12 가 있어도)")
        #expect(await search(provider, "010").map(\.id) == [Self.john])
        #expect(await search(provider, "555").map(\.id) == [Self.kim])
        #expect(await search(provider, "010-1234").map(\.id) == [Self.john], "하이픈을 넣어 쳐도")
        #expect(await search(provider, "+82 10 1234").map(\.id) == [Self.john], "국제 표기도 국내 번호로 바꿔 찾는다")
        #expect(await search(provider, "999").isEmpty)
    }

    @Test func callAndSmsKeepOnlyDialableEntriesAndSetTheDefaultAction() async throws {
        let provider = await makeLoaded()
        let registry = ActionRegistry.makeDefault()

        let call = await search(provider, "call jo")
        #expect(call.map(\.id) == [Self.john], "번호가 없는 Johanna 는 빠진다")
        #expect(call.allSatisfy { $0.payload[ActionRegistry.defaultActionPayloadKey] == "call" })
        let callRow = try #require(call.first)
        #expect(registry.defaultAction(for: callRow)?.id == CallAction().id)

        let sms = await search(provider, "sms jo")
        #expect(sms.map(\.id) == [Self.john])
        #expect(sms.allSatisfy { $0.payload[ActionRegistry.defaultActionPayloadKey] == "sms" })
        let smsRow = try #require(sms.first)
        #expect(registry.defaultAction(for: smsRow)?.id == SendMessageAction().id)

        // 키워드 뒤에서도 번호는 3자리부터
        #expect(await search(provider, "call 555").map(\.id) == [Self.kim])
        #expect(await search(provider, "call 55").isEmpty)

        // 기본 검색은 번호 없는 연락처도 보이고, 결과 줄 ↩ 설정이 기본(카드)이면 기본 액션을 정하지 않는다
        let plain = await search(provider, "jo")
        #expect(plain.contains { $0.id == Self.johanna })
        #expect(plain.allSatisfy { $0.payload[ActionRegistry.defaultActionPayloadKey] == nil })
    }

    // MARK: - 전화 액션 (실행하지 않고 이름표만)

    @Test func phoneActionsIdentity() {
        let call = CallAction()
        let sms = SendMessageAction()
        let copy = CopyPhoneNumberAction()
        #expect([call.id, sms.id, copy.id] == ["call", "sms", "copyNumber"])
        #expect([call.title, sms.title, copy.title] == ["전화 걸기", "문자 보내기", "번호 복사"])
        #expect(call.shortcutHint == nil)
        #expect(sms.shortcutHint == "⌘↩")
        #expect(copy.shortcutHint == "⌥↩")
        // `call`/`sms` 키워드가 그대로 ↩ 의 액션 ID 가 된다
        #expect(ContactsProvider.phoneKeywords == [call.id, sms.id])

        let entries = Self.index().phoneEntries
        let dialable = entries[0].item
        let noPhone = entries[1].item
        #expect(call.canHandle(dialable) && sms.canHandle(dialable) && copy.canHandle(dialable))
        #expect(!call.canHandle(noPhone) && !sms.canHandle(noPhone) && !copy.canHandle(noPhone))
        #expect(copy.holdHint(for: dialable) == "010-1234-5678", "누르고 있으면 복사할 하이픈 표기를 보인다")
        var notContact = dialable
        notContact.kind = .file
        #expect(!call.canHandle(notContact), "연락처 항목에만")
    }
}
