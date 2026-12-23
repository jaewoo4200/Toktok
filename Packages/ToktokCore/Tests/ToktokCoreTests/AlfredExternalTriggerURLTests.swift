import Foundation
import Testing
@testable import ToktokCore

@Suite("AlfredExternalTriggerURL")
struct AlfredExternalTriggerURLTests {
    struct Valid: Sendable, CustomTestStringConvertible {
        let url: String
        let expected: AlfredExternalTriggerURL
        var testDescription: String { url }
    }

    private static func trigger(bundle bundleID: String = "com.example.wf", id triggerID: String = "eat", argument: String? = nil, variables: [String: String] = [:]) -> AlfredExternalTriggerURL {
        AlfredExternalTriggerURL(bundleID: bundleID, triggerID: triggerID, argument: argument, variables: variables)
    }

    static let valid: [Valid] = [
        // 도움말 예시 그대로 (스킴만 둘)
        Valid(url: "alfred://runtrigger/com.alfredapp.andrew.bananas/eat/?argument=test", expected: trigger(bundle: "com.alfredapp.andrew.bananas", argument: "test")),
        Valid(url: "toktok://runtrigger/com.alfredapp.andrew.bananas/eat/?argument=test", expected: trigger(bundle: "com.alfredapp.andrew.bananas", argument: "test")),
        // 끝 슬래시는 있어도 없어도
        Valid(url: "toktok://runtrigger/com.example.wf/eat?argument=a", expected: trigger(argument: "a")),
        // 인자 없음 / 빈 인자
        Valid(url: "toktok://runtrigger/com.example.wf/eat/", expected: trigger()),
        Valid(url: "toktok://runtrigger/com.example.wf/eat", expected: trigger()),
        Valid(url: "toktok://runtrigger/com.example.wf/eat/?argument=", expected: trigger(argument: "")),
        Valid(url: "toktok://runtrigger/com.example.wf/eat/?argument", expected: trigger(argument: "")),
        // 퍼센트 디코딩: 한글·공백·+·&. 그냥 + 는 공백이 아니다 (RFC 3986)
        Valid(url: "toktok://runtrigger/com.example.wf/eat/?argument=%ED%95%9C%EA%B8%80%20a%2Bb%26c", expected: trigger(argument: "한글 a+b&c")),
        Valid(url: "toktok://runtrigger/com.example.wf/eat/?argument=a+b", expected: trigger(argument: "a+b")),
        Valid(url: "toktok://runtrigger/com.example.wf/eat/?argument=line1%0Aline2", expected: trigger(argument: "line1\nline2")),
        // 트리거 ID 는 공백·한글을 퍼센트 인코딩해 넣을 수 있다
        Valid(url: "toktok://runtrigger/com.example.wf/my%20trigger/", expected: trigger(id: "my trigger")),
        Valid(url: "toktok://runtrigger/com.example.wf/%EB%A8%B9%EA%B8%B0/", expected: trigger(id: "먹기")),
        Valid(url: "toktok://runtrigger/com.example-wf_2/eat/", expected: trigger(bundle: "com.example-wf_2")),
        // 스킴·호스트는 대소문자 무시, ID 는 그대로
        Valid(url: "TokTok://RunTrigger/Com.Example.WF/Eat/", expected: trigger(bundle: "Com.Example.WF", id: "Eat")),
        // 변수 [가정]: var:이름=값. 그 밖의 질의 항목은 무시, 같은 이름은 처음 것
        Valid(
            url: "toktok://runtrigger/com.example.wf/eat/?argument=x&var:lang=ko&var%3Amode=fast%20mode&var:empty=&utm=1&var:lang=en",
            expected: trigger(argument: "x", variables: ["lang": "ko", "mode": "fast mode", "empty": ""])
        ),
        // 인자가 둘이면 처음 것
        Valid(url: "toktok://runtrigger/com.example.wf/eat/?argument=first&argument=second", expected: trigger(argument: "first")),
        // 조각(#)은 무시
        Valid(url: "toktok://runtrigger/com.example.wf/eat/?argument=a#frag", expected: trigger(argument: "a")),
    ]

