import AppKit
import Observation
import ServiceManagement

/// 메뉴 막대 아이콘과 메뉴: 톡톡 열기, 다른 인스턴스가 전역 입력을 맡고 있다는 안내(그럴 때만), 설정…, 사용 통계…, Caffeinate 상태/토글(F-08), 시작 안내…(꺼진 권한 수), 손쉬운 사용 권한 안내(미허용 시), 로그인 시 실행, 종료.
/// Caffeinate 가 켜져 있으면 아이콘이 커피잔으로 바뀐다. 설정 "메뉴 막대 아이콘"(`SettingsStore.showsMenuBarIcon`)을 끄면 아이콘을 숨긴다 (Observation 으로 따라간다).
@MainActor
final class StatusBarController {
    private let launcher: LauncherController
    private let settings: SettingsStore
    private let caffeinate: CaffeinateController

    private let statusItem: NSStatusItem
    /// 메뉴 항목의 target 과 NSMenuDelegate 역할 (NSMenuItem.target 은 약한 참조라 여기서 붙잡아 둔다)
    private let menuBridge: StatusMenuBridge
    private let openItem: NSMenuItem
    private let caffeinateItem: NSMenuItem
    private let accessibilityItem: NSMenuItem
    private let onboardingItem: NSMenuItem
    private let launchAtLoginItem: NSMenuItem
    /// 누를 수 없는 안내 한 줄: 다른 톡톡 인스턴스가 전역 입력을 맡고 있을 때만 보인다
    private let instanceItem: NSMenuItem

    init(launcher: LauncherController, settings: SettingsStore, caffeinate: CaffeinateController = .shared) {
        self.launcher = launcher
        self.settings = settings
        self.caffeinate = caffeinate

        let bridge = StatusMenuBridge()
        menuBridge = bridge
        openItem = bridge.makeItem(.openLauncher, title: "톡톡 열기")
        caffeinateItem = bridge.makeItem(.toggleCaffeinate, title: "잠자기 방지 켜기")
        accessibilityItem = bridge.makeItem(.openAccessibilitySettings, title: "손쉬운 사용 권한이 필요합니다 — 시스템 설정 열기…")
        onboardingItem = bridge.makeItem(.openOnboarding, title: "시작 안내…")
        launchAtLoginItem = bridge.makeItem(.toggleLaunchAtLogin, title: "로그인 시 실행")
        instanceItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        instanceItem.isEnabled = false

        let menu = NSMenu()
        menu.delegate = bridge
        menu.items = [
            openItem,
            instanceItem,
            bridge.makeItem(.openSettings, title: "설정…", keyEquivalent: ","),
            bridge.makeItem(.openStatistics, title: "사용 통계…"),
            .separator(),
            caffeinateItem,
            .separator(),
            onboardingItem,
            accessibilityItem,
            bridge.makeItem(.requestFolderAccess, title: "파일 검색 권한 요청… (데스크탑·문서·다운로드)"),
            launchAtLoginItem,
            .separator(),
            bridge.makeItem(.quit, title: "톡톡 종료", keyEquivalent: "q"),
        ]

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = menu
        if let button = statusItem.button {
            button.image = Self.makeStatusImage()
            button.toolTip = "톡톡"
        }

        bridge.controller = self
        refreshMenu()
        observeCaffeinate()
        observeMenuBarIconVisibility()
    }

    /// 설정의 메뉴 막대 아이콘 보이기/숨기기를 따라간다. onChange 는 한 번만 불리므로 매번 다시 등록한다.
    private func observeMenuBarIconVisibility() {
        withObservationTracking {
            _ = settings.showsMenuBarIcon
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeMenuBarIconVisibility()
            }
        }
        statusItem.isVisible = settings.showsMenuBarIcon
    }

    /// 메뉴가 열릴 때마다 호출: 트리거 기호, Caffeinate 상태, 권한 안내 표시 여부, 로그인 시 실행 체크 상태를 갱신한다.
    fileprivate func refreshMenu() {
        // 실제로 열리는 키 (키 조합만인데 핫키가 없거나 등록되지 않았으면 더블 탭)
        let openMode = ToktokHotkeys.effectiveTriggerMode(settings: settings)
        openItem.title = "톡톡 열기  " + TriggerMode.shortcutText(mode: openMode, modifier: settings.triggerModifier, hotkey: settings.triggerHotkey)
        caffeinateItem.title = caffeinate.isActive ? "잠자기 방지 끄기  (\(caffeinate.statusText))" : "잠자기 방지 켜기 (무기한)"
        caffeinateItem.state = caffeinate.isActive ? .on : .off
        let ownershipStatus = InstanceOwnership.shared.statusText
        instanceItem.title = ownershipStatus ?? ""
        instanceItem.isHidden = ownershipStatus == nil
        accessibilityItem.isHidden = AccessibilityPermission.isTrusted
        // 권한 상태는 마지막으로 읽은 값으로 보이고 새로 읽어 둔다 (파일을 읽어 보는 확인이 있어 메뉴를 막지 않는다)
        let permissions = PermissionMonitor.shared
        let missing = permissions.snapshot.missingRequiredCount(contactsEnabled: settings.contactsEnabled)
        onboardingItem.title = missing == 0 ? "시작 안내…" : "시작 안내… (꺼진 권한 \(missing)개)"
        permissions.refresh()
        LaunchAtLogin.syncFromSystem(settings)
        launchAtLoginItem.state = settings.launchAtLogin ? .on : .off
    }

    /// Caffeinate 상태가 바뀌면 아이콘을 바꾼다. onChange 는 한 번만 불리므로 매번 다시 등록한다.
    private func observeCaffeinate() {
        withObservationTracking {
            _ = caffeinate.isActive
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateStatusImage()
                self.observeCaffeinate()
            }
        }
        updateStatusImage()
    }

    private func updateStatusImage() {
        guard let button = statusItem.button else { return }
        let active = caffeinate.isActive
        button.image = Self.makeStatusImage(caffeinated: active)
        button.toolTip = active ? "톡톡 — 잠자기 방지 켜짐" : "톡톡"
    }

    fileprivate func perform(_ command: StatusMenuCommand) {
        switch command {
        case .openLauncher:
            launcher.show(source: .menu)
        case .openSettings:
            SettingsWindowController.shared.show()
        case .openStatistics:
            UsageStatisticsWindowController.shared.show()
        case .toggleCaffeinate:
            do {
                try caffeinate.toggle()
            } catch {
                presentError(error)
            }
        case .openAccessibilitySettings:
            AccessibilityPermission.openSystemSettings()
        case .openOnboarding:
            OnboardingWindowController.shared.show()
        case .requestFolderAccess:
            FolderAccess.requestStandardFolders()
        case .toggleLaunchAtLogin:
            LaunchAtLogin.setEnabled(!settings.launchAtLogin, settings: settings)
        case .quit:
            NSApp.terminate(nil)
        }
    }

    private static func makeStatusImage(caffeinated: Bool = false) -> NSImage? {
        let name = caffeinated ? "cup.and.saucer.fill" : "hand.tap"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "톡톡")
            ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: "톡톡")
        image?.isTemplate = true
        return image
    }

    private func presentError(_ error: any Error) {
        Task { @MainActor in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "잠자기 방지를 바꾸지 못했습니다"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "확인")
            NSApp.activate()
            alert.runModal()
        }
    }
}

