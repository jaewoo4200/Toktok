import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 부른 것을 기록만 하는 가짜 시스템 이음매 (실제 앱 가리기·종료·추출·AppleScript 를 하지 않는다)
@MainActor
final class FakeSystemControl: SystemControlling {
    enum Call: Equatable {
        case hide(pid_t)
        case hideOthers(pid_t)
        case quit(pid_t, force: Bool)
        case eject(String)
        case showTrash
        case emptyTrash
        case quitAll
        case appleScript(source: String, app: String)
        case userAppleScript(source: String)
    }

    private(set) var calls: [Call] = []
    var installedBundleIDs: Set<String> = []
    var apps: [SystemControl.RunningApp] = []
    var volumes: [MountedVolume] = []
    var trashCount: Int? = 3

    func hide(pid: pid_t) throws { calls.append(.hide(pid)) }
    func hideOthers(keeping pid: pid_t) throws { calls.append(.hideOthers(pid)) }
    func quit(pid: pid_t, force: Bool) throws { calls.append(.quit(pid, force: force)) }
    func eject(_ url: URL) throws { calls.append(.eject(url.path)) }
    func showTrash() throws { calls.append(.showTrash) }
    func emptyTrash() throws { calls.append(.emptyTrash) }
    @discardableResult func quitAllApps() -> Int {
        calls.append(.quitAll)
        return apps.count
    }
    func runningApps() -> [SystemControl.RunningApp] { apps }
    func mountedVolumes() -> [MountedVolume] { volumes }
    func trashItemCount() -> Int? { trashCount }
    func runAppleScript(_ source: String, controlling appName: String) throws { calls.append(.appleScript(source: source, app: appName)) }
    func runUserAppleScript(_ source: String, timeout: Duration) async throws { calls.append(.userAppleScript(source: source)) }
    func isInstalled(bundleIdentifier: String) -> Bool { installedBundleIDs.contains(bundleIdentifier) }
}

/// 시스템 명령의 휴지통 열기·hide·forcequit·명령별 설정·추출 설정. 실행은 가짜 이음매로 확인한다.
@Suite("System command options")
@MainActor
final class SystemCommandOptionTests {
    private let featureDefaults = TestSupport.makeDefaults("features")
    private let commandDefaults = TestSupport.makeDefaults("system")
    private let features: FeatureSettings
    private let commandSettings: SystemCommandSettings
    private let system = FakeSystemControl()

    private let apps = [
        SystemControl.RunningApp(pid: 201, name: "Safari", bundleIdentifier: "com.apple.Safari", bundlePath: "/Applications/Safari.app"),
        SystemControl.RunningApp(pid: 202, name: "메모", bundleIdentifier: "com.apple.Notes", bundlePath: "/System/Applications/Notes.app"),
    ]

    init() {
        features = FeatureSettings(defaults: featureDefaults.defaults)
        commandSettings = SystemCommandSettings(defaults: commandDefaults.defaults)
    }

    deinit {
        featureDefaults.cleanup()
        commandDefaults.cleanup()
    }

    private func provider(volumes: [SystemControl.Volume] = []) -> SystemCommandProvider {
        let apps = self.apps
        return SystemCommandProvider(features: features, commandSettings: commandSettings, runningApps: { apps }, volumes: { volumes }, volumeNotificationCenter: NotificationCenter())
    }

    private func search(_ raw: String, _ provider: SystemCommandProvider) async -> [SearchItem] {
        await provider.search(QueryParser.parse(raw, keywords: provider.keywords), limit: 30)
    }

    // MARK: - 휴지통

