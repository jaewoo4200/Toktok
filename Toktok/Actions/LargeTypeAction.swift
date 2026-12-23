import AppKit
import ToktokCore

/// ⌘L / 액션 목록 "크게 보기": 항목(또는 입력한 글자)을 화면 가운데 큰 글자로 보여준다 (Alfred Large Type 대응).
/// 보여줄 글자는 `payload["largeType"]` (계산 결과, 사전 뜻, 스니펫 내용 등), 없으면 제목.
/// 클립보드 텍스트 항목에 `largeType` 이 없으면(요약이 잘린 긴 텍스트) 실행할 때 저장소에서 전체 텍스트를 읽는다
/// (`ClipboardProvider` 가 검색마다 전체를 읽지 않게). 아주 긴 텍스트는 앞 `clipboardCharacterLimit` 글자까지만 (전체는 ⌘Y Quick Look).
@MainActor
final class LargeTypeAction: ItemAction {
    static let actionID = "largeType"
    let id = LargeTypeAction.actionID
    let title = "크게 보기"
    let symbol = "textformat.size"
    let shortcutHint: String? = "⌘L"

    /// 클립보드 텍스트를 큰 글자로 보일 때의 최대 글자 수 (넘으면 잘라 끝에 전체 글자 수를 적는다)
    static let clipboardCharacterLimit = 3000

    private let features: FeatureSettings
    private let clipboardText: @MainActor (String) -> String?

    /// `clipboardText`: 클립 항목 ID → 전체 텍스트 (테스트는 임시 저장소를 넘긴다)
    init(
        features: FeatureSettings = .shared,
        clipboardText: @escaping @MainActor (String) -> String? = { ClipboardHistory.shared.store?.text(for: $0) }
    ) {
        self.features = features
        self.clipboardText = clipboardText
    }

    /// 가벼운 판단: 저장소를 읽지 않는다 (클립 항목의 제목은 비지 않는다)
    func canHandle(_ item: SearchItem) -> Bool {
        features.largeTypeEnabled && !Self.text(for: item).isEmpty
    }

    func perform(_ item: SearchItem) async throws {
        LargeTypeController.shared.show(displayText(for: item))
    }

    /// 실제로 보여줄 글자: 클립보드 텍스트는 전체(필요하면 지금 읽는다), 그 밖에는 `text(for:)`
    func displayText(for item: SearchItem) -> String {
        guard item.payload[ClipboardPayload.kind] == ClipboardContentKind.text.rawValue,
              let id = ClipboardPayload.entryID(of: item) else { return Self.text(for: item) }
        // 요약이 전체라 provider 가 실어 둔 경우
        if item.payload[LargeTypePayload.text] != nil { return Self.limited(Self.text(for: item)) }
        guard let full = clipboardText(id)?.trimmingCharacters(in: .whitespacesAndNewlines), !full.isEmpty else {
            return Self.text(for: item)
        }
        return Self.limited(full)
    }

    /// 앞 `clipboardCharacterLimit` 글자까지. 잘랐으면 끝에 "… (전체 N자)".
    static func limited(_ text: String, limit: Int = clipboardCharacterLimit) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n… (전체 \(ClipboardFormatter.characterCount(text.count)))"
    }

    static func text(for item: SearchItem) -> String {
        let text = item.payload[LargeTypePayload.text] ?? item.title
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 결과가 없을 때 입력한 글자 자체를 크게 보이기 위한 임시 항목
    static func textItem(_ text: String) -> SearchItem {
        SearchItem(id: "largetype:text", title: text, kind: .other, payload: [LargeTypePayload.text: text])
    }
}
