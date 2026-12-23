import AppKit
import SwiftUI

/// 워크플로 하나의 디버그 로그 창 (workflows-22). 설정 창 워크플로 상세의 "로그 보기…" 가 연다. 워크플로마다 창 하나.
@MainActor
final class WorkflowDebugWindowController {
    static let shared = WorkflowDebugWindowController()

    private var windows: [String: NSWindow] = [:]
    /// 창마다 닫힘 관찰 (닫으면 푼다)
    private var closeObservers: [String: NSObjectProtocol] = [:]

    func show(workflowID: String, name: String) {
        if let window = windows[workflowID] {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = "디버그 로그 · \(name)"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WorkflowDebugLogView(log: .shared, workflowID: workflowID))
        window.center()
        windows[workflowID] = window
        closeObservers[workflowID] = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.windows.removeValue(forKey: workflowID)
                if let token = self.closeObservers.removeValue(forKey: workflowID) { NotificationCenter.default.removeObserver(token) }
            }
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

/// 로그 줄 목록: 수준(요점/전부) 고르기, 지우기, 모두 복사
struct WorkflowDebugLogView: View {
    let log: WorkflowDebugLog
    let workflowID: String
    @State private var level: WorkflowDebugLog.Level = .interesting

    private static let timeFormat: Date.FormatStyle = .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)

    var body: some View {
        let entries = log.entries(for: workflowID, level: level)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("수준", selection: $level) {
                    ForEach(WorkflowDebugLog.Level.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
                Toggle("기록", isOn: Binding(
                    get: { log.isEnabled(workflowID) },
                    set: { log.setEnabled($0, for: workflowID) }
                ))
                .toggleStyle(.switch)
                .help("켜 둔 동안 이 워크플로의 실행을 기록하고 스크립트의 alfred_debug 가 1 입니다")
                Spacer()
                Text("\(entries.count)줄")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("모두 복사") { copy(entries) }
                    .disabled(entries.isEmpty)
                Button("지우기") { log.clear(workflowID: workflowID) }
                    .disabled(entries.isEmpty)
            }
            .controlSize(.small)
            if entries.isEmpty {
                ContentUnavailableView(
                    log.isEnabled(workflowID) ? "아직 기록이 없습니다" : "기록이 꺼져 있습니다",
                    systemImage: "ladybug",
                    description: Text(log.isEnabled(workflowID) ? "워크플로를 실행하면 객체마다 입력·출력이 여기 쌓입니다." : "‘기록’ 을 켜고 워크플로를 실행하세요.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(entries) { entry in
                        row(entry)
                            .id(entry.id)
                    }
                    .font(.caption.monospaced())
                    .onChange(of: entries.last?.id) { _, last in
                        if let last { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
            }
        }
        .padding(12)
        .frame(minWidth: 520, minHeight: 300)
    }

    private func row(_ entry: WorkflowDebugLog.Entry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(entry.date.formatted(Self.timeFormat))
                    .foregroundStyle(.secondary)
                Text(entry.objectName)
                    .fontWeight(.semibold)
                if let uid = entry.objectUID {
                    Text(uid.prefix(8))
                        .foregroundStyle(.tertiary)
                }
                Text(Self.kindLabel(entry.kind))
                    .foregroundStyle(Self.kindColor(entry.kind))
            }
            Text(entry.message)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 1)
    }

    static func kindLabel(_ kind: WorkflowDebugLog.Kind) -> String {
        switch kind {
        case .input: "입력"
        case .output: "출력"
        case .stdout: "stdout"
        case .stderr: "stderr"
        case .variables: "변수"
        case .error: "오류"
        case .info: "진행"
        }
    }

    private static func kindColor(_ kind: WorkflowDebugLog.Kind) -> Color {
        switch kind {
        case .error, .stderr: .orange
        case .input, .output: .accentColor
        default: .secondary
        }
    }

    /// 보이는 줄을 "시각 객체 종류: 내용" 꼴로 이어 클립보드에
    private func copy(_ entries: [WorkflowDebugLog.Entry]) {
        let text = entries.map { entry in
            "\(entry.date.formatted(Self.timeFormat)) [\(entry.objectName)\(entry.objectUID.map { " \($0.prefix(8))" } ?? "")] \(Self.kindLabel(entry.kind)): \(entry.message)"
        }.joined(separator: "\n")
        // 스크립트 출력·변수가 든 로그라 클립보드 기록에 남지 않게 (TransientType)
        WorkflowEngine.copy(text, transient: true, to: .general)
    }
}
