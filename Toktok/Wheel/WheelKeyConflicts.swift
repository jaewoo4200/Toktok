import AppKit
import SwiftUI
import ToktokCore

/// 드래그 휠 키와 다른 키 쓰임의 겹침 (WHEEL-6 / leftovers-3, tangerine-2).
/// - 런처 호출 더블 탭 키가 휠 키 가운데 하나면, 파일을 끄는 중의 두 번 탭(휠 열고 닫기)이 런처까지 열어 키 창을 가져갔다:
///   드래그 중에는 그 더블 탭을 열지 않는다 (`ModifierTapMonitor.isSuppressed` ← `DragWheelController.suppressesLauncherTap`).
/// - 설정 창의 호출 단축키·드래그 휠 섹션 양쪽에 겹침을 알린다 (⇧ 는 검색창의 Quick Look 탭과도 겹친다).
enum WheelKeyConflicts {
    /// 런처 더블 탭을 지금 막아야 하는지: 파일을 끄는 중이고 런처 키가 휠 키 가운데 하나다
    static func suppressesLauncherTap(isDragging: Bool, launcherKey: ModifierKey, wheelKeys: Set<ModifierKey>) -> Bool {
        isDragging && wheelKeys.contains(launcherKey)
    }

    /// 호출 단축키 섹션의 경고들 (더블 탭을 쓰지 않는 호출 방식이면 없다)
    static func launcherWarnings(launcherKey: ModifierKey, mode: TriggerMode, wheelEnabled: Bool, wheelKeys: Set<ModifierKey>) -> [String] {
        guard mode.usesDoubleTap else { return [] }
        var warnings: [String] = []
        if wheelEnabled, wheelKeys.contains(launcherKey) {
            warnings.append("\(launcherKey.symbol) 는 드래그 휠 키이기도 합니다. 파일을 끄는 중에는 더블 탭으로 런처를 열지 않습니다.")
        }
        if launcherKey == .shift {
            warnings.append("⇧ 는 검색창에서 Quick Look 을 여는 탭과 겹칩니다.")
        }
        return warnings
    }

    /// 드래그 휠 섹션의 경고 (런처 호출 키와 같은 휠 키가 있을 때)
    static func wheelWarning(launcherKey: ModifierKey, mode: TriggerMode, wheelEnabled: Bool, wheelKeys: Set<ModifierKey>) -> String? {
        guard mode.usesDoubleTap, wheelEnabled, wheelKeys.contains(launcherKey) else { return nil }
        return "런처 호출 키(\(launcherKey.symbol) 더블 탭)와 같은 키가 휠에 있습니다. 파일을 끄는 중에는 휠이 먼저이고 런처는 열리지 않습니다."
    }
}

/// Tangerine 과의 공존 안내 (tangerine-11). 번들 ID 로 설치·실행 여부만 본다 (앱 번들 안은 읽지 않는다).
/// Tangerine 도 파일을 끄는 중 ⇧·⌘·⌃ 탭으로 휠을 띄우므로, 둘이 같이 돌고 키가 겹치면 휠 두 개가 함께 뜬다.
enum TangerinePresence {
    static let bundleIdentifier = "com.th.Tangerine"
    /// Tangerine 이 휠에 쓰는 기본 키
    static let defaultKeys: Set<ModifierKey> = [.shift, .command, .control]

    struct Status: Equatable {
        var isInstalled: Bool
        var isRunning: Bool
    }

    /// 지금 상태. 기본 조회는 실행 중인 앱 목록과 LaunchServices 만 본다 (테스트는 번들 ID 를 받는 가짜 조회를 넘긴다).
    @MainActor
    static func current(
        isRunning: (String) -> Bool = { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty },
        isInstalled: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    ) -> Status {
        let running = isRunning(bundleIdentifier)
        let installed = running || isInstalled(bundleIdentifier)
        return Status(isInstalled: installed, isRunning: running)
    }

    /// 드래그 휠 섹션의 안내. 휠이 꺼져 있거나 Tangerine 이 없거나 키가 겹치지 않으면 nil.
    static func notice(_ status: Status, wheelEnabled: Bool, wheelKeys: Set<ModifierKey>) -> String? {
        let shared = defaultKeys.intersection(wheelKeys)
        guard wheelEnabled, status.isInstalled, !shared.isEmpty else { return nil }
        let keys = ModifierKey.allCases.filter(shared.contains).map(\.symbol).joined(separator: "·")
        if status.isRunning {
            return "Tangerine 이 실행 중입니다. 같은 키(\(keys))를 쓰면 파일을 끄는 중 두 휠이 함께 뜹니다. Tangerine 을 끄거나 한쪽 키를 바꾸세요."
        }
        return "Tangerine 이 설치되어 있습니다. 함께 실행하면 같은 키(\(keys))로 두 휠이 함께 뜹니다. 둘 중 하나는 로그인 시 실행을 꺼 두세요."
    }
}

/// 설정 창 호출 단축키 섹션에 붙는 겹침 경고 줄들 (SettingsWindowController 가 한 줄로 넣는다)
struct LauncherKeyConflictNotes: View {
    @Bindable var settings: SettingsStore
    @Bindable var wheel: DragWheelSettings

    var body: some View {
        ForEach(warnings, id: \.self) { warning in
            Label(warning, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
        }
    }

    private var warnings: [String] {
        WheelKeyConflicts.launcherWarnings(
            launcherKey: settings.triggerModifier, mode: settings.triggerMode, wheelEnabled: wheel.isEnabled, wheelKeys: wheel.wheelModifiers
        )
    }
}