    @Test func trashOpensTrashAndEmptyTrashNeedsItsOwnName() async {
        let provider = provider()
        // '휴지통'·'trash' (와 그 앞부분)에는 휴지통 비우기가 아예 나오지 않는다
        for text in ["trash", "Trash", "tra", "휴지통", "휴지", "ㅎㅈㅌ", "gbwlxhd"] {
            let ids = await search(text, provider).map(\.id)
            #expect(ids.first == "system:showTrash", "\(text)")
            #expect(!ids.contains("system:emptyTrash"), "\(text)")
        }
        for text in ["emptytrash", "empty trash", "휴지통 비우기", "비우기", "empty"] {
            #expect(await search(text, provider).map(\.id).contains("system:emptyTrash"), "\(text)")
        }
        #expect(SystemCommand.showTrash.names.contains("trash"))
        #expect(!SystemCommand.emptyTrash.names.contains("휴지통"))
        #expect(!SystemCommand.showTrash.needsConfirmation)
    }

    @Test func showTrashRunsThroughTheSeam() async throws {
        let action = SystemCommandAction(commandSettings: commandSettings, system: system, confirmer: { _ in Issue.record("확인 창이 뜨면 안 된다") })
        let item = try #require(await search("trash", provider()).first)
        try await action.perform(item)
        #expect(system.calls == [.showTrash])
    }

    @Test func volupAndVoldownAreNames() async {
        let provider = provider()
        #expect(await search("volup", provider).first?.id == "system:volumeUp")
        #expect(await search("voldown", provider).first?.id == "system:volumeDown")
    }

    // MARK: - hide · forcequit

    @Test func hideKeywordListsAppsAndHides() async throws {
        let provider = provider()
        #expect(provider.keywords.isSuperset(of: ["hide", "forcequit"]))
        let all = await search("hide", provider)
        #expect(all.map(\.id) == ["system:hide:com.apple.Safari", "system:hide:com.apple.Notes"])
        let notes = await search("hide 메모", provider)
        #expect(notes.map(\.title) == ["‘메모’ 가리기"])

        let registry = ActionRegistry()
        registry.register(HideAppAction(system: system))
        registry.register(HideOtherAppsAction(system: system), trigger: .option_)
        registry.register(QuitAppAction(system: system))
        let item = try #require(notes.first)
        #expect(registry.defaultAction(for: item)?.id == HideAppAction.actionID)
        try await registry.defaultAction(for: item)?.perform(item)
        try await registry.action(for: item, trigger: .option_)?.perform(item)
        #expect(system.calls == [.hide(202), .hideOthers(202)])
        #expect(!QuitAppAction(system: system).canHandle(item), "가리기 항목에 종료가 섞이지 않는다")
    }

    @Test func forceQuitKeywordMakesReturnForceQuit() async throws {
        let provider = provider()
        let items = await search("forcequit saf", provider)
        #expect(items.map(\.id) == ["system:forcequit:com.apple.Safari"])
        let item = try #require(items.first)
        #expect(item.payload[ActionRegistry.defaultActionPayloadKey] == ForceQuitAppAction.actionID)
        let registry = ActionRegistry.makeDefault()
        #expect(registry.defaultAction(for: item)?.id == ForceQuitAppAction.actionID)
        try await ForceQuitAppAction(system: system).perform(item)
        try await QuitAppAction(system: system).perform(SystemCommandProvider.quitItem(apps[1]))
        #expect(system.calls == [.quit(201, force: true), .quit(202, force: false)])
        #expect(!(await search("forcequit", provider)).contains { $0.id == "system:quitAll" }, "모든 앱 종료는 quit 목록에만")
    }

    @Test func hideAndForceQuitKeywordsAreConfigurable() async {
        commandSettings.hideKeyword = "hd"
        commandSettings.forceQuitKeyword = "fq, kill"
        let provider = provider()
        #expect(provider.keywords.isSuperset(of: ["hd", "fq", "kill"]))
        #expect(!provider.keywords.contains("hide"))
        #expect(await search("kill", provider).count == 2)
    }

    // MARK: - 명령별 설정

