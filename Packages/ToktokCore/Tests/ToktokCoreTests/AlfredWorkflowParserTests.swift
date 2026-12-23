import Foundation
import Testing
@testable import ToktokCore

/// 테스트용 info.plist. Alfred 5 의 XML plist 형식을 따라 손으로 쓴 것이다 (실제 워크플로 파일을 복사하지 않았다).
/// 객체 종류마다 하나씩 넣고, 연결·변수·사용자 설정까지 채웠다.
private let fixturePlist = #"""
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>bundleid</key>
	<string>kr.toktok.test</string>
	<key>name</key>
	<string>테스트 워크플로</string>
	<key>description</key>
	<string>테스트용</string>
	<key>version</key>
	<string>1.2.0</string>
	<key>createdby</key>
	<string>Gildong</string>
	<key>readme</key>
	<string># 읽어 주세요</string>
	<key>category</key>
	<string>Tools</string>
	<key>webaddress</key>
	<string>https://example.com</string>
	<key>disabled</key>
	<true/>
	<key>objects</key>
	<array>
		<dict>
			<key>config</key>
			<dict>
				<key>alfredfiltersresults</key>
				<true/>
				<key>alfredfiltersresultsmatchmode</key>
				<integer>2</integer>
				<key>argumenttreatemptyqueryasnil</key>
				<true/>
				<key>argumenttrimmode</key>
				<integer>1</integer>
				<key>argumenttype</key>
				<integer>0</integer>
				<key>escaping</key>
				<integer>68</integer>
				<key>keyword</key>
				<string>na</string>
				<key>queuedelaycustom</key>
				<integer>3</integer>
				<key>queuedelayimmediatelyinitially</key>
				<true/>
				<key>queuedelaymode</key>
				<integer>2</integer>
				<key>queuemode</key>
				<integer>2</integer>
				<key>runningsubtext</key>
				<string>찾는 중…</string>
				<key>script</key>
				<string>python3 search.py "{query}"</string>
				<key>scriptargtype</key>
				<integer>0</integer>
				<key>scriptfile</key>
				<string></string>
				<key>subtext</key>
				<string>검색어를 입력하세요</string>
				<key>title</key>
				<string>네이버 검색</string>
				<key>type</key>
				<integer>0</integer>
				<key>withspace</key>
				<true/>
			</dict>
			<key>type</key>
			<string>alfred.workflow.input.scriptfilter</string>
			<key>uid</key>
			<string>SF</string>
			<key>version</key>
			<integer>3</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>argumenttype</key>
				<integer>1</integer>
				<key>keyword</key>
				<string>kw</string>
				<key>subtext</key>
				<string>키워드 부제</string>
				<key>text</key>
				<string>키워드 제목</string>
				<key>withspace</key>
				<false/>
			</dict>
			<key>type</key>
			<string>alfred.workflow.input.keyword</string>
			<key>uid</key>
			<string>KW</string>
			<key>version</key>
			<integer>1</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>argumenttype</key>
				<integer>2</integer>
				<key>fixedorder</key>
				<true/>
				<key>items</key>
				<string>[{"title":"하나","subtitle":"첫째","arg":"1","imagefile":"one.png"},{"title":"Two","subtitle":"second","arg":"2","imagefile":"two.png","match":"two deux","uid":"u2"},{"title":"Three","subtitle":"third","arg":"3","imagefile":"three.png","variables":{"v":"x"}}]</string>
				<key>keyword</key>
				<string>lf</string>
				<key>runningsubtext</key>
				<string>불러오는 중</string>
				<key>subtext</key>
				<string>목록 부제</string>
				<key>title</key>
				<string>목록</string>
				<key>withspace</key>
				<true/>
			</dict>
			<key>type</key>
			<string>alfred.workflow.input.listfilter</string>
			<key>uid</key>
			<string>LF</string>
			<key>version</key>
			<integer>1</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>anchorfields</key>
				<false/>
				<key>argumenttype</key>
				<integer>0</integer>
				<key>daterange</key>
				<integer>30</integer>
				<key>fields</key>
				<array>
					<dict>
						<key>field</key>
						<string>kMDItemDisplayName</string>
						<key>split</key>
						<true/>
						<key>value</key>
						<string>{query}</string>
						<key>words</key>
						<false/>
					</dict>
					<dict>
						<key>field</key>
						<string>kMDItemContentType</string>
						<key>not</key>
						<true/>
						<key>split</key>
						<false/>
						<key>value</key>
						<string>com.apple.application-bundle</string>
						<key>words</key>
						<true/>
					</dict>
					<dict>
						<key>field</key>
						<string>kMDItemFSName</string>
					</dict>
				</array>
				<key>includesystem</key>
				<true/>
				<key>keyword</key>
				<string>call</string>
				<key>limit</key>
				<integer>100</integer>
				<key>scopes</key>
				<array>
					<string>~/Documents</string>
					<string>/Volumes/Data</string>
				</array>
				<key>subtext</key>
				<string>파일 찾기</string>
				<key>title</key>
				<string>통화 녹음</string>
				<key>types</key>
				<array>
					<string>public.audio</string>
					<string>+public.movie</string>
				</array>
				<key>withspace</key>
				<true/>
			</dict>
			<key>type</key>
			<string>alfred.workflow.input.filefilter</string>
			<key>uid</key>
			<string>FF</string>
			<key>version</key>
			<integer>2</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>action</key>
				<integer>0</integer>
				<key>argument</key>
				<integer>0</integer>
				<key>argumenttext</key>
				<string></string>
				<key>hotkey</key>
				<integer>40</integer>
				<key>hotmod</key>
				<integer>1572864</integer>
				<key>hotstring</key>
				<string>k</string>
			</dict>
			<key>type</key>
			<string>alfred.workflow.trigger.hotkey</string>
			<key>uid</key>
			<string>HK</string>
			<key>version</key>
			<integer>2</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>browser</key>
				<string>com.apple.Safari</string>
				<key>skipqueryencode</key>
				<false/>
				<key>skipvarencode</key>
				<true/>
				<key>spaces</key>
				<string>+</string>
				<key>url</key>
				<string>https://search.naver.com/search.naver?query={query}&amp;lang={var:lang}</string>
			</dict>
			<key>type</key>
			<string>alfred.workflow.action.openurl</string>
			<key>uid</key>
			<string>URL</string>
			<key>version</key>
			<integer>1</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>concurrently</key>
				<true/>
				<key>script</key>
				<string>echo "$1"</string>
				<key>scriptargtype</key>
				<integer>1</integer>
				<key>scriptfile</key>
				<string></string>
				<key>type</key>
				<integer>5</integer>
			</dict>
			<key>type</key>
			<string>alfred.workflow.action.script</string>
			<key>uid</key>
			<string>SC</string>
			<key>version</key>
			<integer>2</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>applescript</key>
				<string>on alfred_script(q)&#10;  display dialog q&#10;end alfred_script</string>
				<key>cachescript</key>
				<false/>
			</dict>
			<key>type</key>
			<string>alfred.workflow.action.applescript</string>
			<key>uid</key>
			<string>AS</string>
			<key>version</key>
			<integer>1</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>lastpathcomponent</key>
				<true/>
				<key>onlyshowifquerypopulated</key>
				<false/>
				<key>removeextension</key>
				<false/>
				<key>sticky</key>
				<true/>
				<key>text</key>
				<string>{query} 처리됨</string>
				<key>title</key>
				<string>완료</string>
			</dict>
			<key>type</key>
			<string>alfred.workflow.output.notification</string>
			<key>uid</key>
			<string>NT</string>
			<key>version</key>
			<integer>1</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>autopaste</key>
				<true/>
				<key>clipboardtext</key>
				<string>{query}</string>
				<key>ignoredynamicplaceholders</key>
				<false/>
				<key>transient</key>
				<true/>
			</dict>
			<key>type</key>
			<string>alfred.workflow.output.clipboard</string>
			<key>uid</key>
			<string>CB</string>
			<key>version</key>
			<integer>3</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>argument</key>
				<string>x {query}</string>
				<key>passthroughargument</key>
				<true/>
				<key>variables</key>
				<dict>
					<key>a</key>
					<string>1</string>
				</dict>
			</dict>
			<key>type</key>
			<string>alfred.workflow.utility.argument</string>
			<key>uid</key>
			<string>ARG</string>
			<key>version</key>
			<integer>1</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>conditions</key>
				<array>
					<dict>
						<key>inputstring</key>
						<string>{query}</string>
						<key>matchcasesensitive</key>
						<false/>
						<key>matchmode</key>
						<integer>0</integer>
						<key>matchstring</key>
						<string>yes</string>
						<key>outputlabel</key>
						<string>예</string>
						<key>uid</key>
						<string>COND1</string>
					</dict>
					<dict>
						<key>inputstring</key>
						<string>{var:lang}</string>
						<key>matchcasesensitive</key>
						<true/>
						<key>matchmode</key>
						<integer>4</integer>
						<key>matchstring</key>
						<string>^k</string>
						<key>outputlabel</key>
						<string>한국어</string>
						<key>uid</key>
						<string>COND2</string>
					</dict>
				</array>
				<key>elselabel</key>
				<string>아니오</string>
				<key>hideelse</key>
				<false/>
			</dict>
			<key>type</key>
			<string>alfred.workflow.utility.conditional</string>
			<key>uid</key>
			<string>CD</string>
			<key>version</key>
			<integer>1</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>inputstring</key>
				<string>{query}</string>
				<key>matchcasesensitive</key>
				<true/>
				<key>matchmode</key>
				<integer>6</integer>
				<key>matchstring</key>
				<string>abc</string>
			</dict>
			<key>type</key>
			<string>alfred.workflow.utility.filter</string>
			<key>uid</key>
			<string>FL</string>
			<key>version</key>
			<integer>1</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>seconds</key>
				<real>2.5</real>
			</dict>
			<key>type</key>
			<string>alfred.workflow.utility.delay</string>
			<key>uid</key>
			<string>DL</string>
			<key>version</key>
			<integer>1</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict/>
			<key>type</key>
			<string>alfred.workflow.utility.junction</string>
			<key>uid</key>
			<string>JN</string>
			<key>version</key>
			<integer>1</integer>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>whatever</key>
				<string>?</string>
			</dict>
			<key>type</key>
			<string>alfred.workflow.action.foo</string>
			<key>uid</key>
			<string>FOO</string>
			<key>version</key>
			<integer>9</integer>
		</dict>
	</array>
	<key>connections</key>
	<dict>
		<key>SF</key>
		<array>
			<dict>
				<key>destinationuid</key>
				<string>URL</string>
				<key>modifiers</key>
				<integer>0</integer>
				<key>modifiersubtext</key>
				<string></string>
				<key>vitoclose</key>
				<false/>
			</dict>
			<dict>
				<key>destinationuid</key>
				<string>CB</string>
				<key>modifiers</key>
				<integer>1048576</integer>
				<key>modifiersubtext</key>
				<string>복사</string>
				<key>vitoclose</key>
				<true/>
			</dict>
		</array>
		<key>CD</key>
		<array>
			<dict>
				<key>destinationuid</key>
				<string>NT</string>
				<key>modifiers</key>
				<integer>0</integer>
				<key>modifiersubtext</key>
				<string></string>
				<key>sourceoutputuid</key>
				<string>COND1</string>
				<key>vitoclose</key>
				<false/>
			</dict>
			<dict>
				<key>destinationuid</key>
				<string>JN</string>
				<key>modifiers</key>
				<integer>0</integer>
				<key>modifiersubtext</key>
				<string></string>
				<key>vitoclose</key>
				<false/>
			</dict>
		</array>
	</dict>
	<key>variables</key>
	<dict>
		<key>count</key>
		<integer>7</integer>
		<key>lang</key>
		<string>ko</string>
		<key>name</key>
		<string>wf-name</string>
		<key>token</key>
		<string>workflow-token</string>
	</dict>
	<key>variablesdontexport</key>
	<array>
		<string>token</string>
	</array>
	<key>userconfigurationconfig</key>
	<array>
		<dict>
			<key>config</key>
			<dict>
				<key>default</key>
				<string>x</string>
				<key>placeholder</key>
				<string>이름</string>
				<key>required</key>
				<true/>
				<key>trim</key>
				<true/>
			</dict>
			<key>description</key>
			<string>이름을 입력</string>
			<key>label</key>
			<string>이름</string>
			<key>type</key>
			<string>textfield</string>
			<key>variable</key>
			<string>name</string>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>default</key>
				<true/>
				<key>required</key>
				<false/>
				<key>text</key>
				<string>켜기</string>
			</dict>
			<key>description</key>
			<string></string>
			<key>label</key>
			<string>사용</string>
			<key>type</key>
			<string>checkbox</string>
			<key>variable</key>
			<string>enabled</string>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>default</key>
				<string>val</string>
				<key>pairs</key>
				<array>
					<array>
						<string>Label</string>
						<string>val</string>
					</array>
					<array>
						<string>malformed</string>
					</array>
				</array>
			</dict>
			<key>description</key>
			<string></string>
			<key>label</key>
			<string>모드</string>
			<key>type</key>
			<string>popupbutton</string>
			<key>variable</key>
			<string>mode</string>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>default</key>
				<integer>3</integer>
				<key>markercount</key>
				<integer>5</integer>
				<key>maxvalue</key>
				<integer>5</integer>
				<key>minvalue</key>
				<integer>1</integer>
				<key>onlystoponmarkers</key>
				<true/>
			</dict>
			<key>description</key>
			<string></string>
			<key>label</key>
			<string>단계</string>
			<key>type</key>
			<string>slider</string>
			<key>variable</key>
			<string>level</string>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>default</key>
				<string>dropped</string>
			</dict>
			<key>label</key>
			<string>변수 이름 없음</string>
			<key>type</key>
			<string>textfield</string>
		</dict>
		<dict>
			<key>config</key>
			<dict>
				<key>default</key>
				<string>red</string>
			</dict>
			<key>label</key>
			<string>색</string>
			<key>type</key>
			<string>colorwell</string>
			<key>variable</key>
			<string>color</string>
		</dict>
	</array>
