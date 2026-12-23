import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 사용자 환경 동작을 기록만 하는 가짜
@MainActor
final class FakeWorkflowSystemActions: WorkflowSystemActions {
    private(set) var terminalCommands: [String] = []
    private(set) var terminalFolders: [URL] = []
    private(set) var systemCalls: [(command: AlfredSystemCommand, confirms: Bool)] = []
    var systemCommands: [AlfredSystemCommand] { systemCalls.map(\.command) }
    private(set) var sounds: [String] = []
    private(set) var spoken: [String] = []
    private(set) var keys: [(code: Int, modifiers: AlfredModifiers, count: Int)] = []
    private(set) var dialogs: [(title: String, buttons: [String])] = []
    /// 대화상자에서 고를 버튼 번호 (nil 이면 닫음)
    var dialogChoice: Int? = 0

    func runInTerminal(_ command: String) async throws { terminalCommands.append(command) }
    func openTerminal(at folder: URL) async throws { terminalFolders.append(folder) }
    func perform(_ command: AlfredSystemCommand, confirms: Bool) async throws { systemCalls.append((command, confirms)) }
    func playSound(named name: String, isSystemSound: Bool, in workflowFolder: URL) throws { sounds.append("\(isSystemSound ? "system" : "file"):\(name)") }
    func speak(_ text: String) { spoken.append(text) }
    func dispatchKey(keyCode: Int, modifiers: AlfredModifiers, count: Int) throws { keys.append((keyCode, modifiers, count)) }
    func chooseButton(title: String, message: String, buttons: [String]) async -> Int? {
        dialogs.append((title, buttons))
        return dialogChoice
    }
}