    @Test func keywordsReplaceTheDefaultNames() async {
        // 화면 잠금은 켜 둔 채 'lock' 을 빼고, 화면 보호기에 'lock' 을 준다
        var lock = commandSettings.options(for: .lockScreen)
        lock.keywords = ["화면 잠금"]
        commandSettings.setOptions(lock, for: .lockScreen)
        var saver = commandSettings.options(for: .screenSaver)
        saver.keywords = ["화면 보호기", "Lock", " "]
        commandSettings.setOptions(saver, for: .screenSaver)

        #expect(await search("lock", provider()).map(\.id) == ["system:screenSaver"])
        #expect(await search("화면 잠금", provider()).map(\.id).contains("system:lockScreen"))
        #expect(commandSettings.names(for: .screenSaver) == ["화면 보호기", "lock"])
        #expect(commandSettings.names(for: .lockScreen) == ["화면 잠금"])

        // 빈 칸이면 기본 이름으로 돌아간다
        var blank = commandSettings.options(for: .sleep)
        blank.keywords = ["", "  "]
        commandSettings.setOptions(blank, for: .sleep)
        #expect(commandSettings.names(for: .sleep) == SystemCommand.sleep.names)

        // 끈 명령은 이름으로 찾아지지 않는다. 저장했다가 다시 읽어도 같고, 기본값으로 되돌리면 비워진다.
        var display = commandSettings.options(for: .sleepDisplays)
        display.isEnabled = false
        commandSettings.setOptions(display, for: .sleepDisplays)
        #expect(!(await search("sleepdisplays", provider()).map(\.id).contains("system:sleepDisplays")))
        let reloaded = SystemCommandSettings(defaults: commandDefaults.defaults)
        #expect(!reloaded.isEnabled(.sleepDisplays))
        #expect(reloaded.names(for: .screenSaver) == ["화면 보호기", "lock"])
        reloaded.resetCommandOptions()
        #expect(reloaded.isEnabled(.sleepDisplays))
        #expect(SystemCommandSettings(defaults: commandDefaults.defaults).names(for: .lockScreen) == SystemCommand.lockScreen.names)
    }

    @Test func confirmationFollowsPerCommandSetting() async throws {
        let action = SystemCommandAction(commandSettings: commandSettings, system: system, confirmer: { _ in })
        #expect(try action.confirmationRequest(for: .restart)?.confirmTitle == "재시작")
        #expect(try action.confirmationRequest(for: .emptyTrash)?.defaultIsCancel == true)
        #expect(try action.confirmationRequest(for: .showTrash) == nil)

        var restart = commandSettings.options(for: .restart)
        restart.confirm = false
        commandSettings.setOptions(restart, for: .restart)
        #expect(try action.confirmationRequest(for: .restart) == nil)
        #expect(!commandSettings.needsConfirmation(.restart))

        var trash = commandSettings.options(for: .showTrash)
        trash.confirm = true
        commandSettings.setOptions(trash, for: .showTrash)
        #expect(try action.confirmationRequest(for: .showTrash)?.title == "‘휴지통 열기’ 을(를) 실행할까요?")

        // 확인 창에서 취소하면 명령을 실행하지 않는다
        let cancelling = SystemCommandAction(commandSettings: commandSettings, system: system, confirmer: { _ in throw ConfirmationPrompt.Cancelled() })
        let item = try #require(await search("trash", provider()).first)
        await #expect(throws: ConfirmationPrompt.Cancelled.self) { try await cancelling.perform(item) }
        #expect(system.calls.isEmpty)
        // 부제도 설정을 따른다
        let restartItem = await search("restart", provider()).first
        #expect(restartItem?.subtitle == "재시작합니다")
    }

    @Test func disabledEjectAllIsNotOffered() async {
        let volumes = [
            SystemControl.Volume(url: URL(fileURLWithPath: "/Volumes/A"), name: "A"),
            SystemControl.Volume(url: URL(fileURLWithPath: "/Volumes/B"), name: "B"),
        ]
        var options = commandSettings.options(for: .ejectAll)
        options.isEnabled = false
        commandSettings.setOptions(options, for: .ejectAll)
        let ids = await search("eject", provider(volumes: volumes)).map(\.id)
        #expect(ids == ["system:eject:/Volumes/A", "system:eject:/Volumes/B"])
    }

