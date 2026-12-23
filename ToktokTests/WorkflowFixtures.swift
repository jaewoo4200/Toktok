import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 워크플로 테스트 하나가 쓰는 임시 환경: Alfred 폴더(`…/Alfred.alfredpreferences/workflows`), 톡톡 설치 폴더, 작업 폴더, 전용 UserDefaults 도메인.
///
/// WorkflowStore 의 캐시·데이터 폴더(`alfred_workflow_cache`/`alfred_workflow_data`)는 앱 전체가 함께 쓰는
/// `WorkflowStore.{cachesFolder,applicationSupportFolder}/Workflow Data/<번들 ID>` 에 만들어진다 (테스트 host 에서는 임시 폴더 아래,
/// `AppDataLocation`). 테스트끼리 섞이지 않게 픽스처의 번들 ID 에 테스트마다 다른 접두사(`com.jaewoolee.toktok.tests.<token>.`)를 붙이고
/// `cleanup()` 에서 그 폴더들만 지운다.
final class WorkflowTestEnvironment: @unchecked Sendable {
    let root: URL
    /// Alfred 환경설정의 workflows 폴더 (WorkflowStore 의 alfredWorkflowsFolder 로 넘긴다)
    let alfredFolder: URL
    /// `.alfredworkflow` 설치 폴더 (WorkflowStore 의 toktokWorkflowsFolder)
    let toktokFolder: URL
    /// 압축 파일, 스크립트 출력 파일 등을 두는 곳
    let scratch: URL
    let suiteName: String
    let defaults: UserDefaults
    let token: String
    private let dataFolderBases: [URL]

    init() throws {
        root = try TestSupport.makeTemporaryDirectory()
        alfredFolder = root.appendingPathComponent("Alfred.alfredpreferences/workflows", isDirectory: true)
        toktokFolder = root.appendingPathComponent("Toktok Workflows", isDirectory: true)
        scratch = root.appendingPathComponent("scratch", isDirectory: true)
        for folder in [alfredFolder, toktokFolder, scratch] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        token = String(UUID().uuidString.prefix(8)).lowercased()
        let suite = TestSupport.makeDefaults("workflows." + token)
        suiteName = suite.suiteName
        defaults = suite.defaults
        dataFolderBases = [
            WorkflowStore.applicationSupportFolder.appendingPathComponent("Workflow Data", isDirectory: true),
            WorkflowStore.cachesFolder.appendingPathComponent("Workflow Data", isDirectory: true),
        ]
    }

    /// 이 환경 전용 번들 ID
    func bundleID(_ name: String) -> String {
        "\(bundlePrefix)\(name)"
    }

    private var bundlePrefix: String { "com.jaewoolee.toktok.tests.\(token)." }

    /// 픽스처를 Alfred 폴더(기본) 또는 톡톡 폴더에 쓴다. 워크플로 폴더 URL 을 돌려준다.
    @discardableResult
    func write(_ fixture: WorkflowFixture, to source: InstalledWorkflow.Source = .alfred) throws -> URL {
        try fixture.write(into: source == .alfred ? alfredFolder : toktokFolder)
    }

    @MainActor
    func makeStore() -> WorkflowStore {
        // 지우기는 사용자 휴지통이 아니라 이 환경의 가짜 휴지통으로 (tests-9)
        let trash = root.appendingPathComponent("Trash", isDirectory: true)
        return WorkflowStore(defaults: defaults, toktokWorkflowsFolder: toktokFolder, alfredWorkflowsFolder: alfredFolder, moveToTrash: { url in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent + "-" + UUID().uuidString))
        })
    }

    /// 가짜 휴지통에 들어간 항목 수
    var trashedCount: Int {
        (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Trash").path).count) ?? 0
    }

    /// 스크립트가 줄을 덧붙일 출력 파일 (아직 만들지 않는다)
    func outputFile(_ name: String = "out.txt") -> URL {
        scratch.appendingPathComponent(name)
    }

    /// 파일의 줄들 (없으면 nil)
    func lines(of url: URL) -> [String]? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    /// 임시 폴더, UserDefaults 도메인의 값, 이 환경의 번들 ID 로 만들어진 워크플로 데이터 폴더를 지운다
    func cleanup() {
        let fm = FileManager.default
        try? fm.removeItem(at: root)
        // 메모리 도메인(InMemoryDefaults)이라 파일은 생기지 않는다. 값만 비운다.
        defaults.removePersistentDomain(forName: suiteName)
        for base in dataFolderBases {
            let entries = (try? fm.contentsOfDirectory(atPath: base.path)) ?? []
            for entry in entries where entry.hasPrefix(bundlePrefix) {
                try? fm.removeItem(at: base.appendingPathComponent(entry, isDirectory: true))
            }
        }
    }
}

