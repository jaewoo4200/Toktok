import Foundation
import Testing
import ToktokCore
@testable import Toktok

// MARK: - 공용 가짜

/// 연 주소를 적어 두는 URL 처리기
@MainActor
final class FakeURLOpener: URLOpening {
    var opened: [(url: URL, bundleID: String?)] = []
    /// 이 스킴은 열지 못한 것으로 (예: imessage 실패 → sms 대체)
    var failingSchemes: Set<String> = []

    func open(_ url: URL, bundleID: String?) -> Bool {
        if let scheme = url.scheme, failingSchemes.contains(scheme) { return false }
        opened.append((url, bundleID))
        return true
    }

    var lastURL: String? { opened.last?.url.absoluteString }
}

/// 연동 기능 설정 (테스트 전용 도메인)
@MainActor
func makeIntegrationSettings() -> IntegrationSettings {
    IntegrationSettings(defaults: TestSupport.makeDefaults("integrations").defaults)
}

// MARK: - 배터리

@MainActor
private final class FakePowerSource: PowerSourceReading {
    var status: BatteryStatus?
    init(_ status: BatteryStatus?) { self.status = status }
    func readBattery() -> BatteryStatus? { status }
}

@Suite("배터리 프로바이더 (F-10)")
@MainActor
struct BatteryProviderTests {
    @Test func rowsCarryLargeTypeAndDefaultAction() async {
        let settings = makeIntegrationSettings()
        let reader = FakePowerSource(BatteryStatus(percent: 64, powerSource: .battery, minutesToEmpty: 95, cycleCount: 12))
        let provider = BatteryProvider(settings: settings, reader: reader)
        #expect(provider.keywords == ["battery", "bat"])
        let items = await provider.search(QueryParser.parse("bat", keywords: provider.keywords), limit: 10)
        #expect(items.map(\.id) == ["battery:charge", "battery:health"])
        #expect(items[0].title == "64% · 배터리 사용 중")
        #expect(items[0].subtitle == "남은 시간 1시간 35분")
        #expect(items[0].payload[LargeTypePayload.text] == "64%\n배터리 사용 중 · 남은 시간 1시간 35분")
        #expect(items[0].payload[ActionRegistry.defaultActionPayloadKey] == OpenBatterySettingsAction.actionID)
        // 인자는 보지 않는다
        let withArgument = await provider.search(QueryParser.parse("battery 아무거나", keywords: provider.keywords), limit: 10)
        #expect(withArgument.map(\.id) == ["battery:charge", "battery:health"])
    }

    @Test func noBatteryAndDisabled() async {
        let settings = makeIntegrationSettings()
        let provider = BatteryProvider(settings: settings, reader: FakePowerSource(nil))
        let items = await provider.search(QueryParser.parse("battery", keywords: provider.keywords), limit: 10)
        #expect(items.map(\.id) == ["battery:none"])
        settings.batteryKeyword = "power"
        #expect(provider.keywords == ["power"])
        settings.batteryEnabled = false
        #expect(provider.keywords.isEmpty)
        #expect(await provider.search(QueryParser.parse("power", keywords: ["power"]), limit: 10).isEmpty)
    }

    @Test func enterOpensBatterySettings() async throws {
        let opener = FakeURLOpener()
        let action = OpenBatterySettingsAction(opener: opener)
        let item = SearchItem(id: "battery:charge", title: "x", kind: .command, payload: [BatteryPayload.row: "battery:charge"])
        #expect(action.canHandle(item))
        try await action.perform(item)
        #expect(opener.lastURL == OpenBatterySettingsAction.settingsURL)
    }

    @Test func registryRoutesBatteryRows() {
        let registry = ActionRegistry.makeDefault()
        let item = SearchItem(id: "battery:charge", title: "64%", kind: .command, payload: [
            BatteryPayload.row: "battery:charge", LargeTypePayload.text: "64%",
            ActionRegistry.defaultActionPayloadKey: OpenBatterySettingsAction.actionID,
        ])
        #expect(registry.defaultAction(for: item)?.id == OpenBatterySettingsAction.actionID)
        #expect(registry.actions(for: item).contains { $0.id == LargeTypeAction.actionID })
    }
}

