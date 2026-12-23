import SwiftUI
import ToktokCore

/// 설정 창 "호출 단축키" 섹션의 호출 방식·호출 핫키 줄 (clipboard-snippets-ui-22): 더블 탭 / 키 조합 / 둘 다, 핫키 녹화 칸과 경고.
/// 섹션 머리와 더블 탭 칸은 `SettingsWindowController.triggerSection` 에 있고, 이 뷰는 그 안에 한 줄로 들어간다.
struct TriggerHotkeySettingsView: View {
    @Bindable var settings: SettingsStore
    var hotkeys: GlobalHotkeyController = ToktokHotkeys.launcher

    var body: some View {
        Picker("호출 방식", selection: $settings.triggerMode) {
            ForEach(TriggerMode.allCases, id: \.self) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        LabeledContent("호출 핫키") {
            // 녹화하는 동안은 톡톡의 전역 핫키를 모두 잠시 풀어 그 키가 런처 대신 녹화 칸으로 오게 한다
            HotkeyRecorderField(hotkey: $settings.triggerHotkey, defaultHotkey: SettingsStore.defaultTriggerHotkey) { recording in
                hotkeys.setRecording(recording)
            }
        }
        .disabled(!settings.triggerMode.usesHotkey)
        ForEach(warnings, id: \.self) { warning in
            Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
        }
        Text(Self.helpText(mode: settings.triggerMode, modifier: settings.triggerModifier, hotkey: settings.triggerHotkey))
            .font(.footnote)
            .foregroundStyle(.secondary)
        // 같은 번들 ID 의 톡톡이 먼저 떠 있으면 더블 탭·호출 핫키 모두 그쪽이 맡는다 (InstanceOwnership, 리뷰 G 24)
        if let ownership = Self.ownershipNotice(InstanceOwnership.shared.statusText) {
            Label(ownership, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// 전역 입력을 맡지 않은 인스턴스에서 이 섹션에 보일 줄: 이 인스턴스는 더블 탭으로도 호출 핫키로도 열리지 않는다
    static func ownershipNotice(_ statusText: String?) -> String? {
        statusText.map { "\($0). 그동안 이 인스턴스는 더블 탭으로도 호출 핫키로도 열리지 않습니다." }
    }

    /// 경고: 등록 실패(OS 거절), 워크플로·다른 톡톡 핫키·시스템 단축키와 겹침, '키 조합만' 인데 더블 탭으로 되돌아감. 호출 방식이 핫키를 쓸 때만.
    private var warnings: [String] {
        guard settings.triggerMode.usesHotkey else { return [] }
        var result: [String] = []
        if let combo = settings.triggerHotkey {
            if let failure = hotkeys.failureText { result.append(failure) }
            result += hotkeys.warnings(for: combo)
        }
        if let fallback = TriggerMode.doubleTapFallbackNotice(
            mode: settings.triggerMode, modifier: settings.triggerModifier, hotkey: settings.triggerHotkey, hotkeyStatus: hotkeys.status
        ) {
            result.append(fallback)
        }
        return result
    }

    /// 지금 호출 방식 설명 한 줄 (등록 실패로 더블 탭에 되돌아간 사실은 경고 줄이 따로 알린다)
    static func helpText(mode: TriggerMode, modifier: ModifierKey, hotkey: HotkeyCombo?) -> String {
        let tap = "\(modifier.symbol)\(modifier.symbol)"
        switch (mode, hotkey) {
        case (.doubleTap, _):
            return "\(tap) 더블 탭으로 엽니다. 키 조합(Alfred 기본 ⌥Space)으로 열려면 '키 조합' 이나 '둘 다' 를 고르세요."
        case (.hotkey, let hotkey?):
            return "\(hotkey.displayString()) 로 엽니다 (열린 채 다시 누르면 닫힘). 더블 탭으로는 열지 않습니다 — 핫키가 등록되지 않으면 아래 설정의 더블 탭으로 엽니다."
        case (.hotkey, nil):
            // 더블 탭으로 되돌아간 사실은 위 경고 줄(doubleTapFallbackNotice)이 말한다: 여기서는 할 일만
            return "위 칸에 핫키를 녹화하면 그 키 조합으로만 엽니다."
        case (.both, let hotkey?):
            return "\(tap) 더블 탭과 \(hotkey.displayString()) 둘 다로 엽니다."
        case (.both, nil):
            return "\(tap) 더블 탭으로 엽니다. 호출 핫키가 없어 키 조합으로는 열리지 않습니다 — 위 칸에 핫키를 녹화하세요."
        }
    }
}