/// 로그인 시 실행 (N-06). SMAppService 를 기준으로 하고 결과를 `SettingsStore.launchAtLogin` 에 기록한다.
/// 메뉴 막대와 설정 창이 같이 쓴다.
@MainActor
enum LaunchAtLogin {
    /// 켜기/끄기. 성공하면 설정에 기록하고, 실패하면 설정은 그대로 두고 오류 경고창을 띄운다.
    static func setEnabled(_ enabled: Bool, settings: SettingsStore) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled {
                    try service.register()
                }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            settings.launchAtLogin = enabled
        } catch {
            presentFailure(error, enabling: enabled)
        }
    }

    /// 사용자가 시스템 설정 > 로그인 항목에서 직접 바꾼 경우를 반영한다. 승인 대기 중이면 설정값을 유지한다.
    static func syncFromSystem(_ settings: SettingsStore) {
        let actual: Bool
        switch SMAppService.mainApp.status {
        case .enabled:
            actual = true
        case .notRegistered, .notFound:
            actual = false
        case .requiresApproval:
            return
        @unknown default:
            return
        }
        if settings.launchAtLogin != actual {
            settings.launchAtLogin = actual
        }
    }

    /// 메뉴 추적이나 SwiftUI 바인딩 갱신 도중에 모달을 돌리지 않도록 다음 런루프에서 띄운다.
    private static func presentFailure(_ error: any Error, enabling: Bool) {
        Task { @MainActor in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = enabling ? "로그인 시 실행을 켜지 못했습니다" : "로그인 시 실행을 끄지 못했습니다"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "확인")
            NSApp.activate()
            alert.runModal()
        }
    }
}

/// 메뉴 막대 아이콘을 처음 숨길 때 한 번만 보이는 안내 (아이콘 없이 설정 창에 닿는 길). 설정 창 모양 섹션의 토글이 쓴다.
/// 판단은 값만 보고(`shouldPresent`), 띄우기는 토글 쪽 SwiftUI 경고창이 한다 (테스트는 판단과 기록만 본다).
@MainActor
enum MenuBarIconNotice {
    static let title = "메뉴 막대 아이콘을 숨겼습니다"
    static let message = "설정 창은 런처에서 settings(또는 설정)를 치거나, 런처가 열린 채 ⌘, 를 눌러 엽니다. Finder 나 Spotlight 에서 톡톡을 다시 열어도 설정 창이 열립니다."

    /// 아이콘을 숨기는데 아직 안내를 보인 적이 없을 때만
    nonisolated static func shouldPresent(showsIcon: Bool, alreadyShown: Bool) -> Bool {
        !showsIcon && !alreadyShown
    }

    /// 토글 값을 설정에 넣고, 안내를 띄워야 하면 보였다고 기록하고 true
    static func apply(showsIcon: Bool, to settings: SettingsStore) -> Bool {
        settings.showsMenuBarIcon = showsIcon
        guard shouldPresent(showsIcon: showsIcon, alreadyShown: settings.menuBarIconNoticeShown) else { return false }
        settings.menuBarIconNoticeShown = true
        return true
    }
}

private enum StatusMenuCommand: Int {
    case openLauncher
    case openSettings
    case openStatistics
    case toggleCaffeinate
    case openAccessibilitySettings
    case openOnboarding
    case toggleLaunchAtLogin
    case requestFolderAccess
    case quit
}

/// NSMenuItem 의 target/action 과 NSMenuDelegate 는 NSObject 가 필요하므로 작은 다리 객체에 맡긴다.
@MainActor
private final class StatusMenuBridge: NSObject, NSMenuDelegate {
    weak var controller: StatusBarController?

    func makeItem(_ command: StatusMenuCommand, title: String, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(performCommand(_:)), keyEquivalent: keyEquivalent)
        item.target = self
        item.tag = command.rawValue
        return item
    }

    @objc private func performCommand(_ sender: NSMenuItem) {
        guard let command = StatusMenuCommand(rawValue: sender.tag) else { return }
        controller?.perform(command)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        controller?.refreshMenu()
    }
}
