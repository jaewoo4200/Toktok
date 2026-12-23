import Foundation
import Testing
@testable import ToktokCore

/// 여러 키워드 (`first||second`, Alfred 5.1 의 "Advanced Keywords") — workflows-16
@Suite("AlfredKeywordList")
struct AlfredKeywordListTests {
    @Test(arguments: [
        ("gh", ["gh"]),
        ("first||second||third", ["first", "second", "third"]),
        (" a || b ", ["a", "b"]),
        ("a||||b", ["a", "b"]),
        ("||a||", ["a"]),
        ("a||a||b", ["a", "b"]),
        ("", []),
        ("   ", []),
        ("||", []),
        ("a|b", ["a|b"]),
        ("a|||b", ["a", "|b"]),
        ("검색||찾기", ["검색", "찾기"]),
    ])
    func splitsOnDoublePipe(raw: String, expected: [String]) {
        #expect(AlfredKeywordList.split(raw) == expected)
    }

    @Test func keywordBindingsGiveOneBindingPerKeyword() {
        let workflow = AlfredWorkflowParser.parse(dictionary: [
            "objects": [
                ["uid": "A", "type": "alfred.workflow.input.keyword", "config": ["keyword": "gh||github|| hub "]],
                ["uid": "B", "type": "alfred.workflow.input.scriptfilter", "config": ["keyword": "s"]],
                ["uid": "C", "type": "alfred.workflow.input.listfilter", "config": ["keyword": "||"]],
                ["uid": "D", "type": "alfred.workflow.input.filefilter", "config": ["keyword": "f||f"]],
            ],
        ])
        #expect(workflow.keywordBindings == [
            AlfredKeywordBinding(keyword: "gh", objectUID: "A"),
            AlfredKeywordBinding(keyword: "github", objectUID: "A"),
            AlfredKeywordBinding(keyword: "hub", objectUID: "A"),
            AlfredKeywordBinding(keyword: "s", objectUID: "B"),
            AlfredKeywordBinding(keyword: "f", objectUID: "D"),
        ])
    }
}
