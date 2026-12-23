import AppKit
import ImageIO
import Quartz
import ToktokCore
import UniformTypeIdentifiers

/// 띄워 두기 (F-33 Float, spec-10): 파일을 다른 창 위에 떠 있는 작은 창으로 보여 준다. 원본은 읽기만 한다 (F-31).
///
/// - 파일마다 창 하나 (`FloatPanelController`). 한 번에 `maximumPanels` 개까지 띄우고, 더 주어지면 앞의 것만 띄운 뒤
///   몇 개만 띄웠는지 HUD 로 한 번 알린다. 일부만 한 것이지 실패가 아니므로 오류를 던지지 않는다
///   (던지면 검색창은 첫 창이 key 를 가져가 이미 닫힌 뒤라 보이지 않는다). 띄운 창은 그대로 둔다.
/// - 창 처음 크기(파일의 자연 크기)는 메인 액터 밖에서 읽고, `naturalSizeTimeout` 안에 못 읽으면 기본 크기로 띄운다
///   (느린 네트워크 볼륨이나 내려받지 않은 iCloud 파일에서 앱이 멈추지 않게).
/// - 폴더·앱 번들도 받는다: Quick Look 이 큰 아이콘과 정보를 보여 준다.
/// - 같은 파일이 이미 떠 있으면 새 창을 만들지 않고 그 창을 앞으로 가져온다.
/// - 만드는 파일이 없으므로 결과는 빈 배열이다.
@MainActor
final class FloatFileAction: FileAction, ItemAction {
    static let actionID = "action.float"
    static let actionTitle = "띄워 두기"
    static let actionSymbol = "pin.square"
    /// 한 번에 띄우는 창 수의 상한
    nonisolated static let maximumPanels = 8
    /// 창 처음 크기를 읽는 시간 상한. 넘으면 그 파일은 기본 크기로 띄운다 (읽기는 끊을 수 없어 결과만 버린다).
    nonisolated static let naturalSizeTimeout: Duration = .milliseconds(1500)

    /// 파일 하나를 창으로 띄우는 함수. `preferredSize` 는 미리 읽은 자연 크기 (못 읽었으면 nil, 기본 크기).
    /// 기본은 실제 창(`FloatPanelController.present`), 테스트는 기록만 하는 가짜를 넘긴다.
    typealias Presenter = @MainActor (_ url: URL, _ preferredSize: NSSize?) -> Void
    /// 파일의 자연 크기를 읽는 함수. 메인 액터 밖에서 부른다 (파일 내용을 읽는다).
    typealias SizeReader = @Sendable (URL) -> NSSize?
    /// 안내 한 줄을 보이는 함수 (상한을 넘겨 앞의 것만 띄웠을 때). 기본은 HUD.
    typealias Notifier = @MainActor (_ message: String) -> Void

    let id = FloatFileAction.actionID
    let title = FloatFileAction.actionTitle
    let symbol = FloatFileAction.actionSymbol
    let category: ActionCategory = .action
    let shortcutHint: String? = nil
    private let present: Presenter
    private let readSize: SizeReader
    private let notify: Notifier
    private let sizeTimeout: Duration

    init(
        present: @escaping Presenter = FloatFileAction.presentInPanel,
        readSize: @escaping SizeReader = { FloatContentSize.preferredSize(for: $0) },
        notify: @escaping Notifier = FloatFileAction.showNotice,
        sizeTimeout: Duration = FloatFileAction.naturalSizeTimeout
    ) {
        self.present = present
        self.readSize = readSize
        self.notify = notify
        self.sizeTimeout = sizeTimeout
    }

    static func presentInPanel(_ url: URL, preferredSize: NSSize?) {
        FloatPanelController.present(url, preferredSize: preferredSize)
    }

    /// 안내를 HUD 로 마우스 근처에 보인다. 표시 수단은 변환 실행과 같다 (`ConversionRunner`, 테스트는 기록용으로 바꿔 끼운다).
    /// 경고 모양(주황 삼각형)으로 오래 보이는 실패 HUD 를 쓴다: 놓치지 않게 하되, 이 액션은 오류를 던지지 않으므로 다른 곳에 두 번 보이지 않는다.
    static func showNotice(_ message: String) {
        ConversionRunner.showFailure(message, title: actionTitle, symbol: actionSymbol, near: NSEvent.mouseLocation)
    }

