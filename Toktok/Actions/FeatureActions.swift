import AppKit
import ToktokCore

/// Alfred 기본 기능(계산기, 시스템 명령, 사전, 북마크, 스니펫, 터미널, 큰 글자)의 액션 등록.
/// `ActionRegistry.makeDefault()` 가 한 줄로 부른다. 각 항목의 ↩ 는 payload["defaultAction"] 으로 정해지고,
/// ⌘↩/⌥↩ 는 기존 파일·연락처 액션 뒤에 등록되므로 그 항목들을 처리할 수 없는 경우(경로·전화번호 없음)에만 여기 것이 실행된다.
@MainActor
enum FeatureActions {
    static func register(in registry: ActionRegistry) {
        // 안내 줄 (사용법, 권한 안내)
        registry.register(HintAction())
        // 계산기 (F-12)
        registry.register(CopyCalculationAction())
        registry.register(CopyFormattedCalculationAction(), trigger: .option_)
        registry.register(CopyEquationAction(), trigger: .command_)
        // 시스템 명령 (F-11)
        registry.register(SystemCommandAction())
        registry.register(QuitAppAction())
        registry.register(ForceQuitAppAction(), trigger: .command_)
        registry.register(HideAppAction())
        registry.register(HideOtherAppsAction(), trigger: .option_)
        registry.register(EjectVolumeAction())
        registry.register(SetVolumeAction())
        // 사전
        registry.register(OpenDictionaryAction(), trigger: .command_)
        registry.register(CopyWordAction())
        registry.register(PasteWordAction())
        registry.register(CopyDefinitionAction(), trigger: .option_)
        // 북마크 (⌥↩ URL 복사는 웹 검색의 CopyURLAction 이 payload["url"] 로 처리한다)
        registry.register(OpenBookmarkAction())
        // 스니펫
        registry.register(PasteSnippetAction())
        registry.register(CopySnippetAction(), trigger: .option_)
        // 터미널
        registry.register(RunInTerminalAction())
        registry.register(CopyTerminalCommandAction(), trigger: .option_)
        // 주소 열기·URL 기록 (F-09)
        URLActions.register(in: registry)
        // 큰 글자 (모든 항목의 액션 목록 끝, ⌘L)
        registry.register(LargeTypeAction())
    }
}