    @Test func ejectVolumeActionUsesTheSeam() async throws {
        let item = SystemCommandProvider.volumeItem(SystemControl.Volume(url: URL(fileURLWithPath: "/Volumes/USB"), name: "USB"))
        try await EjectVolumeAction(system: system).perform(item)
        #expect(system.calls == [.eject("/Volumes/USB")])
    }

    @Test func ejectScopeAndExclusionsPersist() {
        commandSettings.ejectScope = .removableOnly
        commandSettings.ejectExclusions = ["[Bb]ackup*"]
        let reloaded = SystemCommandSettings(defaults: commandDefaults.defaults)
        #expect(reloaded.ejectScope == .removableOnly)
        #expect(reloaded.ejectExclusions == ["[Bb]ackup*"])
    }

    @Test func oldEmptyTrashLatchDoesNotBeatShowTrashThroughTheCoordinator() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // 예전 버전에서 '휴지통' ↩ 로 비우기를 여러 번 고른 학습(강한 래치)이 남아 있다
        let usage = TestSupport.makeUsageStore(in: directory)
        for _ in 0..<3 { usage.record(itemID: "system:emptyTrash", query: "휴지통") }
        let coordinator = SearchCoordinator(providers: [provider()], usageStore: usage, settings: TestSupport.makeSettings())
        for text in ["휴지통", "trash"] {
            coordinator.search(text)
            await TestSupport.waitUntil("검색 완료 \(text)") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
            #expect(coordinator.results.first?.id == "system:showTrash", "\(text)")
            #expect(!coordinator.results.map(\.id).contains("system:emptyTrash"), "\(text)")
        }
        coordinator.search("휴지통 비우기")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
        #expect(coordinator.results.first?.id == "system:emptyTrash")
    }

    @Test func emptyTrashQuitAllAndEjectAllRunThroughTheSeam() async throws {
        system.apps = apps
        system.volumes = [
            MountedVolume(path: "/Volumes/USB", name: "USB", isEjectable: true, isRemovable: true, isInternal: false),
            MountedVolume(path: "/Volumes/Backup", name: "Backup", isEjectable: true, isInternal: false),
        ]
        commandSettings.ejectExclusions = ["Back*"]
        var requests: [ConfirmationRequest] = []
        let action = SystemCommandAction(commandSettings: commandSettings, system: system, confirmer: { requests.append($0) })
        func item(_ command: SystemCommand) -> SearchItem {
            SearchItem(id: "system:\(command.rawValue)", title: command.title, kind: .command, payload: [SystemCommandPayload.command: command.rawValue])
        }
        try await action.perform(item(.emptyTrash))
        try await action.perform(item(.quitAll))
        try await action.perform(item(.ejectAll))
        #expect(system.calls == [.emptyTrash, .quitAll, .eject("/Volumes/USB")], "제외 목록의 Backup 은 빼고 추출")
        #expect(requests.map(\.confirmTitle) == ["휴지통 비우기", "모두 종료"])
        #expect(requests[0].message.contains("3개"), "항목 수는 이음매에서")
        #expect(requests[1].message == "Safari, 메모")

        // 확인 창에서 취소하면 비우지 않는다
        let cancelling = SystemCommandAction(commandSettings: commandSettings, system: system, confirmer: { _ in throw ConfirmationPrompt.Cancelled() })
        await #expect(throws: ConfirmationPrompt.Cancelled.self) { try await cancelling.perform(item(.emptyTrash)) }
        #expect(system.calls.filter { $0 == .emptyTrash }.count == 1)
    }

    @Test func hintUsesTheKeywordTheUserTyped() async {
        commandSettings.hideKeyword = "숨기기"
        let provider = provider()
        let hint = await search("숨기기 없는앱", provider)
        #expect(hint.map(\.id) == ["system:hide:none"])
        #expect(hint.first?.subtitle == "숨기기 뒤에 실행 중인 앱 이름을 적으세요")
    }

}
