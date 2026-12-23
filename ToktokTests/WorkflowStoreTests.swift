import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// WorkflowStore: 두 폴더(Alfred 환경설정, 톡톡 설치 폴더)를 훑고, 켜기/끄기·사용자 변수를 전용 UserDefaults 도메인에 둔다.
/// 실제 ~/Library 의 Alfred·톡톡 폴더는 읽지 않는다 (두 폴더를 모두 임시 폴더로 넘긴다).
@Suite("WorkflowStore")
@MainActor
final class WorkflowStoreTests {
    private let env: WorkflowTestEnvironment

    init() throws {
        env = try WorkflowTestEnvironment()
    }

    deinit {
        env.cleanup()
    }

    private func id(_ dir: String, _ source: InstalledWorkflow.Source = .alfred) -> String {
        "\(source.rawValue):\(dir)"
    }

    /// echo / keyword / list 를 Alfred 폴더에, hotkey 를 톡톡 폴더에 쓴다
    private func writeStandardFixtures() throws {
        try env.write(WorkflowFixtures.echo(env))
        try env.write(WorkflowFixtures.keyword(env))
        try env.write(WorkflowFixtures.list(env))
        try env.write(WorkflowFixtures.hotkey(env), to: .toktok)
    }

    private func require(_ store: WorkflowStore, _ dir: String, _ source: InstalledWorkflow.Source = .alfred) throws -> InstalledWorkflow {
        try #require(store.workflow(id: id(dir, source)), "\(dir) 를 찾지 못함")
    }

    // MARK: - 찾기