    @Test(arguments: valid)
    func parsesValidURL(_ example: Valid) throws {
        let url = try #require(URL(string: example.url))
        #expect(AlfredExternalTriggerURL(url: url) == example.expected)
        #expect(AlfredExternalTriggerURL(string: example.url) == example.expected)
    }

    static let invalid: [String] = [
        // 다른 스킴·호스트, 호스트 없음
        "https://runtrigger/com.example.wf/eat/",
        "file:///runtrigger/com.example.wf/eat/",
        "toktok://search/com.example.wf/eat/",
        "toktok:runtrigger/com.example.wf/eat/",
        "toktok:///com.example.wf/eat/",
        // 빠진 부분
        "toktok://runtrigger",
        "toktok://runtrigger/",
        "toktok://runtrigger/com.example.wf",
        "toktok://runtrigger/com.example.wf/",
        "toktok://runtrigger/com.example.wf//",
        "toktok://runtrigger//eat/",
        "toktok://runtrigger/com.example.wf/%20/",
        // 남는 부분
        "toktok://runtrigger/com.example.wf/eat/extra/",
        "toktok://runtrigger/com.example.wf/eat//",
        "toktok://runtrigger//com.example.wf/eat/",
        // 경로 이동 같은 잡것
        "toktok://runtrigger/com.example.wf/../",
        "toktok://runtrigger/com.example.wf/./",
        "toktok://runtrigger/../eat/",
        "toktok://runtrigger/com.example.wf/a%2Fb/",
        "toktok://runtrigger/com.example.wf/a%5Cb/",
        "toktok://runtrigger/com.example.wf/a%00b/",
        "toktok://runtrigger/com.example.wf/a%0Ab/",
        "toktok://runtrigger/com%2Fexample/eat/",
        "toktok://runtrigger/com..example/eat/",
        "toktok://runtrigger/.com.example/eat/",
        "toktok://runtrigger/com.example./eat/",
        "toktok://runtrigger/com%20example/eat/",
        "toktok://runtrigger/%ED%95%9C%EA%B8%80/eat/",
        // 사용자·포트가 붙은 주소
        "toktok://user@runtrigger/com.example.wf/eat/",
        "toktok://runtrigger:80/com.example.wf/eat/",
        // 변수 이름이 비었거나 이상함
        "toktok://runtrigger/com.example.wf/eat/?var:=v",
        "toktok://runtrigger/com.example.wf/eat/?var:bad-name=v",
        "toktok://runtrigger/com.example.wf/eat/?var:%ED%95%9C=v",
    ]

    @Test(arguments: invalid)
    func rejectsInvalidURL(_ string: String) {
        #expect(AlfredExternalTriggerURL(string: string) == nil)
        if let url = URL(string: string) {
            #expect(AlfredExternalTriggerURL(url: url) == nil)
        }
    }

    @Test func overlongIdentifiersAreRejected() {
        let long = String(repeating: "a", count: AlfredExternalTriggerURL.maxIdentifierLength + 1)
        let fits = String(repeating: "a", count: AlfredExternalTriggerURL.maxIdentifierLength)
        #expect(AlfredExternalTriggerURL(string: "toktok://runtrigger/\(long)/eat/") == nil)
        #expect(AlfredExternalTriggerURL(string: "toktok://runtrigger/com.example.wf/\(long)/") == nil)
        #expect(AlfredExternalTriggerURL(string: "toktok://runtrigger/\(fits)/\(fits)/")?.triggerID == fits)
    }

    @Test func constants() {
        #expect(AlfredExternalTriggerURL.acceptedSchemes == ["toktok", "alfred"])
        #expect(AlfredExternalTriggerURL.host == "runtrigger")
    }
}
