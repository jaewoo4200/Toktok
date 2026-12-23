import AppKit
import SwiftUI
import ToktokCore

/// 설정 창 "고급" 페이지: 검색 학습 데이터 초기화, 입력 기록, 로그 파일·데이터 폴더 열기, 개발 훅 상태.
struct AdvancedSettings: View {
    @Bindable var settings: SettingsStore
    /// 학습 기록에 있는 항목 수 (창을 열 때·앱이 활성화될 때·초기화 뒤에 다시 센다)
    @State private var learnedItemCount = 0

    private static let dataFolder = AppDataLocation.applicationSupport

    var body: some View {
        LabeledContent("검색 학습 데이터") {
            HStack(spacing: 10) {
                Text("\(learnedItemCount)개 항목")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("초기화…", role: .destructive, action: confirmReset)
                    .buttonStyle(.glass)
                    .disabled(Self.usageStore == nil || learnedItemCount == 0)
            }
        }
        .id(SettingsSection.advanced)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        Text("고른 결과를 위로 올리는 기록(31일 보관)과 입력별로 고정된 첫 결과입니다. 초기화하면 처음 설치했을 때의 순서로 돌아갑니다. 사용 통계는 그대로 둡니다.")
            .font(.footnote)
            .foregroundStyle(.secondary)

        // 입력 기록 (Alfred 의 "Store typed query history" / "Show latest query if within 5 minutes")
        Toggle("입력 기록 저장 (최근 \(QueryHistory.defaultLimit)개, 빈 검색창에서 ↑ 로 꺼내기)", isOn: $settings.storeQueryHistory)
        Toggle("5분 안에 다시 열면 마지막 입력 보이기 (전체 선택 상태)", isOn: $settings.restoreLastQuery)
            .disabled(!settings.storeQueryHistory)
        LabeledContent("입력 기록") {
            HStack(spacing: 10) {
                Text("\(settings.queryHistory.entries.count)개")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("지우기") { settings.queryHistory.clear() }
                    .buttonStyle(.glass)
                    .disabled(settings.queryHistory.isEmpty)
            }
        }
        Text("런처를 닫을 때 입력한 글자를 남깁니다. ↑ 는 오래된 쪽, ↓ 는 최근 쪽이고 맨 끝에서 ↓ 는 빈 검색창입니다.")
            .font(.footnote)
            .foregroundStyle(.secondary)

        LabeledContent("로그 파일") {
            HStack(spacing: 8) {
                pathText(DebugLog.url)
                Button("열기") { NSWorkspace.shared.open(DebugLog.url) }
                    .buttonStyle(.glass)
                    .disabled(!FileManager.default.fileExists(atPath: DebugLog.url.path))
                Button("Finder 에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([DebugLog.url]) }
                    .buttonStyle(.glass)
            }
        }
        LabeledContent("데이터 폴더") {
            HStack(spacing: 8) {
                pathText(Self.dataFolder)
                Button("Finder 에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([Self.dataFolder]) }
                    .buttonStyle(.glass)
            }
        }
        Text("데이터 폴더에는 학습 기록(usage.json), 사용 통계, 스니펫, 클립보드 기록, 설치한 워크플로가 있습니다.")
            .font(.footnote)
            .foregroundStyle(.secondary)

        LabeledContent("개발 훅") {
            let installed = DeveloperHooks.isEnabled
            Label(installed ? "켜짐" : "꺼짐", systemImage: installed ? "hammer.circle.fill" : "checkmark.shield.fill")
                .foregroundStyle(installed ? Color.orange : Color.green)
        }
        Text(hooksDescription)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    /// 훅 등록 여부는 AppDelegate 와 같은 판정(`DeveloperHooks.isEnabled`)으로 읽는다
    private var hooksDescription: String {
        if DeveloperHooks.isEnabled {
            return "com.jaewoolee.toktok.* 분산 알림으로 패널 열기·키 입력·창 스냅샷을 할 수 있습니다 (tools/toktokctl.swift, 출력은 임시 폴더만). Debug 빌드 전용이며 TOKTOK_DEV_HOOKS=0 으로 끕니다."
        }
        return DeveloperHooks.isDebugBuild
            ? "TOKTOK_DEV_HOOKS=0 이라 개발용 분산 알림 훅을 등록하지 않았습니다."
            : "Release 빌드라 개발용 분산 알림 훅이 없습니다."
    }

    private func pathText(_ url: URL) -> some View {
        Text((url.path as NSString).abbreviatingWithTildeInPath)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .foregroundStyle(.secondary)
            .help(url.path)
    }

    /// 런처가 쓰는 학습 기록 (앱 조립 지점이 하나만 만든다)
    private static var usageStore: UsageStore? {
        (NSApp.delegate as? AppDelegate)?.usageStore
    }

    private func refresh() {
        learnedItemCount = Self.usageStore?.ledger.entries.count ?? 0
    }

    private func confirmReset() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "검색 학습 데이터를 초기화할까요?"
        alert.informativeText = "자주 고른 결과의 순위와 입력별 고정 결과가 모두 지워집니다. 되돌릴 수 없습니다."
        let resetButton = alert.addButton(withTitle: "초기화")
        resetButton.hasDestructiveAction = true
        let cancelButton = alert.addButton(withTitle: "취소")
        cancelButton.keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Self.usageStore?.reset()
        refresh()
    }
}
