import AppKit
import SwiftUI
import ToktokCore

/// 설정 창 "기능 › 연동 기능" 섹션: 배터리, Music(재생 제어 키워드·핫키), 이메일·iMessage, 1Password, 사용자 정의 명령.
/// 키워드 칸은 쉼표로 여러 개 (FeatureSettingsView 와 같은 `KeywordField`).
struct IntegrationSettingsView: View {
    @Bindable var settings: IntegrationSettings
    var hotkeys: MusicHotkeyController = .shared
    var onePassword: OnePasswordStore = .shared

    @State private var onePasswordInstalled = false

    private var playerHotkeyWarnings: [String] {
        guard let combo = settings.musicPlayerHotkey else { return [] }
        return MusicHotkeyController.warnings(
            for: combo,
            workflowPlan: WorkflowHotkeyController.shared.plan,
            clipboardHotkey: ClipboardHistory.shared.settings.viewerHotkey,
            mediaEnabled: settings.musicHotkeysEnabled
        )
    }

    var body: some View {
        Section {
            IntegrationRow(
                title: "배터리",
                symbol: "battery.75percent",
                detail: "잔량·충전 상태·남은 시간과 최대 용량·사이클·온도. ↩ 시스템 설정의 배터리, ⌘L 크게 보기.",
                isOn: $settings.batteryEnabled
            ) {
                KeywordField(title: "키워드", text: $settings.batteryKeyword, placeholder: IntegrationSettings.Defaults.batteryKeyword)
            }
            .id(SettingsSection.integrations)

            IntegrationRow(
                title: "Music 미니 플레이어",
                symbol: "music.note",
                detail: "‘music ’ (뒤에 공백)을 치면 지금 곡과 재생 제어, 이어 글자를 치면 라이브러리의 곡·앨범·아티스트·재생목록을 찾아 ↩ 로 재생합니다. ‘music’ 만 치면 Music 앱이 맨 위에 그대로 있고 안내 줄 하나만 붙습니다. 처음 쓸 때 macOS 가 자동화 권한(톡톡 → 음악)을 묻습니다. 앨범·아티스트 재생은 “\(MusicScript.queuePlaylistName)” 재생목록을 만들어 씁니다 (같은 이름의 앨범은 아티스트가 달라도 함께 들어갑니다).",
                isOn: $settings.musicEnabled
            ) {
                KeywordField(title: "키워드", text: $settings.musicKeyword, placeholder: IntegrationSettings.Defaults.musicKeyword)
                Toggle("재생 제어 낱말을 보통 검색에서 명령 줄로 (play, pause, next, back, previous, random, volmax, volmid)", isOn: $settings.musicControlKeywordsEnabled)
                Toggle("전역 핫키: ⌃⌘↓ 재생·일시정지, ⌃⌘→ 다음 곡, ⌃⌘← 이전 곡", isOn: $settings.musicHotkeysEnabled)
                LabeledContent("미니 플레이어 핫키") {
                    HotkeyRecorderField(hotkey: $settings.musicPlayerHotkey, defaultHotkey: nil) { recording in
                        hotkeys.setRecording(recording)
                    }
                }
                ForEach(playerHotkeyWarnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                }
                ForEach(hotkeys.failures, id: \.self) { failure in
                    Label(failure, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                }
                if let ownership = InstanceOwnership.shared.statusText, settings.musicHotkeysEnabled || settings.musicPlayerHotkey != nil {
                    Text(ownership).font(.footnote).foregroundStyle(.secondary)
                }
                HStack {
                    Button("자동화 권한 설정 열기") {
                        if let url = URL(string: SystemMusicEnvironment.automationSettingsURL) { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(.glass)
                    Text("거부했다면 여기서 톡톡 아래의 ‘음악’ 을 켜세요. 볼륨 줄은 권한 없이도 됩니다.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            IntegrationRow(
                title: "이메일",
                symbol: "envelope",
                detail: "‘키워드 이름’ 으로 연락처의 메일 주소를 찾아(주소가 여럿이면 주소마다 한 줄) ↩ 로 새 메일을 씁니다. 주소를 그대로 쳐도 됩니다.",
                isOn: $settings.emailEnabled
            ) {
                KeywordField(title: "키워드", text: $settings.emailKeyword, placeholder: IntegrationSettings.Defaults.emailKeyword)
                Picker("메일 쓰는 곳", selection: $settings.emailComposer) {
                    ForEach(EmailCompose.Composer.allCases, id: \.self) { composer in
                        Text(composer.displayName).tag(composer)
                    }
                }
            }

            IntegrationRow(
                title: "iMessage",
                symbol: "bubble.left.and.bubble.right",
                detail: "‘키워드 이름’ 으로 연락처의 전화번호·메일 주소를 찾아 ↩ 로 메시지 앱 대화를 엽니다. 번호를 그대로 쳐도 됩니다.",
                isOn: $settings.iMessageEnabled
            ) {
                KeywordField(title: "키워드", text: $settings.iMessageKeyword, placeholder: IntegrationSettings.Defaults.iMessageKeyword)
            }

            IntegrationRow(
                title: "1Password",
                symbol: "lock.rectangle",
                detail: "1Password CLI(op)가 있고 로그인돼 있을 때 항목 제목·웹 주소로 찾습니다. 웹사이트 항목 ↩ 브라우저, ⌘↩ 1Password 앱. 목록만 읽고 비밀 값은 읽지 않습니다.",
                isOn: $settings.onePasswordEnabled
            ) {
                KeywordField(title: "키워드", text: $settings.onePasswordKeyword, placeholder: IntegrationSettings.Defaults.onePasswordKeyword)
                LabeledContent("op 경로") {
                    TextField("op 경로", text: $settings.onePasswordCLIPath, prompt: Text("비우면 자동 (/opt/homebrew/bin/op)"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 260)
                }
                if onePasswordInstalled {
                    Label("op 를 찾았습니다", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
                } else {
                    Label("op 가 없습니다: brew install 1password-cli 로 설치하고, 1Password 앱 설정 › 개발자 › CLI 연동을 켜세요", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            CustomCommandSettingsView(settings: settings)
        } header: {
            SettingsSectionHeader(section: .integrations)
        }
        .onAppear { onePasswordInstalled = onePassword.isInstalled }
        .onChange(of: settings.onePasswordCLIPath) { _, _ in onePasswordInstalled = onePassword.isInstalled }
    }
}

/// 기능 한 줄: 켜기 토글(이름·설명) 아래에 켜졌을 때만 옵션 (FeatureSettingsView 의 줄과 같은 모양)
private struct IntegrationRow<Options: View>: View {
    let title: String
    let symbol: String
    let detail: String
    @Binding var isOn: Bool
    @ViewBuilder let options: () -> Options

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $isOn) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: symbol)
                        .foregroundStyle(.tint)
                }
            }
            if isOn {
                VStack(alignment: .leading, spacing: 6) { options() }
                    .padding(.leading, 28)
            }
        }
    }
}