    @Test func discoversWorkflowsInBothFolders() throws {
        try writeStandardFixtures()
        let fm = FileManager.default
        // 워크플로가 아닌 것들: info.plist 없는 폴더, 일반 파일, 숨김 폴더
        try fm.createDirectory(at: env.alfredFolder.appendingPathComponent("not-a-workflow"), withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: env.alfredFolder.appendingPathComponent("README.txt"))
        var hidden = WorkflowFixtures.keyword(env)
        hidden.dirName = ".hidden"
        try env.write(hidden)

        let store = env.makeStore()
        #expect(Set(store.workflows.map(\.id)) == [
            id(WorkflowFixtures.echoDir), id(WorkflowFixtures.keywordDir), id(WorkflowFixtures.listDir),
            id(WorkflowFixtures.hotkeyDir, .toktok),
        ])
        // 이름순
        #expect(store.workflows.map(\.name) == ["Echo Test", "Hotkey Demo", "List Test", "Remember Test"])
        #expect(store.unreadableFolders.isEmpty)
        #expect(store.alfredWorkflowsFolder?.path == env.alfredFolder.path)
        #expect(store.toktokWorkflowsFolder.path == env.toktokFolder.path)

        let echo = try require(store, WorkflowFixtures.echoDir)
        #expect(echo.source == .alfred)
        #expect(echo.folder.path == env.alfredFolder.appendingPathComponent(WorkflowFixtures.echoDir).path)
        #expect(echo.workflow.bundleID == env.bundleID("echo"))
        #expect(echo.dataFolderName == env.bundleID("echo"))
        #expect(echo.iconPath == echo.folder.appendingPathComponent("icon.png").path)
        #expect(echo.workflow.keywordBindings == [AlfredKeywordBinding(keyword: "ech", objectUID: "sf")])

        let keyword = try require(store, WorkflowFixtures.keywordDir)
        #expect(keyword.iconPath == nil)

        let hotkey = try require(store, WorkflowFixtures.hotkeyDir, .toktok)
        #expect(hotkey.source == .toktok)
        #expect(hotkey.folder.path == env.toktokFolder.appendingPathComponent(WorkflowFixtures.hotkeyDir).path)
        #expect(hotkey.workflow.hotkeyTriggers.map(\.uid) == ["hk"])
        #expect(hotkey.workflow.unsupportedObjectTypes == ["alfred.workflow.action.toktok-tests-unknown"])
        #expect(hotkey.workflow.keywordBindings.isEmpty)
    }

    @Test func nameFallsBackToFolderName() throws {
        var fixture = WorkflowFixtures.keyword(env)
        fixture.info["name"] = ""
        fixture.dirName = "user.workflow.NONAME"
        try env.write(fixture)

        let store = env.makeStore()
        #expect(store.workflows.map(\.name) == ["user.workflow.NONAME"])
    }

    @Test func dataFolderNameFallsBackToFolderNameWithoutBundleID() throws {
        var fixture = WorkflowFixtures.keyword(env)
        fixture.info["bundleid"] = ""
        try env.write(fixture)

        let store = env.makeStore()
        let keyword = try require(store, WorkflowFixtures.keywordDir)
        // 데이터 폴더는 만들지 않는다 (이름만 확인. 실제 ~/Library 에 번들 ID 없는 폴더를 남기지 않도록)
        #expect(keyword.dataFolderName == WorkflowFixtures.keywordDir)
    }

    @Test(arguments: [
        ("..", WorkflowFixtures.keywordDir),
        (".", WorkflowFixtures.keywordDir),
        ("../x", WorkflowFixtures.keywordDir),
        (".hidden", WorkflowFixtures.keywordDir),
        ("a/b", "a_b"),
        ("a:b", "a_b"),
    ])
    func dataFolderNameIsSanitized(bundleID: String, expected: String) throws {
        var fixture = WorkflowFixtures.keyword(env)
        fixture.info["bundleid"] = bundleID
        try env.write(fixture)

        let store = env.makeStore()
        let keyword = try require(store, WorkflowFixtures.keywordDir)
        // 폴더는 만들지 않고 이름만 본다 (실제 ~/Library 에 테스트 접두사 없는 폴더를 남기지 않도록)
        #expect(keyword.dataFolderName == expected)
    }

    @Test func unreadableInfoPlistIsReported() throws {
        try env.write(WorkflowFixtures.keyword(env))
        let fm = FileManager.default
        let broken = env.alfredFolder.appendingPathComponent("broken")
        try fm.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("this is not a plist".utf8).write(to: broken.appendingPathComponent("info.plist"))
        let arrayRoot = env.alfredFolder.appendingPathComponent("array-root")
        try fm.createDirectory(at: arrayRoot, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["a", "b"], format: .xml, options: 0)
            .write(to: arrayRoot.appendingPathComponent("info.plist"))

        let store = env.makeStore()
        #expect(store.unreadableFolders.sorted() == ["array-root", "broken"])
        #expect(store.workflows.map(\.id) == [id(WorkflowFixtures.keywordDir)])
    }

    @Test func reloadPicksUpNewFoldersDisabled() throws {
        let store = env.makeStore()
        #expect(store.workflows.isEmpty)

        try env.write(WorkflowFixtures.keyword(env))
        #expect(store.workflows.isEmpty, "reload 전에는 그대로")
        store.reload()
        let keyword = try require(store, WorkflowFixtures.keywordDir)
        #expect(!store.isEnabled(keyword))
    }

    @Test func missingFoldersYieldNoWorkflows() {
        let missing = env.root.appendingPathComponent("does-not-exist", isDirectory: true)
        let store = WorkflowStore(defaults: env.defaults, toktokWorkflowsFolder: missing, alfredWorkflowsFolder: missing)
        #expect(store.workflows.isEmpty)
        #expect(store.unreadableFolders.isEmpty)
    }

    // MARK: - 켜기 / 끄기

    @Test func newWorkflowsAreDisabled() throws {
        try writeStandardFixtures()
        let store = env.makeStore()
        #expect(store.workflows.count == 4)
        #expect(store.workflows.allSatisfy { !store.isEnabled($0) })
        #expect(store.enabledWorkflows.isEmpty)
        #expect(store.enabledKeywords.isEmpty)
        #expect(store.bindings(for: "ech").isEmpty)
    }

    @Test func enabledStatePersistsAcrossInstances() throws {
        try writeStandardFixtures()
        let store = env.makeStore()
        let echo = try require(store, WorkflowFixtures.echoDir)

        store.setEnabled(true, for: echo)
        #expect(store.isEnabled(echo))
        #expect(env.defaults.stringArray(forKey: "workflows.enabled") == [echo.id])

        let second = env.makeStore()
        #expect(second.isEnabled(try require(second, WorkflowFixtures.echoDir)))
        #expect(!second.isEnabled(try require(second, WorkflowFixtures.keywordDir)))
        #expect(second.enabledWorkflows.map(\.id) == [echo.id])

        second.setEnabled(false, for: echo)
        #expect(env.defaults.stringArray(forKey: "workflows.enabled") == [])
        #expect(!env.makeStore().isEnabled(echo))
    }

    @Test func workflowDisabledInPlistStaysOff() throws {
        var fixture = WorkflowFixtures.keyword(env)
        fixture.info["disabled"] = true
        try env.write(fixture)

        let store = env.makeStore()
        let keyword = try require(store, WorkflowFixtures.keywordDir)
        store.setEnabled(true, for: keyword)
        #expect(!store.isEnabled(keyword))
        #expect(store.enabledKeywords.isEmpty)
        #expect(store.bindings(for: "rem").isEmpty)
    }

    @Test func enabledKeywordsAreLowercasedAndOnlyForEnabledWorkflows() throws {
        try writeStandardFixtures()
        let mixed = WorkflowFixture(dirName: "user.workflow.MIXED", info: WorkflowPlist.workflow(
            bundleID: env.bundleID("mixed"),
            name: "Mixed Case",
            objects: [
                WorkflowPlist.keyword("kw", keyword: "MiXed", argument: 1, text: "Mixed", subtext: ""),
                // 키워드가 공백뿐인 입력은 키워드로 치지 않는다
                WorkflowPlist.keyword("blank", keyword: "  ", argument: 1, text: "Blank", subtext: ""),
            ]
        ))
        try env.write(mixed)

        let store = env.makeStore()
        let mixedWorkflow = try require(store, "user.workflow.MIXED")
        store.setEnabled(true, for: mixedWorkflow)
        #expect(store.enabledKeywords == ["mixed"])

        store.setEnabled(true, for: try require(store, WorkflowFixtures.echoDir))
        store.setEnabled(true, for: try require(store, WorkflowFixtures.hotkeyDir, .toktok))
        #expect(store.enabledKeywords == ["mixed", "ech"], "핫키 워크플로는 키워드가 없다")

        // 키워드 조회는 대소문자를 가리지 않고, 바인딩에는 원래 표기가 남는다
        let bindings = store.bindings(for: "MIXED")
        #expect(bindings.map(\.keyword) == ["MiXed"])
        #expect(bindings.map(\.object.uid) == ["kw"])
    }

    @Test func bindingsReturnWorkflowAndObjectOnlyWhileEnabled() throws {
        try writeStandardFixtures()
        let store = env.makeStore()
        let echo = try require(store, WorkflowFixtures.echoDir)
        store.setEnabled(true, for: echo)

        let bindings = store.bindings(for: "ech")
        #expect(bindings.count == 1)
        let binding = try #require(bindings.first)
        #expect(binding.workflow.id == echo.id)
        #expect(binding.object.uid == "sf")
        #expect(binding.keyword == "ech")
        guard case .scriptFilter(let input) = binding.object.config else {
            Issue.record("스크립트 필터가 아님: \(binding.object.config.displayName)")
            return
        }
        #expect(input.argument == .optional)
        #expect(input.script.argumentMode == .argv)
        #expect(input.script.type == .bash)

        #expect(store.bindings(for: "rem").isEmpty, "꺼진 워크플로")
        #expect(store.bindings(for: "nope").isEmpty)

        store.setEnabled(false, for: echo)
        #expect(store.bindings(for: "ech").isEmpty)
    }

    /// 키워드를 사용자 설정 항목으로 두는 Alfred 워크플로: keyword "{var:keyword}" + 설정 변수 keyword(기본 "gh")
    @Test func keywordVariablesAreSubstituted() throws {
        let fixture = WorkflowFixture(dirName: "user.workflow.VARKEY", info: WorkflowPlist.workflow(
            bundleID: env.bundleID("varkey"),
            name: "Variable Keyword",
            objects: [
                WorkflowPlist.scriptFilter("sf", keyword: "{var:keyword}", script: "echo '{\"items\":[]}'"),
                // 정의되지 않은 변수만 든 키워드는 빈 문자열이 되어 빠진다
                WorkflowPlist.keyword("missing", keyword: "{var:nope}", argument: 1, text: "Missing", subtext: ""),
            ],
            userConfiguration: [WorkflowPlist.textField("keyword", default: "gh")]
        ))
        try env.write(fixture)
        let store = env.makeStore()
        let workflow = try require(store, "user.workflow.VARKEY")
        #expect(store.enabledKeywords.isEmpty, "켜기 전")

        store.setEnabled(true, for: workflow)
        #expect(store.enabledKeywords == ["gh"])
        #expect(store.keywordBindings(of: workflow) == [AlfredKeywordBinding(keyword: "gh", objectUID: "sf")])
        let bindings = store.bindings(for: "gh")
        #expect(bindings.map(\.keyword) == ["gh"], "바인딩에도 치환한 키워드가 들어간다 (자동완성 접두에 쓰인다)")
        #expect(bindings.map(\.object.uid) == ["sf"])
        #expect(store.bindings(for: "GH").map(\.object.uid) == ["sf"])
        #expect(store.bindings(for: "{var:keyword}").isEmpty)
        #expect(store.bindings(for: "").isEmpty)

        // 사용자가 설정 창에서 바꾸면 그 값을 따른다
        store.setVariable("keyword", value: "Hub", for: workflow)
        #expect(store.enabledKeywords == ["hub"])
        #expect(store.bindings(for: "hub").map(\.keyword) == ["Hub"])
        #expect(store.bindings(for: "gh").isEmpty)

        // 비우면 그 키워드는 없다
        store.setVariable("keyword", value: "  ", for: workflow)
        #expect(store.enabledKeywords.isEmpty)
        #expect(store.bindings(for: "gh").isEmpty)

        store.resetVariables(for: workflow)
        #expect(store.enabledKeywords == ["gh"])
    }

    @Test func keywordVariablesCanBeMixedWithText() throws {
        let fixture = WorkflowFixture(dirName: "user.workflow.MIXVAR", info: WorkflowPlist.workflow(
            bundleID: env.bundleID("mixvar"),
            name: "Mixed Variable Keyword",
            objects: [WorkflowPlist.keyword("kw", keyword: "{var:prefix}x", argument: 1, text: "Mixed", subtext: "")],
            variables: ["prefix": "ab"]
        ))
        try env.write(fixture)
        let store = env.makeStore()
        let workflow = try require(store, "user.workflow.MIXVAR")
        store.setEnabled(true, for: workflow)
        // 워크플로 변수(`variables`)도 치환에 쓰인다
        #expect(store.enabledKeywords == ["abx"])
        #expect(store.bindings(for: "abx").map(\.keyword) == ["abx"])
    }

    // MARK: - 변수

    @Test func resolvedVariablesFollowPrecedence() throws {
        try env.write(WorkflowFixtures.variables(env))
        let store = env.makeStore()
        let workflow = try require(store, WorkflowFixtures.variablesDir)

        // 워크플로 변수 < 사용자 설정 기본값
        #expect(store.resolvedVariables(for: workflow) == ["A": "plist-a", "B": "config-b", "C": "config-c"])
        #expect(store.overrides(for: workflow).isEmpty)

        // < 사용자가 바꾼 값 (설정에 없는 이름도 넣을 수 있다)
        store.setVariable("C", value: "user-c", for: workflow)
        store.setVariable("D", value: "user-d", for: workflow)
        #expect(store.resolvedVariables(for: workflow) == ["A": "plist-a", "B": "config-b", "C": "user-c", "D": "user-d"])
        #expect(store.overrides(for: workflow) == ["C": "user-c", "D": "user-d"])

        // 같은 도메인의 새 인스턴스도 덮어쓴 값을 읽는다
        let second = env.makeStore()
        #expect(second.overrides(for: workflow) == ["C": "user-c", "D": "user-d"])
        #expect(env.defaults.data(forKey: "workflows.variables") != nil)

        // nil 은 그 값만 지운다
        store.setVariable("D", value: nil, for: workflow)
        #expect(store.overrides(for: workflow) == ["C": "user-c"])

        store.resetVariables(for: workflow)
        #expect(store.overrides(for: workflow).isEmpty)
        #expect(store.resolvedVariables(for: workflow) == ["A": "plist-a", "B": "config-b", "C": "config-c"])
        #expect(env.makeStore().overrides(for: workflow).isEmpty)
    }

    @Test func variablesAreKeptPerWorkflow() throws {
        try env.write(WorkflowFixtures.variables(env))
        try env.write(WorkflowFixtures.keyword(env))
        let store = env.makeStore()
        let vars = try require(store, WorkflowFixtures.variablesDir)
        let keyword = try require(store, WorkflowFixtures.keywordDir)

        store.setVariable("OUT", value: "/tmp/x", for: keyword)
        #expect(store.resolvedVariables(for: keyword) == ["OUT": "/tmp/x"])
        #expect(store.resolvedVariables(for: vars)["OUT"] == nil)
    }

    @Test func scriptTimeoutDefaultsAndPersists() {
        let store = env.makeStore()
        #expect(store.scriptTimeout == 10)
        store.scriptTimeout = 2.5
        #expect(env.defaults.double(forKey: "workflows.scriptTimeout") == 2.5)
        #expect(env.makeStore().scriptTimeout == 2.5)
    }

    // MARK: - 환경 변수

    @Test func environmentCarriesAlfredVariables() throws {
        try env.write(WorkflowFixtures.echo(env))
        let store = env.makeStore()
        let echo = try require(store, WorkflowFixtures.echoDir)
        store.setVariable("OUT", value: "/tmp/out.txt", for: echo)

        let environment = WorkflowEnvironment.make(
            for: echo, store: store, keyword: "ech",
            sessionVariables: ["S": "session", "OUT_SUFFIX": "from-session", "alfred_version": "fake"]
        )
        #expect(environment["alfred_workflow_bundleid"] == env.bundleID("echo"))
        #expect(environment["alfred_workflow_name"] == "Echo Test")
        #expect(environment["alfred_workflow_uid"] == WorkflowFixtures.echoDir)
        #expect(environment["alfred_workflow_version"] == "1.0")
        #expect(environment["alfred_workflow_keyword"] == "ech")
        #expect(environment["alfred_version"] == "5.6.2", "세션 변수가 alfred_* 를 덮어쓰지 못한다")
        #expect(environment["alfred_preferences"].map { URL(fileURLWithPath: $0).path } == env.alfredFolder.deletingLastPathComponent().path)
        // 워크플로 변수 < 사용자 설정 < 세션 변수
        #expect(environment["OUT"] == "/tmp/out.txt")
        #expect(environment["OUT_SUFFIX"] == "from-session")
        #expect(environment["S"] == "session")

        let cache = try #require(environment["alfred_workflow_cache"])
        let data = try #require(environment["alfred_workflow_data"])
        #expect(cache == store.cacheFolder(for: echo).path)
        #expect(data == store.dataFolder(for: echo).path)
        #expect(URL(fileURLWithPath: cache).lastPathComponent == env.bundleID("echo"))
        #expect(URL(fileURLWithPath: data).lastPathComponent == env.bundleID("echo"))
        #expect(FileManager.default.fileExists(atPath: cache))
        #expect(FileManager.default.fileExists(atPath: data))

        let withoutKeyword = WorkflowEnvironment.make(for: echo, store: store)
        #expect(withoutKeyword["alfred_workflow_keyword"] == nil)
        #expect(withoutKeyword["OUT_SUFFIX"] == "v")
    }

    // MARK: - 설치 / 제거

    /// 설치용 원본 폴더 (스토어가 훑는 폴더 밖)
    private func makeInstallSource(bundleName: String = "install") throws -> URL {
        var fixture = WorkflowFixtures.keyword(env)
        fixture.dirName = "Source Folder"
        fixture.info["bundleid"] = env.bundleID(bundleName)
        fixture.info["name"] = "Installed Test"
        fixture.files = ["run.sh": Data("#!/bin/bash\necho hi\n".utf8), "icon.png": WorkflowFixtures.iconPNG]
        fixture.executables = ["run.sh"]
        return try fixture.write(into: env.scratch.appendingPathComponent("sources", isDirectory: true))
    }

    @Test(arguments: [true, false])
    func installExtractsArchiveIntoToktokFolder(keepParent: Bool) throws {
        let source = try makeInstallSource()
        let archive = env.scratch.appendingPathComponent("Installed Test.alfredworkflow")
        try WorkflowFixtures.makeArchive(of: source, at: archive, keepParent: keepParent)

        let store = env.makeStore()
        #expect(store.workflows.isEmpty)
        let installed = try store.install(archive: archive)

        let bundleID = env.bundleID("install")
        let destination = env.toktokFolder.appendingPathComponent(bundleID, isDirectory: true)
        #expect(installed.id == "toktok:\(bundleID)")
        #expect(installed.source == .toktok)
        #expect(installed.name == "Installed Test")
        #expect(installed.folder.path == destination.path)
        #expect(installed.iconPath == destination.appendingPathComponent("icon.png").path)
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: destination.appendingPathComponent("info.plist").path))
        #expect(fm.isExecutableFile(atPath: destination.appendingPathComponent("run.sh").path), "실행 권한이 유지된다")
        #expect(fm.fileExists(atPath: source.appendingPathComponent("info.plist").path), "원본은 그대로")

        #expect(store.workflows.map(\.id) == [installed.id], "설치 뒤 다시 읽는다")
        #expect(!store.isEnabled(installed), "새로 설치한 워크플로는 꺼져 있다")
        #expect(env.makeStore().workflow(id: installed.id) != nil)

        // 같은 번들 ID 를 다시 설치하면 덮어쓴다
        let again = try store.install(archive: archive)
        #expect(again.id == installed.id)
        #expect(store.workflows.count == 1)
    }

    @Test func installUsesArchiveNameWithoutBundleID() throws {
        var fixture = WorkflowFixtures.keyword(env)
        fixture.dirName = "No Bundle"
        fixture.info["bundleid"] = ""
        let source = try fixture.write(into: env.scratch.appendingPathComponent("sources", isDirectory: true))
        let archive = env.scratch.appendingPathComponent("Plain Name.alfredworkflow")
        try WorkflowFixtures.makeArchive(of: source, at: archive)

        let store = env.makeStore()
        let installed = try store.install(archive: archive)
        #expect(installed.id == "toktok:Plain Name")
        #expect(installed.folder.lastPathComponent == "Plain Name")
    }

    @Test func installRejectsWrongExtension() throws {
        let text = env.scratch.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)
        let store = env.makeStore()

        let error = #expect(throws: WorkflowStore.InstallError.self) { try store.install(archive: text) }
        guard case .notAnArchive(let name)? = error else {
            Issue.record("notAnArchive 가 아님: \(String(describing: error))")
            return
        }
        #expect(name == "notes.txt")
        #expect(store.workflows.isEmpty)
    }

    @Test func installRejectsFileThatIsNotAZip() throws {
        let fake = env.scratch.appendingPathComponent("fake.alfredworkflow")
        try Data("definitely not a zip archive".utf8).write(to: fake)
        let store = env.makeStore()

        let error = #expect(throws: WorkflowStore.InstallError.self) { try store.install(archive: fake) }
        if case .extractionFailed? = error {} else {
            Issue.record("extractionFailed 가 아님: \(String(describing: error))")
        }
        #expect(store.workflows.isEmpty)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: env.toktokFolder.path)) ?? []).isEmpty)
    }

    @Test func installRejectsArchiveWithoutInfoPlist() throws {
        let folder = env.scratch.appendingPathComponent("empty-workflow", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("readme.txt"))
        let archive = env.scratch.appendingPathComponent("empty.alfredworkflow")
        try WorkflowFixtures.makeArchive(of: folder, at: archive)

        let store = env.makeStore()
        let error = #expect(throws: WorkflowStore.InstallError.self) { try store.install(archive: archive) }
        if case .missingInfoPlist? = error {} else {
            Issue.record("missingInfoPlist 가 아님: \(String(describing: error))")
        }
        #expect(store.workflows.isEmpty)
    }

    /// bundleid 가 ".." 이면 예전에는 덮어쓰기 설치가 `<설치 폴더>/..`(톡톡 폴더 전체)를 지웠다
    @Test(arguments: ["..", ".", "../x", " .. ", ".hidden"])
    func installNeverDeletesOutsideItsFolder(bundleID: String) throws {
        let fm = FileManager.default
        // 설치 폴더의 형제 파일과 이미 설치된 다른 워크플로
        let marker = env.root.appendingPathComponent("marker.txt")
        try Data("keep".utf8).write(to: marker)
        let existing = try env.write(WorkflowFixtures.hotkey(env), to: .toktok)

        var fixture = WorkflowFixtures.keyword(env)
        fixture.dirName = "Unsafe Source"
        fixture.info["bundleid"] = bundleID
        let source = try fixture.write(into: env.scratch.appendingPathComponent("sources", isDirectory: true))
        // 대신 쓰일 압축 파일 이름을 이 환경의 번들 ID 로 해서, 그 이름으로 만들어지는 데이터 폴더도 cleanup() 이 지운다
        let archiveName = env.bundleID("unsafe")
        let archive = env.scratch.appendingPathComponent("\(archiveName).alfredworkflow")
        try WorkflowFixtures.makeArchive(of: source, at: archive)

        let store = env.makeStore()
        let result = Result { try store.install(archive: archive) }
        // 결과와 상관없이 설치 폴더 밖과 다른 워크플로는 그대로여야 한다
        #expect(fm.fileExists(atPath: marker.path), "설치 폴더 밖의 파일이 남아 있다")
        #expect(fm.fileExists(atPath: existing.appendingPathComponent("info.plist").path), "이미 설치된 워크플로가 남아 있다")
        #expect(fm.fileExists(atPath: archive.path))
        #expect(fm.fileExists(atPath: env.alfredFolder.path))

        switch result {
        case .failure(let error):
            // 안전하지 않은 이름이라 거절했다면 그 오류여야 한다
            guard case .unsafeFolderName? = error as? WorkflowStore.InstallError else {
                Issue.record("unsafeFolderName 이 아님: \(error)")
                return
            }
        case .success(let installed):
            #expect(WorkflowFolderName.isDirectChild(installed.folder, of: env.toktokFolder), "설치 폴더 바로 아래")
            #expect(installed.folder.lastPathComponent == archiveName, "번들 ID 대신 압축 파일 이름")
            #expect(installed.id == "toktok:\(archiveName)")
            #expect(fm.fileExists(atPath: installed.folder.appendingPathComponent("info.plist").path))
            #expect(!store.isEnabled(installed))
            #expect(Set(store.workflows.map(\.id)) == [installed.id, id(WorkflowFixtures.hotkeyDir, .toktok)])
            // 캐시·데이터 폴더도 같은 규칙: 번들 ID 를 쓸 수 없으니 폴더 이름
            #expect(installed.dataFolderName == archiveName)
            let dataBase = WorkflowStore.applicationSupportFolder.appendingPathComponent("Workflow Data", isDirectory: true)
            let cacheBase = WorkflowStore.cachesFolder.appendingPathComponent("Workflow Data", isDirectory: true)
            let data = store.dataFolder(for: installed)
            let cache = store.cacheFolder(for: installed)
            #expect(WorkflowFolderName.isDirectChild(data, of: dataBase))
            #expect(WorkflowFolderName.isDirectChild(cache, of: cacheBase))
            #expect(data.lastPathComponent == archiveName)
            #expect(cache.lastPathComponent == archiveName)
        }
    }

    // MARK: - 재설치

    /// 재설치 시험용 원본: 같은 번들 ID, 스크립트 본문(info.plist)과 run.sh 내용만 바꿀 수 있다
    private func makeReinstallArchive(_ label: String, script: String = "echo A", runFile: String = "#!/bin/bash\necho A\n") throws -> URL {
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("reinstall"),
            name: "Reinstall Test",
            objects: [
                WorkflowPlist.keyword("kw", keyword: "rin", argument: 1, text: "Reinstall", subtext: ""),
                WorkflowPlist.script("run", script),
            ],
            connections: ["kw": [WorkflowPlist.connection("run")]],
            userConfiguration: [WorkflowPlist.textField("API_KEY", default: "")]
        )
        let fixture = WorkflowFixture(dirName: "Reinstall \(label)", info: info, files: ["run.sh": Data(runFile.utf8)], executables: ["run.sh"])
        let source = try fixture.write(into: env.scratch.appendingPathComponent("sources", isDirectory: true))
        let archive = env.scratch.appendingPathComponent("Reinstall \(label).alfredworkflow")
        try WorkflowFixtures.makeArchive(of: source, at: archive)
        return archive
    }

    /// 켜 둔 워크플로를 내용이 다른 같은 번들 ID 로 덮어쓰면 꺼진다. 사용자 설정 변수(API 키)는 남는다.
    @Test func reinstallWithDifferentScriptDisablesButKeepsVariables() throws {
        let archiveA = try makeReinstallArchive("A", script: "echo A")
        let archiveB = try makeReinstallArchive("B", script: "echo B")
        let store = env.makeStore()
        let first = try store.install(archive: archiveA)
        store.setEnabled(true, for: first)
        store.setVariable("API_KEY", value: "k", for: first)
        #expect(store.isEnabled(first))

        let second = try store.install(archive: archiveB)
        #expect(second.id == first.id)
        #expect(!store.isEnabled(second), "다른 스크립트는 다시 켜야 돌아간다")
        #expect(!(env.defaults.stringArray(forKey: "workflows.enabled") ?? []).contains(second.id))
        #expect(store.overrides(for: second)["API_KEY"] == "k")
        #expect(env.makeStore().overrides(for: second)["API_KEY"] == "k")
        #expect(store.enabledKeywords.isEmpty)
    }

    @Test func reinstallWithSameContentsStaysEnabled() throws {
        let archive = try makeReinstallArchive("Same")
        let store = env.makeStore()
        let first = try store.install(archive: archive)
        store.setEnabled(true, for: first)
        store.setVariable("API_KEY", value: "k", for: first)

        let again = try store.install(archive: archive)
        #expect(store.isEnabled(again))
        #expect(store.overrides(for: again)["API_KEY"] == "k")
        #expect(store.enabledKeywords == ["rin"])

        // 다른 압축 파일이라도 내용이 같으면 켜 둔 채로 둔다 (압축 안 폴더 이름은 상관없다)
        let copy = try makeReinstallArchive("Same Copy")
        #expect(store.isEnabled(try store.install(archive: copy)))
    }

    /// info.plist 가 같아도 스크립트 파일이 바뀌면 끈다 (`python3 main.py` 처럼 코드를 따로 두는 워크플로)
    @Test func reinstallWithChangedScriptFileDisables() throws {
        let archiveA = try makeReinstallArchive("File A", runFile: "#!/bin/bash\necho A\n")
        let archiveB = try makeReinstallArchive("File B", runFile: "#!/bin/bash\necho B\n")
        let store = env.makeStore()
        let first = try store.install(archive: archiveA)
        store.setEnabled(true, for: first)

        // 실행 중에 워크플로 폴더에 생긴 파일은 비교하지 않는다
        try Data("cache".utf8).write(to: first.folder.appendingPathComponent("generated.cache"))
        #expect(store.isEnabled(try store.install(archive: archiveA)))

        let second = try store.install(archive: archiveB)
        #expect(!store.isEnabled(second))
    }

    /// 켜 둔 기록만 남고 폴더가 없으면(사용자가 직접 지움) 새 설치로 보고 끈다
    @Test func installOverStaleEnabledIDIsDisabled() throws {
        let archive = try makeReinstallArchive("Stale")
        let store = env.makeStore()
        let first = try store.install(archive: archive)
        store.setEnabled(true, for: first)
        try FileManager.default.removeItem(at: first.folder)
        store.reload()

        let again = try store.install(archive: archive)
        #expect(again.id == first.id)
        #expect(!store.isEnabled(again))
    }

    @Test func uninstallTrashesToktokWorkflowAndForgetsSettings() throws {
        let source = try makeInstallSource(bundleName: "uninstall")
        let archive = env.scratch.appendingPathComponent("Uninstall.alfredworkflow")
        try WorkflowFixtures.makeArchive(of: source, at: archive)
        let store = env.makeStore()
        let installed = try store.install(archive: archive)
        store.setEnabled(true, for: installed)
        store.setVariable("OUT", value: "x", for: installed)

        // 가짜 휴지통(이 테스트 환경의 임시 폴더)으로 옮긴다: 사용자 휴지통에 닿지 않는다
        try store.uninstall(installed)
        #expect(env.trashedCount == 1)
        #expect(!FileManager.default.fileExists(atPath: installed.folder.path))
        #expect(store.workflow(id: installed.id) == nil)
        #expect(!(env.defaults.stringArray(forKey: "workflows.enabled") ?? []).contains(installed.id))
        #expect(store.overrides(for: installed).isEmpty)
    }

    @Test func uninstallLeavesAlfredWorkflowsAlone() throws {
        try env.write(WorkflowFixtures.keyword(env))
        let store = env.makeStore()
        let keyword = try require(store, WorkflowFixtures.keywordDir)

        try store.uninstall(keyword)
        #expect(FileManager.default.fileExists(atPath: keyword.folder.appendingPathComponent("info.plist").path))
        #expect(store.workflow(id: keyword.id) != nil)
    }
}