    func canHandle(_ urls: [URL]) -> Bool {
        !urls.isEmpty && FileInspection.allExist(urls)
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        guard !urls.isEmpty else { throw ActionError.failed("띄울 파일이 없습니다") }
        if let missing = urls.first(where: { !($0.isFileURL && FileManager.default.fileExists(atPath: $0.path)) }) {
            throw ActionError.failed("파일을 찾을 수 없습니다: \(missing.lastPathComponent)")
        }
        let shown = Array(urls.prefix(Self.maximumPanels))
        let sizes = await FloatContentSize.preferredSizes(for: shown, within: sizeTimeout, reading: readSize)
        // 크기를 읽는 동안 HUD 로 취소했으면 창을 띄우지 않는다
        try Task.checkCancellation()
        for (url, size) in zip(shown, sizes) {
            present(url, size)
        }
        DebugLog.log("float files=\(shown.count)/\(urls.count) sized=\(sizes.compactMap { $0 }.count)")
        if urls.count > Self.maximumPanels {
            let message = Self.overflowMessage(total: urls.count)
            // 진행 HUD 로 실행 중이면(휠) 그 HUD 의 안내 한 줄로: HUD 두 개가 겹쳐 뜨지 않게. 아니면(검색창) 안내 HUD 를 따로 띄운다.
            if let notes = ConversionNotes.current {
                notes.append(message)
            } else {
                notify(message)
            }
        }
        return []
    }

    /// 상한을 넘겼을 때 알리는 말
    static func overflowMessage(total: Int) -> String {
        "\(total)개 중 처음 \(maximumPanels)개만 띄웠습니다 (한 번에 최대 \(maximumPanels)개)"
    }
}

// MARK: - 창 크기·위치 (순수 계산)

/// 떠 있는 창의 처음 크기·위치와 불투명도 범위. 화면 없이 테스트할 수 있게 값만 다룬다.
enum FloatPanelLayout {
    /// 내용이 화면 보이는 영역의 가로·세로에서 차지할 수 있는 최대 비율
    static let maximumScreenFraction: CGFloat = 0.6
    /// 내용의 최소 크기 (사용자가 줄일 수 있는 한계이기도 하다)
    static let minimumContentSize = NSSize(width: 220, height: 160)
    /// 내용 크기를 모를 때 (문서·텍스트 등)
    static let defaultContentSize = NSSize(width: 640, height: 480)
    /// 이어 띄우는 창끼리 오른쪽 아래로 비켜 놓는 거리
    static let cascadeStep: CGFloat = 28
    /// 이만큼 비켜 놓은 다음 창은 처음 자리로 돌아간다
    static let cascadeCycle = 8
    /// 내용 위에 붙는 제목 막대가 화면 위로 넘치지 않게 비워 두는 높이
    static let titlebarAllowance: CGFloat = 32
    /// 불투명도 조절 범위 (너무 흐려져 창을 잃어버리지 않게 30% 아래로는 내리지 않는다)
    static let opacityRange: ClosedRange<Double> = 0.3...1.0
    /// 화면 정보를 얻지 못했을 때 쓰는 보이는 영역
    static let fallbackVisibleFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)

    /// 처음 내용 크기: 비율을 지키며 보이는 영역의 `maximumScreenFraction` 안으로 줄이고(키우지는 않는다), 최소 크기보다 작으면 늘린다.
    static func contentSize(fitting preferred: NSSize?, in visibleFrame: NSRect) -> NSSize {
        let natural = validSize(preferred) ?? defaultContentSize
        let maxWidth = visibleFrame.width * maximumScreenFraction
        let maxHeight = visibleFrame.height * maximumScreenFraction
        let scale = min(1, maxWidth / natural.width, maxHeight / natural.height)
        let width = min(max((natural.width * scale).rounded(), minimumContentSize.width), visibleFrame.width)
        let height = min(max((natural.height * scale).rounded(), minimumContentSize.height), max(visibleFrame.height - titlebarAllowance, 0))
        return NSSize(width: width, height: height)
    }

    /// 처음 내용 영역 (화면 좌표). 보이는 영역 가운데에서 `cascadeIndex` 만큼 오른쪽 아래로 비켜 놓고, 영역 밖으로 나가면 안으로 들인다.
    static func contentFrame(preferredSize: NSSize?, visibleFrame: NSRect, cascadeIndex: Int) -> NSRect {
        let size = contentSize(fitting: preferredSize, in: visibleFrame)
        let offset = CGFloat(cascadeSteps(for: cascadeIndex)) * cascadeStep
        let top = visibleFrame.maxY - titlebarAllowance
        let centeredX = visibleFrame.midX - size.width / 2
        let centeredY = (visibleFrame.minY + top) / 2 - size.height / 2
        let x = clamp(centeredX + offset, lower: visibleFrame.minX, upper: visibleFrame.maxX - size.width)
        let y = clamp(centeredY - offset, lower: visibleFrame.minY, upper: top - size.height)
        return NSRect(x: x.rounded(.down), y: y.rounded(.down), width: size.width, height: size.height)
    }

    /// 비켜 놓을 칸 수 (0..<cascadeCycle)
    static func cascadeSteps(for index: Int) -> Int {
        ((index % cascadeCycle) + cascadeCycle) % cascadeCycle
    }

    /// 불투명도를 범위 안으로 (숫자가 아니면 불투명)
    static func clampedOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return opacityRange.upperBound }
        return min(max(value, opacityRange.lowerBound), opacityRange.upperBound)
    }

    private static func validSize(_ size: NSSize?) -> NSSize? {
        guard let size, size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return size
    }

    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), max(lower, upper))
    }
}