/// 확장 객체 실행 (workflows-19 유틸리티, 20 액션·출력, 21 External Trigger, 17 이어지는 입력 객체·Browse in Alfred).
/// 스크립트는 실제 bash 로 출력 파일($OUT)에 남기고, 사용자 환경 동작·런처는 가짜로 본다.
@Suite("WorkflowEngine extended objects", .serialized)
@MainActor
final class WorkflowExtendedObjectsTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let system = FakeWorkflowSystemActions()
    private let presenter = FakeLauncherPresenter()
    private let bridge = WorkflowLauncherBridge()
    private let engine: WorkflowEngine
    private let workflow: InstalledWorkflow
    private let output: URL
    private var chainRequests: [WorkflowChainRequest] = []
    /// 엔진이 보낸 실패 알림 (실제 알림 센터 대신)
    private let notifier = NotificationRecorder()
    private var notifications: [(title: String, body: String)] { notifier.posted }

    @MainActor
    final class NotificationRecorder {
        var posted: [(title: String, body: String)] = []
    }

    private static func obj(_ uid: String, _ type: String, _ config: [String: Any] = [:]) -> [String: Any] {
        WorkflowPlist.object(uid, type, config)
    }

    private static func save(_ uid: String, label: String) -> [String: Any] {
        WorkflowPlist.script(uid, #"echo "\#(label):$1|${v-}|${split1-}${split2-}" >> "$OUT""#)
    }

    init() throws {
        let env = try WorkflowTestEnvironment()
        let objects: [[String: Any]] = [
            Self.obj("upper", "alfred.workflow.utility.transform", ["type": 1]),
            Self.obj("regex", "alfred.workflow.utility.replace", ["matchmode": 1, "matchstring": "(\\d+)", "replacestring": "<$1>", "regexcaseinsensitive": false, "regexmultiline": false]),
            Self.obj("splitargs", "alfred.workflow.utility.split", ["delimiter": ",", "outputas": 1, "trimarguments": true, "discardemptyarguments": true, "variableprefix": "split"]),
            Self.obj("splitvars", "alfred.workflow.utility.split", ["delimiter": ",", "outputas": 0, "trimarguments": true, "discardemptyarguments": true, "variableprefix": "split"]),
            Self.obj("join", "alfred.workflow.utility.joinargs", ["delimiter": "+"]),
            Self.obj("rand", "alfred.workflow.utility.random", ["type": 1, "minnumber": "{query}", "maxnumber": "{query}", "words": ""]),
            Self.obj("calc", "alfred.workflow.utility.expression", ["expression": "{query} * 2"]),
            Self.obj("json", "alfred.workflow.utility.json", ["json": #"{"alfredworkflow": {"arg": "{query}!", "variables": {"v": "json"}, "config": {"script": "echo cfg:$1 >> \"$OUT\""}}}"#]),
            WorkflowPlist.script("cfgtarget", #"echo "plain:$1" >> "$OUT""#),
            Self.obj("file", "alfred.workflow.utility.file", ["outputfileuti": true, "fileutivariablename": ""]),
            Self.obj("dialog", "alfred.workflow.utility.dialog", ["title": "Pick {query}", "description": "", "button1": "One", "button2": "Two", "button3": ""]),
            Self.obj("hide", "alfred.workflow.utility.hidealfred", ["unstackview": false]),
            Self.obj("show", "alfred.workflow.utility.showalfred", ["argument": "todo {query}", "leftcursor": true]),
            Self.obj("term", "alfred.workflow.action.terminalcommand", ["script": "echo {query}", "escaping": 1]),
            Self.obj("termraw", "alfred.workflow.action.terminalcommand", ["script": "echo {query} {var:x}", "escaping": 0]),
            Self.obj("termwhole", "alfred.workflow.action.terminalcommand", ["script": "{query}", "escaping": 0]),
            Self.obj("lockconfirm", "alfred.workflow.action.systemcommand", ["command": 6, "confirm": true]),
            Self.obj("browse", "alfred.workflow.action.browseinterminal", ["path": ""]),
            Self.obj("lock", "alfred.workflow.action.systemcommand", ["command": 6, "confirm": false]),
            Self.obj("write", "alfred.workflow.output.writefile", ["filename": "notes/{var:name}", "filetext": "{query}\n", "type": 2, "relativepathmode": 1, "adduuid": false, "createintermediatefolders": true, "allowemptyfiles": false, "ignoredynamicplaceholders": false]),
            Self.obj("writevar", "alfred.workflow.output.writefile", ["filename": "{var:name}", "filetext": "{query}", "type": 1, "relativepathmode": 1]),
            Self.obj("writeabs", "alfred.workflow.output.writefile", ["filename": env.scratch.appendingPathComponent("docs/{query}.txt").path, "filetext": "{query}", "type": 1, "relativepathmode": 1, "createintermediatefolders": true]),
            Self.obj("writejoin", "alfred.workflow.output.writefile", ["filename": env.scratch.appendingPathComponent("docs/{var:a}{query}.txt").path, "filetext": "{query}", "type": 1, "relativepathmode": 1, "createintermediatefolders": true]),
            Self.obj("writecache", "alfred.workflow.output.writefile", ["filename": "c.txt", "filetext": "{query}", "type": 1, "relativepathmode": -1, "createintermediatefolders": true]),
            Self.obj("sound", "alfred.workflow.output.playsound", ["soundname": "Basso", "systemsound": true]),
            Self.obj("speak", "alfred.workflow.output.speak", ["text": "", "usevoiceover": false]),
            Self.obj("key", "alfred.workflow.output.dispatchkeycombo", ["keychar": "v", "keycode": -1, "keymod": 1_048_576, "count": 2, "overridewithargument": false]),
            Self.obj("call", "alfred.workflow.output.callexternaltrigger", ["externaltriggerid": "incoming", "workflowbundleid": "self", "passinputasargument": true, "passvariables": true]),
            Self.obj("ext", "alfred.workflow.trigger.external", ["triggerid": "incoming", "availableviaurlhandler": true]),
            Self.obj("locked", "alfred.workflow.trigger.external", ["triggerid": "private"]),
            WorkflowPlist.scriptFilter("chained", keyword: "", script: "echo '{\"items\":[]}'"),
            Self.obj("browsealfred", "alfred.workflow.action.browseinalfred"),
            Self.save("s1", label: "out"),
            Self.save("exists", label: "exists"),
            Self.save("missing", label: "missing"),
            Self.save("b1", label: "button1"),
            Self.save("b2", label: "button2"),
            Self.save("extout", label: "ext"),
            Self.save("lockedout", label: "locked"),
        ]
        var connections: [String: [[String: Any]]] = [:]
        for uid in ["upper", "regex", "splitargs", "splitvars", "join", "rand", "calc"] { connections[uid] = [WorkflowPlist.connection("s1")] }
        connections["json"] = [WorkflowPlist.connection("cfgtarget")]
        connections["file"] = [WorkflowPlist.connection("exists", sourceOutput: "fileexists"), WorkflowPlist.connection("missing")]
        connections["dialog"] = [WorkflowPlist.connection("b1", sourceOutput: "_button1"), WorkflowPlist.connection("b2", sourceOutput: "_button2")]
        connections["ext"] = [WorkflowPlist.connection("extout")]
        connections["locked"] = [WorkflowPlist.connection("lockedout")]
        let info = WorkflowPlist.workflow(bundleID: env.bundleID("extended"), name: "Extended", objects: objects, connections: connections)
        try env.write(WorkflowFixture(dirName: "user.workflow.EXTENDED", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.EXTENDED"))
        store.setEnabled(true, for: workflow)
        let output = env.outputFile()
        store.setVariable("OUT", value: output.path, for: workflow)
        self.env = env
        self.store = store
        self.workflow = workflow
        self.output = output
        bridge.attach(presenter: presenter, coordinator: nil)
        engine = WorkflowEngine(
            store: store, bridge: bridge, pasteboard: NSPasteboard(name: NSPasteboard.Name("toktok.tests.ext.\(env.token)")), system: system,
            notify: { [notifier] title, body in notifier.posted.append((title, body)) }
        )
        bridge.chainHandler = { [weak self] request in
            self?.chainRequests.append(request)
            return "» \(request.arg)"
        }
    }

    deinit {
        env.cleanup()
    }

    private var lines: [String] { env.lines(of: output) ?? [] }

    /// 객체 하나로 들어가는 가짜 출발점에서 실행
    private func run(_ uid: String, arg: [String], variables: [String: String] = [:]) async throws {
        var info = workflow.workflow
        info.connections["⟨test⟩"] = [AlfredConnection(destinationUID: uid)]
        let patched = InstalledWorkflow(id: workflow.id, folder: workflow.folder, source: workflow.source, workflow: info, iconPath: nil)
        try await engine.runChain(from: "⟨test⟩", in: patched, arg: arg, variables: variables)
    }

    // MARK: - workflows-19 유틸리티

    @Test func textUtilities() async throws {
        try await run("upper", arg: ["abc"])
        try await run("regex", arg: ["a1b22"])
        try await run("splitargs", arg: [" x , ,y "])
        try await run("splitvars", arg: ["p,q"])
        try await run("join", arg: ["m", "n"])
        try await run("rand", arg: ["7"])
        try await run("calc", arg: ["21"])
        #expect(lines == ["out:ABC||", "out:a<1>b<22>||", "out:x||", "out:p,q||pq", "out:m+n||", "out:7||", "out:42||"])
    }

    @Test func splitArgumentsBecomeSeparateArgv() async throws {
        var info = workflow.workflow
        info.connections["⟨test⟩"] = [AlfredConnection(destinationUID: "splitargs")]
        info.connections["splitargs"] = [AlfredConnection(destinationUID: "argc")]
        info.objects.append(WorkflowPlistParser.object(WorkflowPlist.script("argc", #"echo "argc=$#" >> "$OUT""#)))
        let patched = InstalledWorkflow(id: workflow.id, folder: workflow.folder, source: workflow.source, workflow: info, iconPath: nil)
        try await engine.runChain(from: "⟨test⟩", in: patched, arg: ["a,b,c"])
        #expect(lines == ["argc=3"])
    }

    @Test func jsonConfigurationSetsArgVariablesAndConfig() async throws {
        try await run("json", arg: [#"say "hi""#])
        #expect(lines == [#"cfg:say "hi"!"#])
    }

    @Test func fileConditionalBranchesOnExistence() async throws {
        let file = env.scratch.appendingPathComponent("present.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        try await run("file", arg: [file.path])
        try await run("file", arg: [env.scratch.appendingPathComponent("absent").path])
        #expect(lines == ["exists:\(file.path)||", "missing:\(env.scratch.appendingPathComponent("absent").path)||"])
    }

    @Test func dialogConditionalFollowsChosenButton() async throws {
        system.dialogChoice = 1
        try await run("dialog", arg: ["now"])
        #expect(system.dialogs.first?.title == "Pick now")
        #expect(system.dialogs.first?.buttons == ["One", "Two"], "빈 버튼은 보이지 않는다")
        system.dialogChoice = nil
        try await run("dialog", arg: ["cancel"])
        #expect(lines == ["button2:now||"], "닫으면 아무 가지도 타지 않는다")
    }

    @Test func hideAndShowAlfredUseLauncher() async throws {
        presenter.isVisible = true
        try await run("hide", arg: ["x"])
        #expect(!presenter.isVisible)
        try await run("show", arg: ["milk"])
        #expect(presenter.shownQueries == ["todo milk"])
        #expect(presenter.caretAtStartCount == 1)
    }

    // MARK: - workflows-20 액션·출력

    @Test func terminalAndSystemActionsGoThroughSystemHooks() async throws {
        try await run("term", arg: ["a b"])
        #expect(system.terminalCommands == [#"echo a\ b"#], "escaping 비트(공백)를 적용한다")
        try await run("termraw", arg: ["$HOME"], variables: ["x": "a'b"])
        #expect(system.terminalCommands.last == #"echo $HOME a'b"#, "이스케이프 비트가 없으면(escaping 0) 값을 그대로 넣는다 (Alfred 와 같다)")
        try await run("termwhole", arg: ["ls -la"])
        #expect(system.terminalCommands.last == "ls -la", "{query} 하나뿐인 템플릿은 친 명령을 그대로 실행한다")
        let file = env.scratch.appendingPathComponent("doc.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        try await run("browse", arg: [file.path])
        #expect(system.terminalFolders.map(\.standardizedFileURL.path) == [env.scratch.standardizedFileURL.path], "파일이면 그 폴더")
        try await run("lock", arg: [""])
        try await run("lockconfirm", arg: [""])
        #expect(system.systemCommands == [.lock, .lock])
        #expect(system.systemCalls.map(\.confirms) == [false, true], "워크플로의 confirm 을 넘긴다")
        try await run("sound", arg: [""])
        try await run("speak", arg: ["안녕"])
        try await run("key", arg: [""])
        #expect(system.sounds == ["system:Basso"])
        #expect(system.spoken == ["안녕"])
        #expect(system.keys.first?.code == 9 && system.keys.first?.modifiers == .command && system.keys.first?.count == 2)
    }

    @Test func writeFileAppendsWithoutClobbering() async throws {
        let target = workflow.folder.appendingPathComponent("notes/log.txt")
        try await run("write", arg: ["first"], variables: ["name": "log.txt"])
        try await run("write", arg: ["second"], variables: ["name": "log.txt"])
        #expect(try String(contentsOf: target, encoding: .utf8) == "first\nsecond\n", "relativepathmode 1 = 워크플로 폴더 기준")
    }

    @Test func writeFileRelativeBasesAndEscapes() async throws {
        try await run("writecache", arg: ["cached"])
        #expect(try String(contentsOf: store.cacheFolder(for: workflow).appendingPathComponent("c.txt"), encoding: .utf8) == "cached", "-1 = 캐시 폴더")
        // 치환한 값으로 기준 폴더 밖을 가리키면 거부한다
        await #expect(throws: (any Error).self) { try await self.run("write", arg: ["x"], variables: ["name": "../../escape.txt"]) }
        await #expect(throws: (any Error).self) { try await self.run("writevar", arg: ["x"], variables: ["name": "/tmp/toktok-escape-\(self.env.token).txt"]) }
        #expect(!FileManager.default.fileExists(atPath: "/tmp/toktok-escape-\(env.token).txt"), "치환한 절대 경로로는 쓰지 않는다")
        #expect(!FileManager.default.fileExists(atPath: workflow.folder.deletingLastPathComponent().appendingPathComponent("escape.txt").path))
        // plist 가 직접 준 절대 경로는 허용 (정적 함수 기본값)
        let absolute = env.scratch.appendingPathComponent("abs.txt").path
        #expect(try WorkflowEngine.writeFile(AlfredWriteFileOutput(fileName: absolute, mode: .overwrite), name: absolute, text: "ok", base: env.scratch) == absolute)
    }

    @Test func writeFileRejectsParentComponentInsertedIntoAbsoluteTemplate() async throws {
        // plist 의 절대 경로 템플릿(`~/Documents/{query}.txt` 같은 것)이라도 넣은 값에 '..' 이 있으면 쓰지 않는다
        try await run("writeabs", arg: ["ok"])
        #expect(try String(contentsOf: env.scratch.appendingPathComponent("docs/ok.txt"), encoding: .utf8) == "ok", "평범한 값은 템플릿 경로에 쓴다")
        await #expect(throws: (any Error).self) { try await self.run("writeabs", arg: ["../../.ssh/x"]) }
        await #expect(throws: (any Error).self) { try await self.run("writeabs", arg: [".."]) }
        #expect(!FileManager.default.fileExists(atPath: env.scratch.deletingLastPathComponent().appendingPathComponent(".ssh/x.txt").path))
        #expect(!FileManager.default.fileExists(atPath: env.scratch.appendingPathComponent("docs/...txt").path))
        // 이름 안의 점 두 개(경로 구성요소가 아닌 것)는 괜찮다
        try await run("writeabs", arg: ["a..b"])
        #expect(FileManager.default.fileExists(atPath: env.scratch.appendingPathComponent("docs/a..b.txt").path))
        #expect(WorkflowEngine.containsParentComponent("x/../y") && WorkflowEngine.containsParentComponent("..") && !WorkflowEngine.containsParentComponent("a..b"))
    }

    @Test func writeFileRejectsParentComponentFormedByAdjacentPlaceholders() async throws {
        // 값 하나씩은 '..' 이 아니어도 붙어 있는 자리 표시자가 이어져 '..' 이 되면 쓰지 않는다 ("x/." + "./y" = "x/../y")
        try await run("writejoin", arg: ["b"], variables: ["a": "a"])
        #expect(FileManager.default.fileExists(atPath: env.scratch.appendingPathComponent("docs/ab.txt").path), "평범한 값은 이어 붙여 쓴다")
        await #expect(throws: (any Error).self) { try await self.run("writejoin", arg: ["./y"], variables: ["a": "x/."]) }
        #expect(!FileManager.default.fileExists(atPath: env.scratch.appendingPathComponent("docs/y.txt").path))
        // 점 둘이 이어져도 뒤에 글자가 붙으면 경로 성분 '..' 이 아니다 ("." + "." + ".txt" = "...txt")
        try await run("writejoin", arg: ["."], variables: ["a": "."])
        #expect(FileManager.default.fileExists(atPath: env.scratch.appendingPathComponent("docs/...txt").path))
        #expect(WorkflowEngine.parentComponentCount("../a/../b") == 2 && WorkflowEngine.parentComponentCount("a..b/c") == 0)
    }

    @Test func writeFileKeepsSymlinkAndPermissions() throws {
        let real = env.scratch.appendingPathComponent("real.txt")
        try "a".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real.path)
        let link = env.scratch.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        for mode in [AlfredWriteFileMode.append, .overwrite, .prepend] {
            _ = try WorkflowEngine.writeFile(AlfredWriteFileOutput(fileName: "link.txt", mode: mode), name: "link.txt", text: "z", base: env.scratch, allowsOutsideBase: false)
        }
        #expect((try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType) == .typeSymbolicLink, "링크는 링크로 남는다")
        #expect((try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int) == 0o600, "권한을 되돌리지 않는다")
        #expect(try String(contentsOf: real, encoding: .utf8) == "zz")
    }

    @Test func shellQuoting() {
        #expect(WorkflowShell.quoted("/tmp/a b") == "'/tmp/a b'")
        #expect(WorkflowShell.quoted("$(x)`y`") == "'$(x)`y`'")
        #expect(WorkflowShell.quoted("it's") == #"'it'\''s'"#)
    }

    @Test func writeFileModes() throws {
        let base = env.scratch
        let file = base.appendingPathComponent("m.txt")
        try "old".write(to: file, atomically: true, encoding: .utf8)
        var output = AlfredWriteFileOutput(fileName: "m.txt", text: "", mode: .skip)
        #expect(try WorkflowEngine.writeFile(output, name: "m.txt", text: "new", base: base) == file.path)
        #expect(try String(contentsOf: file, encoding: .utf8) == "old", "건너뜀이면 원본을 덮어쓰지 않는다")
        output.mode = .prepend
        _ = try WorkflowEngine.writeFile(output, name: "m.txt", text: "new-", base: base)
        #expect(try String(contentsOf: file, encoding: .utf8) == "new-old")
        output.mode = .overwrite
        _ = try WorkflowEngine.writeFile(output, name: "m.txt", text: "z", base: base)
        #expect(try String(contentsOf: file, encoding: .utf8) == "z")
        #expect(try WorkflowEngine.writeFile(output, name: "m.txt", text: "", base: base) == nil, "빈 글은 쓰지 않는다")
        output.allowsEmptyFiles = true
        output.addsUUID = true
        let withUUID = try #require(try WorkflowEngine.writeFile(output, name: "u.txt", text: "", base: base))
        #expect(withUUID.hasSuffix(".txt") && withUUID.contains("u-"))
    }

    @Test func webSearchURLs() {
        #expect(WorkflowEngine.webSearchURL(searcherCode: "awgo", query: "a b").absoluteString == "https://www.google.com/search?q=a%20b")
        #expect(WorkflowEngine.webSearchURL(searcherCode: "awty", query: "x").absoluteString == "https://www.youtube.com/results?search_query=x")
        #expect(WorkflowEngine.webSearchURL(searcherCode: nil, query: "x").host() == "www.google.com")
    }

    // MARK: - workflows-21 External Trigger

    @Test func callExternalTriggerRunsTargetTrigger() async throws {
        try await run("call", arg: ["payload"], variables: ["v": "carried"])
        #expect(lines == ["ext:payload|carried|"])
    }

    @Test func runTriggerURLRunsOnlyTriggersAvailableViaURL() async throws {
        let bundle = workflow.workflow.bundleID
        #expect(engine.handleExternalTriggerURL(URL(string: "toktok://runtrigger/\(bundle)/incoming/?argument=hello%20there")!))
        await TestSupport.waitUntil("URL 체인") { self.lines == ["ext:hello there||"] }
        #expect(engine.handleExternalTriggerURL(URL(string: "toktok://runtrigger/\(bundle)/private/?argument=no")!), "거절해도 처리한 URL 이다")
        #expect(notifications.count == 1, "거절은 알림 하나로 알린다 (가짜 알림)")
        // 순서로 맞춘다: 허용 URL 을 하나 더 보내 그 결과가 나온 뒤에도 거절한 트리거의 줄이 없어야 한다
        #expect(engine.handleExternalTriggerURL(URL(string: "toktok://runtrigger/\(bundle)/incoming/?argument=after")!))
        await TestSupport.waitUntil("뒤 URL 체인") { self.lines.count == 2 }
        #expect(lines == ["ext:hello there||", "ext:after||"], "URL 로 부를 수 있게 하지 않은 트리거는 돌지 않는다")
        #expect(!engine.handleExternalTriggerURL(URL(string: "toktok://other/x")!))
    }

    @Test func runTriggerURLIgnoresVariables() async throws {
        let bundle = workflow.workflow.bundleID
        // URL 의 var: 변수는 받지 않는다 (웹 페이지가 스크립트 환경 변수를 정하지 못하게)
        #expect(engine.handleExternalTriggerURL(URL(string: "toktok://runtrigger/\(bundle)/incoming/?argument=a&var:v=evil&var:BASH_ENV=x")!))
        await TestSupport.waitUntil("URL 체인") { self.lines == ["ext:a||"] }
    }

    @Test func sessionVariablesCannotOverrideProtectedEnvironment() throws {
        let env = WorkflowEnvironment.make(for: workflow, store: store, sessionVariables: [
            "PATH": "/evil", "BASH_ENV": "/evil.sh", "DYLD_INSERT_LIBRARIES": "/x.dylib", "PYTHONSTARTUP": "/x.py", "page": "2",
        ])
        #expect(env["PATH"] == nil, "PATH 는 실행기가 채운다")
        #expect(env["BASH_ENV"] == nil)
        #expect(env["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(env["PYTHONSTARTUP"] == nil)
        #expect(env["page"] == "2", "보통 이름은 그대로")
        #expect(env["OUT"] == output.path, "워크플로 작성자의 변수는 그대로")
    }

    @Test func disabledWorkflowTriggerIsNotFound() async throws {
        store.setEnabled(false, for: workflow)
        #expect(engine.externalTrigger(bundleID: workflow.workflow.bundleID, triggerID: "incoming") == nil)
    }

    // MARK: - workflows-17 이어지는 입력 객체

    @Test func actionChainContinuesIntoInputObjectInLauncher() async throws {
        try await run("chained", arg: ["next step"], variables: ["list": "groceries"])
        let request = try #require(chainRequests.first)
        #expect(request.objectUID == "chained")
        #expect(request.arg == "next step")
        #expect(request.variables["list"] == "groceries")
        #expect(presenter.shownQueries == ["» next step"])
        #expect(!request.isSensitive, "평소 흐름은 민감 표식 없이")
    }

    @Test func sensitiveValueStaysSensitiveWhenTheChainContinuesInTheLauncher() async throws {
        // 클립보드·선택에서 시작한 흐름이 체인 중간에 입력 객체로 이어져도 민감 표식을 잇는다 (그 결과를 실행할 때 로그에 원문을 남기지 않게)
        var info = workflow.workflow
        info.connections["⟨test⟩"] = [AlfredConnection(destinationUID: "chained")]
        let patched = InstalledWorkflow(id: workflow.id, folder: workflow.folder, source: workflow.source, workflow: info, iconPath: nil)
        try await engine.runChain(from: "⟨test⟩", in: patched, value: WorkflowEngine.StreamValue(arg: ["비밀"], variables: [:], isSensitive: true))
        let request = try #require(chainRequests.first)
        #expect(request.arg == "비밀")
        #expect(request.isSensitive)
    }

    @Test func browseInAlfredOpensFolderPath() async throws {
        let file = env.scratch.appendingPathComponent("b.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        try await run("browsealfred", arg: [file.path])
        #expect(presenter.shownQueries == [(env.scratch.path as NSString).abbreviatingWithTildeInPath + "/"])
    }
}

/// 테스트용: 사전 → AlfredObject (파서를 그대로 쓴다)
enum WorkflowPlistParser {
    static func object(_ raw: [String: Any]) -> AlfredObject {
        AlfredWorkflowParser.parse(dictionary: ["objects": [raw]]).objects[0]
    }
}

/// 실제 System Command 경로의 확인 분기: 확인 창·톡톡 설정·실행을 가짜로 바꿔 끼워 본다 (실제 명령은 실행하지 않는다)
@Suite("LiveWorkflowSystemActions confirm")
@MainActor
struct LiveWorkflowSystemActionsConfirmTests {
    @MainActor
    final class Recorder {
        var confirmed: [String] = []
        var ran: [SystemCommand] = []
        var settingsConfirm: Set<SystemCommand> = []
        var cancels = false
    }

    private let recorder = Recorder()

    private func makeActions() -> LiveWorkflowSystemActions {
        let recorder = self.recorder
        return LiveWorkflowSystemActions(
            confirm: { title in
                recorder.confirmed.append(title)
                if recorder.cancels { throw ActionError.failed("취소") }
            },
            settingsNeedConfirmation: { recorder.settingsConfirm.contains($0) },
            runSystemCommand: { recorder.ran.append($0) }
        )
    }

    @Test func workflowConfirmAsksOnceWhenSettingsDoNot() async throws {
        try await makeActions().perform(.lock, confirms: true)
        #expect(recorder.confirmed == ["Lock"])
        #expect(recorder.ran == [.lockScreen])
    }

    @Test func settingsConfirmationIsLeftToSystemCommandAction() async throws {
        recorder.settingsConfirm = [.restart]
        try await makeActions().perform(.restart, confirms: true)
        #expect(recorder.confirmed.isEmpty, "설정이 묻는 명령은 실행 경로(SystemCommandAction)가 한 번만 묻는다")
        #expect(recorder.ran == [.restart])
    }

    @Test func noConfirmRunsDirectly() async throws {
        try await makeActions().perform(.sleepDisplays, confirms: false)
        #expect(recorder.confirmed.isEmpty)
        #expect(recorder.ran == [.sleepDisplays])
    }

    @Test func cancelledConfirmationDoesNotRun() async throws {
        recorder.cancels = true
        await #expect(throws: (any Error).self) { try await makeActions().perform(.emptyTrash, confirms: true) }
        #expect(recorder.ran.isEmpty)
    }

    @Test func showTrashGoesThroughToktokSystemCommand() async throws {
        recorder.settingsConfirm = [.showTrash]
        try await makeActions().perform(.showTrash, confirms: false)
        #expect(recorder.ran == [.showTrash], "휴지통 보기도 톡톡 내장 명령 경로 (확인 설정이 적용된다)")
    }

    @Test func everyAlfredCommandMapsToToktokCommand() {
        for command in AlfredSystemCommand.allCases {
            #expect(LiveWorkflowSystemActions.toktokCommand(command) != nil, "\(command.title)")
        }
    }
}
