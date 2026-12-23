import AppKit
import SwiftUI
import ToktokCore

/// "검색 › 연락처" 섹션 안의 추가 옵션 (SPEC F-07 확장, Alfred Contacts 설정 대응):
/// 결과 줄의 ↩, 카드의 이메일·주소 ↩ 와 지도, 이름 표시(성 먼저·호칭·직함), 연락처를 열 앱, Contact Action 워크플로.
struct ContactOptionsSettingsView: View {
    @Bindable var settings: IntegrationSettings
    @State private var openerWarning: String?

    var body: some View {
        Picker("카드에서 전화번호에 ↩", selection: $settings.contactPhoneFieldAction) {
            ForEach(ContactFieldPreferences.choices(for: .phone), id: \.self) { Text($0.title).tag($0) }
        }
        Picker("결과 줄에서 ↩", selection: $settings.contactResultAction) {
            ForEach(ContactResultAction.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Picker("카드에서 이메일에 ↩", selection: $settings.contactEmailAction) {
            ForEach(ContactFieldPreferences.choices(for: .email), id: \.self) { Text($0.title).tag($0) }
        }
        Picker("카드에서 주소에 ↩", selection: $settings.contactAddressAction) {
            ForEach(ContactFieldPreferences.choices(for: .address), id: \.self) { Text($0.title).tag($0) }
        }
        Picker("주소를 열 지도", selection: $settings.mapsProvider) {
            ForEach(MapsProvider.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        Toggle("결과에 직함 보이기 (직함 · 소속)", isOn: $settings.contactShowsJobTitle)
        Toggle("한글이 아닌 이름도 성을 먼저 (Hong Gildong)", isOn: $settings.contactFamilyNameFirst)
        Toggle("호칭 붙이기 (Dr. 등)", isOn: $settings.contactShowsNamePrefix)
        LabeledContent("연락처를 열 앱") {
            HStack(spacing: 8) {
                Text(openerName)
                    .foregroundStyle(.secondary)
                Button("앱 고르기…") { chooseOpener() }
                    .buttonStyle(.glass)
                if !settings.contactOpenerBundleID.isEmpty {
                    Button("기본값") { settings.contactOpenerBundleID = "" }
                }
            }
        }
        if let openerWarning {
            Label(openerWarning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
        }
        Text(workflowNote)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private var openerName: String {
        let bundleID = settings.contactOpenerBundleID
        guard !bundleID.isEmpty else { return "연락처 (기본)" }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return "\(bundleID) (설치 안 됨)" }
        return FileManager.default.displayName(atPath: url.path)
    }

    private var workflowNote: String {
        let count = ContactWorkflowMenuAction.enabledTriggers(in: .shared).count
        let workflows = count == 0 ? "켜진 워크플로에 Contact Action 트리거가 없습니다" : "켜진 Contact Action 트리거 \(count)개"
        return "‘email 이름’·‘im 이름’ 키워드는 기능 › 연동 기능에서 바꿉니다. 결과의 → 액션 목록 › 워크플로로 보내기: \(workflows)."
    }

    /// `addressbook:` 을 처리할 앱 (BusyContacts 등)을 고른다
    private func chooseOpener() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "고르기"
        guard panel.runModal() == .OK, let url = panel.url, let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        // addressbook: 주소를 처리한다고 등록한 앱만 받는다 (아니면 열기가 조용히 실패한다)
        guard WorkspaceURLOpener.canOpen(ShowInContactsAction.sampleURL, withBundleID: bundleID) else {
            openerWarning = "\(FileManager.default.displayName(atPath: url.path)) 은(는) 연락처 주소(addressbook:)를 열지 않습니다"
            return
        }
        openerWarning = nil
        settings.contactOpenerBundleID = bundleID
    }
}
