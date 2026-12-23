import AppKit

/// F-30 전역 드래그 감시 (Q-06 실험 결과, docs/drag-detection.md).
///
/// 원리: 파일 드래그가 시작되면 드래그 소스가 드래그 페이스트보드(`NSPasteboard(name: .drag)`)를 새로 쓰므로 `changeCount` 가 오른다.
/// 왼쪽 버튼이 눌린 동안에만 (전역/로컬 leftMouseDown ~ leftMouseUp) 페이스트보드를 지켜보다가, changeCount 가 바뀌고 파일 URL 이 들어 있으면
/// "파일 드래그 중" 으로 본다. 끝은 leftMouseUp (드롭이든 취소든). 마우스 이벤트 전역 감시는 손쉬운 사용 권한 없이도 된다.
///
/// 계약:
/// - `onDragBegan(files)` 는 드래그 하나당 한 번, 메인 스레드에서. `onDragEnded(point)` 는 그 뒤 버튼을 뗄 때 한 번.
///   point 는 뗀 자리의 화면 좌표: leftMouseUp 이벤트의 위치. mouseUp 을 놓쳐 폴링이 알아챈 경우와 `stop()` 은 그때의 커서 위치.
/// - 파일 약속(NSFilePromiseReceiver 만 있는 드래그: 사진 앱, 메일 첨부 등)은 지금은 무시한다 (URL 이 없다).
/// - 이벤트당 비용은 changeCount 비교 하나. 페이스트보드 내용은 changeCount 가 바뀔 때만 읽는다.
@MainActor
final class DragMonitor {
    struct Session: Equatable {
        /// 드래그 중인 파일들 (페이스트보드 순서)
        let files: [URL]
        /// 그때의 페이스트보드 changeCount
        let changeCount: Int
        /// 시작 시각 (NSEvent.timestamp 기준)
        let startedAt: TimeInterval
    }

    var onDragBegan: ((Session) -> Void)?
    var onDragEnded: ((NSPoint) -> Void)?

    private(set) var session: Session?
    private(set) var isRunning = false
    /// false 면 `start()` 가 마우스 이벤트 모니터를 걸지 않는다 (테스트용: 사용자의 실제 클릭·드래그가 섞이지 않게)
    let installsEventMonitors: Bool
    /// 지금 걸려 있는 이벤트 모니터 수 (전역 + 로컬)
    var monitorCount: Int { monitorTokens.count }

    private let pasteboard = NSPasteboard(name: .drag)
    private var lastChangeCount: Int
    private var monitorTokens: [Any] = []
    private var pollTimer: Timer?
    private var mouseIsDown = false

    private static let observedEvents: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
    /// 버튼이 눌린 동안 페이스트보드를 확인하는 간격. 드래그 이벤트가 안 오는 경우(다른 Space 등)의 안전망이다.
    private static let pollInterval: TimeInterval = 0.05

    init(installsEventMonitors: Bool = true) {
        self.installsEventMonitors = installsEventMonitors
        lastChangeCount = pasteboard.changeCount
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastChangeCount = pasteboard.changeCount
        guard installsEventMonitors else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: Self.observedEvents, handler: { [weak self] event in
            self?.handle(event)
        }) {
            monitorTokens.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: Self.observedEvents, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) {
            monitorTokens.append(local)
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        monitorTokens.forEach(NSEvent.removeMonitor)
        monitorTokens.removeAll()
        stopPolling()
        mouseIsDown = false
        if session != nil {
            session = nil
            onDragEnded?(NSEvent.mouseLocation)
        }
    }

    // MARK: - 이벤트

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            mouseIsDown = true
            lastChangeCount = pasteboard.changeCount
            startPolling()
        case .leftMouseDragged:
            if !mouseIsDown {
                // mouseDown 을 못 봤다 (앱 시작 전에 눌렀거나 다른 이유). 드래그 이벤트가 오면 눌린 것이다.
                mouseIsDown = true
                startPolling()
            }
            if session == nil { checkPasteboard(at: event.timestamp) }
        case .leftMouseUp:
            endPress(at: Self.screenLocation(of: event))
        default:
            break
        }
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// 버튼이 눌린 동안 주기적으로: 페이스트보드 변화와, 놓친 mouseUp (버튼이 이미 떨어져 있음) 을 확인한다.
    private func poll() {
        guard mouseIsDown else {
            stopPolling()
            return
        }
        if NSEvent.pressedMouseButtons & 1 == 0 {
            endPress(at: NSEvent.mouseLocation)
            return
        }
        if session == nil { checkPasteboard(at: ProcessInfo.processInfo.systemUptime) }
    }

    private func endPress(at point: NSPoint) {
        mouseIsDown = false
        stopPolling()
        if session != nil {
            session = nil
            onDragEnded?(point)
        }
    }

    /// 마우스 이벤트의 화면 좌표. 전역 모니터 이벤트는 창이 없고 locationInWindow 가 곧 화면 좌표다. 로컬(우리 창) 이벤트는 창 좌표를 바꾼다.
    static func screenLocation(of event: NSEvent) -> NSPoint {
        guard let window = event.window else { return event.locationInWindow }
        return window.convertPoint(toScreen: event.locationInWindow)
    }

    /// changeCount 는 바뀌었지만 아직 내용이 없던 횟수. 소스가 clearContents 뒤 내용을 쓰기까지 수십 ms 가 걸리는데 그 사이에는 changeCount 가 더 오르지 않는다
    /// (실측: 비움 → 24 ms 뒤 파일 URL, 같은 changeCount). 그래서 비어 있으면 lastChangeCount 를 올리지 않고 다음 확인에서 다시 읽는다.
    private func checkPasteboard(at time: TimeInterval) {
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        let files = Self.fileURLs(in: pasteboard)
        guard !files.isEmpty else {
            // 파일이 아닌 드래그(텍스트 등)도 여기로 온다. 버튼을 떼면 폴링이 멈추므로 다시 읽는 비용은 드래그 동안으로 한정된다.
            if pasteboard.pasteboardItems?.isEmpty == false { lastChangeCount = count }
            return
        }
        lastChangeCount = count
        let session = Session(files: files, changeCount: count, startedAt: time)
        self.session = session
        onDragBegan?(session)
    }

    /// 드래그 페이스트보드의 파일 URL 들 (순서 유지, 중복 제거)
    static func fileURLs(in pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        var seen: Set<URL> = []
        return objects.filter { seen.insert($0.standardizedFileURL).inserted }
    }
}
