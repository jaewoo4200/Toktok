import AppKit
import Quartz
import ToktokCore

/// 결과 미리보기 (Alfred 의 Previews). ⇧ 를 혼자 짧게 눌렀다 떼거나 ⌘Y 를 누르면 선택한 항목의 파일을 Quick Look 패널로 보여주고, 다시 누르면 닫는다.
///
/// - 런처 패널은 nonactivating 이라 앱이 활성화되지 않는다. 미리보기 패널을 key 로 만들면 런처가 key 를 잃고(resignKey → hide) 닫히므로
///   미리보기 패널은 key 로 만들지 않고 앞에만 띄운다 (`orderFrontRegardless`). 키 입력은 계속 런처 검색창이 받는다.
/// - 이 객체를 런처 패널 응답자 사슬의 끝(`nextResponder`)에 붙여 QLPreviewPanel 의 컨트롤러가 된다 (`acceptsPreviewPanelControl`).
/// - 선택이 바뀌면(↑↓) 미리보기도 따라간다. 결과가 없어지거나 런처를 숨기면 닫는다. 미리보기 중 Esc 는 미리보기만 닫는다.
/// - 키는 로컬 이벤트 모니터로 본다. 런처 패널이 key 일 때만 반응하고, ⇧ 탭은 사이에 다른 키가 끼면(대문자·쌍자음 입력, ⇧Tab) 무효다.
/// - 워크플로 결과의 `quicklookurl` 이 웹 주소(http·https)면 QLPreviewPanel 대신 같은 자리에 웹 미리보기 패널(`WebPreviewPanel`)을 띄운다
///   (workflows-2). 열고 닫기·선택 따라가기·Esc 는 파일 미리보기와 같고, 선택이 파일↔웹으로 바뀌면 패널을 바꿔 띄운다.
@MainActor
final class QuickLookController: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// ⇧ 를 이보다 오래 누르고 있으면 탭이 아니다
    static let shiftTapMaxDuration: TimeInterval = 0.35

    private weak var panel: NSPanel?
    private let selection: () -> SearchItem?
    /// 클립 항목의 미리볼 파일 (이미지 PNG, 첫 파일, 텍스트를 쓴 임시 파일)
    private let clipboardFiles: ClipboardPreviewFiles
    private var monitor: Any?
    /// 단독 ⇧ 가 눌린 시각 (다른 키가 끼면 nil)
    private var shiftDownAt: TimeInterval?
    /// 미리볼 대상
    enum PreviewTarget: Equatable {
        /// QLPreviewPanel 로 보는 파일
        case file(URL)
        /// 웹 미리보기 패널로 보는 웹 주소
        case web(URL)
    }

    /// 지금 보여주는 대상
    private var current: PreviewTarget?
    /// 웹 주소 미리보기 패널
    private let webPreview: WebPreviewPresenting
    /// 지금 QLPreviewPanel 로 보여주는 파일 (웹 미리보기 중이면 nil)
    private var currentURL: URL? {
        if case .file(let url) = current { return url }
        return nil
    }
    /// 이 객체가 미리보기 패널의 컨트롤러인 동안 true
    private var isControlling = false
    /// 미리보기 패널의 크기·위치 변경 알림 (스스로 크기를 바꾸면 다시 놓는다)
    private var frameObservers: [NSObjectProtocol] = []

    init(panel: NSPanel, clipboardFiles: ClipboardPreviewFiles = .shared, webPreview: WebPreviewPresenting? = nil, selection: @escaping () -> SearchItem?) {
        self.panel = panel
        self.selection = selection
        self.clipboardFiles = clipboardFiles
        self.webPreview = webPreview ?? WebPreviewPanel()
        super.init()
        nextResponder = panel.nextResponder
        panel.nextResponder = self
        installMonitor()
        observeSelection()
        #if DEBUG
        DeveloperKeyEvents.installOnce()
        #endif
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var isPreviewVisible: Bool {
        switch current {
        case .file:
            return QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
        case .web:
            return webPreview.isVisible
        case nil:
            return false
        }
    }

    func toggle() {
        if isPreviewVisible { close() } else { show() }
    }

    /// 선택한 항목에 미리볼 파일이나 웹 주소가 있으면 미리보기를 띄운다. 없으면 아무 일도 하지 않는다.
    func show() {
        guard let target = selectedTarget() else { return }
        switch target {
        case .file(let url): showFile(url)
        case .web(let url): showWeb(url)
        }
    }

    private func showWeb(_ url: URL) {
        closeQuickLookPanel()
        current = .web(url)
        guard let frame = targetFrame() else { return }
        webPreview.show(url, frame: frame, level: previewLevel)
    }

    private func showFile(_ url: URL) {
        guard let preview = QLPreviewPanel.shared() else { return }
        webPreview.close()
        current = .file(url)
        // 앱이 활성 상태가 아니어도 사라지지 않게 한다
        preview.hidesOnDeactivate = false
        preview.updateController()
        if (preview.currentController as AnyObject?) !== self {
            // 응답자 사슬로 컨트롤러를 못 찾은 경우(key 창이 없다고 보는 경우)에도 보여줄 수 있게 직접 붙인다
            preview.dataSource = self
            preview.delegate = self
        }
        preview.reloadData()
        place(preview)
        observeFrameChanges(of: preview)
        preview.orderFrontRegardless()
        DebugLog.log("quicklook show \(url.path) controller=\((preview.currentController as AnyObject?) === self)")
    }

    /// 런처 바로 아래, 같은 화면 가운데에 놓고 층은 런처 바로 아래로 둔다. 아래 공간이 모자라면 화면 가운데.
    /// (key 로 만들지 않고 띄우면 미리보기 패널이 스스로 자리를 잡지 않아 화면 구석에 뜬다. 또 항목을 바꾸면 미리보기 패널이
    ///  내용 크기와 자기 층(런처보다 위)으로 되돌아가 런처 목록을 덮으므로, 항목을 바꿀 때마다 다시 놓는다.)
    private func place(_ preview: QLPreviewPanel) {
        preview.level = previewLevel
        guard let frame = targetFrame() else { return }
        preview.setFrame(frame, display: true)
    }

    private var previewLevel: NSWindow.Level {
        NSWindow.Level(rawValue: (panel?.level.rawValue ?? NSWindow.Level.popUpMenu.rawValue) - 1)
    }

    private func targetFrame() -> NSRect? {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return nil }
        let visible = screen.visibleFrame
        let launcher = panel.frame
        let gap: CGFloat = 10
        let width = min(max(launcher.width, 640), visible.width - 40)
        let below = launcher.minY - gap - visible.minY - 20
        let height = min(below, visible.height * 0.62)
        let frame: NSRect
        if height >= 280 {
            frame = NSRect(x: launcher.midX - width / 2, y: launcher.minY - gap - height, width: width, height: height)
        } else {
            let fallbackHeight = visible.height * 0.6
            frame = NSRect(x: visible.midX - width / 2, y: visible.midY - fallbackHeight / 2, width: width, height: fallbackHeight)
        }
        return frame.integral
    }

    /// 미리보기 패널은 항목을 불러온 뒤 비동기로(파일에 따라 0.5초 넘게 걸려) 크기를 지난번 크기나 내용 크기로, 층을 런처 위로 바꾼다.
    /// 그때마다 다시 놓는다. 다시 놓은 뒤의 알림은 프레임이 같아 아무 일도 하지 않는다.
    private func observeFrameChanges(of preview: QLPreviewPanel) {
        guard frameObservers.isEmpty else { return }
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            frameObservers.append(NotificationCenter.default.addObserver(forName: name, object: preview, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.currentURL != nil, let frame = self.targetFrame(),
                          preview.frame != frame || preview.level != self.previewLevel else { return }
                    self.place(preview)
                }
            })
        }
    }

    func close() {
        guard current != nil else { return }
        current = nil
        webPreview.close()
        closeQuickLookPanel()
    }

    private func closeQuickLookPanel() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let preview = QLPreviewPanel.shared(), preview.isVisible || preview.dataSource === self else { return }
        preview.orderOut(nil)
        if preview.dataSource === self { preview.dataSource = nil }
        if preview.delegate === self { preview.delegate = nil }
        DebugLog.log("quicklook close")
    }

    /// 선택한 항목의 미리볼 파일 (웹 주소 미리보기면 nil)
    func selectedURL() -> URL? {
        if case .file(let url) = selectedTarget() { return url }
        return nil
    }

    /// 선택한 항목의 미리볼 대상 (`previewTarget(for:clipboardFiles:)`)
    func selectedTarget() -> PreviewTarget? {
        guard let item = selection() else { return nil }
        return Self.previewTarget(for: item, clipboardFiles: clipboardFiles)
    }

    /// 미리볼 대상: 워크플로 결과의 quicklookurl 이 웹 주소(http·https)면 웹 미리보기, 그 밖에는 `previewURL(for:clipboardFiles:)` 의 파일.
    static func previewTarget(for item: SearchItem, clipboardFiles: ClipboardPreviewFiles) -> PreviewTarget? {
        if let web = quickLookWebURL(from: item.payload[WorkflowPayload.quickLookURL]) { return .web(web) }
        return previewURL(for: item, clipboardFiles: clipboardFiles).map { .file($0) }
    }

    /// quicklookurl 값 → 웹 주소 (http·https 이고 호스트가 있는 것만)
    static func quickLookWebURL(from raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        return url
    }

    /// 미리볼 파일: 워크플로 결과의 quicklookurl 이 파일 경로면 그 파일, 클립 항목이면 `ClipboardPreviewFiles` 가 정한 파일
    /// (이미지 PNG, 첫 파일, 전체 텍스트를 쓴 임시 파일), 아니면 항목의 경로. 없거나 파일이 없으면 nil.
    /// quicklookurl 이 웹 주소(http·https)면 여기서는 건너뛴다 (웹은 `previewTarget` 이 따로 고른다. 항목에 경로가 있으면 그 파일).
    static func previewURL(for item: SearchItem, clipboardFiles: ClipboardPreviewFiles) -> URL? {
        if let url = quickLookFileURL(from: item.payload[WorkflowPayload.quickLookURL]) { return url }
        if item.kind == .clipboard { return clipboardFiles.url(for: item) }
        guard let path = item.path, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// quicklookurl 값 → 존재하는 파일의 URL. `/경로`, `~/경로`, `file://` 만. 웹 주소·빈 값·없는 파일은 nil.
    static func quickLookFileURL(from raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let url: URL
        if raw.hasPrefix("/") || raw.hasPrefix("~") {
            url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        } else if raw.lowercased().hasPrefix("file://"), let parsed = URL(string: raw), parsed.isFileURL {
            url = parsed
        } else {
            return nil
        }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - 키

    private func installMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return event }
                return self.handle(event)
            }
        }
    }

    /// 처리한 이벤트는 nil 로 삼킨다
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let panel, panel.isKeyWindow, event.window === panel else {
            shiftDownAt = nil
            return event
        }
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        switch event.type {
        case .flagsChanged:
            if flags == .shift, shiftDownAt == nil {
                shiftDownAt = event.timestamp
            } else if flags.isEmpty, let downAt = shiftDownAt {
                shiftDownAt = nil
                if event.timestamp - downAt <= Self.shiftTapMaxDuration { toggle() }
            } else {
                shiftDownAt = nil
            }
            return event
        case .keyDown:
            shiftDownAt = nil
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "y" {
                toggle()
                return nil
            }
            // Esc: 미리보기가 떠 있으면 미리보기만 닫는다
            if event.keyCode == 53, flags.isEmpty, isPreviewVisible {
                close()
                return nil
            }
            return event
        default:
            return event
        }
    }

    // MARK: - 선택 따라가기

    private func observeSelection() {
        // 클립 항목은 경로가 없어 ID 도 함께 본다 (클립끼리 ↑↓ 해도 미리보기가 따라가게)
        let paths = Observations { [weak self] in
            self?.selection().map { "\($0.id)\u{0}\($0.path ?? "")\u{0}\($0.payload[WorkflowPayload.quickLookURL] ?? "")" }
        }
        Task { [weak self] in
            for await _ in paths {
                self?.selectionDidChange()
            }
        }
    }

    private func selectionDidChange() {
        guard let current else { return }
        guard let target = selectedTarget() else {
            close()
            return
        }
        guard target != current else { return }
        switch (current, target) {
        case (.file, .file(let url)):
            guard let preview = QLPreviewPanel.shared() else { return }
            self.current = .file(url)
            preview.reloadData()
            place(preview)
        case (_, .web(let url)):
            showWeb(url)
        case (.web, .file(let url)):
            showFile(url)
        }
    }

    // MARK: - QLPreviewPanel 컨트롤러

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        isControlling = true
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        isControlling = false
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { currentURL == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { currentURL as NSURL? }
    }
}
