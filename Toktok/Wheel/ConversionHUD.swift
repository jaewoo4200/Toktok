import AppKit
import Observation
import SwiftUI

/// 변환 진행·결과를 보여 주는 작은 유리 창 (F-30/F-31). 휠이 닫힌 자리(검색창에서 실행했으면 검색창) 근처에 뜨고, 끝나면 잠시 뒤 사라진다.
/// 실패와 '취소됐지만 일부는 처리됨' 은 더 오래 보여 준다. 실행 중에 클릭하면 취소하고(`onCancel` 이 있을 때, "클릭하면 취소" 안내),
/// 끝난 뒤 클릭하면 결과 파일을 Finder 에서 보여 주고(있으면) 닫는다.
@MainActor
final class ConversionHUD {
    @MainActor
    @Observable
    final class State {
        enum Phase: Equatable {
            case running
            case success(String)
            case failure(String)
            /// 취소로 끝났지만 이미 처리된 결과가 있다 (오류가 아니다)
            case cancelled(String)
        }

        /// 클릭의 뜻
        enum ClickEffect: Equatable {
            case none
            /// 실행 중: 취소를 요청한다 (한 번만)
            case cancel
            /// 끝남: 결과가 있으면 Finder 에서 보여 주고 닫는다
            case close(reveal: [URL])
        }

        let title: String
        let symbol: String
        let progress: ConversionProgress
        var phase: Phase = .running
        var outputs: [URL] = []
        /// 실행 중에 클릭으로 취소할 수 있는지 (취소 처리기가 있을 때)
        var canCancel = false
        /// 취소를 요청했고 실행이 끝나기를 기다리는 중
        private(set) var isCancelling = false

        init(title: String, symbol: String, progress: ConversionProgress) {
            self.title = title
            self.symbol = symbol
            self.progress = progress
        }

        var showsCancelHint: Bool {
            phase == .running && canCancel && !isCancelling
        }

        /// 클릭을 처리한다: 실행 중이면 취소(한 번만), 끝났으면 닫기
        func handleClick() -> ClickEffect {
            switch phase {
            case .running:
                guard canCancel, !isCancelling else { return .none }
                isCancelling = true
                return .cancel
            case .success, .failure, .cancelled:
                return .close(reveal: outputs)
            }
        }
    }

    static let width: CGFloat = 280
    static let height: CGFloat = 60
    private static let successDuration: Duration = .milliseconds(2800)
    private static let failureDuration: Duration = .seconds(7)

    private let panel: NSPanel
    private let state: State
    /// 실행 중에 HUD 를 클릭하면 부른다 (실행 Task 취소). nil 이면 실행 중 클릭은 무시한다.
    var onCancel: (() -> Void)? {
        didSet { state.canCancel = onCancel != nil }
    }
    private var closeTask: Task<Void, Never>?
    /// 창이 닫힐 때까지 자기 자신을 붙잡아 둔다 (호출자가 참조를 유지하지 않아도 된다)
    private var retained: ConversionHUD?

    init(title: String, symbol: String, progress: ConversionProgress, near point: NSPoint) {
        state = State(title: title, symbol: symbol, progress: progress)
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        let content = ClickCatchingView(frame: NSRect(origin: .zero, size: panel.frame.size))
        content.onClick = { [weak self] in self?.clicked() }
        let hosting = NSHostingView(rootView: ConversionHUDView(state: state))
        hosting.sizingOptions = []
        hosting.frame = content.bounds
        hosting.autoresizingMask = [.width, .height]
        content.addSubview(hosting)
        panel.contentView = content
        place(near: point)
        retained = self
        panel.orderFrontRegardless()
        DebugLog.log("hud show window=\(panel.windowNumber) title=\(title)")
    }

    func finish(success message: String, outputs: [URL]) {
        state.outputs = outputs
        state.phase = .success(message)
        scheduleClose(after: Self.successDuration)
    }

    /// 실패. 일부 파일은 만들어졌으면 `outputs` 로 넘기면 클릭했을 때 보여 준다.
    func finish(failure message: String, outputs: [URL] = []) {
        state.outputs = outputs
        state.phase = .failure(message)
        scheduleClose(after: Self.failureDuration)
    }

    /// 취소됐지만 `outputs` 는 이미 만들거나 옮겼다. 실패처럼 오래 보여 주고, 클릭하면 그 결과를 보여 준다.
    func finish(cancelled message: String, outputs: [URL]) {
        state.outputs = outputs
        state.phase = .cancelled(message)
        scheduleClose(after: Self.failureDuration)
    }

    func dismiss() {
        closeTask?.cancel()
        closeTask = nil
        panel.orderOut(nil)
        retained = nil
    }

    private func scheduleClose(after delay: Duration) {
        closeTask?.cancel()
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private func clicked() {
        switch state.handleClick() {
        case .none:
            break
        case .cancel:
            DebugLog.log("hud cancel title=\(state.title)")
            onCancel?()
        case .close(let reveal):
            if !reveal.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(reveal)
            }
            dismiss()
        }
    }

    /// 점 바로 아래에 가운데 맞춰 놓는다. 화면 밖이면 안으로.
    private func place(near point: NSPoint) {
        let size = panel.frame.size
        var origin = NSPoint(x: point.x - size.width / 2, y: point.y - size.height - 28)
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) ?? NSScreen.main {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        }
        panel.setFrameOrigin(origin)
    }
}

/// 클릭을 받는 투명 뷰 (SwiftUI 는 아래에서 그리기만)
private final class ClickCatchingView: NSView {
    var onClick: (() -> Void)?

    override func mouseUp(with event: NSEvent) {
        onClick?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? self : nil
    }
}

private struct ConversionHUDView: View {
    let state: ConversionHUD.State

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbolName)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(symbolStyle)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(state.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    if state.showsCancelHint {
                        Spacer(minLength: 4)
                        Text("클릭하면 취소")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if state.phase == .running {
                    ProgressView(value: state.progress.overallFraction)
                        .controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: ConversionHUD.width, height: ConversionHUD.height)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    private var symbolName: String {
        switch state.phase {
        case .running: return state.symbol
        case .success: return "checkmark.circle.fill"
        case .failure: return "exclamationmark.triangle.fill"
        case .cancelled: return "stop.circle.fill"
        }
    }

    private var symbolStyle: AnyShapeStyle {
        switch state.phase {
        case .running: return AnyShapeStyle(.tint)
        case .success: return AnyShapeStyle(Color.green)
        case .failure: return AnyShapeStyle(Color.orange)
        case .cancelled: return AnyShapeStyle(.secondary)
        }
    }

    private var detail: String {
        switch state.phase {
        case .running:
            if state.isCancelling { return "취소하는 중…" }
            let p = state.progress
            if p.total > 1 {
                let name = p.currentName.isEmpty ? "" : " · \(p.currentName)"
                return "\(min(p.completed + 1, p.total))/\(p.total)\(name)"
            }
            return p.currentName.isEmpty ? "처리 중…" : p.currentName
        case .success(let message):
            return message
        case .failure(let message):
            return message
        case .cancelled(let message):
            return message
        }
    }
}
