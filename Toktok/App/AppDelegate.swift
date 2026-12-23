import AppKit
import ToktokCore

/// 앱의 조립 지점. 각 모듈은 생성자 주입으로 연결하고, 이 파일은 "무엇을 어떻게 잇는지"만 안다.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = SettingsStore.shared

    private(set) var usageStore: UsageStore!
    private(set) var coordinator: SearchCoordinator!
    /// 검색 프로바이더 (설정 창이 키워드 겹침을 보는 데 쓴다)
    private(set) var providers: [SearchProvider] = []
    private(set) var actions: ActionRegistry!
    private(set) var launcher: LauncherController!
    private(set) var statusBar: StatusBarController!
    private(set) var tapMonitor: ModifierTapMonitor!
    private(set) var dragWheel: DragWheelController!
    private(set) var snippetExpansion: SnippetExpansionMonitor!
    private var terminationSignalSource: DispatchSourceSignal?

    /// 이 실행에서 켜는 것 (테스트 host 면 전역 입력·개발 훅·정리·안내 창을 모두 끈다, `LaunchPlan`)
    let launchPlan = LaunchPlan.current

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 데이터·로그 폴더를 먼저 정한다 (테스트 host 면 임시 폴더와 다른 인스턴스가 알아볼 표식, `AppDataLocation`)
        _ = AppDataLocation.current
        UserNotificationPresenter.install() // 톡톡이 앞에 있을 때도 알림 배너가 뜨게 (Caffeinate·워크플로)
        if launchPlan.clearsStaleState {
            CaffeinateController.shared.clearStaleNoticeAtLaunch()
            // 비정상 종료로 남은 클립 미리보기 임시 파일 (끝난 프로세스의 폴더만)
            ClipboardPreviewFiles.sweepStale()
        }
        usageStore = UsageStore()

        let providers: [SearchProvider] = [
            AppIndexProvider(settings: settings),
            SpotlightProvider(settings: settings),
            FileBrowserProvider(settings: settings.fileBrowser),
            ContactsProvider(settings: settings),
            CaffeinateProvider(),
            // 워크플로를 웹 검색보다 앞에: 같은 키워드(wiki, maps …)를 둘 다 쓰면 쓰던 워크플로 결과가 새 기본 웹 엔진 줄보다 먼저 나온다
            WorkflowProvider(store: WorkflowStore.shared, usageCount: { [usageStore = usageStore!] in usageStore.stats(for: $0)?.count ?? 0 }),
            WebSearchProvider(settings: settings),
            SettingsProvider(),
            ClipboardProvider(snippetListQuery: ClipboardProvider.snippetListQuery(features: .shared)),
            ClipboardClearProvider(),
        ] + FeatureProviders.make()
        self.providers = providers
        coordinator = SearchCoordinator(providers: providers, usageStore: usageStore, settings: settings)
        coordinator.statistics = UsageStatistics.shared
        actions = ActionRegistry.makeDefault()
        WorkflowActions.register(in: actions)

        launcher = LauncherController(
            coordinator: coordinator,
            actions: actions,
            usageStore: usageStore,
            settings: settings,
            statistics: UsageStatistics.shared
        )
        statusBar = StatusBarController(launcher: launcher, settings: settings)
        // 클립보드 기록 읽기(런처 `clip` 검색·붙여넣기)는 모든 인스턴스에서 된다. 보드 감시는 아래 소유 인스턴스만 켠다.
        ClipboardHistory.shared.hideLauncher = { [weak self] in self?.launcher.hide() }
        // 클립보드 뷰어 핫키가 여는 런처 (핫키 등록은 아래 소유 인스턴스만)
        ClipboardHotkeyController.shared.presenter = launcher
        MusicHotkeyController.shared.attach(presenter: launcher) // Music 핫키 (설정에서 켜야, 전역 입력을 맡은 인스턴스만)
        ToktokHotkeys.launcher.presenter = launcher
        ToktokHotkeys.snippetViewer.presenter = launcher
        WorkflowLauncherBridge.shared.attach(presenter: launcher, coordinator: coordinator) // 워크플로 'Show Alfred'·이어지는 입력·rerun·창 유지
        UniversalActionsController.shared.launcher = launcher
        ToktokHotkeys.universalActions.presenter = UniversalActionsController.shared

        tapMonitor = ModifierTapMonitor(settings: settings) { [weak self] in
            self?.launcher.toggle(source: .doubleTap)
        }
        snippetExpansion = SnippetExpansionMonitor()
        // F-30 드래그 휠: 파일 드래그 중 수정키 탭 → 변환/도구/액션 휠 (같은 액션 레지스트리를 쓴다)
        dragWheel = DragWheelController(registry: actions, settings: DragWheelSettings.shared)
        // 파일을 끄는 중에는 휠 키와 같은 런처 더블 탭을 열지 않는다. 여기서는 잇기만 한다:
        // 휠 감시와 ⌥⌥ 감시의 시작은 아래 소유 인스턴스만 한다 (`OwnedFeatures.startDragWheel`·`startDoubleTapTrigger`).
        dragWheel.connectLauncherSuppression(to: tapMonitor, launcher: settings)

        // 전역 입력을 보는 기능들(⌥⌥ 호출, 드래그 휠, 스니펫 자동 확장, 핫키)과 클립보드 기록 감시는 앱 테스트의 host 로 떠 있을 때와
        // 같은 번들 ID 의 톡톡이 먼저 떠 있을 때는 켜지 않는다 (OwnedFeatures: 같은 키 입력에 둘 다 반응하거나, 맡은 쪽이 되돌린 클립보드를 다른 쪽이 기록하지 않게).
        if launchPlan.startsOwnedFeatures { startOwnedFeaturesWhenOwner() }

        installMainMenu()
        installTerminationSignalHandler()
        // 개발용 분산 알림 훅은 누구나 보낼 수 있으므로 Debug 빌드에서만 켠다 (Release 설치본에는 없다). 테스트 host 도 끈다.
        // `#if DEBUG` 는 지우지 않는다: 휠의 훅 함수(`DragWheelController.installDeveloperHooks`)는 Debug 에서만 컴파일된다 (리뷰 G 1·2).
        #if DEBUG
        if launchPlan.installsDeveloperHooks {
            dragWheel.installDeveloperHooks()
            installDeveloperHooks()
        }
        #endif

        // 프로바이더 미리 읽기 (앱 색인, 연락처, 북마크). 테스트 host 는 실제 연락처·북마크를 읽지 않게 건너뛴다 (리뷰 G 5)
        if launchPlan.warmsUpProviders { Task { await coordinator.warmUp() } }
        Task { await logLaunch() }
        PermissionMonitor.shared.refresh()
        if launchPlan.showsOnboarding { OnboardingWindowController.shared.showOnFirstLaunch() }
    }

    /// 이 인스턴스가 전역 입력을 맡으면(InstanceOwnership) ⌥⌥ 호출, 드래그 휠, 클립보드 기록 감시, 스니펫 자동 확장, 핫키들을 켠다.
    /// 먼저 뜬 톡톡이 있으면 그쪽이 끝날 때까지 실행 목록을 지켜보다가 이어받는다. 테스트 host 에서는 부르지 않는다 (`LaunchPlan`).
    private func startOwnedFeaturesWhenOwner() {
        InstanceOwnership.shared.start(features: OwnedFeatures(
            startClipboardHistory: { [weak self] in
                ClipboardHistory.shared.start(hideLauncher: { self?.launcher.hide() })
            },
            // 스니펫 전역 자동 확장 (설정에서 켜야 모니터가 설치된다)
            startSnippetExpansion: { [weak self] in self?.snippetExpansion.start() },
            // 켜진 워크플로의 핫키 트리거를 전역 핫키로 등록
            startWorkflowHotkeys: { WorkflowHotkeyController.shared.start() },
            // 클립보드 뷰어 핫키 (설정 기본 ⌥⌘C)
            startClipboardHotkey: { ClipboardHotkeyController.shared.start() },
            // 런처 호출 핫키 (호출 방식이 키 조합일 때)·스니펫 뷰어 핫키 (설정했을 때)
            startLauncherHotkey: {
                ToktokHotkeys.launcher.start()
                ToktokHotkeys.universalActions.start()
            },
            startSnippetViewerHotkey: { ToktokHotkeys.snippetViewer.start() },
            // ⌘C⌘C 클립 이어 붙이기 (설정에서 켰을 때만 전역 키 입력을 본다)
            startClipboardMerge: { ClipboardMergeMonitor.shared.start() },
            // ⌥⌥ 런처 호출 (손쉬운 사용 권한이 없으면 여기서 묻는다)
            startDoubleTapTrigger: { [weak self] in self?.tapMonitor.start() },
            startDragWheel: { [weak self] in self?.dragWheel.start() }
        ))
    }

    /// 종료 때: 클립보드 뷰어 핫키를 풀고 미리보기 임시 파일을 지운다 (테스트는 가짜 registrar 컨트롤러와 임시 폴더를 넘긴다)
    static func releaseClipboardResources(hotkeys: ClipboardHotkeyController, previewFiles: ClipboardPreviewFiles) {
        hotkeys.stop()
        previewFiles.removeAll()
    }

    /// 한 기능(`providerID`, 기본은 클립보드 뷰어) 말고 키워드를 쓰는 기능들의 (이름, 지금 키워드). 설정 창 키워드 겹침 경고용
    /// (클립보드 섹션, 웹 검색 표는 "web").
    static func otherKeywordOwners(excluding providerID: String = "clipboard") -> [(name: String, keywords: Set<String>)] {
        guard let delegate = NSApp.delegate as? AppDelegate else { return [] }
        return delegate.providers.compactMap { provider in
            guard provider.id != providerID, let keywordProvider = provider as? KeywordSearchProvider else { return nil }
            return (keywordFeatureName(provider.id), keywordProvider.keywords)
        }
    }

    static func keywordFeatureName(_ providerID: String) -> String {
        switch providerID {
        case "web": "웹 검색"
        case "caffeinate": "Caffeinate"
        case "workflows": "워크플로"
        case "bookmarks": "북마크"
        case "snippets": "스니펫"
        case "terminal": "터미널"
        case "dictionary": "사전"
        case "system": "시스템 명령"
        case "contacts": "연락처"
        case "calculator": "계산기"
        case "settings": "설정"
        case "battery": "배터리"
        case "music": "Music"
        case "onePassword": "1Password"
        case "customCommands": CustomCommandProvider.featureName
        case "clipboard": "클립보드"
        case "help": "도움말"
        case ClipboardClearProvider.providerID: "클립보드 기록 지우기"
        default: providerID
        }
    }

    /// 실행 위치·버전·권한 상태를 로그에 한 줄 남긴다 (설치 후 권한이 이어졌는지 `tools/install.sh` 와 사용자가 확인하는 데 쓴다).
    private func logLaunch() async {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif
        let snapshot = await PermissionSnapshot.current()
        DebugLog.log("launch: version=\(version) config=\(configuration) path=\(Bundle.main.bundlePath) pid=\(ProcessInfo.processInfo.processIdentifier) \(snapshot.logDescription)")
    }

    /// `kill <pid>` (SIGTERM) 도 ⌘Q 처럼 정상 종료해 학습 기록·통계·스니펫을 저장하게 한다.
    /// 기본 SIGTERM 처리는 applicationWillTerminate 를 거치지 않고 프로세스를 끝내므로, 아직 저장 예약 중인 기록을 잃는다.
    private func installTerminationSignalHandler() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                DebugLog.log("SIGTERM: terminating")
                NSApp.terminate(nil)
            }
        }
        source.resume()
        terminationSignalSource = source
    }

    /// 메뉴 막대 앱이라 보이는 메뉴는 없지만, ⌘C/⌘V/⌘A/⌘Z/⌘W 같은 표준 편집 단축키가 창 안에서 동작하려면 main menu 가 있어야 한다.
    private func installMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "톡톡 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "편집")
        edit.addItem(withTitle: "실행 취소", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "실행 복귀", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "오려두기", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "복사", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "붙여넣기", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "전체 선택", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "윈도우")
        window.addItem(withTitle: "닫기", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)

        NSApp.mainMenu = main
    }

    /// 개발·자동화용 훅: 손쉬운 사용 권한 없이도 패널을 열고 닫고, 상태를 파일로 받을 수 있게 분산 알림을 받는다.
    /// Debug 빌드에서만 등록한다 (`DeveloperHooks`: 이름 규칙, 끄는 법, 출력 경로 제한). 예) swift tools/toktokctl.swift show
    private func installDeveloperHooks() {
        // 릴리스 빌드에서는 아무것도 등록하지 않는다 (DeveloperHooks.observe 도 같은 판정으로 막는다)
        guard DeveloperHooks.isEnabled else { return }
        installWindowSnapshotHook()
        DeveloperHooks.observe("show") { [weak self] _ in self?.launcher.show() }
        DeveloperHooks.observe("hide") { [weak self] _ in self?.launcher.hide() }
        // 패널 PNG 와 옆에 결과 목록(.txt). object = "/임시/경로.png" (임시 폴더 밖이면 쓰지 않는다)
        DeveloperHooks.observe("snapshot") { [weak self] note in
            guard let self, let path = note.object as? String,
                  let pngURL = DeveloperHooks.checkedOutputURL(path, hook: "snapshot")
            else { return }
            let ok = self.launcher.writeSnapshot(to: pngURL)
            let lines = self.coordinator.results.map {
                "\($0.item.kind.rawValue)\t\(String(format: "%.3f", $0.score))\t\($0.item.title)\t\($0.item.path ?? "")"
            }
            let report = "snapshot=\(ok ? "ok" : "failed")\nvisible=\(self.launcher.isVisible)\nquery=\(self.coordinator.query.raw)\npending=\(self.coordinator.pendingProviders)\nstate=\(self.launcher.debugState)\n" + lines.joined(separator: "\n") + "\n"
            DeveloperHooks.writeReport(report, to: path + ".txt", hook: "snapshot")
            NSLog("toktok snapshot %@ -> %@", pngURL.path, ok ? "ok" : "failed")
        }
        // 창을 띄우지 않고 검색만 실행해 결과를 파일로 쓴다 (사용자 키 입력을 가로채지 않는 검증용). object = "검색어|/임시/결과.txt"
        DeveloperHooks.observe("probe") { [weak self] note in
            guard let self, let payload = note.object as? String,
                  let separator = payload.lastIndex(of: "|") else { return }
            let text = String(payload[..<separator])
            let path = String(payload[payload.index(after: separator)...])
            // 검색을 돌리기 전에 경로부터 거른다 (writeReport 가 쓰기 직전에 한 번 더 본다)
            guard DeveloperHooks.checkedOutputURL(path, hook: "probe") != nil else { return }
            guard !self.launcher.isVisible else {
                DeveloperHooks.writeReport("busy: panel visible\n", to: path, hook: "probe")
                return
            }
            let started = Date()
            // 검증용 검색은 사용 통계(검색 횟수)에 세지 않는다: 같은 데이터 폴더를 쓰는 설치본의 stats.json 에 쓰지 않게 (tools/smoke.sh)
            let statistics = self.coordinator.statistics
            self.coordinator.statistics = nil
            self.coordinator.search(text)
            self.coordinator.statistics = statistics
            Task { @MainActor in
                while self.coordinator.pendingProviders > 0, Date().timeIntervalSince(started) < 5 {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                let lines = self.coordinator.results.map {
                    "\($0.item.kind.rawValue)\t\(String(format: "%.3f", $0.score))\t\($0.item.title)\t\($0.item.path ?? "")\t\($0.item.subtitle ?? "")"
                }
                let elapsed = Int(Date().timeIntervalSince(started) * 1000)
                let report = "query=\(text)\nelapsed_ms=\(elapsed)\npending=\(self.coordinator.pendingProviders)\nmode=\(self.coordinator.query.mode)\nfallback=\(self.coordinator.isShowingFallback)\n" + lines.joined(separator: "\n") + "\n"
                DeveloperHooks.writeReport(report, to: path, hook: "probe")
                if !self.launcher.isVisible { self.coordinator.clear() }
            }
        }
        DeveloperHooks.observe("query") { [weak self] note in
            guard let self, let text = note.object as? String else { return }
            self.launcher.show()
            self.launcher.setQuery(text)
        }
        // "key" 훅은 DeveloperKeyEvents 하나가 받아 spec 을 순서대로 처리한다. 키 이벤트로 게시하지 않는 spec 은 이 처리기로 넘어온다.
        DeveloperKeyEvents.launcherCommandHandler = { [weak self] spec in
            guard let self, let command = AppDelegate.launcherKeyCommands[spec] else { return false }
            self.launcher.inject(command)
            return true
        }
        DeveloperKeyEvents.installOnce()
    }

    /// `key` 훅에서 키 이벤트 대신 런처 명령으로 바로 넣는 spec (스크롤·수정키 힌트 확인용).
    /// down/up/esc/return/tab/글자는 DeveloperKeyEvents 가 실제 키 이벤트로 게시한다 (↓/↑ 는 필드 편집기를 거쳐 같은 moveDown/moveUp 이 된다).
    /// 두 집합은 겹치지 않아야 한다 (DeveloperHooksTests). 겹치면 한 번 보낸 키가 두 번 실행된다.
    static let launcherKeyCommands: [String: LauncherCommand] = [
        "pagedown": .pageDown, "pageup": .pageUp, "home": .moveToFirst, "end": .moveToLast,
        "right": .openActions, "left": .closeActions,
        "cmd": .modifiersChanged(.command_), "opt": .modifiersChanged(.option_),
        "ctrl": .modifiersChanged(.control_), "none": .modifiersChanged(.plain),
    ]

    static var launcherKeySpecs: Set<String> { Set(launcherKeyCommands.keys) }

    /// 설정 창·통계 창을 열어 PNG 로 찍고 닫는다. object = "settings|/임시/경로.png", "settings.<섹션>|/임시/경로.png", "stats|/임시/경로.png", "onboarding|/임시/경로.png"
    private func installWindowSnapshotHook() {
        DeveloperHooks.observe("window") { note in
            guard let payload = note.object as? String, let separator = payload.lastIndex(of: "|") else { return }
            let target = String(payload[..<separator])
            let path = String(payload[payload.index(after: separator)...])
            // 창을 열기 전에 경로부터 거른다
            guard DeveloperHooks.checkedOutputURL(path, hook: "window") != nil else { return }
            let isStats = target == "stats"
            let isOnboarding = target == "onboarding"
            if isStats {
                UsageStatisticsWindowController.shared.show()
            } else if isOnboarding {
                OnboardingWindowController.shared.show()
            } else {
                SettingsWindowController.shared.show(hookTarget: target)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1600))
                // 기다리는 사이 경로가 바뀌었을 수 있어 쓰기 직전에 다시 거른다 (거부되면 창은 열어 둔 채 둔다)
                guard let url = DeveloperHooks.checkedOutputURL(path, hook: "window") else { return }
                let ok = isStats
                    ? UsageStatisticsWindowController.shared.writeSnapshotAndClose(to: url)
                    : isOnboarding
                        ? OnboardingWindowController.shared.writeSnapshotAndClose(to: url)
                        : SettingsWindowController.shared.writeSnapshotAndClose(to: url)
                NSLog("toktok window snapshot %@ -> %@", target, ok ? "ok" : "failed")
            }
        }
    }

    /// `toktok://runtrigger/…` (워크플로 External Trigger, WorkflowURLScheme.swift)
    func application(_ application: NSApplication, open urls: [URL]) { WorkflowURLScheme.open(urls) }

    /// Finder·Spotlight 에서 이미 떠 있는 톡톡을 다시 열면 설정 창을 연다 (메뉴 막대 아이콘을 숨겼을 때 설정에 닿는 길).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.shared.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 스니펫 붙여넣기 뒤 원래 클립보드 복원이 기다리는 중이면 지금 되돌린다 (기다리는 작업은 프로세스와 함께 사라진다)
        ClipboardRestoreScheduler.shared.restorePendingNow()
        ConversionRunner.cancelAll()
        IWorkBackend.sendPendingQuitsNow()
        Shell.terminateAll()
        WorkflowScriptRunner.terminateAll() // 워크플로 스크립트·osascript (사용자 AppleScript 포함)
        tapMonitor?.stop()
        dragWheel?.stop()
        snippetExpansion?.stop()
        WorkflowHotkeyController.shared.stop()
        Self.releaseClipboardResources(hotkeys: .shared, previewFiles: .shared)
        ToktokHotkeys.stopLauncherAndSnippetViewer()
        ClipboardMergeMonitor.shared.stop()
        CaffeinateController.shared.deactivate()
        usageStore?.flush()
        UsageStatistics.shared.flush()
        SnippetStore.shared.flush()
    }
}
