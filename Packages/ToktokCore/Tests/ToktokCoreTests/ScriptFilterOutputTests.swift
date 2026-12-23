import Foundation
import Testing
@testable import ToktokCore

@Suite("ScriptFilterOutput JSON")
struct ScriptFilterOutputJSONTests {
    private let fullJSON = #"""
    {
      "rerun": 1.5,
      "variables": {"session": "abc", "n": 3, "flag": true},
      "cache": {"seconds": 60, "loosereload": true},
      "skipknowledge": true,
      "items": [
        {
          "uid": "u1",
          "title": "제목",
          "subtitle": "부제",
          "arg": "~/Desktop/report.pdf",
          "icon": {"type": "fileicon", "path": "~/Desktop"},
          "valid": true,
          "match": "report pdf",
          "autocomplete": "report",
          "type": "file",
          "mods": {
            "cmd": {"valid": false, "arg": ["c1", "c2"], "subtitle": "⌘ 부제", "icon": {"path": "cmd.png"}, "variables": {"m": "cmd"}},
            "alt+shift": {"subtitle": "⌥⇧ 부제"}
          },
          "text": {"copy": "복사할 글", "largetype": "크게"},
          "quicklookurl": "https://example.com/preview",
          "variables": {"k": "v"}
        }
      ]
    }
    """#

    private var fullItem: ScriptFilterItem {
        ScriptFilterItem(
            uid: "u1",
            title: "제목",
            subtitle: "부제",
            arg: ["~/Desktop/report.pdf"],
            icon: ScriptFilterIcon(kind: .fileIcon, path: "~/Desktop"),
            valid: true,
            match: "report pdf",
            autocomplete: "report",
            type: "file",
            mods: [
                "cmd": ScriptFilterMod(valid: false, arg: ["c1", "c2"], subtitle: "⌘ 부제", icon: ScriptFilterIcon(kind: .image, path: "cmd.png"), variables: ["m": "cmd"]),
                "alt+shift": ScriptFilterMod(subtitle: "⌥⇧ 부제"),
            ],
            copyText: "복사할 글",
            largeTypeText: "크게",
            quickLookURL: "https://example.com/preview",
            variables: ["k": "v"]
        )
    }

    @Test func parsesEveryItemField() throws {
        let output = try ScriptFilterOutputParser.parse(fullJSON)
        #expect(output.items == [fullItem])
        let item = try #require(output.items.first)
        #expect(item.isFile)
        #expect(item.argString == "~/Desktop/report.pdf")
    }

    @Test func parsesTopLevelFields() throws {
        let output = try ScriptFilterOutputParser.parse(fullJSON)
        #expect(output.rerun == 1.5)
        // 숫자·불리언 변수도 문자열로
        #expect(output.variables == ["session": "abc", "n": "3", "flag": "1"])
        #expect(output.cacheSeconds == 60)
        #expect(output.loosereload)
        #expect(output.skipsKnowledge)
    }

    @Test func looseReloadDefaultsToFalseAndAcceptsStrings() throws {
        let plain = try ScriptFilterOutputParser.parse(#"{"cache": {"seconds": 30}, "items": []}"#)
        #expect(plain.cacheSeconds == 30)
        #expect(!plain.loosereload)
        let string = try ScriptFilterOutputParser.parse(#"{"cache": {"seconds": "30", "loosereload": "true"}, "items": []}"#)
        #expect(string.cacheSeconds == 30)
        #expect(string.loosereload)
    }

    @Test func parsesFromData() throws {
        let output = try ScriptFilterOutputParser.parse(Data(fullJSON.utf8))
        #expect(output.items == [fullItem])
    }

    @Test func topLevelDefaults() throws {
        let output = try ScriptFilterOutputParser.parse(#"{"items": []}"#)
        #expect(output == ScriptFilterOutput())
        #expect(output.rerun == nil)
        #expect(output.cacheSeconds == nil)
        #expect(output.skipsKnowledge == false)
        #expect(output.variables.isEmpty)
    }

    @Test func minimalItemUsesDefaults() throws {
        let output = try ScriptFilterOutputParser.parse(#"{"items": [{"title": "A"}, {}]}"#)
        #expect(output.items == [ScriptFilterItem(title: "A"), ScriptFilterItem(title: "")])
        let item = try #require(output.items.first)
        #expect(item.valid)
        #expect(item.type == "default")
        #expect(item.arg == nil)
        #expect(item.argString == "")
        #expect(item.isFile == false)
    }

    @Test func argAsStringArrayOrNumber() throws {
        let output = try ScriptFilterOutputParser.parse(#"""
        {"items": [
          {"title": "s", "arg": "one"},
          {"title": "a", "arg": ["x", "y z", 3]},
          {"title": "n", "arg": 42},
          {"title": "e", "arg": []}
        ]}
        """#)
        #expect(output.items.map(\.arg) == [["one"], ["x", "y z", "3"], ["42"], []])
        // 배열 인자는 탭으로 잇는다
        #expect(output.items[1].argString == "x\ty z\t3")
    }

    @Test func validDefaultsToTrueAndAcceptsStrings() throws {
        let output = try ScriptFilterOutputParser.parse(#"""
        {"items": [
          {"title": "missing"},
          {"title": "bool false", "valid": false},
          {"title": "string false", "valid": "false"},
          {"title": "string no", "valid": "no"},
          {"title": "zero", "valid": 0},
          {"title": "string yes", "valid": "yes"},
          {"title": "garbage", "valid": "maybe"}
        ]}
        """#)
        #expect(output.items.map(\.valid) == [true, false, false, false, false, true, true])
    }

    @Test func iconKinds() throws {
        let output = try ScriptFilterOutputParser.parse(#"""
        {"items": [
          {"title": "image", "icon": {"path": "icon.png"}},
          {"title": "fileicon", "icon": {"type": "fileicon", "path": "/Applications/Safari.app"}},
          {"title": "filetype", "icon": {"type": "filetype", "path": "public.jpeg"}},
          {"title": "unknown type", "icon": {"type": "weird", "path": "x.png"}},
          {"title": "empty path", "icon": {"path": ""}},
          {"title": "not a dict", "icon": "icon.png"}
        ]}
        """#)
        #expect(output.items.map(\.icon) == [
            ScriptFilterIcon(kind: .image, path: "icon.png"),
            ScriptFilterIcon(kind: .fileIcon, path: "/Applications/Safari.app"),
            ScriptFilterIcon(kind: .fileType, path: "public.jpeg"),
            ScriptFilterIcon(kind: .image, path: "x.png"),
            nil,
            nil,
        ])
    }

    @Test func modKeysAreNormalised() throws {
        let output = try ScriptFilterOutputParser.parse(#"""
        {"items": [{"title": "m", "mods": {
          "shift+alt": {"subtitle": "alt shift"},
          "alt+cmd": {"subtitle": "cmd alt"},
          "ctrl": {"subtitle": "ctrl"},
          "hyper": {"subtitle": "unknown"},
          "fn": "not a dict"
        }}]}
        """#)
        let mods = try #require(output.items.first?.mods)
        #expect(Set(mods.keys) == ["alt+shift", "cmd+alt", "ctrl", "hyper"])
        #expect(mods["alt+shift"]?.subtitle == "alt shift")
        #expect(mods["cmd+alt"]?.subtitle == "cmd alt")
        // 모르는 이름은 원문 키 그대로
        #expect(mods["hyper"]?.subtitle == "unknown")
        // variables 키가 없으면 nil (항목 변수를 그대로 쓴다는 뜻)
        #expect(mods["ctrl"]?.variables == nil)
    }

    @Test func applyingModifierReturnsModifiedCopy() throws {
        let item = fullItem
        let command = item.applying(.command)
        #expect(command.valid == false)
        #expect(command.arg == ["c1", "c2"])
        #expect(command.subtitle == "⌘ 부제")
        #expect(command.icon == ScriptFilterIcon(kind: .image, path: "cmd.png"))
        #expect(command.variables == ["m": "cmd"])
        // 바꾸지 않는 값은 그대로
        #expect(command.title == item.title)
        #expect(command.uid == item.uid)
        #expect(command.copyText == item.copyText)
        // 원본은 그대로 (값 타입)
        #expect(item.subtitle == "부제")
        #expect(item.valid)

        let altShift = item.applying([.option, .shift])
        #expect(altShift.subtitle == "⌥⇧ 부제")
        #expect(altShift.arg == item.arg)
        #expect(altShift.valid == item.valid)
        #expect(altShift.icon == item.icon)
        #expect(altShift.variables == item.variables)
    }

    @Test func applyingWithoutMatchingModReturnsSelf() {
        let item = fullItem
        #expect(item.applying([]) == item)
        #expect(item.applying(.control) == item)
        #expect(item.applying([.command, .option]) == item)
        #expect(ScriptFilterItem(title: "plain").applying(.command) == ScriptFilterItem(title: "plain"))
    }

    @Test func modWithEmptyVariablesReplacesItemVariables() throws {
        let output = try ScriptFilterOutputParser.parse(#"{"items": [{"title": "t", "variables": {"a": "1"}, "mods": {"cmd": {"variables": {}}}}]}"#)
        let item = try #require(output.items.first)
        #expect(item.mods["cmd"]?.variables == [:])
        // 병합이 아니라 교체
        #expect(item.applying(.command).variables == [:])
    }

    @Test func numbersAreReadAsStrings() throws {
        let output = try ScriptFilterOutputParser.parse(#"{"rerun": "0.5", "items": [{"uid": 7, "title": 12, "subtitle": 3.5}]}"#)
        #expect(output.rerun == 0.5)
        let item = try #require(output.items.first)
        #expect(item.uid == "7")
        #expect(item.title == "12")
        #expect(item.subtitle == "3.5")
    }

    @Test func emptyUIDBecomesNil() throws {
        let output = try ScriptFilterOutputParser.parse(#"{"items": [{"title": "a", "uid": ""}, {"title": "b", "uid": "x"}]}"#)
        #expect(output.items.map(\.uid) == [nil, "x"])
    }

    @Test func toleratesLeadingWhitespace() throws {
        let output = try ScriptFilterOutputParser.parse("\n\n  \t{\"items\": [{\"title\": \"A\"}]}\n")
        #expect(output.items.map(\.title) == ["A"])
    }
}

@Suite("ScriptFilterOutput XML")
struct ScriptFilterOutputXMLTests {
    /// 배터리 상태 워크플로가 내는 것과 같은 구조 (내용은 지어낸 것)
    @Test func batteryStyleOutput() throws {
        let xml = #"<?xml version="1.0"?><items><item><title>98% (충전 중)</title><subtitle>남은 시간 0:25</subtitle><icon>charging.png</icon></item><item><title>배터리 상태 91%</title><subtitle>충전 횟수 312회</subtitle><icon>health.png</icon></item><item><title>온도 31.2 °C</title><subtitle>정상</subtitle><icon>temp.png</icon></item></items>"#
        let output = try ScriptFilterOutputParser.parse(xml)
        #expect(output.items.map(\.title) == ["98% (충전 중)", "배터리 상태 91%", "온도 31.2 °C"])
        #expect(output.items.map(\.subtitle) == ["남은 시간 0:25", "충전 횟수 312회", "정상"])
        #expect(output.items.map(\.icon) == [
            ScriptFilterIcon(kind: .image, path: "charging.png"),
            ScriptFilterIcon(kind: .image, path: "health.png"),
            ScriptFilterIcon(kind: .image, path: "temp.png"),
        ])
        #expect(output.items.allSatisfy { $0.valid && $0.arg == nil && $0.uid == nil && $0.type == "default" })
        #expect(output.rerun == nil)
        #expect(output.variables.isEmpty)
    }

    @Test func itemAttributesAndChildElements() throws {
        let xml = #"""
        <?xml version="1.0" encoding="utf-8"?>
        <items>
          <item uid="u1" arg="/tmp/attr.txt" valid="no" autocomplete="auto" type="file">
            <title>Tom &amp; Jerry &lt;3&gt;</title>
            <subtitle>Plain sub</subtitle>
            <subtitle mod="cmd">Cmd sub</subtitle>
            <icon type="fileicon">/Applications/Safari.app</icon>
            <arg>/tmp/element.txt</arg>
            <text type="copy">copy me</text>
            <text type="largetype">LARGE</text>
            <quicklookurl> https://example.com/q </quicklookurl>
            <mod key="alt" subtitle="Alt sub" arg="alt-arg" valid="no"/>
          </item>
        </items>
        """#
        let output = try ScriptFilterOutputParser.parse(xml)
        #expect(output.items == [ScriptFilterItem(
            uid: "u1",
            title: "Tom & Jerry <3>",
            subtitle: "Plain sub",
            // 원소 형태의 arg 가 속성보다 우선
            arg: ["/tmp/element.txt"],
            icon: ScriptFilterIcon(kind: .fileIcon, path: "/Applications/Safari.app"),
            valid: false,
            autocomplete: "auto",
            type: "file",
            mods: [
                "cmd": ScriptFilterMod(subtitle: "Cmd sub"),
                "alt": ScriptFilterMod(valid: false, arg: ["alt-arg"], subtitle: "Alt sub"),
            ],
            copyText: "copy me",
            largeTypeText: "LARGE",
            quickLookURL: "https://example.com/q"
        )])
        let item = try #require(output.items.first)
        #expect(item.isFile)
        #expect(item.applying(.option).subtitle == "Alt sub")
        #expect(item.applying(.option).arg == ["alt-arg"])
        #expect(item.applying(.command).subtitle == "Cmd sub")
        #expect(item.applying(.command).arg == ["/tmp/element.txt"])
    }

    @Test func emptyUIDAttributeBecomesNil() throws {
        let output = try ScriptFilterOutputParser.parse(#"<items><item uid=""><title>a</title></item><item uid="x"><title>b</title></item></items>"#)
        #expect(output.items.map(\.uid) == [nil, "x"])
    }

    @Test func argAttributeWithoutElement() throws {
        let output = try ScriptFilterOutputParser.parse(#"<items><item arg="attr" valid="YES"><title>t</title></item><item valid="1"><title>u</title></item></items>"#)
        #expect(output.items.map(\.arg) == [["attr"], nil])
        #expect(output.items.map(\.valid) == [true, true])
    }

    @Test func modSubtitleAndModElementMerge() throws {
        let xml = #"<items><item><title>t</title><subtitle mod="shift+cmd">from subtitle</subtitle><mod key="cmd+shift" arg="from mod"/></item></items>"#
        let output = try ScriptFilterOutputParser.parse(xml)
        let item = try #require(output.items.first)
        #expect(item.mods == ["cmd+shift": ScriptFilterMod(arg: ["from mod"], subtitle: "from subtitle")])
        #expect(item.subtitle == "")
    }

    @Test func iconTypes() throws {
        let xml = #"<items><item><title>a</title><icon type="filetype">public.folder</icon></item><item><title>b</title><icon>  </icon></item></items>"#
        let output = try ScriptFilterOutputParser.parse(xml)
        #expect(output.items.map(\.icon) == [ScriptFilterIcon(kind: .fileType, path: "public.folder"), nil])
    }

    @Test func outputWrapperWithVariablesAndRerun() throws {
        let xml = #"""
        <?xml version="1.0"?>
        <output>
          <variables>
            <variable name="x">v</variable>
            <variable name="이름">값</variable>
          </variables>
          <rerun>0.5</rerun>
          <items>
            <item uid="1"><title>하나</title></item>
            <item uid="2"><title>둘</title></item>
          </items>
        </output>
        """#
        let output = try ScriptFilterOutputParser.parse(xml)
        #expect(output.variables == ["x": "v", "이름": "값"])
        #expect(output.rerun == 0.5)
        #expect(output.items.map(\.uid) == ["1", "2"])
        #expect(output.items.map(\.title) == ["하나", "둘"])
    }

    @Test func decodesEntitiesAndKoreanText() throws {
        let xml = #"<items><item><title>A &amp; B &lt;C&gt; &quot;D&quot; &#xD55C;&#44544;</title><subtitle>한글 부제 &apos;따옴표&apos;</subtitle></item></items>"#
        let output = try ScriptFilterOutputParser.parse(xml)
        #expect(output.items.first?.title == "A & B <C> \"D\" 한글")
        #expect(output.items.first?.subtitle == "한글 부제 '따옴표'")
    }

    @Test func unknownModOnSubtitleIsIgnored() throws {
        // mod 이름을 모르는 <subtitle> 은 무시한다 (기본 부제를 덮어쓰지 않는다)
        let xml = #"<items><item><title>t</title><subtitle>plain</subtitle><subtitle mod="hyper">hyper sub</subtitle></item></items>"#
        let item = try #require(try ScriptFilterOutputParser.parse(xml).items.first)
        #expect(item.subtitle == "plain")
        #expect(item.mods.isEmpty)
    }

    @Test func toleratesLeadingWhitespaceBeforeXMLDeclaration() throws {
        // XML 선언 앞에 공백이 있으면 XMLParser 는 실패한다. 파서가 먼저 잘라내야 한다.
        let output = try ScriptFilterOutputParser.parse("\n\n   <?xml version=\"1.0\"?><items><item><title>A</title></item></items>\n")
        #expect(output.items.map(\.title) == ["A"])
    }

    @Test func cdataTitleIsRead() throws {
        // 구식 XML 을 손으로 만드는 스크립트는 CDATA 로 특수 문자를 감싸는 경우가 많다.
        // foundCDATA 를 구현하지 않으면 XMLParser 가 foundCharacters 로 넘겨 준다.
        let xml = #"<items><item><title><![CDATA[Tom & Jerry <3>]]></title><subtitle>s</subtitle></item></items>"#
        let output = try ScriptFilterOutputParser.parse(xml)
        #expect(output.items.first?.title == "Tom & Jerry <3>")
        #expect(output.items.first?.subtitle == "s")
    }
}

@Suite("ScriptFilterOutput errors")
struct ScriptFilterOutputErrorTests {
    @Test func emptyOutput() {
        #expect(throws: ScriptFilterParseError.empty) { try ScriptFilterOutputParser.parse("") }
        #expect(throws: ScriptFilterParseError.empty) { try ScriptFilterOutputParser.parse("  \n\t\n") }
    }

    @Test func unrecognizedOutput() {
        #expect(throws: ScriptFilterParseError.unrecognized(preview: "hello")) { try ScriptFilterOutputParser.parse("hello") }
        // JSON 배열은 지원하지 않는다
        let error = #expect(throws: ScriptFilterParseError.self) { try ScriptFilterOutputParser.parse("[1, 2]") }
        guard case .unrecognized? = error else {
            Issue.record("unrecognized 가 아니다: \(String(describing: error))")
            return
        }
        // 미리보기는 80자로 자른다
        let long = String(repeating: "가", count: 200)
        #expect(throws: ScriptFilterParseError.unrecognized(preview: String(repeating: "가", count: 80))) { try ScriptFilterOutputParser.parse(long) }
    }

    @Test func invalidJSON() {
        let error = #expect(throws: ScriptFilterParseError.self) { try ScriptFilterOutputParser.parse("{bad json") }
        guard case .invalidJSON(let reason)? = error else {
            Issue.record("invalidJSON 이 아니다: \(String(describing: error))")
            return
        }
        #expect(!reason.isEmpty)
        #expect(error?.errorDescription?.isEmpty == false)
    }

    @Test func invalidXML() {
        let error = #expect(throws: ScriptFilterParseError.self) { try ScriptFilterOutputParser.parse("<items><item></items>") }
        guard case .invalidXML(let reason)? = error else {
            Issue.record("invalidXML 이 아니다: \(String(describing: error))")
            return
        }
        #expect(!reason.isEmpty)
    }
}

@Suite("AlfredScriptOutput")
struct AlfredScriptOutputTests {
    @Test func jsonWithStringArgAndVariables() {
        let output = AlfredScriptOutput.parse(#"{"alfredworkflow": {"arg": "hello", "variables": {"a": "1", "n": 2}}}"# + "\n")
        #expect(output == AlfredScriptOutput(arg: ["hello"], variables: ["a": "1", "n": "2"], wasJSON: true))
        #expect(output.argString == "hello")
    }

    @Test func jsonWithArrayArg() {
        let output = AlfredScriptOutput.parse(#"  {"alfredworkflow": {"arg": ["a", "b c"]}}"#)
        #expect(output.arg == ["a", "b c"])
        #expect(output.argString == "a\tb c")
        #expect(output.variables.isEmpty)
        #expect(output.wasJSON)
    }

    @Test func jsonWithoutArgGivesEmptyArg() {
        // 도움말 (JSON Utility): arg 를 빼면 query 가 지워진다
        let output = AlfredScriptOutput.parse(#"{"alfredworkflow": {"variables": {"only": "vars"}}}"#)
        #expect(output == AlfredScriptOutput(arg: [], variables: ["only": "vars"], wasJSON: true, hasArg: false))
        #expect(output.argString == "")
    }

    @Test func plainTextKeepsInternalNewlinesAndDropsTrailingOnes() {
        #expect(AlfredScriptOutput.parse("line1\nline2\n\n\n") == AlfredScriptOutput(arg: ["line1\nline2"], wasJSON: false))
        #expect(AlfredScriptOutput.parse("one\n").arg == ["one"])
        #expect(AlfredScriptOutput.parse("no newline").arg == ["no newline"])
        // 줄바꿈 외의 앞뒤 공백은 그대로
        #expect(AlfredScriptOutput.parse("  spaced  \n").arg == ["  spaced  "])
        #expect(AlfredScriptOutput.parse("\n\nlead").arg == ["\n\nlead"])
        #expect(AlfredScriptOutput.parse("한글 출력\n").arg == ["한글 출력"])
    }

    @Test func trailingCRLFIsDropped() {
        #expect(AlfredScriptOutput.parse("windows\r\n").arg == ["windows"])
        #expect(AlfredScriptOutput.parse("mixed\n\r\n").arg == ["mixed"])
    }

    @Test func emptyOutputIsEmptyArg() {
        #expect(AlfredScriptOutput.parse("") == AlfredScriptOutput(arg: [""], wasJSON: false))
        #expect(AlfredScriptOutput.parse("\n\n") == AlfredScriptOutput(arg: [""], wasJSON: false))
    }

    @Test func nonAlfredworkflowJSONIsPlainText() {
        let other = #"{"other": {"arg": "x"}}"#
        #expect(AlfredScriptOutput.parse(other + "\n") == AlfredScriptOutput(arg: [other], wasJSON: false))
        // 깨진 JSON 도 그냥 문자열
        #expect(AlfredScriptOutput.parse("{oops\n") == AlfredScriptOutput(arg: ["{oops"], wasJSON: false))
        // alfredworkflow 가 객체가 아니면 문자열
        let notObject = #"{"alfredworkflow": "x"}"#
        #expect(AlfredScriptOutput.parse(notObject) == AlfredScriptOutput(arg: [notObject], wasJSON: false))
    }

    @Test func configIsParsedAsValues() {
        let output = AlfredScriptOutput.parse(#"{"alfredworkflow": {"arg": "x", "config": {"url": "https://a/{query}", "utf8": true, "spaces": "", "n": 3, "list": ["a", 1]}}}"#)
        #expect(output.config == [
            "url": .string("https://a/{query}"),
            "utf8": .bool(true),
            "spaces": .string(""),
            "n": .number(3),
            "list": .array([.string("a"), .number(1)]),
        ])
        #expect(output.hasArg)
        #expect(output.arg == ["x"])
    }

    @Test func configAbsentOrNotObjectIsNil() {
        #expect(AlfredScriptOutput.parse(#"{"alfredworkflow": {"arg": "x"}}"#).config == nil)
        #expect(AlfredScriptOutput.parse(#"{"alfredworkflow": {"arg": "x", "config": "nope"}}"#).config == nil)
        #expect(AlfredScriptOutput.parse(#"{"alfredworkflow": {"config": {}}}"#).config == [:])
        #expect(AlfredScriptOutput.parse("plain\n").config == nil)
    }

    @Test func hasArgTracksPresence() {
        #expect(AlfredScriptOutput.parse(#"{"alfredworkflow": {"arg": ""}}"#) == AlfredScriptOutput(arg: [""], wasJSON: true, hasArg: true))
        #expect(AlfredScriptOutput.parse(#"{"alfredworkflow": {"arg": []}}"#).hasArg)
        #expect(AlfredScriptOutput.parse(#"{"alfredworkflow": {"arg": 7}}"#).arg == ["7"])
        // null·객체는 arg 가 없는 것으로 (query 를 지운다)
        #expect(AlfredScriptOutput.parse(#"{"alfredworkflow": {"arg": null}}"#) == AlfredScriptOutput(arg: [], wasJSON: true, hasArg: false))
        #expect(AlfredScriptOutput.parse(#"{"alfredworkflow": {"arg": {"a": 1}}}"#).hasArg == false)
        // 일반 텍스트 출력은 그 자체가 arg
        #expect(AlfredScriptOutput.parse("text").hasArg)
    }
}

@Suite("AlfredScriptOutput.parseJSONConfiguration")
struct AlfredJSONConfigurationTests {
    @Test func parsesSameShapeAsScriptOutput() throws {
        let json = """