/// 파일 내용의 자연 크기 (창 처음 크기용). 메타데이터만 읽는다.
enum FloatContentSize {
    /// 영상: 크기를 읽지 않고 흔한 16:9 로
    static let movieSize = NSSize(width: 720, height: 405)
    /// 폴더·앱 번들: Quick Look 은 큰 아이콘과 정보를 보인다
    static let folderSize = NSSize(width: 420, height: 320)

    /// 그림은 픽셀 크기(방향 반영), PDF 는 첫 쪽 크기(회전 반영), 영상·폴더는 고정 크기, 그 밖은 nil (기본 크기를 쓴다)
    static func preferredSize(for url: URL) -> NSSize? {
        if FileKind.isPlainFolder(url) || FileKind.isLaunchable(url) { return folderSize }
        guard let type = FileKind.contentType(of: url) else { return nil }
        if type.conforms(to: .pdf) { return pdfPageSize(url) }
        if type.conforms(to: .image) { return imageSize(url) }
        if type.conforms(to: .movie) { return movieSize }
        return nil
    }

    private static func imageSize(_ url: URL) -> NSSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        // EXIF 방향 5…8 은 90° 돌려 보이므로 가로세로가 바뀐다
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? NSSize(width: height, height: width) : NSSize(width: width, height: height)
    }

    private static func pdfPageSize(_ url: URL) -> NSSize? {
        guard let page = CGPDFDocument(url as CFURL)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let quarterTurned = (Int(page.rotationAngle) / 90) % 2 != 0
        return quarterTurned ? NSSize(width: box.height, height: box.width) : box.size
    }

    /// 여러 파일의 자연 크기를 메인 액터 밖에서 함께 읽는다 (입력 순서대로). `timeout` 안에 못 읽은 파일은 nil (기본 크기로 띄운다).
    /// 읽기(ImageIO·CGPDFDocument)는 도중에 끊을 수 없으므로, 시간이 지나면 기다리지 않고 늦게 나온 값은 버린다.
    static func preferredSizes(
        for urls: [URL], within timeout: Duration, reading read: @escaping @Sendable (URL) -> NSSize?
    ) async -> [NSSize?] {
        await withTaskGroup(of: (index: Int, size: NSSize?).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask { (index, await firstValue(within: timeout) { read(url) }) }
            }
            return await group.reduce(into: [NSSize?](repeating: nil, count: urls.count)) { sizes, result in
                sizes[result.index] = result.size
            }
        }
    }

    /// 크기 읽기 전용 큐의 이름 (테스트가 읽기가 이 큐에서 도는지 본다)
    static let readQueueLabel = "toktok.float.naturalSize"
    /// 막힐 수 있는 크기 읽기(느린 볼륨·내려받지 않은 iCloud 파일)를 돌리는 전용 큐. Swift 협력 스레드에서 돌리면 제한 시간이 지난 뒤에도
    /// 그 스레드를 붙잡아 변환·타이머가 밀린다 (리뷰 H V5). 여러 파일을 함께 읽는다.
    private static let readQueue = DispatchQueue(label: readQueueLabel, qos: .userInitiated, attributes: .concurrent)

    /// `work` 를 전용 큐에서 돌려 `timeout` 안에 끝나면 그 값, 아니면 nil. 기다리는 쪽은 늦어도 `timeout` 뒤에 돌아온다.
    private static func firstValue<Value: Sendable>(
        within timeout: Duration, _ work: @escaping @Sendable () -> Value?
    ) async -> Value? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let timer = Task.detached {
                do { try await Task.sleep(for: timeout) } catch { return }
                once.resume(returning: nil)
            }
            readQueue.async {
                once.resume(returning: work())
                timer.cancel()
            }
        }
    }
}