// MARK: - Music

/// osascript 대신: 보낸 스크립트를 적고 정해 둔 출력을 돌려준다
actor FakeMusicRunner: MusicScriptRunning {
    private(set) var scripts: [(source: String, javaScript: Bool)] = []
    var libraryJSON = ""
    var nowPlaying = ""
    var denyAll = false

    init(libraryJSON: String = "", nowPlaying: String = "", denyAll: Bool = false) {
        self.libraryJSON = libraryJSON
        self.nowPlaying = nowPlaying
        self.denyAll = denyAll
    }

    func run(_ source: String, javaScript: Bool, timeout: TimeInterval) async throws -> String {
        scripts.append((source, javaScript))
        if denyAll { throw MusicError.automationDenied }
        if javaScript { return libraryJSON }
        if source == MusicScript.nowPlaying { return nowPlaying }
        return ""
    }

    var appleScripts: [String] { scripts.filter { !$0.javaScript }.map(\.source) }
    var libraryReads: Int { scripts.filter(\.javaScript).count }
}

@MainActor
final class FakeMusicEnvironment: MusicAppEnvironment {
    var isInstalled = true
    var isRunning = true
    var status: MusicAutomationStatus = .granted
    var volumes: [Float] = []
    var openedApp = 0
    var openedSettings = 0

    func automationStatus() -> MusicAutomationStatus { status }
    func setSystemVolume(_ value: Float) throws { volumes.append(value) }
    func openMusicApp() { openedApp += 1 }
    func openAutomationSettings() { openedSettings += 1 }
}

@Suite("Music 미니 플레이어 (F-15)")
@MainActor
struct MusicProviderTests {
    static let libraryJSON = """
    {"tracks":{"ids":["T1","T2"],"names":["Hype Boy","Ditto"],"artists":["NewJeans","NewJeans"],"albums":["New Jeans","OMG"],"albumArtists":["",""]},
     "playlists":{"ids":["P1"],"names":["출근길"],"special":["none"]}}
    """

    private func make(runner: FakeMusicRunner = FakeMusicRunner(libraryJSON: libraryJSON, nowPlaying: "playing\tHype Boy\tNewJeans\tNew Jeans"),
                      environment given: FakeMusicEnvironment? = nil) -> (MusicProvider, MusicController, FakeMusicRunner, FakeMusicEnvironment, IntegrationSettings) {
        let environment = given ?? FakeMusicEnvironment()
        let settings = makeIntegrationSettings()
        let controller = MusicController(runner: runner, environment: environment)
        return (MusicProvider(settings: settings, controller: controller, libraryWait: .seconds(2)), controller, runner, environment, settings)
    }

    private func search(_ provider: MusicProvider, _ text: String) async -> [SearchItem] {
        await provider.search(QueryParser.parse(text, keywords: provider.keywords), limit: 20)
    }

    /// 보통 검색 질의 (SearchCoordinator 가 키워드 아닌 질의와 키워드만 친 질의의 보통 쪽에 보내는 것)
    private func plain(_ provider: MusicProvider, _ text: String) async -> [SearchItem] {
        await provider.search(ParsedQuery(raw: text, mode: .default, text: text), limit: 20)
    }

    /// `music` 만 치면 키워드 줄 없이 보통 검색 쪽 안내 줄 하나 (Music.app 이 위에 남는다)
    @Test func bareKeywordGivesOnlyAHint() async {
        let (provider, _, runner, _, _) = make()
        #expect(provider.respondsOutsideKeywordMode && provider.searchesBareKeywordAsPlainQuery)
        #expect(await search(provider, "music").isEmpty) // 키워드 쪽
        let hint = await plain(provider, "music")
        #expect(hint.map(\.id) == ["music:hint"])
        #expect(hint[0].kindPriority == MusicProvider.hintKindPriority)
        #expect(hint[0].payload[LauncherViewModel.invalidPayloadKey] == "1")
        #expect(hint[0].payload[LauncherViewModel.autocompletePayloadKey] == "music ")
        #expect(await runner.scripts.isEmpty) // 안내 줄만으로는 Music 에 묻지 않는다
    }

