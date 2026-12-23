import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// ActionRegistry: → 액션 목록의 순서(↩ 기본 액션 먼저, 큰 글자 맨 끝)와 기본 액션 규칙. 여섯 기능이 각자 등록한 액션이 섞여도 첫 줄이 ↩ 와 같아야 한다.
@Suite("ActionRegistry")
@MainActor
struct ActionRegistryTests {
    private let registry = ActionRegistry.makeDefault()

    @Test func actionListStartsWithDefaultActionAndEndsWithLargeType() {
        // 북마크: payload 에 url 과 browser 가 있어 범용 OpenURLAction(먼저 등록)도 처리할 수 있지만 ↩ 는 OpenBookmarkAction 이다
        let bookmark = SearchItem(
            id: "bookmark:1",
            title: "Apple",
            kind: .other,
            payload: ["url": "https://www.apple.com", BookmarkPayload.browser: "org.mozilla.firefox", ActionRegistry.defaultActionPayloadKey: OpenBookmarkAction.actionID]
        )
        let ids = registry.actions(for: bookmark).map(\.id)
        #expect(registry.defaultAction(for: bookmark)?.id == OpenBookmarkAction.actionID)
        #expect(ids.first == OpenBookmarkAction.actionID)
        #expect(ids.contains("openURL"))
        #expect(ids.last == LargeTypeAction.actionID)
        #expect(ids.filter { $0 == LargeTypeAction.actionID }.count == 1)
    }

    @Test func fileActionListKeepsRegistrationOrderAfterDefault() {
        let file = TestSupport.fileItem("보고서.txt")
        let ids = registry.actions(for: file).map(\.id)
        #expect(ids == ["open", "reveal", "copyPath", "terminal", "trash", LargeTypeAction.actionID])
    }

    /// 연락처: ↩ 는 카드, ⌘↩ 문자·⌥↩ 번호 복사는 그대로, `call 이름` 항목은 payload 로 전화가 ↩
    @Test func contactListStartsWithCardAndKeepsCallSmsCopy() {
        let contact = SearchItem(
            id: "contact:1:01012345678", title: "홍길동", kind: .contact,
            payload: [ContactPayload.contactID: "1", ContactPayload.phone: "010-1234-5678", ContactPayload.dial: "01012345678"],
            kindPriority: 70
        )
        #expect(registry.defaultAction(for: contact)?.id == ShowContactCardAction.actionID)
        // iMessage 보내기(IntegrationActions)는 연락처 앱에서 보기 뒤에 붙는다
        #expect(registry.actions(for: contact).map(\.id) == [
            ShowContactCardAction.actionID, "call", "sms", "copyNumber", ShowInContactsAction.actionID, IMessageAction.actionID, LargeTypeAction.actionID,
        ])
        #expect(registry.triggeredAction(for: contact, trigger: .command_)?.id == "sms")
        #expect(registry.triggeredAction(for: contact, trigger: .option_)?.id == "copyNumber")

        var dialed = contact
        dialed.payload[ActionRegistry.defaultActionPayloadKey] = "call"
        #expect(registry.defaultAction(for: dialed)?.id == "call")
        #expect(registry.actions(for: dialed).map(\.id).first == "call")

        // 번호 없는 연락처도 카드가 ↩
        let noPhone = SearchItem(id: "contact:2", title: "홍길순", kind: .contact, payload: [ContactPayload.contactID: "2"], kindPriority: 70)
        #expect(registry.defaultAction(for: noPhone)?.id == ShowContactCardAction.actionID)
        #expect(registry.actions(for: noPhone).map(\.id) == [ShowContactCardAction.actionID, ShowInContactsAction.actionID, LargeTypeAction.actionID])
    }

    @Test func itemWithOnlyLargeTypeHasNoDefaultAction() {
        let calculation = SearchItem(id: "calc:1", title: "2", kind: .calculation)
        #expect(registry.defaultAction(for: calculation) == nil)
        #expect(registry.actions(for: calculation).map(\.id) == [LargeTypeAction.actionID])
    }

    @Test func defaultActionFollowsPayloadThenPlainTriggerThenFirstApplicable() {
        let file = TestSupport.fileItem("a.txt")
        #expect(registry.defaultAction(for: file)?.id == "open", "plain 트리거")
        var copyFirst = file
        copyFirst.payload[ActionRegistry.defaultActionPayloadKey] = "copyPath"
        #expect(registry.defaultAction(for: copyFirst)?.id == "copyPath", "payload 가 우선")
        #expect(registry.actions(for: copyFirst).map(\.id).first == "copyPath")
    }
}