/// 먼저 도착한 값으로 한 번만 이어 가는 continuation (읽기와 시간 제한 중 먼저 끝난 쪽)
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?

    init(_ continuation: CheckedContinuation<Value?, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: Value?) {
        let pending: CheckedContinuation<Value?, Never>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
    }
}

/// 떠 있는 창에서 창을 닫는 키: 수정키 없는 Esc, ⌘W
enum FloatPanelKeys {
    static let escapeKeyCode: UInt16 = 53
    /// ANSI W 자리 (한글 입력 중에도 ⌘W 가 되게 문자와 함께 본다)
    static let wKeyCode: UInt16 = 13

    static func closes(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) -> Bool {
        let flags = modifiers.intersection([.command, .option, .control, .shift])
        if keyCode == escapeKeyCode { return flags.isEmpty }
        return flags == .command && (keyCode == wKeyCode || characters?.lowercased() == "w")
    }
}

// MARK: - 창

/// 떠 있는 파일 창. 제목 막대가 있는 유틸리티 패널로, 앱을 활성화하지 않고 key 가 된다 (다른 앱에서 하던 일의 흐름을 끊지 않는다).
/// 모든 스페이스·전체 화면 앱 위에 뜨고, 앱이 비활성이어도 숨지 않는다.
/// Esc·⌘W 는 안쪽 뷰(미리보기의 텍스트 뷰 등)가 먼저 삼키지 않게 창에서 먼저 본다.
final class FloatPanel: NSPanel {
    /// Esc·⌘W 를 눌렀을 때 (컨트롤러가 정리까지 하도록 넘긴다). nil 이면 창만 닫는다.
    var onCloseRequest: (() -> Void)?

    convenience init(contentRect: NSRect) {
        self.init(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        tabbingMode = .disallowed
        isRestorable = false
        contentMinSize = FloatPanelLayout.minimumContentSize
    }

    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if closeIfRequested(by: event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if closeIfRequested(by: event) { return }
        super.sendEvent(event)
    }

    private func closeIfRequested(by event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              FloatPanelKeys.closes(keyCode: event.keyCode, modifiers: event.modifierFlags, characters: event.charactersIgnoringModifiers)
        else { return false }
        if let onCloseRequest {
            onCloseRequest()
        } else {
            close()
        }
        return true
    }
}

/// 떠 있는 창 하나: Quick Look 미리보기, 제목 막대의 파일 아이콘(끌어 내보내기)과 불투명도 막대.
/// 떠 있는 동안 `openControllers` 가 붙잡아 두고, 창이 닫히면 미리보기를 닫고(QLPreviewView 는 직접 닫아야 한다) 놓아준다.
@MainActor
final class FloatPanelController: NSObject, NSWindowDelegate {
    /// 지금 떠 있는 창들 (닫힐 때까지 컨트롤러를 붙잡아 둔다)
    private(set) static var openControllers: [FloatPanelController] = []
    /// 다음 창을 비켜 놓을 순번. 떠 있는 창이 모두 닫히면 0 부터 다시.
    private static var nextCascadeIndex = 0

