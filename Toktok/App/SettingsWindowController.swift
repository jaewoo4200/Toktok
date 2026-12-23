import AppKit
import SwiftUI
import ToktokCore

/// 설정 창 (일반 NSWindow + SwiftUI SettingsView). 단일 인스턴스, 열면 앱을 활성화해 앞으로 가져온다.
/// 왼쪽 사이드바에서 페이지(`SettingsPage`)를 고른다. `show(section:)` 은 그 섹션이 있는 페이지를 열고 섹션까지 스크롤해 잠깐 강조한다
/// (설정 검색 결과, 메뉴 등에서 호출). `show()` 는 마지막으로 보던 페이지를 연다 (SettingsNavigator 가 UserDefaults 에 기록).
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    /// 창 최소 크기. 처음 크기는 `initialSize`, 그 뒤로는 사용자가 바꾼 크기·위치를 기억한다.
    static let minimumSize = NSSize(width: 720, height: 520)
    private static let initialSize = NSSize(width: 820, height: 640)
    nonisolated static let defaultFrameAutosaveName = "ToktokSettingsWindow"

    private(set) var window: NSWindow?
    /// SettingsView 가 관찰하는 페이지 선택과 "이 섹션으로 가라" 요청
    let navigator: SettingsNavigator
    /// nil 이면 SettingsStore.shared (테스트는 별도 도메인의 설정을 넘긴다)
    private let settings: SettingsStore?
    /// 창 크기·위치를 기억할 이름 (nil: 기억하지 않음. 테스트는 표준 UserDefaults 에 쓰지 않도록 nil)
    private let frameAutosaveName: String?
    /// 창을 앞으로 가져오는 방법 (기본: 앱 활성화 + key 창. 테스트는 활성화하지 않는다)
    private let present: @MainActor (NSWindow) -> Void

    /// 막 만든 창에서 섹션 이동을 미루는 시간: 막 만든 창의 목록은 첫 배치가 끝나기 전에는 scrollTo 를 무시한다 (실측).
    var layoutDelay: Duration = .milliseconds(350)
    /// 막 만든 창이 섹션 이동을 받을 수 있게 되는 때 (`makeWindow` + `layoutDelay`)
    private var layoutReadyAt: ContinuousClock.Instant?
    /// 막 만든 창의 미룬 섹션 이동. 다음 show… 요청이 취소한다 (나중 요청이 이긴다).
    /// 미룬 사이 사이드바·검색으로 다른 곳에 가면 `SettingsNavigator.goAfterLayout` 이 스스로 버린다.
    private(set) var pendingNavigation: Task<Void, Never>?

    init(
        navigator: SettingsNavigator? = nil,
        settings: SettingsStore? = nil,
        frameAutosaveName: String? = SettingsWindowController.defaultFrameAutosaveName,
        present: (@MainActor (NSWindow) -> Void)? = nil
    ) {
        self.navigator = navigator ?? SettingsNavigator()
        self.settings = settings
        self.frameAutosaveName = frameAutosaveName
        self.present = present ?? { window in
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func show(section: SettingsSection? = nil) {
        prepareToShow()
        // 페이지는 창을 그리기 전에 고른다 (마지막 페이지가 잠깐 보였다가 바뀌지 않게)
        if let section { navigator.open(section.page) }
        let window = self.window ?? makeWindow()
        present(window)
        guard let section else { return }
        let wait = layoutReadyAt.map { $0 - .now } ?? .zero
        if wait > .zero {
            // 창이 아직 첫 배치 중이다: 배치가 끝난 뒤에 요청한다 (그 사이 다른 이동이 있으면 버린다)
            pendingNavigation = navigator.goAfterLayout(to: section, delay: wait)
        } else {
            navigator.go(to: section)
        }
    }

    /// 페이지를 맨 위부터 연다
    func show(page: SettingsPage) {
        prepareToShow()
        navigator.open(page)
        let window = self.window ?? makeWindow()
        present(window)
    }

    /// 밖(메뉴·액션·개발 훅)에서 창을 열 때마다: 앞선 요청의 미룬 이동을 취소하고, 사이드바 검색어·결과 선택을 비운다
    /// (창은 닫아도 재사용되므로 지난 검색 결과가 페이지 목록을 가린 채 다른 페이지 줄이 선택돼 보이지 않게).
    /// 개발 훅이 강제한 창 모양(@dark/@light)도 시스템 모양으로 되돌린다 (`show(hookTarget:)` 은 이 뒤에 다시 정한다).
    private func prepareToShow() {
        pendingNavigation?.cancel()
        pendingNavigation = nil
        navigator.resetSearch()
        window?.appearance = nil
    }

    /// 개발 훅(창 스냅샷)의 대상 이름으로 연다. `destination(forHookTarget:)`, `appearanceName(forHookTarget:)` 참고.
    func show(hookTarget target: String) {
        switch Self.destination(forHookTarget: target) {
        case .section(let section)?: show(section: section)
        case .page(let page)?: show(page: page)
        case nil: show()
        }
        window?.appearance = Self.appearanceName(forHookTarget: target).flatMap(NSAppearance.init(named:))
    }

    enum Destination: Equatable {
        case section(SettingsSection)
        case page(SettingsPage)
    }

    /// "settings" → nil (마지막 페이지), "settings.<섹션>" → 그 섹션으로 이동, "settings.<페이지>" → 페이지 맨 위. 이름이 같으면 섹션이 먼저다.
    static func destination(forHookTarget target: String) -> Destination? {
        let target = target.split(separator: "@", maxSplits: 1).first.map(String.init) ?? target
        guard target.hasPrefix("settings.") else { return nil }
        let name = String(target.dropFirst("settings.".count))
        if let section = SettingsSection(rawValue: name) { return .section(section) }
        if let page = SettingsPage(rawValue: name) { return .page(page) }
        return nil
    }

    /// 대상 이름 끝의 "@dark" / "@light": 시스템 모양과 상관없이 이 창만 그 모양으로 그린다 (스냅샷 확인용). 없으면 nil (시스템 모양).
    static func appearanceName(forHookTarget target: String) -> NSAppearance.Name? {
        if target.hasSuffix("@dark") { return .darkAqua }
        if target.hasSuffix("@light") { return .aqua }
        return nil
    }

    /// 개발용: 열려 있는 설정 창을 PNG 로 저장하고 닫는다
    func writeSnapshotAndClose(to url: URL) -> Bool {
        guard let window, window.isVisible else { return false }
        let ok = WindowSnapshot.write(window, to: url)
        window.orderOut(nil)
        // 스냅샷용으로 강제한 모양을 남기지 않는다 (다음에 메뉴로 연 창은 시스템 모양을 따른다)
        window.appearance = nil
        return ok
    }

    private func makeWindow() -> NSWindow {
        let window = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: Self.initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "톡톡 설정"
        // 툴바 없이: 제목 막대를 투명하게 하고 제목 글자를 숨겨 사이드바 유리가 창 위 끝까지 올라가게 한다.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentMinSize = Self.minimumSize
        window.isReleasedWhenClosed = false
        // 다른 Space 에서 열어도 지금 보고 있는 Space 로 데려온다.
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.onFind = { [navigator] in navigator.focusSearch() }
        let hostingView = NSHostingView(rootView: SettingsView(settings: settings ?? SettingsStore.shared, navigator: navigator))
        // 창 크기는 사용자가 정한다. SwiftUI 내용 크기로 창이 늘거나 줄지 않게 한다.
        hostingView.sizingOptions = []
        window.contentView = hostingView
        if let frameAutosaveName {
            if !window.setFrameUsingName(frameAutosaveName) {
                window.center()
            }
            window.setFrameAutosaveName(frameAutosaveName)
        } else {
            window.center()
        }
        self.window = window
        layoutReadyAt = .now + layoutDelay
        return window
    }
}

/// 설정 창의 페이지 선택과 "이 섹션으로 가라" 요청. `token` 이 바뀔 때마다 SettingsView 가 `target` 으로 스크롤한다 (같은 섹션을 다시 요청해도 다시 스크롤).
/// 고른 페이지는 UserDefaults 에 기록해 두었다가, 다음 실행에서 창을 처음 열 때 그 페이지로 연다 (메뉴 막대 "설정…").
@MainActor
@Observable
final class SettingsNavigator {
    static let lastPageKey = "settings.lastPage"

    /// 지금 보이는 페이지
    private(set) var page: SettingsPage {
        didSet {
            if page != oldValue { defaults.set(page.rawValue, forKey: Self.lastPageKey) }
        }
    }
    private(set) var target: SettingsSection?
    private(set) var token = 0
    /// 사이드바 검색 칸에 초점을 주라는 요청 (⌘F)
    private(set) var searchFocusToken = 0
    /// 사이드바 검색어와 결과 선택을 비우라는 요청 (`SettingsWindowController` 가 창을 열 때마다)
    private(set) var searchResetToken = 0
    /// 페이지가 실제로 바뀌거나 섹션 이동을 요청할 때마다 오른다. 미룬 이동(`goAfterLayout`)이 그 사이의 이동을 덮어쓰지 않게 비교한다.
    @ObservationIgnored private(set) var revision = 0

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        page = defaults.string(forKey: Self.lastPageKey).flatMap(SettingsPage.init(rawValue:)) ?? .general
    }

    /// 섹션이 있는 페이지를 열고 그 섹션으로 스크롤·강조하라고 요청한다
    func go(to section: SettingsSection) {
        page = section.page
        target = section
        token += 1
        revision += 1
    }

    /// 페이지만 고른다 (맨 위부터). 지금 페이지를 다시 고른 것(사이드바 목록이 처음 붙을 때 등)은 이동으로 치지 않는다.
    func open(_ page: SettingsPage) {
        guard page != self.page else { return }
        self.page = page
        revision += 1
    }

    /// `delay` 뒤에 섹션으로 간다 (막 만든 창이 배치를 마친 뒤). 그 사이 다른 이동(사이드바 클릭, 검색 결과, 다른 show…)이 있었으면
    /// 사용자가 고른 곳을 되돌리지 않도록 아무것도 하지 않는다. 취소해도 아무것도 하지 않는다.
    @discardableResult
    func goAfterLayout(to section: SettingsSection, delay: Duration) -> Task<Void, Never> {
        let expected = revision
        return Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.revision == expected else { return }
            self.go(to: section)
        }
    }

    func focusSearch() {
        searchFocusToken += 1
    }

    func resetSearch() {
        searchResetToken += 1
    }
}