/// 디스크에 쓸 워크플로 폴더 하나: info.plist 사전 + 덧붙일 파일들
struct WorkflowFixture {
    var dirName: String
    var info: [String: Any]
    /// 폴더 기준 상대 경로 → 내용
    var files: [String: Data] = [:]
    /// 실행 권한을 줄 파일들 (files 의 키)
    var executables: Set<String> = []

    /// `<root>/<dirName>/info.plist` (+ 파일들) 을 쓰고 폴더 URL 을 돌려준다
    @discardableResult
    func write(into root: URL) throws -> URL {
        let fm = FileManager.default
        let folder = root.appendingPathComponent(dirName, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try WorkflowPlist.data(info).write(to: folder.appendingPathComponent("info.plist"))
        for (path, data) in files {
            let url = folder.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            if executables.contains(path) {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        }
        return folder
    }
}

/// info.plist 조각을 만드는 도우미. 키 이름은 Alfred 5 info.plist 와 같다.
enum WorkflowPlist {
    /// 사전 → XML plist 데이터
    static func data(_ info: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    }

    static func workflow(
        bundleID: String,
        name: String,
        objects: [[String: Any]],
        connections: [String: [[String: Any]]] = [:],
        variables: [String: String] = [:],
        userConfiguration: [[String: Any]] = [],
        disabled: Bool = false
    ) -> [String: Any] {
        var info: [String: Any] = [
            "bundleid": bundleID,
            "name": name,
            "description": "\(name) fixture",
            "version": "1.0",
            "createdby": "toktok tests",
            "category": "Tools",
            "readme": "",
            "webaddress": "",
            "disabled": disabled,
            "objects": objects,
            "connections": connections,
            "uidata": [String: Any](),
        ]
        if !variables.isEmpty { info["variables"] = variables }
        if !userConfiguration.isEmpty { info["userconfigurationconfig"] = userConfiguration }
        return info
    }

    static func object(_ uid: String, _ type: String, _ config: [String: Any] = [:]) -> [String: Any] {
        ["uid": uid, "type": type, "version": 1, "config": config]
    }

    // MARK: 입력

    /// argument: 0 필수, 1 선택, 2 없음 / scriptArgType: 0 {query}, 1 argv / type: 0 bash
    static func scriptFilter(
        _ uid: String,
        keyword: String,
        argument: Int = 1,
        script: String,
        scriptArgType: Int = 1,
        type: Int = 0,
        title: String = "",
        subtext: String = "",
        alfredFiltersResults: Bool = false
    ) -> [String: Any] {
        object(uid, "alfred.workflow.input.scriptfilter", [
            "keyword": keyword,
            "withspace": true,
            "argumenttype": argument,
            "script": script,
            "scriptargtype": scriptArgType,
            "scriptfile": "",
            "type": type,
            "escaping": 102,
            "title": title,
            "subtext": subtext,
            "runningsubtext": "",
            "alfredfiltersresults": alfredFiltersResults,
            "alfredfiltersresultsmatchmode": 0,
            "queuemode": 1,
            "queuedelaymode": 0,
            "queuedelaycustom": 3,
            "queuedelayimmediatelyinitially": true,
            "argumenttrimmode": 0,
            "argumenttreatemptyqueryasnil": false,
        ])
    }

    static func keyword(_ uid: String, keyword: String, argument: Int, text: String, subtext: String) -> [String: Any] {
        object(uid, "alfred.workflow.input.keyword", [
            "keyword": keyword,
            "withspace": true,
            "argumenttype": argument,
            "text": text,
            "subtext": subtext,
        ])
    }

    /// items 는 Alfred 5 처럼 JSON 문자열로 넣는다
    static func listFilter(_ uid: String, keyword: String, argument: Int, title: String, subtext: String, items: [[String: Any]], fixedOrder: Bool) throws -> [String: Any] {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: items), as: UTF8.self)
        return object(uid, "alfred.workflow.input.listfilter", [
            "keyword": keyword,
            "withspace": true,
            "argumenttype": argument,
            "title": title,
            "subtext": subtext,
            "runningsubtext": "",
            "fixedorder": fixedOrder,
            "items": json,
        ])
    }