    let url: URL
    let panel: FloatPanel
    /// Quick Look 미리보기 (만들지 못했으면 nil, 그때는 파일 아이콘을 보인다)
    private let previewView: QLPreviewView?
    private let opacitySlider: NSSlider
    private(set) var isClosed = false

    /// 창을 만든다 (아직 보이지 않는다, `show()`). 크기·위치는 `preferredSize`(미리 읽은 자연 크기, nil 이면 기본 크기)와
    /// `visibleFrame`, `cascadeIndex` 로 정한다. 파일 내용은 여기서 읽지 않는다 (메인 액터를 막지 않게, `FloatContentSize.preferredSizes`).
    init(url: URL, preferredSize: NSSize?, visibleFrame: NSRect, cascadeIndex: Int) {
        self.url = url
        let contentFrame = FloatPanelLayout.contentFrame(
            preferredSize: preferredSize, visibleFrame: visibleFrame, cascadeIndex: cascadeIndex
        )
        panel = FloatPanel(contentRect: contentFrame)
        previewView = FloatPanelController.makePreviewView(for: url, size: contentFrame.size)
        opacitySlider = NSSlider(
            value: FloatPanelLayout.opacityRange.upperBound,
            minValue: FloatPanelLayout.opacityRange.lowerBound,
            maxValue: FloatPanelLayout.opacityRange.upperBound,
            target: nil,
            action: nil
        )
        super.init()
        panel.title = url.lastPathComponent
        panel.delegate = self
        panel.onCloseRequest = { [weak self] in self?.close() }
        if let previewView {
            panel.contentView = previewView
        } else {
            panel.contentView = Self.makeIconView(for: url)
        }
        opacitySlider.target = self
        opacitySlider.action = #selector(opacityChanged(_:))
        installTitlebarAccessories()
    }

    /// 파일 하나를 마우스가 있는 화면에 띄운다. 같은 파일이 이미 떠 있으면 그 창을 앞으로 가져온다.
    /// `becomesKey`: 키 창으로 만들지 (기본 참: Esc·⌘W 를 바로 받게). 테스트는 거짓으로 사용자의 키 입력을 가져가지 않게 한다.
    @discardableResult
    static func present(_ url: URL, preferredSize: NSSize?, becomesKey: Bool = true) -> FloatPanelController {
        let key = identityPath(of: url)
        if let existing = openControllers.first(where: { identityPath(of: $0.url) == key }) {
            existing.show(becomesKey: becomesKey)
            return existing
        }
        let controller = FloatPanelController(
            url: url, preferredSize: preferredSize, visibleFrame: visibleFrameUnderMouse(), cascadeIndex: nextCascadeIndex
        )
        nextCascadeIndex += 1
        controller.show(becomesKey: becomesKey)
        return controller
    }

    /// 앞에 띄우고 (`becomesKey` 면) key 로 만든다 (Esc·⌘W 를 바로 받게). 앱은 활성화하지 않는다.
    func show(becomesKey: Bool = true) {
        guard !isClosed else { return }
        if !Self.openControllers.contains(where: { $0 === self }) {
            Self.openControllers.append(self)
        }
        panel.orderFrontRegardless()
        if becomesKey { panel.makeKey() }
        DebugLog.log("float show open=\(Self.openControllers.count) key=\(becomesKey)")
    }

    func close() {
        panel.close()
        // 화면에 나온 적 없는 창은 닫힘 알림이 오지 않을 수 있다
        finish()
    }

    /// 지금 불투명도 (0.3…1)
    var opacity: Double { Double(panel.alphaValue) }

    var showsQuickLookPreview: Bool { previewView != nil }

    func setOpacity(_ value: Double) {
        let clamped = FloatPanelLayout.clampedOpacity(value)
        panel.alphaValue = CGFloat(clamped)
        opacitySlider.doubleValue = clamped
    }

    func windowWillClose(_ notification: Notification) {
        finish()
    }

