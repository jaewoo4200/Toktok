import SwiftUI
import ToktokCore

/// 설정 창 스니펫 섹션의 "스니펫 뷰어 핫키" 줄 (백로그 clipboard-snippets-ui-10). `SnippetSettingsView` 가 이 뷰를 한 줄로 넣는다.
/// 공용 계약: 이름과 인자 없는 init 은 그대로 둔다. 핫키를 누르면 런처가 스니펫 키워드(기본 `snip `)로 열린다 (`ToktokHotkeys.snippetViewer`).
/// 스니펫 기능이 꺼져 있으면 핫키를 등록하지 않으므로(`ToktokHotkeys.snippetViewerHotkey`) 녹화 칸을 끄고 그 이유를 한 줄로 보인다.
struct SnippetViewerHotkeyRow: View {
    @Bindable private var settings: SnippetViewerHotkeySettings
    /// 스니펫 기능 켜짐 여부만 읽는다
    private let features: FeatureSettings
    private let hotkeys: GlobalHotkeyController

    static let snippetsDisabledNotice = "스니펫 기능이 꺼져 있어 핫키가 동작하지 않습니다 (기능 페이지에서 켭니다)"

    /// 인자를 비우면 앱의 공용 값 (기본값을 init 안에서 채워 main actor 밖 기본 인자 식이 되지 않게)
    init(
        settings: SnippetViewerHotkeySettings? = nil,
        features: FeatureSettings? = nil,
        hotkeys: GlobalHotkeyController? = nil
    ) {
        self.settings = settings ?? .shared
        self.features = features ?? .shared
        self.hotkeys = hotkeys ?? ToktokHotkeys.snippetViewer
    }

    var body: some View {
        LabeledContent("스니펫 뷰어 핫키") {
            // 녹화하는 동안은 톡톡의 전역 핫키를 모두 잠시 푼다
            HotkeyRecorderField(hotkey: $settings.hotkey, defaultHotkey: nil) { recording in
                hotkeys.setRecording(recording)
            }
        }
        .help("누르면 런처가 스니펫 목록(snip)으로 열립니다. 열린 채 다시 누르면 닫힙니다")
        .disabled(!features.snippetsEnabled)
        ForEach(Self.messages(snippetsEnabled: features.snippetsEnabled, hotkey: settings.hotkey, hotkeys: hotkeys), id: \.self) { message in
            Label(message, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
        }
    }

    /// 줄 아래 경고: 스니펫 기능이 꺼져 있으면 그 사실 하나만 (등록하지 않으니 겹침·실패는 의미 없다), 아니면 등록 실패와 겹침
    static func messages(snippetsEnabled: Bool, hotkey: HotkeyCombo?, hotkeys: GlobalHotkeyController) -> [String] {
        guard snippetsEnabled else { return [snippetsDisabledNotice] }
        guard let combo = hotkey else { return [] }
        var result: [String] = []
        if let failure = hotkeys.failureText { result.append(failure) }
        result += hotkeys.warnings(for: combo)
        return result
    }
}