    /// argument: 0 없음, 1 선택 텍스트, 2 클립보드, 3 고정 텍스트(argumentText) / relatedAppsMode: 1 이면 relatedApps 가 앞에 있을 때만
    /// action: 0 워크플로로 전달, 1 Alfred 창 열기 (톡톡은 실행하지 않는다)
    static func hotkey(
        _ uid: String,
        keyCode: Int = 40,
        modifiers: AlfredModifiers = [.command, .option],
        keyString: String = "K",
        argument: Int = 0,
        argumentText: String = "",
        action: Int = 0,
        relatedApps: [String] = [],
        relatedAppsMode: Int = 0
    ) -> [String: Any] {
        var config: [String: Any] = [
            "hotkey": keyCode,
            "hotmod": modifiers.rawValue,
            "hotstring": keyString,
            "argument": argument,
            "argumenttext": argumentText,
            "action": action,
            "leftcursor": false,
            "modsmode": 0,
            "relatedAppsMode": relatedAppsMode,
        ]
        if !relatedApps.isEmpty { config["relatedApps"] = relatedApps }
        return object(uid, "alfred.workflow.trigger.hotkey", config)
    }

    // MARK: 액션 · 출력 · 유틸리티

    /// Run Script (bash argv 가 기본)
    static func script(_ uid: String, _ script: String, argType: Int = 1, type: Int = 0) -> [String: Any] {
        object(uid, "alfred.workflow.action.script", [
            "script": script,
            "scriptargtype": argType,
            "scriptfile": "",
            "type": type,
            "escaping": 102,
            "concurrently": false,
        ])
    }

    static func clipboard(_ uid: String, text: String = "{query}") -> [String: Any] {
        object(uid, "alfred.workflow.output.clipboard", [
            "clipboardtext": text,
            "autopaste": false,
            "transient": false,
            "ignoredynamicplaceholders": false,
        ])
    }

    static func argument(_ uid: String, argument: String, variables: [String: String]) -> [String: Any] {
        object(uid, "alfred.workflow.utility.argument", [
            "argument": argument,
            "passthroughargument": false,
            "variables": variables,
        ])
    }

    /// matchMode: 0 같음, 4 정규식 일치 (AlfredMatchMode)
    static func condition(_ uid: String, matchMode: Int, matchString: String, label: String) -> [String: Any] {
        [
            "uid": uid,
            "inputstring": "{query}",
            "matchmode": matchMode,
            "matchstring": matchString,
            "matchcasesensitive": false,
            "outputlabel": label,
        ]
    }

    static func conditional(_ uid: String, conditions: [[String: Any]]) -> [String: Any] {
        object(uid, "alfred.workflow.utility.conditional", [
            "conditions": conditions,
            "elselabel": "else",
            "hideelse": false,
        ])
    }

    static func filter(_ uid: String, matchMode: Int, matchString: String) -> [String: Any] {
        object(uid, "alfred.workflow.utility.filter", [
            "inputstring": "{query}",
            "matchmode": matchMode,
            "matchstring": matchString,
            "matchcasesensitive": false,
        ])
    }

    static func delay(_ uid: String, seconds: Double) -> [String: Any] {
        object(uid, "alfred.workflow.utility.delay", ["seconds": seconds])
    }

    static func junction(_ uid: String) -> [String: Any] {
        object(uid, "alfred.workflow.utility.junction")
    }

    /// 연결 하나. sourceOutput 은 조건 분기 출력의 uid (else 출력은 nil — Alfred 는 이 키를 쓰지 않는다)
    static func connection(_ destination: String, modifiers: AlfredModifiers = [], subtext: String = "", sourceOutput: String? = nil) -> [String: Any] {
        var connection: [String: Any] = [
            "destinationuid": destination,
            "modifiers": modifiers.rawValue,
            "modifiersubtext": subtext,
            "vitoclose": false,
        ]
        if let sourceOutput { connection["sourceoutputuid"] = sourceOutput }
        return connection
    }