    @Test func keywordWithSpaceShowsNowPlayingAndControls() async {
        let (provider, _, _, _, _) = make()
        let items = await search(provider, "music ")
        #expect(items.map(\.id) == [
            "music:now", "music:playpause", "music:next", "music:previous", "music:random", "music:volmax", "music:volmid",
            "music:utility:refresh",
        ])
        #expect(items[0].title == "Hype Boy — NewJeans")
        #expect(items[1].payload[ActionRegistry.defaultActionPayloadKey] == MusicCommandAction.actionID)
    }

    @Test func textSearchesControlsThenLibrary() async {
        let (provider, controller, runner, _, _) = make()
        let items = await search(provider, "music hype")
        #expect(items.map(\.id) == ["music:track:T1"])
        #expect(items[0].subtitle == "곡 · NewJeans · New Jeans")
        // 두 번째 검색은 캐시를 쓴다
        _ = await search(provider, "music 출근")
        #expect(await runner.libraryReads == 1)
        #expect(controller.libraryLoadCount == 1)
        let next = await search(provider, "music next")
        #expect(next.first?.id == "music:next")
        let playlist = await search(provider, "music 출근")
        #expect(playlist.map(\.id) == ["music:playlist:P1"])
    }

    /// 30분 지난 캐시는 그대로 보이고 뒤에서 다시 읽는다. 읽기가 실패하면 잠깐은 다시 읽지 않는다.
    @Test func staleLibraryRefreshesInBackgroundAndFailuresBackOff() async throws {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let runner = FakeMusicRunner(libraryJSON: Self.libraryJSON)
        let controller = MusicController(runner: runner, environment: FakeMusicEnvironment(), now: { clock.now })
        let provider = MusicProvider(settings: makeIntegrationSettings(), controller: controller, libraryWait: .seconds(2))
        _ = await provider.search(QueryParser.parse("music hype", keywords: provider.keywords), limit: 10)
        #expect(await runner.libraryReads == 1)
        clock.now = clock.now.addingTimeInterval(MusicController.libraryTTL + 1)
        #expect(controller.isLibraryStale)
        let stale = await provider.search(QueryParser.parse("music hype", keywords: provider.keywords), limit: 10)
        #expect(stale.map(\.id) == ["music:track:T1"]) // 캐시로 바로
        // 뒤에서 다시 읽기가 끝날 때까지 (넉넉한 한도로 폴링)
        let deadline = ContinuousClock.now + .seconds(10)
        while await runner.libraryReads < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await runner.libraryReads == 2)

        let broken = FakeMusicRunner(libraryJSON: "not json")
        let failing = MusicController(runner: broken, environment: FakeMusicEnvironment(), now: { clock.now })
        _ = await failing.loadLibrary()
        _ = await failing.loadLibrary()
        #expect(await broken.libraryReads == 1)
        #expect(failing.lastLoadFailed)
        _ = await failing.loadLibrary(force: true)
        #expect(await broken.libraryReads == 2)
    }

    @Test func notRunningDoesNotReadLibrary() async {
        let environment = FakeMusicEnvironment()
        environment.isRunning = false
        let (provider, _, runner, _, _) = make(environment: environment)
        let items = await search(provider, "music hype")
        #expect(items.map(\.id) == ["music:utility:openApp"])
        #expect(await runner.libraryReads == 0)
        // 꺼져 있으면 지금 곡도 묻지 않는다
        let bare = await search(provider, "music ")
        #expect(bare.first?.id == "music:playpause")
    }

    @Test func notInstalledAndDeniedShowHints() async {
        let missing = FakeMusicEnvironment()
        missing.isInstalled = false
        let (provider, _, _, _, _) = make(environment: missing)
        #expect(await search(provider, "music ").map(\.id) == ["music:utility:missing"])
        // Music 이 없으면 보통 검색의 재생 제어 줄도 볼륨만
        #expect(await plain(provider, "next").isEmpty)
        #expect(await plain(provider, "volmax").map(\.id) == ["music:volmax"])

        let denied = FakeMusicEnvironment()
        denied.status = .denied
        let (deniedProvider, _, _, _, _) = make(environment: denied)
        #expect(await search(deniedProvider, "music ").map(\.id) == ["music:utility:openAutomation", "music:volmax", "music:volmid"])
        #expect(await plain(deniedProvider, "next").isEmpty)
        #expect(await plain(deniedProvider, "volmax").map(\.id) == ["music:volmax"])
    }

    /// 재생 제어 낱말은 키워드가 아니다: `next js` 같은 여러 낱말 질의는 보통 검색 그대로, 한 낱말일 때만 명령 줄
    @Test func controlWordsArePlainSearchRows() async {
        let (provider, _, _, _, settings) = make()
        #expect(provider.keywords == ["music"])
        #expect(QueryParser.parse("next js", keywords: provider.keywords).mode == .default)
        let back = await plain(provider, "back")
        #expect(back.map(\.id) == ["music:previous"])
        #expect(back[0].kindPriority == MusicProvider.controlKindPriority)
        #expect(back[0].matchKeys.contains("back"))
        #expect(await plain(provider, "ne").map(\.id) == ["music:next"])
        #expect(await plain(provider, "next js").isEmpty)
        #expect(await plain(provider, "random forest").isEmpty)
        // 미니 플레이어 안에서는 그대로
        #expect(await search(provider, "music play").first?.id == "music:playpause")
        settings.musicControlKeywordsEnabled = false
        #expect(await plain(provider, "next").isEmpty)
        settings.musicEnabled = false
        #expect(provider.keywords.isEmpty)
        #expect(await plain(provider, "music").isEmpty)
    }

    @Test func actionsSendScriptsAndVolume() async throws {
        let (_, controller, runner, environment, _) = make()
        let action = MusicCommandAction(controller: controller)
        func item(_ command: MusicCommand) -> SearchItem {
            SearchItem(id: "music:" + command.payload, title: command.title, kind: .command, payload: [MusicPayload.command: command.payload])
        }
        try await action.perform(item(.next))
        try await action.perform(item(.playTrack(persistentID: "T1")))
        try await action.perform(item(.volumeMid))
        #expect(await runner.appleScripts == [
            "tell application \"Music\" to next track",
            "tell application \"Music\" to play (first track of library playlist 1 whose persistent ID is \"T1\")",
        ])
        #expect(environment.volumes == [0.5])
        #expect(!action.canHandle(SearchItem(id: "x", title: "x", kind: .command, payload: [MusicPayload.command: "bogus"])))
    }

    @Test func randomAlbumPlaysAnAlbumFromTheLibrary() async throws {
        let (_, controller, runner, _, _) = make()
        try await controller.perform(.randomAlbum)
        let scripts = await runner.appleScripts
        #expect(scripts.count == 1)
        #expect(scripts[0].contains("whose album is \"New Jeans\"") || scripts[0].contains("whose album is \"OMG\""))
    }

    @Test func randomAlbumWithEmptyLibraryThrows() async {
        let runner = FakeMusicRunner(libraryJSON: #"{"tracks":{"ids":[],"names":[]}}"#)
        let (_, controller, _, _, _) = make(runner: runner)
        await #expect(throws: MusicError.emptyLibrary) { try await controller.perform(.randomAlbum) }
        // 정말 빈 라이브러리를 읽은 것 (읽기 실패가 아니다)
        #expect(controller.libraryLoadCount == 1)
        #expect(!controller.lastLoadFailed)
    }

    @Test func randomAlbumWithUnreadableLibraryReportsFailure() async {
        let (_, controller, _, _, _) = make(runner: FakeMusicRunner(libraryJSON: "garbage"))
        await #expect(throws: MusicError.libraryUnreadable) { try await controller.perform(.randomAlbum) }
        #expect(controller.lastLoadFailed)
    }

    @Test func deniedScriptMarksController() async {
        let (_, controller, _, _, _) = make(runner: FakeMusicRunner(denyAll: true))
        await #expect(throws: MusicError.automationDenied) { try await controller.perform(.playPause) }
        #expect(controller.automationDenied)
        // 볼륨은 권한과 무관
        await #expect(throws: Never.self) { try await controller.perform(.volumeMax) }
    }

    @Test func notInstalledCommandThrows() async {
        let environment = FakeMusicEnvironment()
        environment.isInstalled = false
        let (_, controller, runner, _, _) = make(environment: environment)
        await #expect(throws: MusicError.notInstalled) { try await controller.perform(.next) }
        #expect(await runner.scripts.isEmpty)
    }

    @Test func utilityActionsOpenAppAndSettings() async throws {
        let (_, controller, _, environment, _) = make()
        let action = MusicUtilityAction(controller: controller)
        try await action.perform(SearchItem(id: "a", title: "a", kind: .command, payload: [MusicPayload.utility: MusicPayload.openApp]))
        try await action.perform(SearchItem(id: "b", title: "b", kind: .command, payload: [MusicPayload.utility: MusicPayload.openAutomation]))
        #expect(environment.openedApp == 1)
        #expect(environment.openedSettings == 1)
    }
}