          {
            "alfredworkflow" : {
              "arg" : ["one", "two"],
              "config" : { "url" : "https://example.com/?q=검색", "browser" : "" },
              "variables" : { "lang" : "ko", "flag" : true }
            }
          }

        """
        let output = try AlfredScriptOutput.parseJSONConfiguration(json)
        #expect(output == AlfredScriptOutput(
            arg: ["one", "two"],
            variables: ["lang": "ko", "flag": "1"],
            wasJSON: true,
            config: ["url": .string("https://example.com/?q=검색"), "browser": .string("")],
            hasArg: true
        ))
    }

    @Test func omittedArgClearsQuery() throws {
        let output = try AlfredScriptOutput.parseJSONConfiguration(#"{"alfredworkflow": {"config": {"utf8": false}}}"#)
        #expect(output.hasArg == false)
        #expect(output.arg.isEmpty)
        #expect(output.argString == "")
        #expect(output.config == ["utf8": .bool(false)])
    }

    @Test func invalidJSONThrows() {
        for text in ["", "   ", "{oops", #"{"alfredworkflow": {"arg": "x"}"#, "plain text", #"{"alfredworkflow": {"arg": "say "hi""}}"#] {
            #expect(throws: AlfredJSONConfigurationError.self, "\(text)") { try AlfredScriptOutput.parseJSONConfiguration(text) }
            do {
                _ = try AlfredScriptOutput.parseJSONConfiguration(text)
            } catch {
                guard case .invalidJSON(let reason) = error else { Issue.record("\(text): \(error)"); continue }
                #expect(!reason.isEmpty)
            }
        }
    }

    @Test func missingAlfredWorkflowObjectThrows() {
        for text in [#"{"other": {}}"#, #"{"alfredworkflow": "x"}"#, #"[{"alfredworkflow": {}}]"#, "{}"] {
            #expect(throws: AlfredJSONConfigurationError.missingAlfredWorkflow, "\(text)") { try AlfredScriptOutput.parseJSONConfiguration(text) }
        }
    }

    @Test func errorsHaveMessages() {
        #expect(AlfredJSONConfigurationError.missingAlfredWorkflow.errorDescription?.isEmpty == false)
        #expect(AlfredJSONConfigurationError.invalidJSON("x").errorDescription?.contains("x") == true)
    }

    @Test func jsonEscapeKeepsSubstitutedQueryValid() throws {
        let query = "say \"hi\" \\ C:\\path\n\ttab \u{01} 한글"
        let template = #"{"alfredworkflow": {"arg": "{query}", "variables": {"v": "{var:v}"}}}"#
        let json = AlfredTemplate.substitute(
            template, query: query, variables: ["v": "\"quoted\""],
            queryTransform: AlfredScriptOutput.escapeForJSONString,
            variableTransform: AlfredScriptOutput.escapeForJSONString
        )
        let output = try AlfredScriptOutput.parseJSONConfiguration(json)
        #expect(output.arg == [query])
        #expect(output.variables == ["v": "\"quoted\""])
    }

    @Test func jsonEscapeTable() {
        #expect(AlfredScriptOutput.escapeForJSONString(#"a"b\c"#) == #"a\"b\\c"#)
        #expect(AlfredScriptOutput.escapeForJSONString("l1\nl2\r\t") == #"l1\nl2\r\t"#)
        #expect(AlfredScriptOutput.escapeForJSONString("\u{07}") == #"\u0007"#)
        #expect(AlfredScriptOutput.escapeForJSONString("한글 👍🏽 /") == "한글 👍🏽 /")
    }
}