    /// 사용자 설정 텍스트 필드 (Workflow Configuration)
    static func textField(_ variable: String, default value: String) -> [String: Any] {
        [
            "type": "textfield",
            "variable": variable,
            "label": variable,
            "description": "",
            "config": ["default": value, "required": false, "placeholder": "", "trim": true] as [String: Any],
        ]
    }
}

/// 테스트에서 쓰는 워크플로들
enum WorkflowFixtures {
    static let echoDir = "user.workflow.ECHO"
    static let keywordDir = "user.workflow.KEYWORD"
    static let listDir = "user.workflow.LIST"
    static let variablesDir = "user.workflow.VARS"
    static let hotkeyDir = "user.workflow.HOTKEY"
    static let hotkeyAlphaDir = "user.workflow.HOTKEY-ALPHA"
    static let hotkeyBetaDir = "user.workflow.HOTKEY-BETA"
    static let hotkeyGammaDir = "user.workflow.HOTKEY-GAMMA"
    static let utilitiesDir = "user.workflow.UTILS"
    static let extrasDir = "user.workflow.EXTRAS"

    /// 1×1 투명 PNG
    static let iconPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=")!

    /// (a)+(d) 스크립트 필터 "ech" (인자 선택, bash argv) → Run Script(인자와 변수 OUT_SUFFIX 를 $OUT 에 기록, 인자를 그대로 출력)
    /// → Arg and Vars → Conditional(c1: == "yes", c2: 정규식 ^re, else) → 각 가지의 스크립트가 "branch1"/"branch2"/"else" 를 $OUT 에 기록.
    /// ⌘ 연결은 클립보드 출력으로 간다 (테스트는 실행하지 않는다). 변수 OUT_SUFFIX="v", 사용자 설정 OUT(기본 "").
    static func echo(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        let filterScript = #"printf '{"items":[{"uid":"a","title":"hello %s","arg":"%s","autocomplete":"done","valid":true,"mods":{"cmd":{"arg":"cmd-%s","subtitle":"cmd"},"ctrl":{"arg":"ctrl-%s","subtitle":"ctrl"}}},{"title":"invalid","valid":false,"autocomplete":"auto"}]}' "$1" "$1" "$1" "$1""#
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("echo"),
            name: "Echo Test",
            objects: [
                WorkflowPlist.scriptFilter("sf", keyword: "ech", argument: 1, script: filterScript, title: "Echo", subtext: "echo something"),
                WorkflowPlist.script("run1", #"echo "$1|$OUT_SUFFIX" >> "$OUT"; printf '%s' "$1""#),
                WorkflowPlist.argument("argvars", argument: "{query}", variables: ["MYVAR": "mv-{query}"]),
                WorkflowPlist.conditional("cond", conditions: [
                    WorkflowPlist.condition("c1", matchMode: 0, matchString: "yes", label: "yes"),
                    WorkflowPlist.condition("c2", matchMode: 4, matchString: "^re", label: "starts with re"),
                ]),
                WorkflowPlist.script("branch1", #"echo "branch1" >> "$OUT""#),
                WorkflowPlist.script("branch2", #"echo "branch2" >> "$OUT""#),
                WorkflowPlist.script("else", #"echo "else" >> "$OUT""#),
                WorkflowPlist.clipboard("clip"),
            ],
            connections: [
                "sf": [
                    WorkflowPlist.connection("run1"),
                    WorkflowPlist.connection("clip", modifiers: .command, subtext: "Copy"),
                    // ⌃ 연결: 런처의 ⌃↩ 웹 검색(기본 켬)이 항목 고유 ⌃ 동작을 덮지 않는지 확인하는 데 쓴다
                    WorkflowPlist.connection("clip", modifiers: .control, subtext: "Ctrl copy"),
                ],
                "run1": [WorkflowPlist.connection("argvars")],
                "argvars": [WorkflowPlist.connection("cond")],
                "cond": [
                    WorkflowPlist.connection("branch1", sourceOutput: "c1"),
                    WorkflowPlist.connection("branch2", sourceOutput: "c2"),
                    WorkflowPlist.connection("else"),
                ],
            ],
            variables: ["OUT_SUFFIX": "v"],
            userConfiguration: [WorkflowPlist.textField("OUT", default: "")]
        )
        return WorkflowFixture(dirName: echoDir, info: info, files: ["icon.png": iconPNG])
    }

    /// (b) 키워드 "rem" (인자 필수, "Add {query}" / "sub") → bash 스크립트가 인자를 $OUT 에 기록
    static func keyword(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("keyword"),
            name: "Remember Test",
            objects: [
                WorkflowPlist.keyword("kw", keyword: "rem", argument: 0, text: "Add {query}", subtext: "sub"),
                WorkflowPlist.script("save", #"echo "$1" >> "$OUT""#),
            ],
            connections: ["kw": [WorkflowPlist.connection("save")]],
            userConfiguration: [WorkflowPlist.textField("OUT", default: "")]
        )
        return WorkflowFixture(dirName: keywordDir, info: info)
    }

    /// (c) 목록 필터 "lst" (인자 필수, 고정 순서) 항목 3개
    static func list(_ env: WorkflowTestEnvironment) throws -> WorkflowFixture {
        let items: [[String: Any]] = [
            ["title": "Blueberry muffin", "arg": "blue", "uid": "bb"],
            ["title": "Apple pie", "arg": "apple"],
            ["title": "Banana bread", "arg": "banana", "subtitle": "yellow"],
        ]
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("list"),
            name: "List Test",
            objects: [
                try WorkflowPlist.listFilter("lf", keyword: "lst", argument: 0, title: "Pick a dessert", subtext: "Type to filter", items: items, fixedOrder: true),
            ]
        )
        return WorkflowFixture(dirName: listDir, info: info)
    }

    /// (d) 변수 우선순위: 워크플로 변수 A/B/C, 사용자 설정 기본값 B/C
    static func variables(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("vars"),
            name: "Variables Test",
            objects: [WorkflowPlist.keyword("kw", keyword: "vars", argument: 2, text: "Vars", subtext: "")],
            variables: ["A": "plist-a", "B": "plist-b", "C": "plist-c"],
            userConfiguration: [
                WorkflowPlist.textField("B", default: "config-b"),
                WorkflowPlist.textField("C", default: "config-c"),
            ]
        )
        return WorkflowFixture(dirName: variablesDir, info: info)
    }

    /// (e) 핫키 트리거 → 지원하지 않는 객체 → 스크립트 ("after-unsupported" 를 $OUT 에 기록. 실행되면 안 된다)
    static func hotkey(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("hotkey"),
            name: "Hotkey Demo",
            objects: [
                WorkflowPlist.hotkey("hk"),
                // 미지원 객체 예시. 실제 객체 종류(System Command 등)를 쓰면 엔진이 실행하게 될 때 테스트가 시스템을 건드린다.
                WorkflowPlist.object("sys", "alfred.workflow.action.toktok-tests-unknown", ["command": 1]),
                WorkflowPlist.script("after", #"echo "after-unsupported" >> "$OUT""#),
            ],
            connections: [
                "hk": [WorkflowPlist.connection("sys")],
                "sys": [WorkflowPlist.connection("after")],
            ],
            userConfiguration: [WorkflowPlist.textField("OUT", default: "")]
        )
        return WorkflowFixture(dirName: hotkeyDir, info: info)
    }

    /// (f) 실행되는 핫키들: hk1 ⌥⌘K (고정 텍스트 "alpha") 와 hk2 ⌘Space (인자 없음, Spotlight 와 겹침) → 스크립트가 "alpha:$1" 을 $OUT 에 기록
    static func hotkeyAlpha(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("hotkey-alpha"),
            name: "Hotkey Alpha",
            objects: [
                WorkflowPlist.hotkey("hk1", argument: 3, argumentText: "alpha"),
                WorkflowPlist.hotkey("hk2", keyCode: 49, modifiers: .command, keyString: "Space", argument: 0),
                WorkflowPlist.script("save", #"echo "alpha:$1" >> "$OUT""#),
            ],
            connections: [
                "hk1": [WorkflowPlist.connection("save")],
                "hk2": [WorkflowPlist.connection("save")],
            ],
            userConfiguration: [WorkflowPlist.textField("OUT", default: "")]
        )
        return WorkflowFixture(dirName: hotkeyAlphaDir, info: info)
    }

    /// (g) hk1 ⌥⌘K (Alpha 와 같은 조합, 고정 텍스트 "beta"), hk3 ⌃⌥B 는 관련 앱(com.example.nobody)이 앞에 있을 때만, hk4 는 미설정
    ///     → 스크립트가 "beta:$1" 을 $OUT 에 기록
    static func hotkeyBeta(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("hotkey-beta"),
            name: "Hotkey Beta",
            objects: [
                WorkflowPlist.hotkey("hk1", argument: 3, argumentText: "beta"),
                WorkflowPlist.hotkey("hk3", keyCode: 11, modifiers: [.control, .option], keyString: "B", argument: 3, argumentText: "gated", relatedApps: ["com.example.nobody"], relatedAppsMode: 1),
                WorkflowPlist.hotkey("hk4", keyCode: 0, modifiers: [], keyString: ""),
                WorkflowPlist.script("save", #"echo "beta:$1" >> "$OUT""#),
            ],
            connections: [
                "hk1": [WorkflowPlist.connection("save")],
                "hk3": [WorkflowPlist.connection("save")],
            ],
            userConfiguration: [WorkflowPlist.textField("OUT", default: "")]
        )
        return WorkflowFixture(dirName: hotkeyBetaDir, info: info)
    }

    /// Gamma 의 hk7/hk8 이 같은 ⇧⌘D 를 나눠 쓰는 관련 앱
    static let gammaXcodeApp = "com.example.xcode"
    static let gammaSafariApp = "com.example.safari"

    /// (h) 등록하지 않거나 앞 앱에 따라 등록하는 핫키들 → 스크립트가 "gamma:$1" 을 $OUT 에 기록
    ///     hk5 ⌥⌘G 는 모르는 동작(action 9), hk6 은 수정키 없는 Space, hk7/hk8 은 같은 ⇧⌘D 를 관련 앱으로 나눈 것
    ///     (hk7 고정 텍스트 "xcode" 는 com.example.xcode 에서만, hk8 "safari" 는 com.example.safari 에서만)
    static func hotkeyGamma(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("hotkey-gamma"),
            name: "Hotkey Gamma",
            objects: [
                // 모르는 동작 값(action 9)은 등록하지 않는다. "Show Alfred"(1)는 WorkflowShowLauncherHotkeyTests 에서 본다.
                WorkflowPlist.hotkey("hk5", keyCode: 5, modifiers: [.command, .option], keyString: "G", argument: 3, argumentText: "alfred-window", action: 9),
                WorkflowPlist.hotkey("hk6", keyCode: 49, modifiers: [], keyString: "Space", argument: 3, argumentText: "bare"),
                WorkflowPlist.hotkey("hk7", keyCode: 2, modifiers: [.command, .shift], keyString: "D", argument: 3, argumentText: "xcode", relatedApps: [gammaXcodeApp], relatedAppsMode: 1),
                WorkflowPlist.hotkey("hk8", keyCode: 2, modifiers: [.command, .shift], keyString: "D", argument: 3, argumentText: "safari", relatedApps: [gammaSafariApp], relatedAppsMode: 1),
                WorkflowPlist.script("save", #"echo "gamma:$1" >> "$OUT""#),
            ],
            connections: [
                "hk5": [WorkflowPlist.connection("save")],
                "hk6": [WorkflowPlist.connection("save")],
                "hk7": [WorkflowPlist.connection("save")],
                "hk8": [WorkflowPlist.connection("save")],
            ],
            userConfiguration: [WorkflowPlist.textField("OUT", default: "")]
        )
        return WorkflowFixture(dirName: hotkeyGammaDir, info: info)
    }

    /// 유틸리티 체인들 (키워드 입력에서 출발):
    /// - uav: Arg and Vars("{query}-x", MYVAR="v-{query}") → 스크립트가 "$1|$MYVAR" 기록
    /// - udl: Delay 0.2초 → "delayed:$1" 기록
    /// - ufl: Filter(== "pass") → "filtered:$1" 기록
    /// - uerr: stderr 만 내고 exit 4 하는 스크립트
    /// - ucy: Junction j1 ↔ j2 순환
    /// - ujs: {"alfredworkflow": …} JSON 을 출력하는 스크립트 → 다음 스크립트가 "$1|$JV" 기록
    static func utilities(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        let jsonScript = #"printf '%s' '{"alfredworkflow":{"arg":"from-json","variables":{"JV":"jv"}}}'"#
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("utils"),
            name: "Utilities Test",
            objects: [
                WorkflowPlist.keyword("avk", keyword: "uav", argument: 1, text: "Arg and Vars", subtext: ""),
                WorkflowPlist.argument("av", argument: "{query}-x", variables: ["MYVAR": "v-{query}"]),
                WorkflowPlist.script("avs", #"echo "$1|$MYVAR" >> "$OUT""#),

                WorkflowPlist.keyword("dlk", keyword: "udl", argument: 1, text: "Delay", subtext: ""),
                WorkflowPlist.delay("dl", seconds: 0.2),
                WorkflowPlist.script("dls", #"echo "delayed:$1" >> "$OUT""#),

                WorkflowPlist.keyword("flk", keyword: "ufl", argument: 1, text: "Filter", subtext: ""),
                WorkflowPlist.filter("fl", matchMode: 0, matchString: "pass"),
                WorkflowPlist.script("fls", #"echo "filtered:$1" >> "$OUT""#),

                WorkflowPlist.keyword("errk", keyword: "uerr", argument: 1, text: "Error", subtext: ""),
                WorkflowPlist.script("errs", "echo boom >&2; exit 4"),

                WorkflowPlist.keyword("cyk", keyword: "ucy", argument: 1, text: "Cycle", subtext: ""),
                WorkflowPlist.junction("j1"),
                WorkflowPlist.junction("j2"),

                WorkflowPlist.keyword("jsk", keyword: "ujs", argument: 1, text: "JSON", subtext: ""),
                WorkflowPlist.script("jsout", jsonScript),
                WorkflowPlist.script("jsnext", #"echo "$1|$JV" >> "$OUT""#),
            ],
            connections: [
                "avk": [WorkflowPlist.connection("av")],
                "av": [WorkflowPlist.connection("avs")],
                "dlk": [WorkflowPlist.connection("dl")],
                "dl": [WorkflowPlist.connection("dls")],
                "flk": [WorkflowPlist.connection("fl")],
                "fl": [WorkflowPlist.connection("fls")],
                "errk": [WorkflowPlist.connection("errs")],
                "cyk": [WorkflowPlist.connection("j1")],
                "j1": [WorkflowPlist.connection("j2")],
                "j2": [WorkflowPlist.connection("j1")],
                "jsk": [WorkflowPlist.connection("jsout")],
                "jsout": [WorkflowPlist.connection("jsnext")],
            ],
            userConfiguration: [WorkflowPlist.textField("OUT", default: "")]
        )
        return WorkflowFixture(dirName: utilitiesDir, info: info)
    }

    /// 스크립트 필터의 오류·캐시 경우들:
    /// - bad: stderr + exit 2 / nonjson: JSON 이 아닌 출력 / quiet: 출력 없음 / need: 인자 필수
    /// - flt: "Alfred filters results" — 실행할 때마다 $OUT 에 한 줄 남기고 Alpha/Beta/Gamma 를 낸다
    static func extras(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        let filtered = #"echo run >> "$OUT"; printf '%s' '{"items":[{"title":"Alpha"},{"title":"Beta"},{"title":"Gamma"}]}'"#
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("extras"),
            name: "Extras Test",
            objects: [
                WorkflowPlist.scriptFilter("bad", keyword: "bad", script: "echo nope >&2; exit 2"),
                WorkflowPlist.scriptFilter("nonjson", keyword: "nonjson", script: "echo hello"),
                WorkflowPlist.scriptFilter("quiet", keyword: "quiet", script: "true"),
                WorkflowPlist.scriptFilter("need", keyword: "need", argument: 0, script: "exit 9", title: "Need input", subtext: ""),
                WorkflowPlist.scriptFilter("flt", keyword: "flt", argument: 1, script: filtered, alfredFiltersResults: true),
            ],
            userConfiguration: [WorkflowPlist.textField("OUT", default: "")]
        )
        return WorkflowFixture(dirName: extrasDir, info: info)
    }

    /// 워크플로 폴더를 `.alfredworkflow`(zip) 로 묶는다. keepParent 면 압축 안에 폴더 하나, 아니면 info.plist 가 맨 위.
    static func makeArchive(of folder: URL, at archive: URL, keepParent: Bool = true) throws {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k"] + (keepParent ? ["--keepParent"] : []) + [folder.path, archive.path]
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "ditto exit \(ditto.terminationStatus)"])
        }
    }
}
