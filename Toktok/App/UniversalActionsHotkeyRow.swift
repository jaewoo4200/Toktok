import SwiftUI
import ToktokCore

/// 설정 창 '호출 단축키' 섹션의 "선택 항목 액션 핫키" 줄 (Universal Actions, alfred-8). 설정 창에 한 줄로 들어간다.
/// 누르면 Finder 에서 고른 파일(없으면 앞 앱의 선택 글자)의 액션 목록이 런처에 뜬다 (`ToktokHotkeys.universalActions`).
struct UniversalActionsHotkeyRow: View {
    @Bindable private var settings: UniversalActionsSettings
    private let hotkeys: GlobalHotkeyController

    init(settings: UniversalActionsSettings = .shared, hotkeys: GlobalHotkeyController = ToktokHotkeys.universalActions) {
        self.settings = settings
        self.hotkeys = hotkeys
    }

    var body: some View {
        LabeledContent("선택 항목 액션 핫키") {
            // 녹화하는 동안은 톡톡의 전역 핫키를 모두 잠시 푼다
            HotkeyRecorderField(hotkey: $settings.hotkey, defaultHotkey: UniversalActionsSettings.defaultHotkey) { recording in
                hotkeys.setRecording(recording)
            }
        }
        .help("Finder 에서 고른 파일, 또는 다른 앱에서 고른 글자의 액션 목록을 엽니다. Finder 는 처음 쓸 때 자동화 권한을 묻습니다")
        ForEach(warnings, id: \.self) { warning in
            Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
        }
    }

    private var warnings: [String] {
        guard let combo = settings.hotkey else { return [] }
        var result: [String] = []
        if let failure = hotkeys.failureText { result.append(failure) }
        result += hotkeys.warnings(for: combo)
        return result
    }
}
