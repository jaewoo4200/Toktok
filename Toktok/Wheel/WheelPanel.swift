import AppKit
import SwiftUI

/// 휠 창 (F-30). 테두리 없는 비활성화 패널. 드래그 중에는 키 창이 되지 않고 드래그 목적지로서 드롭만 받는다.
/// 클릭 메뉴로 남았을 때만(`acceptsKeyboard`) 키 창이 되어 화살표·↩ 를 받는다 (앱을 앞으로 가져오지는 않는다).
/// 드래그 이미지 창(시스템)보다는 아래, 다른 앱 창보다는 위 (`.popUpMenu`).
final class WheelPanel: NSPanel {
    private let dropView: WheelDropView
    /// 키 창을 잃었다 (클릭 메뉴 모드에서 런처·설정 창이 키를 가져갔을 때 메뉴를 닫는다)
    var onResignKey: (() -> Void)?

    /// `tracksPointer`: 커서를 따라 칸을 고르는지 (테스트는 거짓: 실제 커서 이동이 고른 칸을 바꾸지 않게)
    init(model: WheelModel, tracksPointer: Bool = true, onDrop: @escaping (Int?) -> Void, onClick: @escaping (Int?) -> Void) {
        dropView = WheelDropView(model: model, tracksPointer: tracksPointer, onDrop: onDrop, onClick: onClick)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = false
        contentView = dropView
    }

    /// 클릭 메뉴 모드에서 키 입력을 받는지
    var acceptsKeyboard = false

    override var canBecomeKey: Bool { acceptsKeyboard }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
    override var canBecomeMain: Bool { false }

    /// 화면 좌표의 점을 가운데에 두고 보인다. 화면 밖으로 나가면 안으로 밀어 넣는다 (그러면 커서가 정중앙이 아닐 수 있다).
    func present(centeredAt point: NSPoint, side: CGFloat) {
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        var origin = NSPoint(x: point.x - side / 2, y: point.y - side / 2)
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - side))
            origin.y = min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - side))
        }
        setFrame(NSRect(origin: origin, size: NSSize(width: side, height: side)), display: true)
        dropView.hostingView.frame = dropView.bounds
        orderFrontRegardless()
    }

    func dismiss() {
        orderOut(nil)
    }

    /// 창 좌표의 점이 어느 칸인지
    func slot(atWindowPoint point: NSPoint) -> Int? {
        dropView.slot(atWindowPoint: point)
    }

    /// 화면 좌표의 점이 휠 밖인지
    func isOutside(screenPoint: NSPoint, margin: Double = 0) -> Bool {
        let windowPoint = convertPoint(fromScreen: screenPoint)
        return dropView.isOutside(windowPoint: windowPoint, margin: margin)
    }

    /// 휠 중심의 화면 좌표
    var centerOnScreen: NSPoint {
        NSPoint(x: frame.midX, y: frame.midY)
    }
}

/// 드래그 목적지 겸 클릭 받이. SwiftUI 뷰는 그리기만 하고 입력은 모두 여기로 온다 (호스팅 뷰의 hitTest 를 막는다).
final class WheelDropView: NSView {
    let model: WheelModel
    let hostingView: NSHostingView<WheelView>
    private let onDrop: (Int?) -> Void
    private let onClick: (Int?) -> Void
    private let tracksPointer: Bool

    init(model: WheelModel, tracksPointer: Bool = true, onDrop: @escaping (Int?) -> Void, onClick: @escaping (Int?) -> Void) {
        self.model = model
        self.tracksPointer = tracksPointer
        self.onDrop = onDrop
        self.onClick = onClick
        hostingView = PassthroughHostingView(rootView: WheelView(model: model))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.sizingOptions = []
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(hostingView)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { false }

    func slot(atWindowPoint point: NSPoint) -> Int? {
        model.slot(atViewPoint: convert(point, from: nil), in: bounds)
    }

    func isOutside(windowPoint point: NSPoint, margin: Double) -> Bool {
        model.isOutside(viewPoint: convert(point, from: nil), in: bounds, margin: margin)
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateHover(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateHover(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        model.hoveredSlot = nil
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let slot = slot(atWindowPoint: sender.draggingLocation)
        model.hoveredSlot = nil
        onDrop(slot)
        return slot != nil
    }

    private func updateHover(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let slot = slot(atWindowPoint: sender.draggingLocation)
        if model.hoveredSlot != slot { model.hoveredSlot = slot }
        return slot == nil ? [] : Self.dropOperation(for: sender.draggingSourceOperationMask)
    }

    /// 칸 위에서 돌려줄 드래그 연산. 소스가 허용한 것 안에서 고른다: 마스크 밖의 연산을 돌려주면 드래그 관리자가 드롭을 받지 않는다
    /// (⌥ 를 쥐면 Copy 만, ⌃ 를 쥐면 Link 만 남는다). 휠은 원본을 그대로 두고 새 파일을 만들므로 Copy 를 먼저 고른다.
    /// **Move·Delete 는 돌려주지 않는다**: 세션이 Move 로 끝나면 소스 앱이 원본을 지울 수 있다 (F-31 원본 보존). 고를 것이 없으면 [] (드롭 거절).
    static func dropOperation(for mask: NSDragOperation) -> NSDragOperation {
        for operation in [NSDragOperation.copy, .generic, .link] where mask.contains(operation) {
            return operation
        }
        return []
    }

    // MARK: - 클릭 ("더 보기" 에 드롭한 뒤 휠이 메뉴처럼 남아 있을 때)

    override func mouseMoved(with event: NSEvent) {
        let slot = slot(atWindowPoint: event.locationInWindow)
        if model.hoveredSlot != slot { model.hoveredSlot = slot }
    }

    override func mouseExited(with event: NSEvent) {
        model.hoveredSlot = nil
    }

    override func mouseUp(with event: NSEvent) {
        onClick(slot(atWindowPoint: event.locationInWindow))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard tracksPointer else { return }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: self))
    }
}

/// 마우스 이벤트를 받지 않는 호스팅 뷰. 드래그 목적지 탐색과 클릭이 모두 부모(WheelDropView)로 간다.
private final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
