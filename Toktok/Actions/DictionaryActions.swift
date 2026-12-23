import AppKit
import ToktokCore

/// ↩ (`define`) / ⌘↩ (`spell`): 사전 앱에서 단어 열기 (`dict://단어`)
@MainActor
final class OpenDictionaryAction: ItemAction {
    static let actionID = "openDictionary"
    let id = OpenDictionaryAction.actionID
    let title = "사전 앱에서 보기"
    let symbol = "character.book.closed"
    let shortcutHint: String? = "⌘↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[DictionaryPayload.word] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let word = item.payload[DictionaryPayload.word],
              let encoded = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "dict://\(encoded)") else {
            throw ActionError.failed("단어가 없습니다")
        }
        if !NSWorkspace.shared.open(url) {
            throw ActionError.failed("사전 앱을 열지 못했습니다")
        }
    }
}

/// ↩ (`spell`): 단어 복사
@MainActor
final class CopyWordAction: ItemAction {
    static let actionID = "copyWord"
    let id = CopyWordAction.actionID
    let title = "단어 복사"
    let symbol = "doc.on.doc"
    /// `spell` 에서는 ↩, `define` 에서는 액션 목록에서만 (↩ 는 사전 열기) 이라 힌트를 붙이지 않는다
    let shortcutHint: String? = nil

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[DictionaryPayload.word] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let word = item.payload[DictionaryPayload.word] else { throw ActionError.failed("단어가 없습니다") }
        Pasteboard.copy(word)
    }
}

/// ⌥↩ (`define`): 정의문 복사
@MainActor
final class CopyDefinitionAction: ItemAction {
    let id = "copyDefinition"
    let title = "뜻 복사"
    let symbol = "text.quote"
    let shortcutHint: String? = "⌥↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[DictionaryPayload.definition] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let definition = item.payload[DictionaryPayload.definition] else { throw ActionError.failed("뜻이 없습니다") }
        Pasteboard.copy(definition)
    }
}

/// ↩ (`spell`, 설정 `spellPastes` 를 켰을 때): 철자를 복사하고 앞 앱에 붙여넣기 (⌘V 합성, 손쉬운 사용 권한 필요).
/// 권한이 없으면 복사만 하고 알린다.
@MainActor
final class PasteWordAction: ItemAction {
    static let actionID = "pasteWord"
    let id = PasteWordAction.actionID
    let title = "붙여넣기"
    let symbol = "doc.on.clipboard"
    let shortcutHint: String? = nil

    private let copy: @MainActor (String) -> Void
    private let isTrusted: @MainActor () -> Bool
    private let postPaste: @MainActor () -> Void

    /// 테스트는 가짜 복사·권한·⌘V 를 넘긴다 (실제 클립보드와 키 입력에 닿지 않게)
    init(
        copy: @escaping @MainActor (String) -> Void = { Pasteboard.copy($0) },
        isTrusted: @escaping @MainActor () -> Bool = { AccessibilityPermission.isTrusted },
        postPaste: @escaping @MainActor () -> Void = { Keystroke.post(keyCode: Keystroke.keyV, flags: .maskCommand, after: .milliseconds(200)) }
    ) {
        self.copy = copy
        self.isTrusted = isTrusted
        self.postPaste = postPaste
    }

    /// `spell` 항목에서 ↩ 로 고른 때만 (액션 목록에는 "단어 복사" 가 이미 있다)
    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[DictionaryPayload.word] != nil && item.payload[ActionRegistry.defaultActionPayloadKey] == id
    }

    func perform(_ item: SearchItem) async throws {
        guard let word = item.payload[DictionaryPayload.word] else { throw ActionError.failed("단어가 없습니다") }
        copy(word)
        guard isTrusted() else {
            throw ActionError.failed("손쉬운 사용 권한이 없어 붙여넣지 못하고 클립보드에만 복사했습니다")
        }
        postPaste()
    }
}
