import Foundation
import Testing
@testable import ToktokCore

/// 앱이 따로 실행하는 객체(Contact Action 트리거)는 설정 창의 '미지원' 에 세지 않는다 (I 리뷰 29)
@Suite("AlfredWorkflow app-handled types")
struct AlfredAppHandledTypesTests {
    @Test func contactActionTriggerIsNotUnsupported() {
        let workflow = AlfredWorkflowParser.parse(dictionary: ["objects": [
            ["uid": "c", "type": "alfred.workflow.trigger.contact", "config": [:] as [String: Any]],
            ["uid": "x", "type": "alfred.workflow.action.toktok-tests-unknown", "config": [:] as [String: Any]],
        ]])
        #expect(workflow.unsupportedObjectTypes == ["alfred.workflow.action.toktok-tests-unknown"])
        if case .unsupported = workflow.objects[0].config {} else { Issue.record("파서는 여전히 모르는 타입으로 남긴다 (연결은 앱이 따른다)") }
    }
}