@Suite("Music 핫키 (F-15)", .serialized)
@MainActor
struct MusicHotkeyTests {
    @Test func desiredHotkeysFollowSettings() {
        #expect(MusicHotkeyController.desiredHotkeys(musicEnabled: true, mediaEnabled: false, playerHotkey: nil).isEmpty)
        let media = MusicHotkeyController.desiredHotkeys(musicEnabled: true, mediaEnabled: true, playerHotkey: nil)
        #expect(media.count == 3)
        #expect(media[HotkeyCombo(keyCode: 125, modifiers: [.control, .command])] == .command(.playPause))
        #expect(media[HotkeyCombo(keyCode: 124, modifiers: [.control, .command])] == .command(.next))
        #expect(media[HotkeyCombo(keyCode: 123, modifiers: [.control, .command])] == .command(.previous))
        let player = HotkeyCombo(keyCode: 46, modifiers: [.option, .command])
        #expect(MusicHotkeyController.desiredHotkeys(musicEnabled: true, mediaEnabled: false, playerHotkey: player) == [player: .openPlayer])
        // 수정키 없는 키·fn 조합은 등록하지 않는다
        #expect(MusicHotkeyController.desiredHotkeys(musicEnabled: true, mediaEnabled: false, playerHotkey: HotkeyCombo(keyCode: 46, modifiers: [])).isEmpty)
        // Music 기능을 끄면 모두
        #expect(MusicHotkeyController.desiredHotkeys(musicEnabled: false, mediaEnabled: true, playerHotkey: player).isEmpty)
    }

