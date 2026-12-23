import AppKit
import SwiftUI
import ToktokCore

/// 시작 안내 창 (Alfred 의 "Request Permissions…" 에 해당): 권한 네 가지의 상태와 바로 가기, 호출 키, 로그인 시 실행, Alfred 에서 넘어올 때 할 일.
/// 메뉴 막대 > "시작 안내…" 로 언제든 연다. Release 설치본은 그 위치에서 처음 실행할 때 한 번 저절로 연다.
@MainActor
final class OnboardingWindowController {
    static let shared = OnboardingWindowController()

    /// 저절로 연 적이 있는 설치 위치. 다른 위치에 새로 설치하면(예: /Applications) 그곳에서 처음 실행할 때 다시 연다.
    private static let shownPathKey = "onboarding.shownBundlePath"

    private var window: NSWindow?

    func show() {
        let window = self.window ?? makeWindow()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        PermissionMonitor.shared.refresh()
    }

    /// 설치 후 첫 실행이면 연다. 개발용 Debug 빌드(워크트리마다 경로가 다르다)와 앱 테스트 host 는 저절로 열지 않는다.
    func showOnFirstLaunch() {
        #if !DEBUG
        let path = Bundle.main.bundlePath
        guard !ClipboardHistory.isHostingTests,
              UserDefaults.standard.string(forKey: Self.shownPathKey) != path else { return }
        UserDefaults.standard.set(path, forKey: Self.shownPathKey)
        DebugLog.log("onboarding: first launch at \(path)")
        Task { @MainActor in
            // 메뉴 막대 아이콘과 손쉬운 사용 시스템 대화상자가 먼저 자리 잡게 잠깐 기다린다
            try? await Task.sleep(for: .milliseconds(800))
            show()
        }
        #endif
    }

    /// 개발용: 열려 있는 창을 PNG 로 저장하고 닫는다
    func writeSnapshotAndClose(to url: URL) -> Bool {
        guard let window, window.isVisible else { return false }
        let ok = WindowSnapshot.write(window, to: url)
        window.orderOut(nil)
        return ok
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 820),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "톡톡 시작 안내"
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        let view = OnboardingView(
            settings: .shared,
            permissions: .shared,
            workflows: .shared,
            clipboard: ClipboardHistory.shared.settings,
            close: { [weak window] in window?.performClose(nil) }
        )
        let hostingView = NSHostingView(rootView: view)
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.center()
        self.window = window
        return window
    }
}

struct OnboardingView: View {
    @Bindable var settings: SettingsStore
    var permissions: PermissionMonitor
    var workflows: WorkflowStore
    @Bindable var clipboard: ClipboardSettings
    let close: () -> Void

    @State private var isAlfredRunning = AlfredPresence.isRunning

    var body: some View {
        Form {
            Section {
                header
            }

            Section {
                PermissionChecklist(monitor: permissions, contactsEnabled: settings.contactsEnabled)
            } header: {
                Text("권한")
            } footer: {
                Text("허용하지 않은 권한은 그 기능만 빠지고 나머지는 그대로 동작합니다. 시스템 설정에서 바꾸고 이 창으로 돌아오면 상태가 바로 바뀝니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("호출") {
                Picker("더블 탭 수정키", selection: $settings.triggerModifier) {
                    ForEach(ModifierKey.allCases, id: \.self) { key in
                        Text(key.symbol).tag(key)
                    }
                }
                .pickerStyle(.segmented)
                alfredNotice
            }

            Section("Alfred 에서 넘어오면") {
                LabeledContent {
                    Button("설정에서 켜기") { SettingsWindowController.shared.show(section: .workflows) }
                        .buttonStyle(.glass)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Alfred 워크플로")
                            Text(workflowSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .foregroundStyle(.tint)
                    }
                }
                Toggle(isOn: $clipboard.isEnabled) {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("클립보드 기록")
                            Text(LocalizedStringKey(ClipboardSettings.onboardingHint(keyword: clipboard.keywords.first, hotkey: clipboard.viewerHotkey)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "clipboard")
                            .foregroundStyle(.tint)
                    }
                }
                Toggle(isOn: launchAtLoginBinding) {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("로그인 시 실행")
                            Text("Alfred 는 Alfred 설정이나 시스템 설정 > 일반 > 로그인 항목에서 뺍니다")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "power")
                            .foregroundStyle(.tint)
                    }
                }
            }

            Section {
                HStack(spacing: 8) {
                    Button("설정 열기…") { SettingsWindowController.shared.show() }
                    Button("로그 보기") { Self.revealLog() }
                    Spacer()
                    Button("닫기", action: close)
                        .keyboardShortcut(.defaultAction)
                }
                .buttonStyle(.glass)
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAlfredRunning = AlfredPresence.isRunning
            LaunchAtLogin.syncFromSystem(settings)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("톡톡 시작 안내")
                    .font(.title2.weight(.semibold))
                Text(TriggerMode.openingSentence(
                    mode: ToktokHotkeys.effectiveTriggerMode(settings: settings),
                    modifier: settings.triggerModifier,
                    hotkey: settings.triggerHotkey
                ) + " 아래 항목이 모두 초록색이면 준비 끝.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Self.installDescription)
                    .font(.caption)
                    .foregroundStyle(Self.isInstalled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var alfredNotice: some View {
        if isAlfredRunning && settings.triggerModifier == .command {
            Label("Alfred 가 실행 중입니다. Alfred 의 호출 키도 ⌘ 더블 탭이면 둘이 같이 열립니다 — Alfred 설정 > General > Alfred Hotkey 를 다른 키로 바꾸거나 Alfred 를 종료하세요.", systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else if isAlfredRunning {
            Text("Alfred 가 실행 중입니다. Alfred 대신 쓰려면 ⌘ 로 바꾸고 Alfred 의 호출 키를 비우세요 (Alfred 는 지우지 않아도 됩니다).")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("눌림 간격·뗌 유예는 설정 > 호출 단축키 에서 바꿉니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var workflowSummary: String {
        let found = workflows.workflows.count
        guard found > 0 else { return "찾은 워크플로 없음 · 설정에서 Alfred 폴더를 지정하거나 .alfredworkflow 를 설치" }
        return "\(found)개 발견 · \(workflows.enabledWorkflows.count)개 켬 (새로 찾은 워크플로는 꺼져 있습니다)"
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { settings.launchAtLogin },
            set: { LaunchAtLogin.setEnabled($0, settings: settings) }
        )
    }

    private static var isInstalled: Bool {
        Bundle.main.bundlePath.hasPrefix("/Applications/")
    }

    private static var installDescription: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let path = (Bundle.main.bundlePath as NSString).abbreviatingWithTildeInPath
        return isInstalled
            ? "버전 \(version) (\(build)) · \(path)"
            : "버전 \(version) (\(build)) · 개발 빌드 \(path) — 매일 쓰려면 tools/install.sh 로 /Applications 에 설치"
    }

    private static func revealLog() {
        let log = DebugLog.url
        NSWorkspace.shared.activateFileViewerSelecting([log])
    }
}

/// 실행 중인 Alfred 를 이름으로 찾는다 (이름만 본다. 번들 안은 읽지 않는다).
enum AlfredPresence {
    static var isRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            app.bundleURL?.lastPathComponent.hasPrefix("Alfred") == true && app.localizedName?.hasPrefix("Alfred") == true
                && app.bundleURL?.lastPathComponent.contains("Preferences") == false
        }
    }
}
