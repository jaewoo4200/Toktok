import AppKit
import SwiftUI

/// 제외 앱 목록 편집기 (클립보드 기록, 스니펫 자동 확장이 같이 쓴다): 앱 아이콘과 이름으로 보여주고, (+) 로 앱을 골라 번들 ID 를 추가, (−) 로 선택 삭제, 기본값 복원.
struct ExcludedAppsEditor: View {
    let title: String
    let panelMessage: String
    @Binding var bundleIDs: [String]
    let restoreDefaults: () -> Void

    @State private var selection: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            List(selection: $selection) {
                ForEach(bundleIDs, id: \.self) { bundleID in
                    ExcludedAppRow(bundleID: bundleID)
                }
            }
            .listStyle(.bordered)
            .alternatingRowBackgrounds()
            .frame(height: 132)
            .onDeleteCommand(perform: removeSelected)
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button(action: addApps) {
                        Image(systemName: "plus")
                            .frame(width: 14, height: 14)
                    }
                    .help("앱 추가")
                    Button(action: removeSelected) {
                        Image(systemName: "minus")
                            .frame(width: 14, height: 14)
                    }
                    .help("선택한 앱 삭제")
                    .disabled(selection.isEmpty)
                    Spacer()
                    Button("기본값 복원") {
                        selection = []
                        restoreDefaults()
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = "추가"
        panel.message = panelMessage
        guard panel.runModal() == .OK else { return }
        var updated = bundleIDs
        for url in panel.urls {
            if let bundleID = Bundle(url: url)?.bundleIdentifier, !updated.contains(bundleID) {
                updated.append(bundleID)
            }
        }
        if updated != bundleIDs {
            bundleIDs = updated
        }
    }

    private func removeSelected() {
        guard !selection.isEmpty else { return }
        bundleIDs.removeAll { selection.contains($0) }
        selection = []
    }
}

/// 제외 앱 한 줄: 설치돼 있으면 아이콘과 이름, 아니면 번들 ID 만 흐리게.
private struct ExcludedAppRow: View {
    let bundleID: String

    var body: some View {
        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        HStack(spacing: 8) {
            if let appURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                    .resizable()
                    .frame(width: 18, height: 18)
                Text(FileManager.default.displayName(atPath: appURL.path).replacingOccurrences(of: ".app", with: ""))
                Text(bundleID)
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Image(systemName: "app.dashed")
                    .frame(width: 18, height: 18)
                Text(bundleID)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .help(appURL == nil ? "\(bundleID) — 설치되지 않은 앱" : bundleID)
    }
}
