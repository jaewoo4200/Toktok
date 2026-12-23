import Foundation
import Testing
@testable import ToktokCore

/// 객체 `config` 원문 보존과 실행별 덮어쓰기 뒤 다시 읽기 (workflows-18)
@Suite("AlfredRawConfig")
struct AlfredRawConfigTests {
    private let openURL: [String: Any] = [
        "uid": "URL", "type": "alfred.workflow.action.openurl", "version": 1,
        "config": ["browser": "", "spaces": "", "url": "https://example.com/?q={query}", "utf8": true, "skipqueryencode": false],
    ]

    @Test func parserKeepsRawConfig() {
        let object = AlfredWorkflowParser.parse(dictionary: ["objects": [openURL]]).objects[0]
        #expect(object.rawConfig == [
            "browser": .string(""), "spaces": .string(""), "url": .string("https://example.com/?q={query}"),
            "utf8": .bool(true), "skipqueryencode": .bool(false),
        ])
        #expect(object.config == .openURL(AlfredOpenURLAction(url: "https://example.com/?q={query}")))
    }

    @Test func rawConfigIsEmptyWithoutConfigAndKeepsUnknownTypes() {
        let workflow = AlfredWorkflowParser.parse(dictionary: ["objects": [
            ["uid": "J", "type": "alfred.workflow.utility.junction"],
            ["uid": "F", "type": "alfred.workflow.action.foo", "config": ["n": 3, "list": ["a", 1], "nested": ["k": false]]],
        ]])
        #expect(workflow.objects[0].rawConfig.isEmpty)
        #expect(workflow.objects[1].config == .unsupported("alfred.workflow.action.foo"))
        #expect(workflow.objects[1].rawConfig == [
            "n": .number(3), "list": .array([.string("a"), .number(1)]), "nested": .dictionary(["k": .bool(false)]),
        ])
        #expect(AlfredObject(uid: "x", type: "t", config: .junction).rawConfig.isEmpty, "기본값은 빈 사전")
    }

    @Test func publicParseConfigMatchesObjectParsing() {
        let raw: [String: Any] = ["keyword": "gh||github", "withspace": false, "argumenttype": 1, "text": "GitHub"]
        #expect(AlfredWorkflowParser.parseConfig(type: "alfred.workflow.input.keyword", raw: raw)
            == .keyword(AlfredKeywordInput(keyword: "gh||github", withSpace: false, argument: .optional, title: "GitHub")))
        #expect(AlfredWorkflowParser.parseConfig(type: "alfred.workflow.utility.transform", raw: ["type": 2]) == .transform(AlfredTransformUtility(type: 2)))
        #expect(AlfredWorkflowParser.parseConfig(type: "nope", raw: [:]) == .unsupported("nope"))
    }

    @Test func overridesMergeIntoRawConfigAndReparse() {
        let object = AlfredWorkflowParser.parse(dictionary: ["objects": [openURL]]).objects[0]
        // JSON Configuration 의 {"config": {"url": "{query}", "browser": "org.mozilla.firefox"}}
        let overridden = object.applyingConfigOverrides(["url": .string("{query}"), "browser": .string("org.mozilla.firefox")])
        #expect(overridden.config == .openURL(AlfredOpenURLAction(url: "{query}", browser: "org.mozilla.firefox")))
        #expect(overridden.rawConfig["url"] == .string("{query}"))
        #expect(overridden.rawConfig["utf8"] == .bool(true), "덮어쓰지 않은 키는 그대로")
        #expect(overridden.uid == "URL")
        #expect(overridden.type == "alfred.workflow.action.openurl")
        #expect(overridden.version == 1)
        // 원래 객체는 바뀌지 않는다
        #expect(object.config == .openURL(AlfredOpenURLAction(url: "https://example.com/?q={query}")))
        #expect(object.rawConfig["browser"] == .string(""))
    }

    @Test func overridesCoerceLooseValues() {
        // JSON 에서 오는 값은 문자열 "{var:paste}" 를 치환한 "1" 처럼 문자열이기도 하다: Reader 가 느슨하게 읽는다
        let clipboard = AlfredWorkflowParser.parse(dictionary: ["objects": [
            ["uid": "CB", "type": "alfred.workflow.output.clipboard", "config": ["clipboardtext": "{query}", "autopaste": false]],
        ]]).objects[0]
        #expect(clipboard.applyingConfigOverrides(["autopaste": .string("1")]).config == .clipboard(AlfredClipboardOutput(autoPastes: true)))
        #expect(clipboard.applyingConfigOverrides(["autopaste": .bool(true)]).config == .clipboard(AlfredClipboardOutput(autoPastes: true)))
        // 파일 필터 scopes 배열 덮어쓰기 (alfredapp dynamic-file-search 의 쓰임)
        let fileFilter = AlfredWorkflowParser.parse(dictionary: ["objects": [
            ["uid": "FF", "type": "alfred.workflow.input.filefilter", "config": ["keyword": "f", "scopes": ["~/Documents"]]],
        ]]).objects[0]
        guard case .fileFilter(let input) = fileFilter.applyingConfigOverrides(["scopes": .array([.string("~/Desktop")])]).config else {
            Issue.record("파일 필터가 아니다")
            return
        }
        #expect(input.scopes == ["~/Desktop"])
        #expect(input.keyword == "f")
    }

    @Test func emptyOverridesReturnSameObject() {
        let object = AlfredWorkflowParser.parse(dictionary: ["objects": [openURL]]).objects[0]
        #expect(object.applyingConfigOverrides([:]) == object)
    }
}
