import AppKit
import ToktokCore

/// 클립보드 기록 항목(kind .clipboard)의 payload 키 (ClipboardProvider 가 채운다)
enum ClipboardPayload {
    /// ClipboardEntry.id
    static let entryID = "clipboardID"
    /// ClipboardContentKind.rawValue
    static let kind = "clipboardKind"
    /// 기록 항목이 아닌 안내 줄 (빈 기록)
    static let info = "clipboardInfo"

    static func entryID(of item: SearchItem) -> String? {
        item.kind == .clipboard ? item.payload[entryID] : nil
    }
}

extension ActionRegistry {
    /// 클립보드 액션 등록 (F-13): ↩ 붙여넣기, ⌘↩ 복사만, ⌥↩ 서식 없이 붙여넣기, 삭제, 전체 삭제, (빈 기록) 설정 열기
    /// `snippetsEnabled`: ⌘S '스니펫으로 저장' 이 보일지 (기본은 기능 설정. 테스트는 고정 값)
    func registerClipboardActions(history: ClipboardHistory = .shared, snippetsEnabled: @escaping @MainActor () -> Bool = { FeatureSettings.shared.snippetsEnabled }) {
        register(ClipboardPasteAction(history: history), trigger: .plain)
        register(ClipboardCopyAction(history: history), trigger: .command_)
        register(ClipboardPastePlainAction(history: history), trigger: .option_)
        // ⌘S (LauncherPanel → LauncherCommand.saveAsSnippet) 와 액션 목록
        register(ClipboardSaveAsSnippetAction(history: history, isEnabled: snippetsEnabled))
        register(ClipboardDeleteAction(history: history))
        register(ClipboardClearAllAction(history: history))
        register(ClipboardOpenSettingsAction(), trigger: .plain)
        // 런처 `clear` 줄 (ClipboardClearProvider): 항목 payload 의 기본 액션으로 고른다
        register(ClipboardClearRangeAction(history: history))
    }
}

/// ↩ (클립보드): 보드에 넣고 직전 앱에 붙여넣기. 손쉬운 사용 권한이 없으면 복사만 하고 안내한다.
/// 설정에서 자동 붙여넣기를 끄면(`ClipboardSettings.autoPaste`) ↩ 는 복사만 한다 (제목·기호도 따라 바뀐다. 붙여넣기는 ⌘↩ 로 옮겨 간다).
@MainActor
final class ClipboardPasteAction: ItemAction {
    static let actionID = "clipboardPaste"
    let id = ClipboardPasteAction.actionID
    var title: String { pastes ? "붙여넣기" : "클립보드에 복사" }
    var symbol: String { pastes ? "doc.on.clipboard" : "doc.on.doc" }
    let shortcutHint: String? = "↩"
    private let history: ClipboardHistory

    init(history: ClipboardHistory) {
        self.history = history
    }

    private var pastes: Bool { history.settings.autoPaste }

    func canHandle(_ item: SearchItem) -> Bool {
        ClipboardPayload.entryID(of: item) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let entryID = ClipboardPayload.entryID(of: item) else { throw ClipboardHistory.WriteError.missing }
        if pastes {
            try await history.paste(entryID: entryID, plainText: false)
        } else {
            try history.write(entryID: entryID)
        }
    }
}

/// ⌘↩ (클립보드): 보드에 넣기만 한다. 자동 붙여넣기를 끈 동안에는 거꾸로 붙여넣기 (↩ 가 복사만 하므로 붙여넣는 길을 남긴다).
@MainActor
final class ClipboardCopyAction: ItemAction {
    let id = "clipboardCopy"
    var title: String { pastes ? "붙여넣기" : "클립보드에 복사" }
    var symbol: String { pastes ? "doc.on.clipboard" : "doc.on.doc" }
    let shortcutHint: String? = "⌘↩"
    private let history: ClipboardHistory

    init(history: ClipboardHistory) {
        self.history = history
    }

    private var pastes: Bool { !history.settings.autoPaste }

    func canHandle(_ item: SearchItem) -> Bool {
        ClipboardPayload.entryID(of: item) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let entryID = ClipboardPayload.entryID(of: item) else { throw ClipboardHistory.WriteError.missing }
        if pastes {
            try await history.paste(entryID: entryID, plainText: false)
        } else {
            try history.write(entryID: entryID)
        }
    }
}

/// ⌥↩ (클립보드): 서식 없이 붙여넣기. 텍스트는 평문만, 파일은 경로를 줄 단위 텍스트로.
@MainActor
final class ClipboardPastePlainAction: ItemAction {
    let id = "clipboardPastePlain"
    let title = "서식 없이 붙여넣기"
    let symbol = "textformat"
    let shortcutHint: String? = "⌥↩"
    private let history: ClipboardHistory

    init(history: ClipboardHistory) {
        self.history = history
    }

    func canHandle(_ item: SearchItem) -> Bool {
        ClipboardPayload.entryID(of: item) != nil && item.payload[ClipboardPayload.kind] != ClipboardContentKind.image.rawValue
    }

    func perform(_ item: SearchItem) async throws {
        guard let entryID = ClipboardPayload.entryID(of: item) else { throw ClipboardHistory.WriteError.missing }
        try await history.paste(entryID: entryID, plainText: true)
    }
}

/// ⌘S (클립보드 텍스트): 그 내용으로 새 스니펫을 만들고 설정 창 스니펫 편집기에서 연다 (이름·키워드·모음을 거기서 정한다).
/// Alfred 의 클립보드 뷰어 ⌘S 대응. 이미지·파일 클립에는 없다.
@MainActor
final class ClipboardSaveAsSnippetAction: ItemAction {
    static let actionID = "clipboardSaveAsSnippet"
    let id = ClipboardSaveAsSnippetAction.actionID
    let title = "스니펫으로 저장…"
    let symbol = "text.badge.plus"
    let shortcutHint: String? = "⌘S"
    /// 새 스니펫 이름의 최대 글자 수 (넘으면 … 로 줄인다)
    static let nameLimit = 40