</dict>
</plist>
"""#

@Suite("AlfredWorkflowParser")
struct AlfredWorkflowParserTests {
    private func fixture() throws -> AlfredWorkflow {
        try AlfredWorkflowParser.parse(data: Data(fixturePlist.utf8))
    }

    // MARK: 메타데이터와 객체 순서

    @Test func parsesMetadata() throws {
        let workflow = try fixture()
        #expect(workflow.bundleID == "kr.toktok.test")
        #expect(workflow.name == "테스트 워크플로")
        #expect(workflow.description == "테스트용")
        #expect(workflow.version == "1.2.0")
        #expect(workflow.createdBy == "Gildong")
        #expect(workflow.readme == "# 읽어 주세요")
        #expect(workflow.category == "Tools")
        #expect(workflow.webAddress == "https://example.com")
        #expect(workflow.isDisabled)
    }

    @Test func keepsObjectOrderTypesAndVersions() throws {
        let workflow = try fixture()
        #expect(workflow.objects.map(\.uid) == ["SF", "KW", "LF", "FF", "HK", "URL", "SC", "AS", "NT", "CB", "ARG", "CD", "FL", "DL", "JN", "FOO"])
        #expect(workflow.objects.map(\.version) == [3, 1, 1, 2, 2, 1, 2, 1, 1, 3, 1, 1, 1, 1, 1, 9])
        #expect(workflow.object(uid: "SF")?.type == "alfred.workflow.input.scriptfilter")
        #expect(workflow.object(uid: "FOO")?.type == "alfred.workflow.action.foo")
        #expect(workflow.object(uid: "missing") == nil)
    }

    // MARK: 입력 객체

    @Test func parsesScriptFilter() throws {
        let workflow = try fixture()
        let expected = AlfredScriptFilterInput(
            keyword: "na",
            withSpace: true,
            argument: .required,
            title: "네이버 검색",
            subtitle: "검색어를 입력하세요",
            runningSubtitle: "찾는 중…",
            script: AlfredScript(type: .bash, argumentMode: .query, escaping: AlfredEscaping(rawValue: 68), text: #"python3 search.py "{query}""#, file: "", runsConcurrently: false),
            alfredFiltersResults: true,
            matchMode: .wordsAnyOrder,
            queueMode: 2,
            queueDelayMode: 2,
            queueDelayCustom: 3,
            queueDelayImmediatelyInitially: true,
            argumentTrimMode: 1,
            treatsEmptyQueryAsNil: true
        )
        #expect(workflow.object(uid: "SF")?.config == .scriptFilter(expected))

        guard case .scriptFilter(let parsed)? = workflow.object(uid: "SF")?.config else {
            Issue.record("SF 가 scriptFilter 로 읽히지 않았다")
            return
        }
        // 68 = 큰따옴표(4) + 백슬래시(64)
        #expect(parsed.script.escaping == [.doubleQuotes, .backslashes])
        #expect(parsed.script.type.displayName == "bash")
        // 사용자 지정 지연 3 → 0.3초, 첫 글자는 즉시
        #expect(abs(parsed.queueDelay(isFirstCharacter: false) - 0.3) < 1e-9)
        #expect(parsed.queueDelay(isFirstCharacter: true) == 0)
    }

    @Test func parsesKeywordInput() throws {
        let workflow = try fixture()
        let expected = AlfredKeywordInput(keyword: "kw", withSpace: false, argument: .optional, title: "키워드 제목", subtitle: "키워드 부제")
        #expect(workflow.object(uid: "KW")?.config == .keyword(expected))
        #expect(workflow.object(uid: "KW")?.config.keywordInputTraits == AlfredKeywordInputTraits(keyword: "kw", withSpace: false, argument: .optional, title: "키워드 제목", subtitle: "키워드 부제"))
    }

    @Test func parsesListFilterItemsFromJSONString() throws {
        let workflow = try fixture()
        let expected = AlfredListFilterInput(
            keyword: "lf",
            withSpace: true,
            argument: .none,
            title: "목록",
            subtitle: "목록 부제",
            runningSubtitle: "불러오는 중",
            fixedOrder: true,
            items: [
                AlfredListItem(title: "하나", subtitle: "첫째", arg: "1", imageFile: "one.png"),
                AlfredListItem(title: "Two", subtitle: "second", arg: "2", match: "two deux", imageFile: "two.png", uid: "u2"),
                AlfredListItem(title: "Three", subtitle: "third", arg: "3", imageFile: "three.png", variables: ["v": "x"]),
            ]
        )
        #expect(workflow.object(uid: "LF")?.config == .listFilter(expected))
        #expect(expected.items.map(\.matchText) == ["하나", "two deux", "Three"])
    }

    @Test func listFilterItemsAlsoAcceptPlistArray() {
        let workflow = AlfredWorkflowParser.parse(dictionary: [
            "objects": [[
                "uid": "L", "type": "alfred.workflow.input.listfilter",
                "config": ["keyword": "l", "items": [["title": "A", "arg": "a"]]],
            ]],
        ])
        guard case .listFilter(let list)? = workflow.object(uid: "L")?.config else {
            Issue.record("L 이 listFilter 로 읽히지 않았다")
            return
        }
        #expect(list.items == [AlfredListItem(title: "A", arg: "a")])
    }

    @Test func listFilterWithBrokenJSONHasNoItems() {
        let workflow = AlfredWorkflowParser.parse(dictionary: [
            "objects": [["uid": "L", "type": "alfred.workflow.input.listfilter", "config": ["keyword": "l", "items": "[{not json"]]],
        ])
        guard case .listFilter(let list)? = workflow.object(uid: "L")?.config else {
            Issue.record("L 이 listFilter 로 읽히지 않았다")
            return
        }
        #expect(list.items.isEmpty)
    }

    @Test func parsesFileFilter() throws {
        let workflow = try fixture()
        let expected = AlfredFileFilterInput(
            keyword: "call",
            withSpace: true,
            argument: .required,
            title: "통화 녹음",
            subtitle: "파일 찾기",
            fields: [
                AlfredFileFilterField(field: "kMDItemDisplayName", value: "{query}", splitsWords: true, matchesWords: false, isNegated: false),
                AlfredFileFilterField(field: "kMDItemContentType", value: "com.apple.application-bundle", splitsWords: false, matchesWords: true, isNegated: true),
                // 키가 빠진 필드는 기본값 ({query}, split·words 켜짐, not 꺼짐)
                AlfredFileFilterField(field: "kMDItemFSName", value: "{query}", splitsWords: true, matchesWords: true, isNegated: false),
            ],
            scopes: ["~/Documents", "/Volumes/Data"],
            types: ["public.audio", "+public.movie"],
            includesSystemFiles: true,
            anchorsFields: false,
            limit: 100,
            dateRange: 30
        )
        #expect(workflow.object(uid: "FF")?.config == .fileFilter(expected))
    }

    // MARK: 트리거·액션·출력·유틸리티

    @Test func parsesHotkey() throws {
        let workflow = try fixture()
        let expected = AlfredHotkeyTrigger(keyCode: 40, modifiers: [.command, .option], keyString: "k", argument: 0, argumentText: "")
        #expect(workflow.object(uid: "HK")?.config == .hotkey(expected))
        #expect(expected.modifiers.rawValue == 1_572_864)
        #expect(expected.isConfigured)
        #expect(expected.displayString == "⌥⌘K")
    }

    @Test func parsesOpenURL() throws {
        let workflow = try fixture()
        let expected = AlfredOpenURLAction(
            url: "https://search.naver.com/search.naver?query={query}&lang={var:lang}",
            browser: "com.apple.Safari",
            spaces: "+",
            skipsQueryEncoding: false,
            skipsVariableEncoding: true,
            utf8: true
        )
        #expect(workflow.object(uid: "URL")?.config == .openURL(expected))
    }

    @Test func parsesScriptActionWithDefaultEscaping() throws {
        let workflow = try fixture()
        // escaping 키가 없으면 Alfred 기본값 102
        let expected = AlfredScript(type: .zsh, argumentMode: .argv, escaping: .alfredDefault, text: #"echo "$1""#, file: "", runsConcurrently: true)
        #expect(workflow.object(uid: "SC")?.config == .script(expected))
        #expect(AlfredScriptType(rawValue: 5) == .zsh)
        #expect(AlfredScriptType(rawValue: 8) == .external)
        #expect(AlfredScriptArgumentMode(rawValue: 1) == .argv)
    }

    @Test func parsesAppleScript() throws {
        let workflow = try fixture()
        let expected = AlfredAppleScriptAction(source: "on alfred_script(q)\n  display dialog q\nend alfred_script", cachesScript: false)
        #expect(workflow.object(uid: "AS")?.config == .appleScript(expected))
    }

    @Test func parsesNotificationAndClipboard() throws {
        let workflow = try fixture()
        #expect(workflow.object(uid: "NT")?.config == .notification(AlfredNotificationOutput(
            title: "완료", text: "{query} 처리됨", onlyShowIfQueryPopulated: false, sticky: true, lastPathComponent: true, removesExtension: false
        )))
        #expect(workflow.object(uid: "CB")?.config == .clipboard(AlfredClipboardOutput(
            text: "{query}", autoPastes: true, isTransient: true, ignoresDynamicPlaceholders: false
        )))
    }

    @Test func parsesArgumentUtility() throws {
        let workflow = try fixture()
        #expect(workflow.object(uid: "ARG")?.config == .argument(AlfredArgumentUtility(argument: "x {query}", variables: ["a": "1"], passesThroughArgument: true)))
    }

    @Test func parsesConditional() throws {
        let workflow = try fixture()
        let expected = AlfredConditionalUtility(
            conditions: [
                AlfredCondition(uid: "COND1", inputString: "{query}", matchString: "yes", matchMode: .isEqual, isCaseSensitive: false, outputLabel: "예"),
                AlfredCondition(uid: "COND2", inputString: "{var:lang}", matchString: "^k", matchMode: .matchesRegex, isCaseSensitive: true, outputLabel: "한국어"),
            ],
            elseLabel: "아니오",
            hidesElse: false
        )
        #expect(workflow.object(uid: "CD")?.config == .conditional(expected))
    }

    @Test func parsesFilterDelayJunctionAndUnknown() throws {
        let workflow = try fixture()
        #expect(workflow.object(uid: "FL")?.config == .filter(AlfredFilterUtility(inputString: "{query}", matchString: "abc", matchMode: .contains, isCaseSensitive: true)))
        #expect(workflow.object(uid: "DL")?.config == .delay(AlfredDelayUtility(seconds: 2.5)))
        #expect(workflow.object(uid: "JN")?.config == .junction)
        #expect(workflow.object(uid: "FOO")?.config == .unsupported("alfred.workflow.action.foo"))
        #expect(workflow.object(uid: "FOO")?.config.isUnsupported == true)
        #expect(workflow.object(uid: "FOO")?.config.displayName == "alfred.workflow.action.foo")
        #expect(workflow.object(uid: "JN")?.config.isUnsupported == false)
    }

    // MARK: 연결

    @Test func parsesConnectionsWithModifiers() throws {
        let workflow = try fixture()
        #expect(workflow.connections["SF"] == [
            AlfredConnection(destinationUID: "URL", modifiers: [], modifierSubtext: "", keepsWindowOpen: false, sourceOutputUID: nil),
            AlfredConnection(destinationUID: "CB", modifiers: .command, modifierSubtext: "복사", keepsWindowOpen: true, sourceOutputUID: nil),
        ])
        #expect(workflow.connections(from: "SF").map(\.destinationUID) == ["URL"])
        #expect(workflow.connections(from: "SF", modifiers: .command).map(\.destinationUID) == ["CB"])
        #expect(workflow.connections(from: "SF", modifiers: .option).isEmpty)
        #expect(workflow.connections(from: "SF", modifiers: [.command, .option]).isEmpty)
        #expect(workflow.connections(from: "nope").isEmpty)
    }

    @Test func conditionalConnectionsAreSelectedBySourceOutput() throws {
        let workflow = try fixture()
        #expect(workflow.connections["CD"]?.map(\.sourceOutputUID) == ["COND1", nil])
        #expect(workflow.connections(from: "CD", sourceOutput: "COND1").map(\.destinationUID) == ["NT"])
        // sourceOutput 을 안 주면 sourceoutputuid 가 없는 연결만 (else 출력)
        #expect(workflow.connections(from: "CD").map(\.destinationUID) == ["JN"])
        #expect(workflow.connections(from: "CD", sourceOutput: "COND2").isEmpty)
    }

    @Test func availableModifiersAreDedupedInOrder() throws {
        let workflow = try fixture()
        #expect(workflow.availableModifiers(from: "SF") == [[], .command])
        #expect(workflow.availableModifiers(from: "CD") == [[]])
        #expect(workflow.availableModifiers(from: "nope").isEmpty)

        let reordered = AlfredWorkflow(connections: ["X": [
            AlfredConnection(destinationUID: "a", modifiers: .option),
            AlfredConnection(destinationUID: "b"),
            AlfredConnection(destinationUID: "c", modifiers: .option),
            AlfredConnection(destinationUID: "d", modifiers: [.command, .shift]),
        ]])
        #expect(reordered.availableModifiers(from: "X") == [.option, [], [.command, .shift]])
    }

    // MARK: 파생 값

    @Test func keywordBindingsCoverAllKeywordInputs() throws {
        let workflow = try fixture()
        #expect(workflow.keywordBindings == [
            AlfredKeywordBinding(keyword: "na", objectUID: "SF"),
            AlfredKeywordBinding(keyword: "kw", objectUID: "KW"),
            AlfredKeywordBinding(keyword: "lf", objectUID: "LF"),
            AlfredKeywordBinding(keyword: "call", objectUID: "FF"),
        ])
        #expect(workflow.objects.filter(\.config.isInput).map(\.uid) == ["SF", "KW", "LF", "FF"])
    }

    @Test func keywordBindingsTrimAndSkipEmptyKeywords() {
        let workflow = AlfredWorkflowParser.parse(dictionary: [
            "objects": [
                ["uid": "A", "type": "alfred.workflow.input.keyword", "config": ["keyword": "  gh \n"]],
                ["uid": "B", "type": "alfred.workflow.input.keyword", "config": ["keyword": "   "]],
                ["uid": "C", "type": "alfred.workflow.input.scriptfilter", "config": [:] as [String: Any]],
                ["uid": "D", "type": "alfred.workflow.action.openurl", "config": ["url": "https://x.test"]],
            ],
        ])
        #expect(workflow.keywordBindings == [AlfredKeywordBinding(keyword: "gh", objectUID: "A")])
    }

    @Test func hotkeyTriggersAndDisplayString() throws {
        let workflow = try fixture()
        #expect(workflow.hotkeyTriggers.map(\.uid) == ["HK"])
        guard case .hotkey(let hotkey)? = workflow.hotkeyTriggers.first?.config else {
            Issue.record("핫키 트리거가 없다")
            return
        }
        #expect(hotkey.displayString == "⌥⌘K")

        #expect(AlfredHotkeyTrigger().isConfigured == false)
        #expect(AlfredHotkeyTrigger().displayString == "")
        #expect(AlfredHotkeyTrigger(keyCode: 40, modifiers: .control).displayString == "⌃K", "키 이름이 없으면 키 코드 표")
        #expect(AlfredHotkeyTrigger(keyCode: 999, modifiers: .control).displayString == "⌃key999")
        #expect(AlfredHotkeyTrigger(modifiers: [.command, .shift, .control, .option], keyString: "space").displayString == "⌃⌥⇧⌘space")
        #expect(AlfredHotkeyTrigger(keyCode: 0, modifiers: [.command], keyString: "a").displayString == "⌘A", "A 키(코드 0)도 hotstring 이 있으면 설정된 것")
    }

    @Test func unsupportedObjectTypesAreDedupedInOrder() throws {
        #expect(try fixture().unsupportedObjectTypes == ["alfred.workflow.action.foo"])

        let workflow = AlfredWorkflowParser.parse(dictionary: [
            "objects": [
                ["uid": "1", "type": "alfred.workflow.action.foo"],
                ["uid": "2", "type": "alfred.workflow.utility.junction"],
                ["uid": "3", "type": "alfred.workflow.trigger.snippet"],
                ["uid": "4", "type": "alfred.workflow.action.foo"],
                ["uid": "5", "type": "alfred.workflow.trigger.external"],
            ],
        ])
        #expect(workflow.unsupportedObjectTypes == ["alfred.workflow.action.foo", "alfred.workflow.trigger.snippet"])
    }

    // MARK: 변수와 사용자 설정

    @Test func parsesVariablesAndUserConfiguration() throws {
        let workflow = try fixture()
        // 정수 변수도 문자열로
        #expect(workflow.variables == ["count": "7", "lang": "ko", "name": "wf-name", "token": "workflow-token"])
        #expect(workflow.variablesDontExport == ["token"])
        // variable 이 없는 항목은 버린다, 모르는 type 은 .unknown
        #expect(workflow.userConfiguration == [
            AlfredUserConfigurationItem(variable: "name", label: "이름", description: "이름을 입력", kind: .textField, defaultValue: "x", isRequired: true),
            AlfredUserConfigurationItem(variable: "enabled", label: "사용", description: "", kind: .checkbox, defaultValue: "1", isRequired: false),
            AlfredUserConfigurationItem(variable: "mode", label: "모드", description: "", kind: .popupButton, defaultValue: "val", options: [(label: "Label", value: "val")]),
            AlfredUserConfigurationItem(variable: "level", label: "단계", description: "", kind: .slider, defaultValue: "3", minValue: 1, maxValue: 5),
            AlfredUserConfigurationItem(variable: "color", label: "색", kind: .unknown, defaultValue: "red"),
        ])
        #expect(workflow.userConfiguration.map(\.id) == ["name", "enabled", "mode", "level", "color"])
    }

    @Test func uncheckedCheckboxDefaultsToZero() {
        let workflow = AlfredWorkflowParser.parse(dictionary: [
            "userconfigurationconfig": [
                ["variable": "off", "type": "checkbox", "config": ["default": false]],
                ["variable": "missing", "type": "checkbox"],
            ],
        ])
        #expect(workflow.userConfiguration.map(\.defaultValue) == ["0", "0"])
    }

    @Test func resolvedVariablesPrecedence() throws {
        let workflow = try fixture()
        // 워크플로 변수 < 사용자 설정 기본값
        #expect(workflow.resolvedVariables() == [
            "count": "7", "lang": "ko", "token": "workflow-token",
            "name": "x",
            "enabled": "1", "mode": "val", "level": "3", "color": "red",
        ])
        // 사용자 설정 기본값 < 덮어쓰기, 워크플로 변수 < 덮어쓰기, 새 키도 추가
        let resolved = workflow.resolvedVariables(overrides: ["mode": "other", "lang": "en", "name": "직접", "extra": "e"])
        #expect(resolved["mode"] == "other")
        #expect(resolved["lang"] == "en")
        #expect(resolved["name"] == "직접")
        #expect(resolved["extra"] == "e")
        #expect(resolved["token"] == "workflow-token")
        #expect(resolved["level"] == "3")
        #expect(resolved.count == 9)
    }

    // MARK: 기본값과 느슨한 타입

    @Test func missingConfigKeysUseDefaults() {
        let workflow = AlfredWorkflowParser.parse(dictionary: [
            "objects": [
                ["uid": "SF", "type": "alfred.workflow.input.scriptfilter", "config": ["keyword": "s"]],
                ["uid": "NT", "type": "alfred.workflow.output.notification"],
                ["uid": "CB", "type": "alfred.workflow.output.clipboard"],
                ["uid": "LT", "type": "alfred.workflow.output.largetype"],
                ["uid": "ARG", "type": "alfred.workflow.utility.argument"],
                ["uid": "CD", "type": "alfred.workflow.utility.conditional", "config": ["conditions": [["uid": "c"]]]],
                ["uid": "FL", "type": "alfred.workflow.utility.filter"],
                ["uid": "DL", "type": "alfred.workflow.utility.delay"],
                ["uid": "AS", "type": "alfred.workflow.action.applescript"],
                ["uid": "URL", "type": "alfred.workflow.action.openurl"],
            ],
        ])
        #expect(workflow.object(uid: "SF")?.config == .scriptFilter(AlfredScriptFilterInput(
            keyword: "s",
            script: AlfredScript(type: .bash, argumentMode: .query, escaping: .alfredDefault)
        )))
        #expect(workflow.object(uid: "NT")?.config == .notification(AlfredNotificationOutput()))
        #expect(workflow.object(uid: "CB")?.config == .clipboard(AlfredClipboardOutput()))
        #expect(workflow.object(uid: "LT")?.config == .largeType(AlfredLargeTypeOutput(text: "{query}")))
        #expect(workflow.object(uid: "ARG")?.config == .argument(AlfredArgumentUtility()))
        #expect(workflow.object(uid: "CD")?.config == .conditional(AlfredConditionalUtility(conditions: [AlfredCondition(uid: "c")], elseLabel: "else")))
        #expect(workflow.object(uid: "FL")?.config == .filter(AlfredFilterUtility()))
        #expect(workflow.object(uid: "DL")?.config == .delay(AlfredDelayUtility(seconds: 1)))
        #expect(workflow.object(uid: "AS")?.config == .appleScript(AlfredAppleScriptAction(source: "", cachesScript: true)))
        #expect(workflow.object(uid: "URL")?.config == .openURL(AlfredOpenURLAction(url: "")))
        #expect(workflow.objects.allSatisfy { $0.version == 0 })
    }

    @Test func otherObjectTypes() {
        let workflow = AlfredWorkflowParser.parse(dictionary: [
            "objects": [
                ["uid": "OS", "type": "alfred.workflow.output.script", "config": ["type": 3, "script": "print(1)"]],
                ["uid": "OF", "type": "alfred.workflow.action.openfile", "config": ["openwith": "com.apple.TextEdit", "sourcefile": "~/a.txt"]],
                ["uid": "LA", "type": "alfred.workflow.action.launchfiles", "config": ["paths": ["/Applications/Safari.app", 3], "toggle": true]],
                ["uid": "RF", "type": "alfred.workflow.action.revealfile"],
                ["uid": "BA", "type": "alfred.workflow.action.browseinalfred"],
                ["uid": "LT1", "type": "alfred.workflow.output.largetype", "config": ["largetypetext": "큰 글"]],
                ["uid": "LT2", "type": "alfred.workflow.output.largetype", "config": ["text": "옛 키"]],
            ],
        ])
        #expect(workflow.object(uid: "OS")?.config == .script(AlfredScript(type: .python, argumentMode: .query, escaping: .alfredDefault, text: "print(1)")))
        #expect(workflow.object(uid: "OF")?.config == .openFile(AlfredOpenFileAction(openWith: "com.apple.TextEdit", sourceFile: "~/a.txt")))
        // 문자열이 아닌 원소는 버린다
        #expect(workflow.object(uid: "LA")?.config == .launchFiles(AlfredLaunchFilesAction(paths: ["/Applications/Safari.app"], toggles: true)))
        #expect(workflow.object(uid: "RF")?.config == .revealFile)
        #expect(workflow.object(uid: "BA")?.config == .browseInAlfred)
        #expect(workflow.object(uid: "LT1")?.config == .largeType(AlfredLargeTypeOutput(text: "큰 글")))
        #expect(workflow.object(uid: "LT2")?.config == .largeType(AlfredLargeTypeOutput(text: "옛 키")))
    }

    @Test func looselyTypedValues() {
        let workflow = AlfredWorkflowParser.parse(dictionary: [
            "objects": [
                ["uid": "K", "type": "alfred.workflow.input.keyword", "config": ["keyword": "k", "argumenttype": "1", "withspace": "no"]],
                ["uid": "K2", "type": "alfred.workflow.input.keyword", "config": ["keyword": "k2", "argumenttype": 7, "withspace": "YES"]],
                ["uid": "S", "type": "alfred.workflow.action.script", "config": ["type": 99, "scriptargtype": 5, "escaping": "4"]],
                ["uid": "D1", "type": "alfred.workflow.utility.delay", "config": ["seconds": "0.5"]],
                ["uid": "D2", "type": "alfred.workflow.utility.delay", "config": ["delay": 3]],
            ],
            "variables": ["n": 1, "s": "x", "skip": ["nested"]],
        ])
        #expect(workflow.object(uid: "K")?.config == .keyword(AlfredKeywordInput(keyword: "k", withSpace: false, argument: .optional)))
        // 모르는 argumenttype 은 required 로
        #expect(workflow.object(uid: "K2")?.config == .keyword(AlfredKeywordInput(keyword: "k2", withSpace: true, argument: .required)))
        #expect(workflow.object(uid: "S")?.config == .script(AlfredScript(type: .bash, argumentMode: .query, escaping: .doubleQuotes)))
        #expect(workflow.object(uid: "D1")?.config == .delay(AlfredDelayUtility(seconds: 0.5)))
        #expect(workflow.object(uid: "D2")?.config == .delay(AlfredDelayUtility(seconds: 3)))
        #expect(workflow.variables == ["n": "1", "s": "x"])
    }

    // MARK: parse(data:) 의 입력 형식과 오류

    @Test func parsesPlistProducedByPropertyListSerialization() throws {
        let root: [String: Any] = [
            "bundleid": "kr.toktok.serialized",
            "name": "직렬화",
            "disabled": false,
            "objects": [
                ["uid": "A", "type": "alfred.workflow.input.keyword", "version": 1, "config": ["keyword": "ser", "argumenttype": 2, "text": "제목"]],
                ["uid": "B", "type": "alfred.workflow.output.clipboard", "config": ["clipboardtext": "{query}!", "autopaste": true]],
            ],
            "connections": ["A": [["destinationuid": "B", "modifiers": 524_288, "modifiersubtext": "alt", "vitoclose": false]]],
            "variables": ["k": "v"],
        ]
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let data = try PropertyListSerialization.data(fromPropertyList: root, format: format, options: 0)
            let workflow = try AlfredWorkflowParser.parse(data: data)
            #expect(workflow.bundleID == "kr.toktok.serialized")
            #expect(workflow.name == "직렬화")
            #expect(workflow.isDisabled == false)
            #expect(workflow.object(uid: "A")?.config == .keyword(AlfredKeywordInput(keyword: "ser", argument: .none, title: "제목")))
            #expect(workflow.object(uid: "A")?.version == 1)
            #expect(workflow.object(uid: "B")?.config == .clipboard(AlfredClipboardOutput(text: "{query}!", autoPastes: true)))
            #expect(workflow.connections(from: "A", modifiers: .option) == [AlfredConnection(destinationUID: "B", modifiers: .option, modifierSubtext: "alt")])
            #expect(workflow.variables == ["k": "v"])
        }
    }

    @Test func parseDictionaryMatchesParseData() throws {
        let data = Data(fixturePlist.utf8)
        let dictionary = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let expected = try fixture()
        #expect(AlfredWorkflowParser.parse(dictionary: dictionary) == expected)
    }

    @Test func emptyDictionaryGivesEmptyWorkflow() {
        #expect(AlfredWorkflowParser.parse(dictionary: [:]) == AlfredWorkflow())
    }

    @Test func garbageDataThrowsInvalidPropertyList() {
        for garbage in [Data([0x00, 0xFF, 0xFE, 0x13, 0x37, 0x80]), Data("<plist><dict><key>a</key></plist>".utf8), Data()] {
            let error = #expect(throws: AlfredWorkflowParseError.self) {
                try AlfredWorkflowParser.parse(data: garbage)
            }
            guard case .invalidPropertyList(let reason)? = error else {
                Issue.record("invalidPropertyList 가 아니다: \(String(describing: error))")
                continue
            }
            #expect(!reason.isEmpty)
            #expect(error?.errorDescription?.isEmpty == false)
        }
    }

    @Test func nonDictionaryRootThrowsNotADictionary() throws {
        let xml = #"""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><array><string>a</string></array></plist>
        """#
        #expect(throws: AlfredWorkflowParseError.notADictionary) {
            try AlfredWorkflowParser.parse(data: Data(xml.utf8))
        }
        let serialized = try PropertyListSerialization.data(fromPropertyList: ["a", "b"], format: .xml, options: 0)
        #expect(throws: AlfredWorkflowParseError.notADictionary) {
            try AlfredWorkflowParser.parse(data: serialized)
        }
    }
}

@Suite("AlfredModifiers")
struct AlfredModifiersTests {
    @Test func bitValuesMatchNSEventModifierFlags() {
        #expect(AlfredModifiers.shift.rawValue == 131_072)
        #expect(AlfredModifiers.control.rawValue == 262_144)
        #expect(AlfredModifiers.option.rawValue == 524_288)
        #expect(AlfredModifiers.command.rawValue == 1_048_576)
        #expect(AlfredModifiers.function.rawValue == 8_388_608)
        #expect(AlfredModifiers(rawValue: 1_572_864) == [.command, .option])
    }

    @Test func modsKeyUsesFixedOrder() {
        #expect(AlfredModifiers().modsKey == "")
        #expect(AlfredModifiers.command.modsKey == "cmd")
        #expect(AlfredModifiers([.option, .command]).modsKey == "cmd+alt")
        #expect(AlfredModifiers([.shift, .option]).modsKey == "alt+shift")
        #expect(AlfredModifiers([.function, .shift, .control, .option, .command]).modsKey == "cmd+alt+ctrl+shift+fn")
    }

    @Test func initFromModsKey() {
        #expect(AlfredModifiers(modsKey: "cmd") == .command)
        #expect(AlfredModifiers(modsKey: "alt+cmd") == [.command, .option])
        #expect(AlfredModifiers(modsKey: "Option + Shift") == [.option, .shift])
        #expect(AlfredModifiers(modsKey: "command+control+fn") == [.command, .control, .function])
        #expect(AlfredModifiers(modsKey: "opt") == .option)
        #expect(AlfredModifiers(modsKey: "cmd+hyper") == nil)
        #expect(AlfredModifiers(modsKey: "") == [])
        // 왕복
        for modifiers: AlfredModifiers in [.command, [.option, .shift], [.command, .control, .function]] {
            #expect(AlfredModifiers(modsKey: modifiers.modsKey) == modifiers)
        }
    }

    @Test func symbolsUseMacOrder() {
        #expect(AlfredModifiers().symbols == "")
        #expect(AlfredModifiers([.command, .option]).symbols == "⌥⌘")
        #expect(AlfredModifiers([.function, .command, .shift, .option, .control]).symbols == "⌃⌥⇧⌘fn")
    }
}