    @Test func hidePlayerOnlyWhenShowingMusicQuery() {
        #expect(MusicHotkeyController.shouldHidePlayer(isVisible: true, query: "music ", keywords: ["music"]))
        #expect(MusicHotkeyController.shouldHidePlayer(isVisible: true, query: "music hype", keywords: ["music"]))
        #expect(!MusicHotkeyController.shouldHidePlayer(isVisible: false, query: "music ", keywords: ["music"]))
        #expect(!MusicHotkeyController.shouldHidePlayer(isVisible: true, query: "musicx", keywords: ["music"]))
    }

    @Test func registersAndRunsMediaCommands() async throws {
        let settings = makeIntegrationSettings()
        let registrar = FakeHotkeyRegistrar()
        let runner = FakeMusicRunner()
        let controller = MusicController(runner: runner, environment: FakeMusicEnvironment())
        let hotkeys = MusicHotkeyController(settings: settings, registrar: registrar, controller: controller)
        hotkeys.start()
        defer { hotkeys.stop() }
        #expect(registrar.registered.isEmpty) // 기본 꺼짐
        settings.musicHotkeysEnabled = true
        try await waitUntil { registrar.registered.count == 3 }
        let nextID = try #require(registrar.registered.first { $0.value.keyCode == 124 }?.key)
        registrar.onPress?(nextID)
        #expect(hotkeys.lastPress == .command(.next))
        #expect(hotkeys.pressCount == 1)
        try await waitUntil { await runner.appleScripts == ["tell application \"Music\" to next track"] }
        settings.musicHotkeysEnabled = false
        try await waitUntil { registrar.registered.isEmpty }
    }