    private let history: ClipboardHistory
    private let snippetStore: @MainActor () -> SnippetStore
    private let openSnippetSettings: @MainActor () -> Void
    /// 스니펫 기능이 켜져 있는지 (꺼져 있으면 액션이 보이지 않는다 — '모든 스니펫' 줄·스니펫 뷰어 핫키와 같은 규칙, 리뷰 D 34)
    private let isEnabled: @MainActor () -> Bool

    /// 테스트는 임시 파일의 저장소와 창 열기 기록을 넘긴다 (기본값은 실행할 때 처음 읽는다)
    init(
        history: ClipboardHistory,
        snippetStore: @escaping @MainActor () -> SnippetStore = { .shared },
        openSnippetSettings: @escaping @MainActor () -> Void = { SettingsWindowController.shared.show(section: .snippets) },
        isEnabled: @escaping @MainActor () -> Bool = { FeatureSettings.shared.snippetsEnabled }
    ) {
        self.history = history
        self.snippetStore = snippetStore
        self.openSnippetSettings = openSnippetSettings
        self.isEnabled = isEnabled
    }

    func canHandle(_ item: SearchItem) -> Bool {
        isEnabled() && ClipboardPayload.entryID(of: item) != nil && item.payload[ClipboardPayload.kind] == ClipboardContentKind.text.rawValue
    }

    func perform(_ item: SearchItem) async throws {
        guard let entryID = ClipboardPayload.entryID(of: item) else { throw ClipboardHistory.WriteError.missing }
        guard let text = history.store?.text(for: entryID), !text.isEmpty else { throw ClipboardHistory.WriteError.unreadable }
        let store = snippetStore()
        // 스니펫(모음) 파일을 읽지 못해 저장이 멈춰 있으면 만들어도 남지 않는다: 성공처럼 보이지 않게 알린다 (리뷰 D 35)
        guard store.canSave else {
            throw ActionError.failed("스니펫 파일을 읽지 못해 저장이 멈춰 있어 스니펫을 만들 수 없습니다 (설정 > 스니펫 의 안내를 보세요)")
        }
        let snippet = store.add(keyword: "", name: Self.defaultName(for: text), text: text)
        store.requestedSelectionID = snippet.id
        openSnippetSettings()
    }

    /// 새 스니펫의 이름: 내용이 있는 첫 줄(앞뒤 공백 제거), 길면 `nameLimit` 글자에서 줄임
    static func defaultName(for text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? "새 스니펫"
        guard line.count > nameLimit else { return line }
        return String(line.prefix(nameLimit - 1)) + "…"
    }
}

/// 기록에서 이 항목 삭제
@MainActor
final class ClipboardDeleteAction: ItemAction {
    let id = "clipboardDelete"
    let title = "기록에서 삭제"
    let symbol = "trash"
    let shortcutHint: String? = nil
    private let history: ClipboardHistory

    init(history: ClipboardHistory) {
        self.history = history
    }

    func canHandle(_ item: SearchItem) -> Bool {
        ClipboardPayload.entryID(of: item) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let entryID = ClipboardPayload.entryID(of: item) else { throw ClipboardHistory.WriteError.missing }
        history.delete(entryID: entryID)
    }
}

/// 기록 전체 삭제 (확인 대화상자). 취소하면 아무것도 지우지 않는다.
@MainActor
final class ClipboardClearAllAction: ItemAction {
    let id = "clipboardClearAll"
    let title = "클립보드 기록 전체 삭제…"
    let symbol = "trash.slash"
    let shortcutHint: String? = nil
    private let history: ClipboardHistory

    init(history: ClipboardHistory) {
        self.history = history
    }

    func canHandle(_ item: SearchItem) -> Bool {
        ClipboardPayload.entryID(of: item) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard ClipboardClearConfirmation.confirmFromLauncher(history) else { throw CancellationError() }
        history.deleteAll()
    }
}

/// 빈 기록 안내 줄의 ↩: 설정 창 열기
@MainActor
final class ClipboardOpenSettingsAction: ItemAction {
    let id = "clipboardSettings"
    let title = "클립보드 설정 열기"
    let symbol = "gearshape"
    let shortcutHint: String? = "↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .clipboard && item.payload[ClipboardPayload.info] != nil
    }

    func perform(_ item: SearchItem) async throws {
        SettingsWindowController.shared.show(section: .clipboard)
    }
}

/// 전체 삭제 확인 대화상자 (런처 액션과 설정 창이 같이 쓴다)
@MainActor
enum ClipboardClearConfirmation {
    /// 런처에서 부를 때: 대화상자가 패널 뒤에 가리지 않게 먼저 닫고, 끝나면 원래 앱으로 돌려보낸다. 지우기로 했으면 true.
    static func confirmFromLauncher(_ history: ClipboardHistory) -> Bool {
        let previousApp = NSWorkspace.shared.frontmostApplication
        history.hideLauncher?()
        let confirmed = run(count: history.entries.count)
        if previousApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp?.activate()
        }
        return confirmed
    }

    static func run(count: Int) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "클립보드 기록을 모두 지울까요?"
        alert.informativeText = "기록 \(count)개와 저장된 이미지가 지워집니다. 되돌릴 수 없습니다."
        let delete = alert.addButton(withTitle: "모두 지우기")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "취소")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
