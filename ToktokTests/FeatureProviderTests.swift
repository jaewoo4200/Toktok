import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// Alfred 기본 기능 프로바이더(계산기, 터미널, 시스템 명령, 스니펫, 북마크, 사전)와 큰 글자 연결.
/// 실제 OS 동작(잠자기, 붙여넣기, 터미널 실행)은 부르지 않고 항목·라우팅·payload 만 확인한다.
@Suite("Feature providers")
@MainActor
final class FeatureProviderTests {
    private let directory: URL
    /// 기능 설정의 테스트 전용 UserDefaults 도메인 (끝나면 값과 plist 파일을 지운다)
    private let featureDefaults: TestSupport.TestDefaults
    private let features: FeatureSettings
    /// 시스템 명령 추가 설정의 테스트 전용 도메인 (실제 설정의 명령별 끄기·키워드에 영향받지 않게)
    private let commandDefaults: TestSupport.TestDefaults
    private let commandSettings: SystemCommandSettings

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        featureDefaults = TestSupport.makeDefaults("features")
        features = FeatureSettings(defaults: featureDefaults.defaults)
        commandDefaults = TestSupport.makeDefaults("system")
        commandSettings = SystemCommandSettings(defaults: commandDefaults.defaults)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        featureDefaults.cleanup()
        commandDefaults.cleanup()
    }

    private func parse(_ raw: String, _ provider: KeywordSearchProvider) -> ParsedQuery {
        QueryParser.parse(raw, keywords: provider.keywords)
    }

    private func makeCoordinator(_ providers: [SearchProvider]) -> SearchCoordinator {
        SearchCoordinator(providers: providers, usageStore: TestSupport.makeUsageStore(in: directory), settings: TestSupport.makeSettings())
    }

    // MARK: - 계산기

    @Test func calculatorAnswersExpressionsInDefaultMode() async {
        let provider = CalculatorProvider(features: features)
        let items = await provider.search(parse("1+2*3", provider), limit: 10)
        #expect(items.map(\.title) == ["7"])
        #expect(items.first?.kind == .calculation)
        #expect(items.first?.payload[CalculatorPayload.plain] == "7")
        #expect(items.first?.payload[ActionRegistry.defaultActionPayloadKey] == CopyCalculationAction.actionID)

        let big = await provider.search(parse("1234*1000", provider), limit: 10)
        #expect(big.first?.title == "1,234,000")
        #expect(big.first?.payload[CalculatorPayload.plain] == "1234000")
    }

    @Test func trigonometryUsesDegreesByDefaultAndShowsTheUnit() async {
        // 설정을 건드리지 않은 상태: `sin 45` 는 0.7071 이고, 부제가 어느 단위로 계산했는지와 다른 단위의 값을 알려 준다
        #expect(features.calculatorAngleUnit == .degrees)
        let provider = CalculatorProvider(features: features)
        let sine = await provider.search(parse("sin 45", provider), limit: 10)
        #expect(sine.map(\.title) == ["0.7071067812"])
        #expect(sine.first?.subtitle == "sin 45 = 0.7071067812 · 도 기준 · 라디안 단위로는 0.8509035245 · ↩ 결과 복사")
        // π 가 든 각도는 도 모드에서도 라디안이고, 단위에 달려 있지 않으니 안내가 없다
        let pi = await provider.search(parse("sin(pi/2)", provider), limit: 10)
        #expect(pi.first?.subtitle == "sin(pi/2) = 1 · ↩ 결과 복사")
        // 단위를 적은 식과 각도와 무관한 식에도 안내가 없다
        for text in ["sin 45°", "sin 45도", "cos 1.5 rad", "1+2", "sqrt 2 * 3"] {
            let items = await provider.search(parse(text, provider), limit: 10)
            #expect(items.first?.subtitle?.contains("기준") == false, "\(text)")
        }
    }

    @Test func radianSettingShowsTheDegreeAlternative() async {
        features.calculatorAngleUnit = .radians
        let provider = CalculatorProvider(features: features)
        let sine = await provider.search(parse("sin 45", provider), limit: 10)
        #expect(sine.first?.title == "0.8509035245")
        #expect(sine.first?.subtitle == "sin 45 = 0.8509035245 · 라디안 기준 · 도 단위로는 0.7071067812 · ↩ 결과 복사")
        let inverse = await provider.search(parse("asin 1", provider), limit: 10)
        #expect(inverse.first?.subtitle == "asin 1 = 1.5707963268 · 라디안 기준 · 도 단위로는 90 · ↩ 결과 복사")
    }

    @Test func errorRowNamesTheUnitWhenTheOtherUnitWorks() async {
        let provider = CalculatorProvider(features: features)
        let tangent = await provider.search(parse("tan 90", provider), limit: 10)
        #expect(tangent.map(\.id) == ["calculator:error"])
        #expect(tangent.first?.subtitle == "tan 90 · 결과가 정의되지 않거나 너무 큽니다 · 도 기준 · 라디안 단위로는 -1.9952004122")
        // 어느 단위에서도 안 되는 식에는 단위 안내가 없다
        let zero = await provider.search(parse("1/0", provider), limit: 10)
        #expect(zero.first?.subtitle == "1/0 · 0으로 나눌 수 없습니다")
        #expect(CalculatorProvider.angleText(AngleNote(unit: .radians, alternative: nil)) == "라디안 기준")
    }

    @Test func pastedTrailingEqualsIsNotShownInTheExpression() async {
        let provider = CalculatorProvider(features: features)
        let sum = await provider.search(parse("2+3=", provider), limit: 10)
        #expect(sum.first?.title == "5")
        #expect(sum.first?.subtitle == "2+3 = 5 · ↩ 결과 복사")
        #expect(sum.first?.payload[CalculatorPayload.expression] == "2+3")
        let error = await provider.search(parse("= 1/0=", provider), limit: 10)
        #expect(error.first?.subtitle == "1/0 · 0으로 나눌 수 없습니다")
        // 끝의 = 는 하나만 뗀다: 둘이면 계산기와 같이 오류 줄
        let doubled = await provider.search(parse("= 2+3==", provider), limit: 10)
        #expect(doubled.map(\.id) == ["calculator:error"])
    }

    @Test func equalsContinuationFollowsTheDefaultDegreeSetting() {
        // 결과 줄(0.7071…)과 이어 계산에 들어가는 값이 같은 단위여야 한다
        let continued = CalculatorProvider.continuedQuery(previous: "sin 45", current: "sin 45=", features: features, otherKeywords: [])
        #expect(continued == "0.707106781186547")
        features.calculatorAngleUnit = .radians
        #expect(CalculatorProvider.continuedQuery(previous: "sin 45", current: "sin 45=", features: features, otherKeywords: []) == "0.850903524534118")
    }

    @Test func angleUnitHelpExplainsTheCurrentSetting() {
        #expect(FeatureSettingsView.angleUnitHelp(.degrees).hasPrefix("sin 45 = 0.7071"))
        #expect(FeatureSettingsView.angleUnitHelp(.radians).hasPrefix("sin 45 = 0.8509"))
        for unit in AngleUnit.allCases {
            #expect(FeatureSettingsView.angleUnitHelp(unit).contains("45°·45도·45 deg"), "\(unit)")
        }
    }

    @Test(arguments: ["safari", "010-1234-5678", "42", "2026-10-21", "pi"])
    func calculatorIgnoresNonExpressions(text: String) async {
        let provider = CalculatorProvider(features: features)
        #expect(await provider.search(parse(text, provider), limit: 10).isEmpty)
    }

    @Test func calculatorKeywordShowsUsageResultsAndErrors() async {
        let provider = CalculatorProvider(features: features)
        #expect(provider.keywords == ["="])
        let usage = await provider.search(parse("=", provider), limit: 10)
        #expect(usage.map(\.id) == ["calculator:usage"])
        let power = await provider.search(parse("=2^10", provider), limit: 10)
        #expect(power.map(\.title) == ["1,024"])
        let error = await provider.search(parse("= 1/0", provider), limit: 10)
        #expect(error.map(\.id) == ["calculator:error"])
        #expect(error.first?.payload[HintPayload.message]?.isEmpty == false)
        // 키워드 모드에서는 낱말도 오류 줄로 답한다
        let word = await provider.search(parse("= hello", provider), limit: 10)
        #expect(word.map(\.id) == ["calculator:error"])
    }

    @Test func disabledCalculatorIsSilent() async {
        features.calculatorEnabled = false
        let provider = CalculatorProvider(features: features)
        #expect(provider.keywords.isEmpty)
        #expect(await provider.search(QueryParser.parse("1+2"), limit: 10).isEmpty)
    }

    @Test func calculatorResultIsPinnedAboveOtherResults() async {
        let apps = FakeProvider(id: "apps") { _ in
            [SearchItem(id: "app:/Applications/1+2.app", title: "1+2", kind: .application, path: "/Applications/1+2.app", kindPriority: 100)]
        }
        let coordinator = makeCoordinator([apps, CalculatorProvider(features: features)])
        coordinator.search("1+2")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 && coordinator.results.count == 2 }
        #expect(coordinator.results.map(\.id) == ["calculator:result", "app:/Applications/1+2.app"])
    }

    // MARK: - 터미널

    @Test func terminalPrefixRoutesOnlyToTerminal() async {
        let files = FakeProvider(id: "files") { _ in [TestSupport.fileItem("ls")] }
        let coordinator = makeCoordinator([files, TerminalProvider(features: features)])
        coordinator.search(">ls -la")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
        #expect(coordinator.query.mode == .keyword(">"))
        #expect(coordinator.results.map(\.id) == ["terminal:run"])
        #expect(coordinator.results.first?.item.payload[TerminalPayload.command] == "ls -la")
        #expect(files.received.isEmpty)
    }

    @Test func terminalPrefixAloneShowsUsageAndCanBeChanged() async {
        let provider = TerminalProvider(features: features)
        #expect(await provider.search(parse(">", provider), limit: 10).map(\.id) == ["terminal:usage"])
        features.terminalPrefix = "$"
        #expect(provider.keywords == ["$"])
        let items = await provider.search(parse("$pwd", provider), limit: 10)
        #expect(items.first?.payload[TerminalPayload.command] == "pwd")
        features.terminalEnabled = false
        #expect(provider.keywords.isEmpty)
    }

    // MARK: - 시스템 명령

    private let apps = [
        SystemControl.RunningApp(pid: 101, name: "Safari", bundleIdentifier: "com.apple.Safari", bundlePath: "/Applications/Safari.app"),
        SystemControl.RunningApp(pid: 102, name: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", bundlePath: "/Applications/Slack.app"),
        SystemControl.RunningApp(pid: 103, name: "카카오톡", bundleIdentifier: "com.kakao.KakaoTalkMac", bundlePath: "/Applications/KakaoTalk.app"),
    ]

    private func systemProvider(volumes: [SystemControl.Volume] = []) -> SystemCommandProvider {
        let apps = self.apps
        return SystemCommandProvider(features: features, commandSettings: commandSettings, runningApps: { apps }, volumes: { volumes })
    }

    @Test(arguments: ["잠자기", "sleep", "ㅈㅈㄱ", "wkawkrl", "Sleep"])
    func systemCommandsMatchByName(text: String) async {
        let provider = systemProvider()
        let ids = await provider.search(parse(text, provider), limit: 20).map(\.id)
        #expect(ids.contains("system:sleep"))
    }

    @Test func systemCommandsCoverEveryCommandByEnglishName() async {
        let provider = systemProvider(volumes: [SystemControl.Volume(url: URL(fileURLWithPath: "/Volumes/USB"), name: "USB")])
        for command in SystemCommand.allCases {
            let english = command.names.first { $0.allSatisfy(\.isASCII) } ?? command.title
            let ids = await provider.search(parse(english, provider), limit: 30).map(\.id)
            #expect(ids.contains("system:\(command.rawValue)"), "\(command) ← \(english)")
        }
    }

    @Test func systemCommandsIgnoreUnrelatedText() async {
        let provider = systemProvider()
        #expect(await provider.search(parse("photoshop", provider), limit: 20).isEmpty)
        #expect(provider.minimumQueryLength(for: .default) == 2)
    }

    @Test func confirmationIsRequiredForDestructiveCommands() {
        let confirmed = SystemCommand.allCases.filter(\.needsConfirmation)
        #expect(Set(confirmed) == [.restart, .shutDown, .logOut, .emptyTrash, .quitAll])
    }

    @Test func quitKeywordListsAndFiltersRunningApps() async {
        let provider = systemProvider()
        #expect(provider.keywords.isSuperset(of: ["quit", "eject", "vol"]))
        let all = await provider.search(parse("quit", provider), limit: 20).map(\.id)
        #expect(all == ["system:quit:com.apple.Safari", "system:quit:com.tinyspeck.slackmacgap", "system:quit:com.kakao.KakaoTalkMac", "system:quitAll"])

        let safari = await provider.search(parse("quit saf", provider), limit: 20)
        #expect(safari.map(\.id) == ["system:quit:com.apple.Safari"])
        #expect(safari.first?.payload[SystemCommandPayload.quitPID] == "101")
        #expect(safari.first?.payload[ActionRegistry.defaultActionPayloadKey] == QuitAppAction.actionID)

        let kakao = await provider.search(parse("quit 카카오", provider), limit: 20)
        #expect(kakao.first?.id == "system:quit:com.kakao.KakaoTalkMac")
    }

    @Test func quitWithoutMatchShowsHint() async {
        let provider = systemProvider()
        let items = await provider.search(parse("quit xcode", provider), limit: 20)
        #expect(items.map(\.id) == ["system:quit:none"])
        #expect(items.first?.payload[HintPayload.message] != nil)
    }

    @Test func quitActionsAreMappedToReturnAndCommandReturn() {
        let registry = ActionRegistry.makeDefault()
        let item = SystemCommandProvider.quitItem(apps[0])
        #expect(registry.defaultAction(for: item)?.id == QuitAppAction.actionID)
        #expect(registry.action(for: item, trigger: .command_)?.id == "forceQuitApp")
    }

    @Test func ejectKeywordListsVolumes() async {
        let volumes = [
            SystemControl.Volume(url: URL(fileURLWithPath: "/Volumes/USB"), name: "USB"),
            SystemControl.Volume(url: URL(fileURLWithPath: "/Volumes/Backup"), name: "Backup"),
        ]
        let provider = systemProvider(volumes: volumes)
        let all = await provider.search(parse("eject", provider), limit: 20).map(\.id)
        #expect(all == ["system:ejectAll", "system:eject:/Volumes/USB", "system:eject:/Volumes/Backup"])
        let usb = await provider.search(parse("eject us", provider), limit: 20).map(\.id)
        #expect(usb == ["system:eject:/Volumes/USB"])
        // 기본 모드에서도 "추출 이름" 으로 찾는다
        let plain = await provider.search(parse("추출 back", provider), limit: 20).map(\.id)
        #expect(plain.contains("system:eject:/Volumes/Backup"))
    }

    @Test func ejectWithoutVolumesShowsHintAndHidesEjectAll() async {
        let provider = systemProvider()
        #expect(await provider.search(parse("eject", provider), limit: 20).map(\.id) == ["system:eject:none"])
        #expect(!(await provider.search(parse("eject all", provider), limit: 20).map(\.id).contains("system:ejectAll")))
    }

    @Test func volumeKeywordParsesLevelsAndWords() async {
        let provider = systemProvider()
        let level = await provider.search(parse("vol 30", provider), limit: 20)
        #expect(level.first?.title == "볼륨을 30%로")
        #expect(level.first?.payload[SystemCommandPayload.volumeLevel] == "30")
        #expect(await provider.search(parse("vol 100%", provider), limit: 20).first?.payload[SystemCommandPayload.volumeLevel] == "100")
        #expect(await provider.search(parse("vol up", provider), limit: 20).map(\.id) == ["system:volumeUp"])
        #expect(await provider.search(parse("vol", provider), limit: 20).map(\.id) == ["system:volumeUp", "system:volumeDown", "system:toggleMute"])
        #expect(await provider.search(parse("vol 300", provider), limit: 20).map(\.id) == ["system:volume:usage"])
    }

    @Test func disabledSystemCommandsAreSilent() async {
        features.systemCommandsEnabled = false
        let provider = systemProvider()
        #expect(provider.keywords.isEmpty)
        #expect(await provider.search(QueryParser.parse("잠자기"), limit: 20).isEmpty)
    }

    /// 볼륨 열거 횟수를 세는 상자 (탈출 클로저가 값을 바꿀 수 있게 참조형)
    private final class CallCounter {
        var count = 0
    }

    @Test func defaultModeEnumeratesVolumesOnceUntilAVolumeChanges() async {
        let counter = CallCounter()
        let center = NotificationCenter()
        let provider = SystemCommandProvider(
            features: features,
            commandSettings: commandSettings,
            runningApps: { [] },
            volumes: {
                counter.count += 1
                return [SystemControl.Volume(url: URL(fileURLWithPath: "/Volumes/USB"), name: "USB")]
            },
            volumeNotificationCenter: center
        )
        for text in ["ka", "sl", "ej"] {
            _ = await provider.search(parse(text, provider), limit: 20)
        }
        #expect(counter.count <= 1, "기본 모드는 키 입력마다 볼륨을 열거하지 않는다")
        // 캐시로도 결과는 같다: "ej" 에 모든 디스크 추출, "추출 us" 에 볼륨 항목
        #expect(await provider.search(parse("ej", provider), limit: 20).map(\.id).contains("system:ejectAll"))
        #expect(await provider.search(parse("추출 us", provider), limit: 20).map(\.id).contains("system:eject:/Volumes/USB"))
        #expect(counter.count == 1)

        // 볼륨이 붙거나 떨어지거나 이름이 바뀌면 다음 검색에서 한 번만 다시 읽는다
        for name in SystemCommandProvider.volumeChangeNotifications {
            let before = counter.count
            center.post(name: name, object: nil)
            // 관찰 블록은 메인 큐에서 돈다 (메인에서 보내면 바로). 혹시 다음 차례로 밀려도 기다린다.
            for _ in 0..<100 where counter.count == before {
                _ = await provider.search(parse("ej", provider), limit: 20)
                if counter.count == before { try? await Task.sleep(for: .milliseconds(10)) }
            }
            _ = await provider.search(parse("ej", provider), limit: 20)
            _ = await provider.search(parse("eject", provider), limit: 20)
            #expect(counter.count == before + 1, "\(name.rawValue)")
        }
    }

    @Test func destructiveConfirmationCanDefaultToCancel() {
        let (safe, safeConfirm) = ConfirmationPrompt.makeAlert(
            title: "휴지통을 비울까요?", message: "되돌릴 수 없습니다.", confirmTitle: "휴지통 비우기", defaultIsCancel: true
        )
        let safeReturn = safe.buttons.filter { $0.keyEquivalent == "\r" }
        #expect(safeReturn.count == 1)
        #expect(safeReturn.first !== safeConfirm, "↩ 는 확인이 아니라 취소")
        #expect(safeReturn.first?.title == "취소")
        #expect(safe.buttons.first?.title == "취소", "취소가 첫 버튼(기본)")
        #expect(safeConfirm.title == "휴지통 비우기")
        #expect(safeConfirm.keyEquivalent.isEmpty)
        #expect(safeConfirm.hasDestructiveAction)

        let (plain, plainConfirm) = ConfirmationPrompt.makeAlert(
            title: "지금 재시작할까요?", message: "", confirmTitle: "재시작", defaultIsCancel: false
        )
        #expect(plainConfirm.keyEquivalent == "\r")
        #expect(plain.buttons.first === plainConfirm)
        #expect(plain.buttons.last?.title == "취소")
        #expect(plain.buttons.last?.keyEquivalent == "\u{1b}")
    }

    // MARK: - 스니펫

    private func makeSnippetStore() -> SnippetStore {
        SnippetStore(fileURL: directory.appending(path: "snippets.json", directoryHint: .notDirectory))
    }

    @Test func snippetStoreRoundTrip() {
        let store = makeSnippetStore()
        #expect(store.snippets.isEmpty)
        let added = store.add(keyword: "addr", name: "집 주소", text: "서울시 {date}")
        store.flush()
        let reloaded = makeSnippetStore()
        #expect(reloaded.snippets == [added])
        reloaded.remove(ids: [added.id])
        reloaded.flush()
        #expect(makeSnippetStore().snippets.isEmpty)
    }

    @Test func snippetsAreFoundByKeywordAndName() async {
        let store = makeSnippetStore()
        let address = store.add(keyword: "addr", name: "집 주소", text: "서울시 어딘가")
        store.add(keyword: "sig", name: "메일 서명", text: "감사합니다.\n홍길동 드림")
        let provider = SnippetProvider(features: features, store: store)

        #expect(await provider.search(parse("addr", provider), limit: 10).map(\.id) == ["snippet:\(address.id)"])
        #expect(await provider.search(parse("ad", provider), limit: 10).map(\.id) == ["snippet:\(address.id)"])
        #expect(await provider.search(parse("주소", provider), limit: 10).map(\.id) == ["snippet:\(address.id)"])
        #expect(await provider.search(parse("xyz", provider), limit: 10).isEmpty)

        let all = await provider.search(parse("snip", provider), limit: 10)
        #expect(all.count == 2)
        #expect(all.first?.payload[ActionRegistry.defaultActionPayloadKey] == PasteSnippetAction.actionID)
        let filtered = await provider.search(parse("snip 서명", provider), limit: 10)
        #expect(filtered.first?.title == "메일 서명")
    }

    @Test func snipKeywordWithoutSnippetsShowsHint() async {
        let provider = SnippetProvider(features: features, store: makeSnippetStore())
        #expect(await provider.search(parse("snip", provider), limit: 10).map(\.id) == ["snippets:empty"])
    }

    @Test func snippetActionsFailForDeletedSnippet() async {
        let store = makeSnippetStore()
        let item = SnippetProvider.item(Snippet(keyword: "x", name: "x", text: "x"))
        await #expect(throws: (any Error).self) { try await CopySnippetAction(store: store).perform(item) }
    }

    // MARK: - 북마크

    private let chromeJSON = """
    {"roots": {
      "bookmark_bar": {"type": "folder", "name": "Bookmarks bar", "children": [
        {"type": "url", "name": "Jira 보드", "url": "https://jira.example.com/board"},
        {"type": "url", "name": "GitHub", "url": "https://github.com/"}
      ]},
      "other": {"type": "folder", "name": "Other", "children": [
        {"type": "url", "name": "사내 위키", "url": "https://wiki.example.com/"}
      ]},
      "synced": {"type": "folder", "name": "Mobile", "children": []}
    }}
    """

    private func bookmarkLocations(safari: String? = nil, safariMode: Int16? = nil) throws -> BookmarkProvider.Locations {
        let chrome = directory.appending(path: "Chrome", directoryHint: .isDirectory)
        let profile = chrome.appending(path: "Default", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try Data(chromeJSON.utf8).write(to: profile.appending(path: "Bookmarks", directoryHint: .notDirectory))
        let safariURL = directory.appending(path: "Safari-Bookmarks.plist", directoryHint: .notDirectory)
        if let safari {
            try Data(safari.utf8).write(to: safariURL)
            if let safariMode {
                try FileManager.default.setAttributes([.posixPermissions: safariMode], ofItemAtPath: safariURL.path)
            }
        }
        return BookmarkProvider.Locations(safariBookmarks: safariURL, chromeRoot: chrome)
    }

    @Test func bookmarksLoadFromChromeProfiles() async throws {
        let provider = BookmarkProvider(features: features, locations: try bookmarkLocations())
        await provider.reload()
        #expect(provider.bookmarks.count == 3)
        #expect(provider.safariStatus == .missing)

        let jira = await provider.search(parse("jira", provider), limit: 10)
        #expect(jira.map(\.title) == ["Jira 보드"])
        #expect(jira.first?.payload[WebSearchPayload.url] == "https://jira.example.com/board")
        #expect(jira.first?.payload[ActionRegistry.defaultActionPayloadKey] == OpenBookmarkAction.actionID)
        #expect(jira.first?.subtitle?.contains("Chrome › 북마크바") == true)

        // 기본 모드는 단어 시작 이상만, bm 키워드는 퍼지도 받는다
        #expect(await provider.search(parse("gthb", provider), limit: 10).isEmpty)
        #expect(await provider.search(parse("bm gthb", provider), limit: 10).map(\.title) == ["GitHub"])
        #expect(await provider.search(parse("bm", provider), limit: 10).count == 3)
        #expect(await provider.search(parse("위키", provider), limit: 10).map(\.title) == ["사내 위키"])
        #expect(await provider.search(parse("ㅅㄴ", provider), limit: 10).map(\.title) == ["사내 위키"])
    }

    @Test func emptyBookmarksAreNotReloadedOnEveryKeystroke() async throws {
        let missing = directory.appending(path: "no-bookmarks-\(UUID().uuidString)", directoryHint: .isDirectory)
        let locations = BookmarkProvider.Locations(
            safariBookmarks: missing.appending(path: "Bookmarks.plist", directoryHint: .notDirectory),
            chromeRoot: missing.appending(path: "Chrome", directoryHint: .isDirectory)
        )
        let provider = BookmarkProvider(features: features, locations: locations)
        for _ in 0..<5 {
            #expect(await provider.search(parse("ab", provider), limit: 10).isEmpty)
        }
        #expect(provider.reloadCountForTesting == 1, "북마크가 0개여도 검색은 처음 한 번만 읽는다")
        #expect(provider.safariStatus == .missing)

        // 주기 읽기(reloadLoop 가 부르는 reload)는 그 뒤 새로 생긴 파일을 읽는다
        let profile = locations.chromeRoot.appending(path: "Default", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try Data(chromeJSON.utf8).write(to: profile.appending(path: "Bookmarks", directoryHint: .notDirectory))
        await provider.reload()
        #expect(provider.reloadCountForTesting == 2)
        #expect(provider.bookmarks.count == 3)
    }

    @Test func disabledBrowserIsFilteredOut() async throws {
        let provider = BookmarkProvider(features: features, locations: try bookmarkLocations())
        await provider.reload()
        features.chromeBookmarksEnabled = false
        #expect(await provider.search(parse("jira", provider), limit: 10).isEmpty)
        features.safariBookmarksEnabled = false
        #expect(provider.keywords.isEmpty)
    }

    @Test func unreadableSafariBookmarksShowPermissionHint() async throws {
        let locations = try bookmarkLocations(safari: "x", safariMode: 0o000)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locations.safariBookmarks.path) }
        let provider = BookmarkProvider(features: features, locations: locations)
        await provider.reload()
        #expect(provider.safariStatus == .noPermission)
        #expect(BookmarkProvider.isSafariReadable(locations: locations) == false)
        let items = await provider.search(parse("bm", provider), limit: 10)
        #expect(items.first?.id == "bookmarks:safari-permission")
        #expect(items.first?.payload[WebSearchPayload.url] == BookmarkProvider.fullDiskAccessURL)
        // 기본 모드에는 안내를 섞지 않는다
        #expect(await provider.search(parse("jira", provider), limit: 10).map(\.title) == ["Jira 보드"])
    }

    @Test func bookmarkActionsAreMapped() {
        let registry = ActionRegistry.makeDefault()
        let item = BookmarkProvider.item(for: Bookmark(title: "A", url: "https://a.test/", source: .chrome), browserPath: nil)
        #expect(registry.defaultAction(for: item)?.id == OpenBookmarkAction.actionID)
        #expect(registry.action(for: item, trigger: .option_)?.id == "copyURL")
    }

    // MARK: - 사전

    @Test func dictionaryKeywordsShowUsage() async {
        let provider = DictionaryProvider(features: features)
        #expect(provider.keywords == ["define", "spell"])
        #expect(await provider.search(parse("define", provider), limit: 10).map(\.id) == ["dictionary:usage:define"])
        #expect(await provider.search(parse("spell", provider), limit: 10).map(\.id) == ["dictionary:usage:spell"])
        #expect(await provider.search(QueryParser.parse("apple"), limit: 10).isEmpty)
    }

    @Test func defineReturnsDefinitionOrSuggestions() async {
        let provider = DictionaryProvider(features: features)
        let items = await provider.search(parse("define apple", provider), limit: 10)
        #expect(!items.isEmpty)
        #expect(["dictionary:define", "dictionary:none"].contains(items.first?.id ?? ""))
        #expect(items.first?.payload[DictionaryPayload.word] == "apple")
        #expect(items.first?.payload[ActionRegistry.defaultActionPayloadKey] == OpenDictionaryAction.actionID)
    }

    @Test func spellSuggestsCorrections() async {
        let provider = DictionaryProvider(features: features)
        let items = await provider.search(parse("spell recieve", provider), limit: 10)
        // 순서는 실제 철자 검사기의 판정에 따라 달라지므로 여기서는 보지 않는다 (순서는 TerminalSpellFeatureTests 가 가짜 검사기로 확인)
        #expect(items.contains { $0.id == "dictionary:spell" })
        #expect(items.map(\.title).contains("receive"))
        #expect(items.first?.payload[ActionRegistry.defaultActionPayloadKey] == CopyWordAction.actionID)
    }

    // MARK: - 큰 글자

    @Test func largeTypeTextPrefersPayload() {
        #expect(LargeTypeAction.text(for: SearchItem(id: "a", title: "제목", kind: .other)) == "제목")
        #expect(LargeTypeAction.text(for: SearchItem(id: "a", title: "제목", kind: .other, payload: [LargeTypePayload.text: " 7 "])) == "7")
        #expect(LargeTypeAction.textItem("안녕").payload[LargeTypePayload.text] == "안녕")
    }

    @Test func commandLShowsSelectionOrTypedText() async {
        let settings = TestSupport.makeSettings()
        let calculator = CalculatorProvider(features: features)
        let coordinator = SearchCoordinator(providers: [calculator], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        let viewModel = LauncherViewModel(coordinator: coordinator, registry: .makeDefault(), settings: settings)

        viewModel.setQuery("6*7")
        await TestSupport.waitUntil("계산 결과") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
        let performed = viewModel.handle(.largeType).performed
        #expect(performed?.actionID == LargeTypeAction.actionID)
        #expect(performed?.itemID == "calculator:result")

        viewModel.setQuery("그냥 글자")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.handle(.largeType).performed?.itemID == "largetype:text")

        viewModel.setQuery("")
        #expect(viewModel.handle(.largeType).isHandled)
    }

    // MARK: - 설정

    @Test func keywordFieldsAreNormalized() {
        #expect(FeatureSettings.keywords(" Define, def ,, two words,DEF") == ["define", "def"])
        #expect(FeatureSettings.keywords(">") == [">"])
        #expect(FeatureSettings.keywords("  ").isEmpty)
    }

    @Test func featureSettingsPersist() {
        let suite = TestSupport.makeDefaults("features")
        defer { suite.cleanup() }
        let first = FeatureSettings(defaults: suite.defaults)
        #expect(first.calculatorKeyword == "=")
        #expect(first.terminalApp == .terminal)
        #expect(first.calculatorAngleUnit == .degrees, "기본 각도 단위는 도")
        first.calculatorKeyword = "calc"
        first.terminalApp = .iTerm
        first.dictionaryEnabled = false
        first.calculatorAngleUnit = .radians
        let second = FeatureSettings(defaults: suite.defaults)
        #expect(second.calculatorKeyword == "calc")
        #expect(second.terminalApp == .iTerm)
        #expect(second.dictionaryEnabled == false)
        #expect(second.calculatorAngleUnit == .radians, "고른 단위는 저장된다")
    }
}