    /// 녹화하는 동안 Music 핫키를 풀고 다른 톡톡 핫키도 함께 풀게 한다
    @Test func recordingSuspendsHotkeys() async throws {
        let settings = makeIntegrationSettings()
        settings.musicHotkeysEnabled = true
        let registrar = FakeHotkeyRegistrar()
        var others: [Bool] = []
        let hotkeys = MusicHotkeyController(settings: settings, registrar: registrar, controller: MusicController(runner: FakeMusicRunner(), environment: FakeMusicEnvironment()),
                                            suspendOtherHotkeys: { others.append($0) })
        hotkeys.start()
        defer { hotkeys.stop() }
        #expect(registrar.registered.count == 3)
        hotkeys.setRecording(true)
        try await waitUntil { registrar.registered.isEmpty }
        hotkeys.setRecording(false)
        try await waitUntil { registrar.registered.count == 3 }
        #expect(others == [true, false])
    }

    @Test func playerHotkeyWarnings() {
        let mediaDown = HotkeyCombo(keyCode: 125, modifiers: [.control, .command])
        let viewer = HotkeyCombo(keyCode: 8, modifiers: [.option, .command])
        #expect(MusicHotkeyController.warnings(for: mediaDown, workflowPlan: HotkeyPlan(), clipboardHotkey: nil, mediaEnabled: true)
            .contains { $0.contains("재생 제어") })
        #expect(MusicHotkeyController.warnings(for: viewer, workflowPlan: HotkeyPlan(), clipboardHotkey: viewer, mediaEnabled: false)
            .contains { $0.contains("클립보드 뷰어") })
        #expect(!MusicHotkeyController.warnings(for: mediaDown, workflowPlan: HotkeyPlan(), clipboardHotkey: nil, mediaEnabled: false)
            .contains { $0.contains("재생 제어") })
    }

    /// 미니 플레이어 핫키: 숨겨져 있으면 `music ` 으로 열고, 이미 music 질의가 보이면 숨긴다
    @Test func playerHotkeyOpensAndHidesLauncher() async throws {
        let settings = makeIntegrationSettings()
        let combo = HotkeyCombo(keyCode: 46, modifiers: [.option, .command])
        settings.musicPlayerHotkey = combo
        let registrar = FakeHotkeyRegistrar()
        let presenter = FakeClipboardViewerPresenter()
        let hotkeys = MusicHotkeyController(settings: settings, registrar: registrar, controller: MusicController(runner: FakeMusicRunner(), environment: FakeMusicEnvironment()),
                                            suspendOtherHotkeys: { _ in })
        hotkeys.presenter = presenter
        hotkeys.start()
        defer { hotkeys.stop() }
        let id = try #require(registrar.registered.first { $0.value == combo }?.key)
        registrar.onPress?(id)
        #expect(presenter.shown.map(\.query) == ["music "])
        registrar.onPress?(id)
        #expect(presenter.hideCount == 1)
        #expect(hotkeys.lastPress == .openPlayer)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !(await condition()) {
            guard Date() < deadline else { Issue.record("시간 안에 조건이 되지 않았습니다"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

// MARK: - 설정

@Suite("연동 기능 설정")
@MainActor
struct IntegrationSettingsTests {
    @Test func defaultsAndPersistence() {
        let store = TestSupport.makeDefaults("integrations-persist")
        defer { store.cleanup() }
        let settings = IntegrationSettings(defaults: store.defaults)
        #expect(settings.musicKeywords == ["music"])
        #expect(settings.emailKeywords == ["email"])
        #expect(settings.iMessageKeywords == ["im"])
        #expect(settings.onePasswordKeywords == ["1p"])
        #expect(!settings.musicHotkeysEnabled)
        #expect(settings.musicPlayerHotkey == nil)
        #expect(settings.contactResultAction == .card)
        #expect(settings.mapsProvider == .apple)
        #expect(settings.customCommands.isEmpty)

        let combo = HotkeyCombo(keyCode: 46, modifiers: [.control, .option])
        settings.musicPlayerHotkey = combo
        settings.emailComposer = .gmail
        settings.contactAddressAction = .copy
        settings.mapsProvider = .kakao
        settings.contactShowsJobTitle = true
        settings.customCommands = [CustomCommand(keyword: "up", script: "echo hi", output: .clipboard)]

        let reloaded = IntegrationSettings(defaults: store.defaults)
        #expect(reloaded.musicPlayerHotkey == combo)
        #expect(reloaded.emailComposer == .gmail)
        #expect(reloaded.contactAddressAction == .copy)
        #expect(reloaded.mapsProvider == .kakao)
        #expect(reloaded.contactShowsJobTitle)
        #expect(reloaded.customCommands == settings.customCommands)
        reloaded.musicPlayerHotkey = nil
        #expect(IntegrationSettings(defaults: store.defaults).musicPlayerHotkey == nil)
    }

    @Test func fieldPreferencesUseExistingPhoneSetting() {
        let settings = makeIntegrationSettings()
        settings.contactEmailAction = .copy
        settings.contactPhoneFieldAction = .iMessage
        #expect(settings.contactFieldPreferences == ContactFieldPreferences(phone: .iMessage, email: .copy, address: .openInMaps))
    }

    /// 카드 전화번호 ↩ 의 처음 값은 예전 설정(contacts.phoneAction 복사/전화)에서 가져온다
    @Test func phoneFieldActionMigratesFromLegacySetting() {
        let store = TestSupport.makeDefaults("integrations-legacy-phone")
        defer { store.cleanup() }
        #expect(IntegrationSettings(defaults: store.defaults).contactPhoneFieldAction == .copy)
        store.defaults.set("call", forKey: "contacts.phoneAction")
        #expect(IntegrationSettings(defaults: store.defaults).contactPhoneFieldAction == .call)
        store.defaults.set("message", forKey: "contacts.phoneFieldAction")
        #expect(IntegrationSettings(defaults: store.defaults).contactPhoneFieldAction == .message)
        store.defaults.set("openInMaps", forKey: "contacts.phoneFieldAction") // 전화에 없는 선택은 버린다
        #expect(IntegrationSettings(defaults: store.defaults).contactPhoneFieldAction == .call)
    }

    /// 런처 질의와 겹칠 말(기능 키워드·앱 이름)은 설정 검색어에 넣지 않는다 (SettingsProviderTests 의 자모 충돌 전례)
    @Test func integrationSectionKeywordsAvoidLauncherWords() {
        let words = Set(SettingsSection.integrations.keywords.map { $0.lowercased() })
        for word in ["music", "battery", "bat", "email", "im", "1p", "1password", "음악", "배터리", "play", "next"] {
            #expect(!words.contains(word), "\(word)")
        }
        #expect(SettingsSection.integrations.page == .features)
    }
}
