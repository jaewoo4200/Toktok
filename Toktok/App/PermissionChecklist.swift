import AppKit
import SwiftUI

/// 권한 네 가지(손쉬운 사용, 파일 및 폴더, 연락처, 전체 디스크 접근)를 한 줄씩: 상태 표시 + 요청/시스템 설정 버튼 + 안내.
/// Form 의 Section 안에 행들만 돌려준다 (시작 안내 창과 설정 창 "시스템" 섹션이 같이 쓴다).
/// 앱이 활성화될 때마다(시스템 설정에서 돌아올 때) 상태를 다시 읽는다.
struct PermissionChecklist: View {
    var monitor: PermissionMonitor
    /// 연락처 검색을 끈 경우 연락처 행을 "꺼 둠" 으로 보인다
    var contactsEnabled: Bool

    var body: some View {
        Group {
            ForEach(PermissionKind.allCases) { kind in
                PermissionRow(monitor: monitor, kind: kind, isInUse: kind != .contacts || contactsEnabled)
            }
        }
        .onAppear { monitor.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            monitor.refresh()
        }
    }
}

private struct PermissionRow: View {
    var monitor: PermissionMonitor
    let kind: PermissionKind
    let isInUse: Bool

    var body: some View {
        let state = monitor.snapshot[kind]
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                HStack(spacing: 10) {
                    Label(isInUse ? state.label : "검색 꺼 둠", systemImage: Self.statusSymbol(state, isInUse: isInUse))
                        .foregroundStyle(Self.statusColor(state, kind: kind, isInUse: isInUse))
                        .lineLimit(1)
                    if !state.isGranted {
                        Button(monitor.actionTitle(for: kind)) { monitor.perform(kind) }
                            .buttonStyle(.glass)
                    }
                }
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(kind.title)
                        Text(kind.purpose)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: kind.symbol)
                        .foregroundStyle(.tint)
                }
            }
            if isInUse, let hint = monitor.hint(for: kind) {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 1)
    }

    private static func statusSymbol(_ state: PermissionState, isInUse: Bool) -> String {
        guard isInUse else { return "minus.circle" }
        switch state {
        case .granted: return "checkmark.circle.fill"
        case .unknown: return "questionmark.circle"
        default: return "exclamationmark.circle.fill"
        }
    }

    private static func statusColor(_ state: PermissionState, kind: PermissionKind, isInUse: Bool) -> Color {
        guard isInUse else { return .secondary }
        switch state {
        case .granted: return .green
        case .unknown: return .secondary
        default: return kind.isRequired ? .orange : .secondary
        }
    }
}