    @objc private func opacityChanged(_ sender: NSSlider) {
        setOpacity(sender.doubleValue)
    }

    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        previewView?.close()
        Self.openControllers.removeAll { $0 === self }
        if Self.openControllers.isEmpty { Self.nextCascadeIndex = 0 }
        DebugLog.log("float close open=\(Self.openControllers.count)")
        // Esc 처럼 창이 자기 이벤트 처리 안에서 닫히면 여기서 마지막 참조가 사라진다: 이번 이벤트가 끝날 때까지 붙잡아 둔다
        DispatchQueue.main.async { withExtendedLifetime(self) {} }
    }

    /// 제목 막대: 앞쪽에 파일 아이콘(끌어 내보내기), 뒤쪽에 불투명도 막대
    private func installTitlebarAccessories() {
        opacitySlider.controlSize = .mini
        opacitySlider.isContinuous = true
        opacitySlider.toolTip = "불투명도"
        opacitySlider.setAccessibilityLabel("불투명도")
        opacitySlider.translatesAutoresizingMaskIntoConstraints = false
        opacitySlider.widthAnchor.constraint(equalToConstant: 72).isActive = true
        panel.addTitlebarAccessoryViewController(Self.accessory(FloatDragHandleView(url: url), at: .leading))
        panel.addTitlebarAccessoryViewController(Self.accessory(opacitySlider, at: .trailing))
    }

    private static func accessory(_ content: NSView, at attribute: NSLayoutConstraint.Attribute) -> NSTitlebarAccessoryViewController {
        let stack = NSStackView(views: [content])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 8)
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        let controller = NSTitlebarAccessoryViewController()
        controller.view = stack
        controller.layoutAttribute = attribute
        return controller
    }

    private static func makePreviewView(for url: URL, size: NSSize) -> QLPreviewView? {
        guard let view = QLPreviewView(frame: NSRect(origin: .zero, size: size), style: .normal) else { return nil }
        // 창 닫힘에 맡기지 않고 finish() 에서 직접 닫는다 (보이지 않은 채 닫히는 창도 확실히 닫게)
        view.shouldCloseWithWindow = false
        view.autoresizingMask = [.width, .height]
        view.previewItem = url as NSURL
        return view
    }

    private static func makeIconView(for url: URL) -> NSView {
        let imageView = NSImageView(image: NSWorkspace.shared.icon(forFile: url.path))
        imageView.imageScaling = .scaleProportionallyUpOrDown
        return imageView
    }

    private static func visibleFrameUnderMouse() -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        return screen?.visibleFrame ?? FloatPanelLayout.fallbackVisibleFrame
    }

    /// 같은 파일인지 비교할 경로 (심볼릭 링크와 /private 접두를 정리한 것)
    private static func identityPath(of url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

/// 제목 막대의 파일 아이콘. 끌면 파일 URL 을 다른 앱·Finder 로 내보낸다.
/// 복사만 허락한다 (같은 볼륨의 Finder 로 끌어도 옮겨지지 않는다). 원본을 옮기거나 지우지 않는다 (F-31).
final class FloatDragHandleView: NSView, NSDraggingSource {
    static let iconSize = NSSize(width: 16, height: 16)
    /// 이만큼 움직여야 끌기로 본다 (클릭과 구분)
    static let dragThreshold: CGFloat = 3

    let url: URL
    private let icon: NSImage
    private var mouseDownLocation: NSPoint?

    init(url: URL) {
        self.url = url
        icon = NSWorkspace.shared.icon(forFile: url.path)
        super.init(frame: NSRect(origin: .zero, size: Self.iconSize))
        toolTip = "끌어서 다른 곳에 놓기 (복사)"
        setAccessibilityLabel("\(url.lastPathComponent) 끌어 내보내기")
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { Self.iconSize }
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        icon.draw(in: bounds)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownLocation = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let distance = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
        guard distance >= Self.dragThreshold else { return }
        mouseDownLocation = nil
        let session = beginDraggingSession(with: [makeDraggingItem()], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    /// 끌기 항목: 파일 URL 과 아이콘 그림
    func makeDraggingItem() -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: icon)
        return item
    }

    /// 앱 안팎 모두 복사만
    static func operationMask(for context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        Self.operationMask(for: context)
    }

    /// ⌘ 를 눌러도 이동으로 바뀌지 않게
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}
