import AppKit
import WebKit

/// 웹 주소 미리보기를 보여 주는 쪽 (QuickLookController 가 쓴다). 테스트는 가짜를 넣는다.
@MainActor
protocol WebPreviewPresenting: AnyObject {
    /// 지금 보이는 주소 (닫혀 있으면 nil)
    var currentURL: URL? { get }
    var isVisible: Bool { get }
    /// `url` 을 `frame` 에 `level` 층으로 보인다. 이미 떠 있으면 주소와 자리만 바꾼다.
    func show(_ url: URL, frame: NSRect, level: NSWindow.Level)
    func close()
}

/// 워크플로 결과의 `quicklookurl` 이 웹 주소(http·https)일 때 런처 아래에 띄우는 미리보기 패널 (workflows-2).
/// QLPreviewPanel 은 웹 페이지를 보여 주지 못해 WKWebView 로 대신한다.
///
/// - key 창이 되지 않는다 (`canBecomeKey` false, nonactivating): 키 입력은 계속 런처 검색창이 받아 ↑↓·⇧ 탭·⌘Y·Esc 가 그대로 동작한다.
/// - 쿠키·캐시를 남기지 않는 데이터 저장소를 쓴다 (미리보기가 사용자 브라우저 상태와 섞이지 않게).
/// - 처음 띄울 때 패널을 만들고, 닫으면 페이지를 비우고 숨긴다 (다음 미리보기에 이전 페이지가 잠깐 보이지 않게).
@MainActor
final class WebPreviewPanel: WebPreviewPresenting {
    private var panel: NSPanel?
    private var webView: WKWebView?
    private(set) var currentURL: URL?

    init() {}

    var isVisible: Bool { currentURL != nil && panel?.isVisible == true }

    func show(_ url: URL, frame: NSRect, level: NSWindow.Level) {
        let panel = panel ?? makePanel(frame: frame)
        panel.level = level
        panel.setFrame(frame, display: true)
        if url != currentURL {
            currentURL = url
            webView?.load(URLRequest(url: url))
        }
        panel.orderFrontRegardless()
        DebugLog.log("web preview show \(url.host() ?? "-")")
    }

    func close() {
        guard currentURL != nil else { return }
        currentURL = nil
        webView?.stopLoading()
        webView?.loadHTMLString("", baseURL: nil)
        panel?.orderOut(nil)
        DebugLog.log("web preview close")
    }

    private func makePanel(frame: NSRect) -> NSPanel {
        let panel = NonKeyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.wantsLayer = true
        container.layer?.cornerRadius = 14
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        container.autoresizingMask = [.width, .height]

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: container.bounds, configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
        panel.contentView = container

        self.panel = panel
        self.webView = webView
        return panel
    }

    /// key 가 되지 않는 패널 (런처 검색창이 키를 계속 받는다)
    private final class NonKeyPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}