/// 메뉴 막대 상주 앱이라 주 메뉴의 "닫기"가 없으므로 ⌘W 를 창이 직접 처리한다. ⌘F 는 사이드바 검색 칸으로 간다.
private final class SettingsWindow: NSWindow {
    var onFind: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        if flags == .command, event.charactersIgnoringModifiers == "f", let onFind {
            onFind()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 설정 화면: 왼쪽 사이드바(설정 검색 칸 + 페이지 목록, 폭 고정), 오른쪽에 고른 페이지. 긴 페이지는 그 페이지 안에서 스크롤한다.
/// 페이지(`SettingsPage`)와 섹션(`SettingsSection.page`): 일반(앱 표식, 호출 단축키, 시스템: 로그인 시 실행·권한 상태),
/// 검색(검색 범위, 기본 결과 종류, 연락처 F-07, 웹 검색 키워드 F-09), 기능(FeatureSettingsView, Caffeinate F-08), 스니펫, 클립보드(F-13),
/// 워크플로(Alfred 워크플로), 드래그 휠(F-30), 모양(유리 스타일·색조·어둡기·미리보기, 표시 줄 수, 결과 최대 수, 창 너비), 사용 통계(통계 창과 같은 화면),
/// 고급(학습 데이터 초기화, 로그·데이터 폴더, 개발 훅 상태).
/// 각 섹션의 첫 줄(컨트롤 하나)에 `.id(SettingsSection)` 이 붙어 있어 `SettingsNavigator` 요청으로 그 페이지를 열고 섹션까지 스크롤해 섹션 제목을 잠시 강조색으로 보인다.
/// (`.id` 는 한 줄짜리 뷰에만 붙인다. 여러 줄을 내는 뷰 그룹에 붙이면 막 만든 창에서 scrollTo 가 무시된다 — 실측.)
struct SettingsView: View {
    @Bindable var settings: SettingsStore
    var navigator: SettingsNavigator
    private let caffeinate = CaffeinateController.shared

    /// AXIsProcessTrusted 는 관찰할 수 없으므로 앱이 활성화될 때마다 다시 읽는다.
    /// (시스템 설정에서 허용하고 이 창으로 돌아오면 앱이 활성화된다. 런처 패널은 앱을 활성화하지 않으므로 런처 호출에는 비용이 없다.)
    @State private var contactsStatus = ContactsAccess.statusDescription
    @State private var isContactsAuthorized = ContactsAccess.isAuthorized
    /// 방금 이동해 온 섹션 (잠깐 강조)
    @State private var highlightedSection: SettingsSection?
    @State private var highlightTask: Task<Void, Never>?
    /// 이미 처리한 이동 요청 (`navigator.token`). 다른 페이지에 갔다가 돌아왔을 때 지난 요청으로 다시 스크롤하지 않게 한다.
    @State private var handledToken = 0

    static let sidebarWidth: CGFloat = 180

    /// 기본 모드에서 켜고 끌 수 있는 파일 종류 (SPEC 3.3)
    private static let selectableFileKinds: [ItemKind] = [.folder, .image, .textFile, .document]

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            SettingsSidebar(navigator: navigator)
                .navigationSplitViewColumnWidth(Self.sidebarWidth)
                // 사이드바는 접지 않는다 (폭 고정, 제목 막대의 사이드바 버튼 없음)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            detail(for: navigator.page)
        }
        .onAppear(perform: refreshSystemState)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshSystemState()
        }
    }

    @ViewBuilder
    private func detail(for page: SettingsPage) -> some View {
        if page == .statistics {
            // 통계 창과 같은 화면 (자체 Form 과 아래 복사·초기화 막대). 이 페이지로의 섹션 이동은 페이지를 여는 것으로 끝난다.
            UsageStatisticsView(statistics: .shared)
        } else {
            ScrollViewReader { proxy in
                Form {
                    pageContent(page)
                }
                .formStyle(.grouped)
                // 섹션 제목(SettingsSectionHeader)이 하위 뷰 파일 안에 있어도 강조 상태를 읽게 한다
                .environment(\.highlightedSettingsSection, highlightedSection)
                .onAppear { handleNavigation(on: page, proxy: proxy) }
                .onChange(of: navigator.token) { _, _ in handleNavigation(on: page, proxy: proxy) }
            }
            // 페이지마다 새 Form (스크롤 위치는 맨 위에서 시작)
            .id(page)
        }
    }

    @ViewBuilder
    private func pageContent(_ page: SettingsPage) -> some View {
        switch page {
        case .general:
            Section {
                SettingsHeader(modifier: settings.triggerModifier)
            }
            triggerSection
            systemSection
        case .search:
            searchScopeSection
            defaultKindsSection
            contactsSection
            webSearchSection
            BookmarkSettingsSection(features: .shared)
        case .features:
            FeatureSettingsView(features: .shared)
            caffeinateSection
            IntegrationSettingsView(settings: .shared)
        case .snippets:
            SnippetSettingsView(store: .shared, features: .shared)
        case .clipboard:
            ClipboardSettingsSection(history: .shared)
        case .workflows:
            // 섹션 ID 는 WorkflowSettingsView 의 첫 행(폴더 상태)에 붙어 있다
            Section(header: sectionHeader(.workflows)) { WorkflowSettingsView(store: WorkflowStore.shared) }
        case .dragWheel:
            DragWheelSettingsSection(settings: DragWheelSettings.shared, launcher: settings)
        case .appearance:
            Section(header: sectionHeader(.appearance)) {
                // 섹션 ID 는 여러 줄짜리 뷰 그룹이 아니라 첫 줄(다크 모드 테마 토글)에 붙어 있다 (AppearanceSettings 안)
                AppearanceSettings(settings: settings)
            }
            LargeTypeSettingsSection(settings: .shared)
        case .statistics:
            // detail(for:) 가 통계 화면을 그대로 보인다
            EmptyView()
        case .advanced:
            Section(header: sectionHeader(.advanced)) {
                // 섹션 ID 는 첫 줄(학습 데이터)에 붙어 있다 (AdvancedSettings 안)
                AdvancedSettings(settings: settings)
            }
        }
    }

    // MARK: - 섹션

    private var triggerSection: some View {
        Section(header: sectionHeader(.trigger)) {
            Picker("수정키", selection: $settings.triggerModifier) {
                ForEach(ModifierKey.allCases, id: \.self) { key in
                    Text("\(key.symbol) \(Self.name(of: key))").tag(key)
                }
            }
            .pickerStyle(.segmented)
            .id(SettingsSection.trigger)
            if settings.triggerModifier == .command {
                Label("Alfred 가 ⌘ 더블 탭을 쓰고 있으면 충돌합니다", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            LauncherKeyConflictNotes(settings: settings, wheel: .shared)
            TriggerHotkeySettingsView(settings: settings)
            UniversalActionsHotkeyRow()
            ValueSlider(title: "눌림→눌림 최대 간격", value: $settings.tapMaxInterval, range: 0.15...0.50, step: 0.01) {
                String(format: "%.2f s", $0)
            }
            ValueSlider(title: "첫 탭 뗌 유예 (이보다 오래 누르면 무효)", value: $settings.tapReleaseGrace, range: 0.15...0.60, step: 0.01) {
                String(format: "%.2f s", $0)
            }
            Text("두 번째 눌림 즉시 열립니다. 기본값: 간격 0.26 s, 유예 0.30 s")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Toggle("⌃ 키를 혼자 눌렀다 떼면 액션 목록 열기", isOn: $settings.controlTapShowsActions)
            Toggle("fn 키를 혼자 눌렀다 떼면 액션 목록 열기", isOn: $settings.fnShowsActions)
            Text("→ 는 항상 액션 목록을 엽니다. ⌃ 탭이 ⌃Space 한/영 전환과 겹쳐 거슬리면 끄세요. fn 은 macOS 의 fn 키 동작(이모지·받아쓰기)과 겹칠 수 있어 기본은 꺼짐.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var systemSection: some View {
        Section(header: sectionHeader(.system)) {
            Toggle("로그인 시 실행", isOn: launchAtLoginBinding)
                .id(SettingsSection.system)
            // 권한 네 가지(손쉬운 사용·파일 및 폴더·연락처·전체 디스크 접근)는 PermissionChecklist 가 상태와 바로 가기를 그린다
            PermissionChecklist(monitor: .shared, contactsEnabled: settings.contactsEnabled)
            LabeledContent("시작 안내") {
                Button("시작 안내 열기…") { OnboardingWindowController.shared.show() }
                    .buttonStyle(.glass)
            }
        }
    }

    private var searchScopeSection: some View {
        Section(header: sectionHeader(.searchScope)) {
            PathListEditor(
                title: "앱 검색 폴더",
                panelMessage: "앱(.app)이나 환경설정 패널을 찾을 폴더를 고르세요",
                paths: $settings.appScopes
            )
            .id(SettingsSection.searchScope)
            Toggle("홈 폴더의 최상위 폴더 포함 (~/Library 제외)", isOn: $settings.includeHomeFolders)
            PathListEditor(
                title: "추가 파일 검색 경로",
                panelMessage: "파일 검색에 넣을 폴더를 고르세요",
                paths: $settings.extraFileScopes
            )
            FileBrowserSettingsRows(settings: settings.fileBrowser)
        }
    }

    private var defaultKindsSection: some View {
        Section(header: sectionHeader(.defaultKinds)) {
            // 첫 줄에만 섹션 ID 를 붙인다 (.id(nil) 을 여러 줄에 붙이면 같은 정체성으로 묶여 잘못 그려진다)
            Toggle(Self.title(of: Self.selectableFileKinds[0]), isOn: fileKindBinding(Self.selectableFileKinds[0]))
                .id(SettingsSection.defaultKinds)
            ForEach(Self.selectableFileKinds.dropFirst(), id: \.self) { kind in
                Toggle(Self.title(of: kind), isOn: fileKindBinding(kind))
            }
        }
    }

    private var contactsSection: some View {
        Section(header: sectionHeader(.contacts)) {
            Toggle("연락처 검색 (이름 · 초성 · 전화번호)", isOn: $settings.contactsEnabled)
                .id(SettingsSection.contacts)
            // 카드 항목(전화·이메일·주소)의 ↩, 결과 줄 ↩, 지도, 이름 표시, 열 앱 (전화번호 ↩ 는 문자·iMessage 까지 고르게 이쪽으로 옮겼다)
            ContactOptionsSettingsView(settings: .shared)
            LabeledContent("연락처 권한") {
                HStack(spacing: 10) {
                    Label(
                        contactsStatus,
                        systemImage: isContactsAuthorized ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
                    )
                    .foregroundStyle(isContactsAuthorized ? Color.green : Color.orange)
                    if ContactsAccess.isUndetermined {
                        Button("권한 요청") {
                            Task {
                                _ = await ContactsAccess.request()
                                refreshSystemState()
                            }
                        }
                        .buttonStyle(.glass)
                    } else if !isContactsAuthorized {
                        Button("시스템 설정 열기") {
                            ContactsAccess.openSystemSettings()
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
            Text("↩ 전화, ⌘↩ 문자, ⌥↩ 번호 복사. `call 이름`, `sms 이름` 키워드도 됩니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var webSearchSection: some View {
        Section(header: sectionHeader(.webSearch)) {
            // 엔진 표·세부 설정·Fallback 목록·⌃↩·URL 기록 (WebSearchSettingsView.swift). 섹션 ID 는 첫 줄(엔진 표)에 붙어 있다.
            WebSearchSettingsView(settings: settings)
        }
    }

    private var caffeinateSection: some View {
        Section(header: sectionHeader(.caffeinate)) {
            Toggle("디스플레이도 켜 둠 (끄면 시스템 잠자기만 막음)", isOn: $settings.caffeinateKeepsDisplayOn)
                .id(SettingsSection.caffeinate)
            Toggle("켜질 때와 시간이 다 돼 꺼질 때 알림", isOn: $settings.caffeinateNotifies)
            LabeledContent("상태") {
                HStack(spacing: 10) {
                    Text(caffeinate.statusText)
                        .foregroundStyle(caffeinate.isActive ? Color.green : Color.secondary)
                    Button(caffeinate.isActive ? "끄기" : "켜기 (무기한)") {
                        try? caffeinate.toggle()
                    }
                    .buttonStyle(.glass)
                }
            }
            Text("키워드: `caf` (무기한), `caf 1h`, `caf 30m`, `caf 1h30m`, `caf off`. 메뉴 막대 아이콘이 커피잔이면 켜진 상태입니다. 알림 권한은 톡톡 전체에 하나라 워크플로 알림과 같이 씁니다. 처음 알림을 보낼 때 macOS 가 묻고, 거부하면 잠자기 방지 알림은 조용히 건너뜁니다 (이 알림만 원치 않으면 권한 대신 위 토글을 끄세요).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 섹션 이동

    /// 아직 처리하지 않은 이동 요청이 이 페이지의 섹션을 가리키면 그리로 스크롤한다 (페이지를 막 연 경우는 onAppear, 같은 페이지 안이면 onChange).
    private func handleNavigation(on page: SettingsPage, proxy: ScrollViewProxy) {
        guard navigator.token != handledToken, let target = navigator.target, target.page == page else { return }
        handledToken = navigator.token
        scroll(to: target, proxy: proxy)
    }

    /// 섹션으로 스크롤하고 1.5초 동안 그 섹션 제목을 강조색으로 보인다.
    /// 창이나 페이지를 막 만든 직후에는 목록이 아직 배치되지 않아 scrollTo 가 먹지 않을 수 있으므로 1초 안에 몇 번 더 시도한다.
    /// 애니메이션 트랜잭션 안에서 불러야 한다: 창을 막 만든 뒤의 애니메이션 없는 scrollTo 는 macOS 26 의 Form 에서 무시된다 (실측).
    private func scroll(to section: SettingsSection, proxy: ScrollViewProxy) {
        highlightTask?.cancel()
        highlightTask = Task {
            withAnimation(.easeOut(duration: 0.2)) { highlightedSection = section }
            for delay in [0, 60, 200, 450, 900] {
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                guard !Task.isCancelled else { return }
                // 첫 줄을 위에서 조금 아래에 두어 섹션 제목이 같이 보이게 한다
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(section, anchor: Self.sectionAnchor) }
            }
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.6)) { highlightedSection = nil }
        }
    }

    private static let sectionAnchor = UnitPoint(x: 0.5, y: 0.08)

    /// 섹션 제목 (방금 이동해 온 섹션이면 강조색). 하위 뷰 파일의 섹션도 같은 `SettingsSectionHeader` 를 쓴다.
    private func sectionHeader(_ section: SettingsSection) -> some View {
        SettingsSectionHeader(section: section)
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { settings.launchAtLogin },
            set: { LaunchAtLogin.setEnabled($0, settings: settings) }
        )
    }

    private func fileKindBinding(_ kind: ItemKind) -> Binding<Bool> {
        Binding(
            get: { settings.defaultFileKinds.contains(kind) },
            set: { isOn in
                if isOn {
                    settings.defaultFileKinds.insert(kind)
                } else {
                    settings.defaultFileKinds.remove(kind)
                }
            }
        )
    }

    private func refreshSystemState() {
        contactsStatus = ContactsAccess.statusDescription
        isContactsAuthorized = ContactsAccess.isAuthorized
        LaunchAtLogin.syncFromSystem(settings)
    }

    private static func title(of kind: ItemKind) -> String {
        switch kind {
        case .folder: return "폴더"
        case .image: return "이미지"
        case .textFile: return "텍스트 파일"
        case .document: return "문서"
        default: return kind.rawValue
        }
    }

    private static func name(of key: ModifierKey) -> String {
        switch key {
        case .command: return "Command"
        case .option: return "Option"
        case .control: return "Control"
        case .shift: return "Shift"
        }
    }
}

extension EnvironmentValues {
    /// 설정 창에서 방금 이동해 온 섹션 (그 섹션 제목을 1.5초 동안 강조색으로). SettingsView 가 페이지 Form 에 넣는다.
    @Entry var highlightedSettingsSection: SettingsSection? = nil
}

/// 설정 창 섹션 제목. 설정 검색·`show(section:)` 으로 방금 이동해 온 섹션이면 강조색으로 보인다 (Form 의 헤더 글꼴은 그대로, 색만 바꾼다).
/// 섹션을 그리는 뷰는 파일이 어디에 있든 `Section { … } header: { SettingsSectionHeader(section: .x) }` 로 제목을 단다 (제목 글자도 `SettingsSection.title` 하나로).
struct SettingsSectionHeader: View {
    let section: SettingsSection
    @Environment(\.highlightedSettingsSection) private var highlighted

    var body: some View {
        Text(section.title)
            .foregroundStyle(Self.isHighlighted(section, highlighted: highlighted) ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
    }

    static func isHighlighted(_ section: SettingsSection, highlighted: SettingsSection?) -> Bool {
        section == highlighted
    }
}

/// 사이드바: 맨 위 설정 검색 칸, 그 아래 페이지 목록 (아이콘 + 이름). 검색어가 있으면 목록 자리에 결과(페이지·섹션)가 나오고, 입력할 때마다 맨 위 결과를 바로 연다.
/// 맞는 결과가 없어지면 검색을 시작하기 전 페이지로 돌아간다 (`SettingsSidebarSearchState`).
/// 검색 칸에서 ↓↑ 로 결과를 옮기고 ↩ 로 다시 열며, Esc 로 검색어를 지운다 (지우면 페이지 목록으로 돌아가고 지금 페이지가 선택돼 있다).
private struct SettingsSidebar: View {
    var navigator: SettingsNavigator

    @State private var query = ""
    @State private var selectedResult: SettingsSearchResult.ID?
    @State private var searchState = SettingsSidebarSearchState()
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let results = SettingsSearch.results(for: query)
        Group {
            if query.isEmpty {
                List(selection: pageSelection) {
                    ForEach(SettingsPage.allCases) { page in
                        Label {
                            Text(page.title)
                        } icon: {
                            SettingsPageIcon(page: page)
                        }
                        .tag(page)
                    }
                }
            } else {
                List(selection: $selectedResult) {
                    ForEach(results) { result in
                        SettingsSearchResultRow(result: result)
                            .tag(result.id)
                    }
                }
                .overlay {
                    if results.isEmpty {
                        Text("맞는 설정이 없습니다")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            SettingsSearchField(
                text: $query,
                isFocused: $isSearchFocused,
                onSubmit: { open(results.first { $0.id == selectedResult } ?? results.first) },
                onMove: { moveSelection(by: $0, in: results) }
            )
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 8)
        }
        .onChange(of: query) { _, newQuery in
            switch searchState.queryChanged(to: newQuery, currentPage: navigator.page) {
            case .open(let result):
                // 맨 위 결과를 연다 (onChange(of: selectedResult) 가 연다. 같은 결과면 그대로 둔다)
                selectedResult = result.id
            case .restore(let page):
                selectedResult = nil
                navigator.open(page)
            case .stay:
                selectedResult = nil
            }
        }
        .onChange(of: selectedResult) { _, id in
            guard let id else { return }
            open(SettingsSearch.results(for: query).first { $0.id == id })
        }
        .onChange(of: navigator.searchFocusToken) { _, _ in
            isSearchFocused = true
        }
        .onChange(of: navigator.searchResetToken) { _, _ in
            // 검색어가 비면 onChange(of: query) 가 결과 선택을 지우고 지금 페이지에 머문다
            searchState.reset()
            query = ""
            selectedResult = nil
        }
    }

    private var pageSelection: Binding<SettingsPage?> {
        Binding(
            get: { navigator.page },
            set: { page in
                if let page { navigator.open(page) }
            }
        )
    }

    private func open(_ result: SettingsSearchResult?) {
        guard let result else { return }
        if let section = result.section {
            navigator.go(to: section)
        } else {
            navigator.open(result.page)
        }
    }

    private func moveSelection(by offset: Int, in results: [SettingsSearchResult]) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == selectedResult } ?? -1
        let next = min(max(current + offset, 0), results.count - 1)
        selectedResult = results[next].id
    }
}

/// 사이드바 맨 위 검색 칸. 사이드바가 이미 유리라 칸은 유리를 겹치지 않고 옅은 채움 캡슐로 그린다 (유리 위 유리는 다크 모드에서 밝게 뜬다 — 실측).
private struct SettingsSearchField: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void
    let onMove: (Int) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("설정 검색", text: $text)
                .textFieldStyle(.plain)
                .focused(isFocused)
                .onSubmit(onSubmit)
                .onKeyPress(.downArrow) {
                    onMove(1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    onMove(-1)
                    return .handled
                }
                .onKeyPress(.escape) {
                    guard !text.isEmpty else { return .ignored }
                    text = ""
                    return .handled
                }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
                .help("검색어 지우기")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(.fill.tertiary, in: .capsule)
    }
}

/// 검색 결과 한 줄: 페이지 아이콘, 섹션(또는 페이지) 이름, 어느 페이지의 무엇인지
private struct SettingsSearchResultRow: View {
    let result: SettingsSearchResult

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(result.title)
                    .lineLimit(1)
                Text(result.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        } icon: {
            SettingsPageIcon(page: result.page)
        }
        .help(result.subtitle)
    }
}

/// 사이드바 아이콘: 페이지 색 둥근 사각형 위의 흰 기호
struct SettingsPageIcon: View {
    let page: SettingsPage
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: page.symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(page.tint.gradient, in: .rect(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

extension SettingsPage {
    /// 사이드바 아이콘 바탕색. 다크/라이트 모두 보이도록 시스템 색만 쓴다.
    var tint: Color {
        switch self {
        case .general: return .gray
        case .search: return .blue
        case .features: return .orange
        case .snippets: return .teal
        case .clipboard: return .indigo
        case .workflows: return .purple
        case .dragWheel: return .pink
        case .appearance: return .cyan
        case .statistics: return .green
        case .advanced: return .brown
        }
    }
}

/// 설정 창 맨 위: 앱 표식과 현재 호출 키를 Liquid Glass 키캡으로 보여준다.
private struct SettingsHeader: View {
    let modifier: ModifierKey

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "hand.tap.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 46, height: 46)
                .glassEffect(.regular.tint(.accentColor.opacity(0.25)), in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text("톡톡")
                    .font(.title2.weight(.semibold))
                Text("\(modifier.symbol) 키를 두 번 톡톡 눌러 런처를 엽니다")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    keycap
                    keycap
                }
            }
            .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
    }

    private var keycap: some View {
        Text(modifier.symbol)
            .font(.system(size: 17, weight: .medium))
            .frame(width: 34, height: 34)
            .glassEffect(.regular, in: .rect(cornerRadius: 9))
    }
}

/// 이름표, 슬라이더, 현재 값을 한 줄에 보여준다. 값은 `step` 단위로 반올림해 기록한다.
struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: snappedValue, in: range)
                Text(format(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
        }
    }

    private var snappedValue: Binding<Double> {
        Binding(
            get: { value },
            set: { newValue in
                let snapped = (newValue / step).rounded() * step
                value = min(max(snapped, range.lowerBound), range.upperBound)
            }
        )
    }
}

/// 폴더 경로 목록 편집기: 선택 + (−) 삭제, (+) NSOpenPanel 로 폴더 추가. 홈 아래 경로는 `~` 로 줄여 저장한다.
private struct PathListEditor: View {
    let title: String
    let panelMessage: String
    @Binding var paths: [String]

    @State private var selection: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            List(selection: $selection) {
                ForEach(paths, id: \.self) { path in
                    PathRow(path: path)
                }
            }
            .listStyle(.bordered)
            .alternatingRowBackgrounds()
            .frame(height: 132)
            .onDeleteCommand(perform: removeSelected)
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button(action: addPaths) {
                        Image(systemName: "plus")
                            .frame(width: 14, height: 14)
                    }
                    .help("폴더 추가")
                    Button(action: removeSelected) {
                        Image(systemName: "minus")
                            .frame(width: 14, height: 14)
                    }
                    .help("선택한 경로 삭제")
                    .disabled(selection.isEmpty)
                    Spacer()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func addPaths() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "추가"
        panel.message = panelMessage
        guard panel.runModal() == .OK else { return }
        var updated = paths
        for url in panel.urls {
            let path = (url.path as NSString).abbreviatingWithTildeInPath
            if !updated.contains(path) {
                updated.append(path)
            }
        }
        if updated != paths {
            paths = updated
        }
    }

    private func removeSelected() {
        guard !selection.isEmpty else { return }
        paths.removeAll { selection.contains($0) }
        selection = []
    }
}

/// 경로 한 줄. 지금 없는 경로는 흐리게 보여준다.
private struct PathRow: View {
    let path: String

    var body: some View {
        let exists = FileManager.default.fileExists(atPath: SettingsStore.expand(path))
        Label {
            Text(path)
                .lineLimit(1)
                .truncationMode(.middle)
        } icon: {
            Image(systemName: exists ? "folder" : "questionmark.folder")
        }
        .foregroundStyle(exists ? HierarchicalShapeStyle.primary : HierarchicalShapeStyle.tertiary)
        .help(exists ? path : "\(path) — 현재 없는 경로입니다")
    }
}
