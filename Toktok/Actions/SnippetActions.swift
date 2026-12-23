import AppKit
import Carbon.HIToolbox
import ToktokCore

/// 스니펫 내용을 지금 시각·클립보드·클립보드 기록으로 치환하고(`SnippetRenderer`, 문법은 ToktokCore `SnippetPlaceholders`) 보드에 쓴다
@MainActor
enum SnippetText {
    /// 항목의 스니펫을 치환한다. `renderer` 를 비우면 사용자 클립보드(스니펫 붙여넣기 뒤 복원이 기다리는 중이면 원래 내용)와 톡톡의 클립보드 기록을 쓴다.
    static func expanded(_ item: SearchItem, store: SnippetStore, renderer: SnippetRenderer? = nil) throws -> RenderedSnippet {
        guard let id = item.payload[SnippetPayload.id], let snippet = store.snippet(id: id) else {
            throw ActionError.failed("스니펫을 찾지 못했습니다 (삭제됐을 수 있습니다)")
        }
        let renderer = renderer ?? SnippetRenderer(
            store: store,
            currentClipboard: { ClipboardRestoreScheduler.shared.currentUserString() },
            history: .live
        )
        return renderer.render(snippet)
    }

    /// 붙여넣을 내용을 보드에 임시로 쓴다. 클립보드 기록 앱(톡톡의 클립보드 기능 포함)이 이 임시 복사를 저장하지 않도록
    /// TransientType 표식(nspasteboard.org 관례)과 톡톡 자기 쓰기 표식(`ToktokSelfWrite`)을 붙인다. 쓴 직후의 changeCount 를 돌려준다.
    /// `richText`(RTF)가 있으면 .rtf 를 먼저(앞 앱이 서식을 고르게), .string 을 함께 쓴다.
    @discardableResult
    static func writeTemporary(_ text: String, richText: Data? = nil, to pasteboard: NSPasteboard) -> Int {
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        let contentTypes: [NSPasteboard.PasteboardType] = richText == nil ? [.string] : [.rtf, .string]
        pasteboard.declareTypes(contentTypes + [transient, ToktokSelfWrite.type], owner: nil)
        if let richText { pasteboard.setData(richText, forType: .rtf) }
        pasteboard.setString(text, forType: .string)
        pasteboard.setString("", forType: transient)
        pasteboard.setData(Data(), forType: ToktokSelfWrite.type)
        return pasteboard.changeCount
    }

    /// ⌥↩ 복사: 사용자가 가질 복사라 임시 표식 없이 쓴다 (서식 있는 스니펫은 .rtf + .string)
    static func copy(_ rendered: RenderedSnippet, to pasteboard: NSPasteboard = .general) {
        guard let richText = rendered.richText else {
            Pasteboard.copy(rendered.text, to: pasteboard)
            return
        }
        SelectedTextCapture.cancelLateRestore(on: pasteboard)
        pasteboard.declareTypes([.rtf, .string], owner: nil)
        pasteboard.setData(richText, forType: .rtf)
        pasteboard.setString(rendered.text, forType: .string)
    }
}

/// 톡톡 자기 쓰기 표식 (ToktokCore `ClipboardPolicy.selfWriteType`, 빈 데이터). 톡톡이 보드에 쓰는 모든 곳(스니펫 임시 쓰기와 복원,
/// 클립보드 기록 다시 쓰기, 선택 텍스트 ⌘C 뒤 복원)이 함께 쓴다. 보드에 남으므로 같은 기록 DB 를 쓰는 다른 톡톡 인스턴스의 감시도
/// 그 쓰기를 새 복사로 세지 않는다 (`ClipboardHistory.noteSelfWrite` 는 자기 프로세스의 감시만 건너뛴다).
enum ToktokSelfWrite {
    static let type = NSPasteboard.PasteboardType(ClipboardPolicy.selfWriteType)

    /// 보드(첫 항목)에 표식을 더한다. 내용을 다 쓴 뒤 부른다.
    static func mark(_ pasteboard: NSPasteboard) {
        pasteboard.setData(Data(), forType: type)
    }
}

/// ↩ (스니펫): 앞 앱에 붙여넣기. 클립보드에 넣고 런처가 닫힌 뒤(`pasteDelay`) ⌘V 를 합성한다 (손쉬운 사용 권한 필요).
/// 내용에 `{cursor}` 가 있으면 ⌘V 뒤에 ← 를 그만큼 보내 캐럿을 그 자리로 옮긴다 (설정의 키 이벤트 지연이 있으면 ← 앞에서 쉰다).
/// 서식 있는 스니펫은 보드에 .rtf 와 .string 을 함께 쓴다. 합성 키에는 자동 확장 모니터가 무시하는 표식을 붙인다.
/// 설정에 따라 정한 시간 뒤 원래 클립보드 내용을 되돌린다 (`ClipboardRestoreScheduler`: 그 사이 다른 복사가 있었으면 건드리지 않고,
/// 이어진 붙여넣기는 처음의 원래 내용을 이어 쓰며, 비밀번호 관리자가 숨김 표시한 내용은 되돌리지 않는다).
/// 임시 쓰기와 복원 직후에는 `onSelfWrite` 로 클립보드 기록에 자기 쓰기임을 알린다. 소리는 내지 않는다 (확장 소리는 자동 확장 전용).
@MainActor
final class PasteSnippetAction: ItemAction {
    static let actionID = "pasteSnippet"
    let id = PasteSnippetAction.actionID
    let title = "붙여넣기"
    let symbol = "doc.on.clipboard"
    let shortcutHint: String? = "↩"
    /// 런처 패널이 닫히고 앞 앱이 키를 받을 때까지 기다리는 시간
    nonisolated static let defaultPasteDelay: Duration = .milliseconds(200)

    private let store: SnippetStore
    private let features: FeatureSettings
    private let settings: SnippetSettings
    private let restoreScheduler: ClipboardRestoreScheduler
    private let isTrusted: @MainActor () -> Bool
    private let post: SnippetKeyEvents.Post?
    private let pasteDelay: Duration
    private let sleep: @MainActor (Duration) async -> Void
    private let clipboardHistory: SnippetClipboardHistory
    private let onSelfWrite: @MainActor () -> Void
    /// 마지막으로 예약한 ⌘V·← 게시 (테스트가 끝나기를 기다린다)
    private(set) var keyTask: Task<Void, Never>?

    /// 테스트는 이름 붙은 보드의 scheduler, 권한·키 게시·쉬기·자기 쓰기 알림 가짜와 빈 클립보드 기록을 넘긴다 (실제 키 입력을 만들지 않게).
    init(
        store: SnippetStore = .shared,
        features: FeatureSettings = .shared,
        settings: SnippetSettings = .shared,
        restoreScheduler: ClipboardRestoreScheduler? = nil,
        isTrusted: @escaping @MainActor () -> Bool = { AccessibilityPermission.isTrusted },
        post: SnippetKeyEvents.Post? = nil,
        pasteDelay: Duration = PasteSnippetAction.defaultPasteDelay,
        sleep: @escaping @MainActor (Duration) async -> Void = SnippetKeyEvents.realSleep,
        clipboardHistory: SnippetClipboardHistory? = nil,
        onSelfWrite: @escaping @MainActor () -> Void = { ClipboardHistory.shared.noteSelfWrite() }
    ) {
        self.store = store
        self.features = features
        self.settings = settings
        self.restoreScheduler = restoreScheduler ?? .shared
        self.isTrusted = isTrusted
        self.post = post
        self.pasteDelay = pasteDelay
        self.sleep = sleep
        self.clipboardHistory = clipboardHistory ?? .live
        self.onSelfWrite = onSelfWrite
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[SnippetPayload.id] != nil
    }

    func perform(_ item: SearchItem) async throws {
        let scheduler = restoreScheduler
        let renderer = SnippetRenderer(store: store, currentClipboard: { scheduler.currentUserString() }, history: clipboardHistory)
        let rendered = try SnippetText.expanded(item, store: store, renderer: renderer)
        guard isTrusted() else {
            SnippetText.copy(rendered, to: scheduler.pasteboard)
            throw ActionError.failed("손쉬운 사용 권한이 없어 붙여넣지 못하고 클립보드에만 복사했습니다")
        }
        guard let send = post ?? SnippetKeyEvents.markedSender() else {
            SnippetText.copy(rendered, to: scheduler.pasteboard)
            throw ActionError.failed("키 입력을 만들지 못해 붙여넣지 못하고 클립보드에만 복사했습니다")
        }
        let restores = features.snippetRestoresClipboard
        let saved: PasteboardSnapshot?
        if restores {
            saved = scheduler.beginTemporaryWrite()
        } else {
            scheduler.cancelPending()
            saved = nil
        }
        let changeCount = SnippetText.writeTemporary(rendered.text, richText: rendered.richText, to: scheduler.pasteboard)
        onSelfWrite()
        schedulePasteKeys(send: send, leftArrows: rendered.cursorOffsetFromEnd)
        if restores {
            scheduler.scheduleRestore(saved, changeCount: changeCount, afterRestore: onSelfWrite)
        }
    }

    /// 런처가 닫힌 뒤 ⌘V, 그다음 `{cursor}` 의 ← 들. perform 은 기다리지 않고 돌아간다 (런처는 perform 이 끝나야 닫힌다).
    private func schedulePasteKeys(send: @escaping SnippetKeyEvents.Post, leftArrows: Int) {
        let pasteDelay = self.pasteDelay
        let keyDelay = settings.keyEventDelay
        let sleep = self.sleep
        keyTask = Task { @MainActor in
            await sleep(pasteDelay)
            send(CGKeyCode(kVK_ANSI_V), .maskCommand)
            guard leftArrows > 0 else { return }
            if keyDelay > .zero { await sleep(keyDelay) }
            SnippetKeyEvents.postLeftArrows(leftArrows, with: send)
        }
    }
}

/// ⌥↩ (스니펫): 치환한 내용을 클립보드에 복사만
@MainActor
final class CopySnippetAction: ItemAction {
    let id = "copySnippet"
    let title = "클립보드에 복사"
    let symbol = "doc.on.doc"
    let shortcutHint: String? = "⌥↩"

    private let store: SnippetStore

    init(store: SnippetStore = .shared) {
        self.store = store
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[SnippetPayload.id] != nil
    }

    func perform(_ item: SearchItem) async throws {
        SnippetText.copy(try SnippetText.expanded(item, store: store))
    }
}

/// 클립보드 복사본 (항목마다 형식과 데이터, 보드에 있던 순서 그대로). 스니펫을 붙여넣은 뒤 되돌리는 데 쓴다.
/// 내용은 메모리에만 두고 로그에 쓰지 않는다.
@MainActor
struct PasteboardSnapshot {
    struct Entry {
        let type: NSPasteboard.PasteboardType
        let data: Data
    }

    private var items: [[Entry]]
    /// 비밀번호 관리자 등이 숨김 표시(`concealedTypes`)한 내용인지. 스니펫 붙여넣기는 이런 내용을 되돌리지 않는다 (`ClipboardRestoreScheduler`).
    /// 스냅샷에서 뺀 형식까지 포함해 판정한다.
    let isConcealed: Bool
    /// 스냅샷에서 뺀 형식 수 (이유별). 로그·테스트용이고 내용은 없다.
    let leftOut: [LeftOutReason: Int]

    /// 숨김 표식. nspasteboard.org 의 ConcealedType 과 클립보드 기록이 쓰는 관리자별 표식 (ToktokCore `ClipboardPolicy.concealedTypes`).
    static let concealedTypes: Set<String> = ClipboardPolicy.concealedTypes.union(["org.nspasteboard.ConcealedType"])

    static func isConcealed(types: some Sequence<String>) -> Bool {
        types.contains(where: concealedTypes.contains)
    }

    /// 복원하면 깨지는 약속형 파일 형식 (원래 앱의 약속은 다시 쓸 수 없다). 데이터를 읽으면 약속을 지키게(파일을 만들게) 할 수 있어 읽지도 않는다.
    static let promisedTypes: Set<String> = [
        "com.apple.pasteboard.promised-file-url",
        "com.apple.NSFilePromiseItemMetaData",
        "com.apple.pasteboard.promised-file-content-type",
    ]

    /// 표준 텍스트·URL 형식. 스냅샷은 이 형식을 크기와 상관없이 늘 남긴다 (되돌리면 적어도 글자·링크·파일 경로는 돌아온다).
    /// 시스템이 다른 형식에서 바꿔 주는 'public.utf16-external-plain-text' 는 넣지 않는다: 읽으면 시스템이 원본(예: 늦게 제공되는 RTF)을
    /// 요청해 주인 앱을 기다리게 된다 (실측: RTF 지연 제공자가 불린다).
    static let standardTypes: [NSPasteboard.PasteboardType] = [
        .string,
        .URL,
        NSPasteboard.PasteboardType("public.url-name"),
        .fileURL,
    ]

    /// 스냅샷의 크기 상한 (표준 텍스트·URL 형식을 뺀 나머지 형식 데이터 합. 표준 형식도 상한을 깎는다)
    nonisolated static let defaultByteLimit = 32 << 20

    enum LeftOutReason: String, CaseIterable {
        /// 약속형 파일 형식
        case promised
        /// 'dyn.' 동적 형식 (앱이 UTI 가 아닌 사설 이름을 올린 것. 원래 앱만 아는 형식이라 다시 써도 같은 뜻이 된다는 보장이 없다)
        case dynamicType
        /// 데이터 합이 상한을 넘는다
        case tooLarge
        /// 지연 제공이 의심돼 읽지 않았다 (`Scope.standardOnly`)
        case mayBeLazy
    }

    /// 스냅샷이 읽을 형식의 범위
    enum Scope {
        /// 되살릴 수 있는 모든 형식 (런처 ↩ 붙여넣기: 키 입력과 경주하지 않는다)
        case all
        /// 표준 텍스트·URL 형식(`standardTypes`)만. 자동 확장이 ⌫ 앞에서 쓴다: 서식·이미지·앱 사설 형식은 주인 앱이 요청을 받고서야
        /// 만들어 줄 수 있어(NSPasteboardItemDataProvider, 읽기 전에는 알 길이 없다) 메인 스레드가 그동안 묶이고, 그 사이 사용자가 친 글자를
        /// 뒤이은 ⌫ 가 지운다. 평문은 `{clipboard}` 치환이 이미 ⌫ 앞에서 읽으므로 새 기다림을 만들지 않는다.
        case standardOnly
    }

    /// 보드 전체를 읽는다 (모든 항목·형식, 상한 없음). 워크플로 선택 텍스트 읽기 등이 쓴다.
    init(_ pasteboard: NSPasteboard) {
        var concealed = false
        items = (pasteboard.pasteboardItems ?? []).map { item in
            if Self.isConcealed(types: item.types.map(\.rawValue)) { concealed = true }
            return item.types.compactMap { type in item.data(forType: type).map { Entry(type: type, data: $0) } }
        }
        isConcealed = concealed
        leftOut = [:]
    }

    private init(items: [[Entry]], isConcealed: Bool, leftOut: [LeftOutReason: Int]) {
        self.items = items
        self.isConcealed = isConcealed
        self.leftOut = leftOut
    }

    /// 되돌리기용 스냅샷. 되살릴 수 없는 형식(약속형·'dyn.' 동적 형식)과 상한(`byteLimit`)에 들지 못한 형식만 빼고 나머지는 모두 뜬다
    /// (`scope` 가 `.standardOnly` 면 표준 텍스트·URL 형식만 읽고 나머지는 읽지 않고 뺀다).
    /// - 형식을 먼저 보고 거르므로 뺄 형식의 데이터는 읽지 않는다 (상한은 읽어 봐야 알므로 예외).
    /// - 표준 텍스트·URL 형식(`standardTypes`)을 먼저 읽어 늘 남기고, 나머지 형식은 보드 순서대로 남은 상한 안에 드는 것만 남긴다.
    /// - 남길 형식이 하나도 없으면(원래 보드에 항목이 있었는데) nil. 형식을 뺐으면 이유별 개수만 로그에 한 줄 남긴다 (내용은 쓰지 않는다).
    /// - 원래 보드가 비어 있었으면 빈 스냅샷이다 (되돌리면 보드를 비운다).
    static func capture(_ pasteboard: NSPasteboard, byteLimit: Int = defaultByteLimit, scope: Scope = .all) -> PasteboardSnapshot? {
        let pasteboardItems = pasteboard.pasteboardItems ?? []
        var remaining = byteLimit
        var leftOut: [LeftOutReason: Int] = [:]
        var concealed = false
        // 항목마다 (보드에서의 순번, 형식·데이터). 표준 형식을 먼저 읽고 나머지를 읽은 뒤 순번으로 되돌려 놓는다.
        var kept: [[(index: Int, entry: Entry)]] = Array(repeating: [], count: pasteboardItems.count)
        let itemTypes = pasteboardItems.map(\.types)
        for (itemIndex, item) in pasteboardItems.enumerated() {
            if isConcealed(types: itemTypes[itemIndex].map(\.rawValue)) { concealed = true }
            for (typeIndex, type) in itemTypes[itemIndex].enumerated() where standardTypes.contains(type) {
                guard let data = item.data(forType: type) else { continue }
                remaining -= data.count
                kept[itemIndex].append((typeIndex, Entry(type: type, data: data)))
            }
        }
        for (itemIndex, item) in pasteboardItems.enumerated() {
            for (typeIndex, type) in itemTypes[itemIndex].enumerated() where !standardTypes.contains(type) {
                if let reason = unrestorableReason(type) {
                    leftOut[reason, default: 0] += 1
                    continue
                }
                guard scope == .all else {
                    leftOut[.mayBeLazy, default: 0] += 1
                    continue
                }
                guard let data = item.data(forType: type) else { continue }
                guard data.count <= remaining else {
                    leftOut[.tooLarge, default: 0] += 1
                    continue
                }
                remaining -= data.count
                kept[itemIndex].append((typeIndex, Entry(type: type, data: data)))
            }
        }
        let items = kept
            .map { $0.sorted { $0.index < $1.index }.map(\.entry) }
            .filter { !$0.isEmpty }
        if !leftOut.isEmpty {
            let summary = LeftOutReason.allCases.compactMap { reason in leftOut[reason].map { "\(reason.rawValue) \($0)" } }
            DebugLog.log("snippet clipboard: snapshot left out \(summary.joined(separator: ", ")) type(s)")
        }
        if items.isEmpty, !pasteboardItems.isEmpty {
            DebugLog.log("snippet clipboard: nothing restorable on the clipboard, will not restore")
            return nil
        }
        return PasteboardSnapshot(items: items, isConcealed: concealed, leftOut: leftOut)
    }

    /// 되살릴 수 없는 형식이면 그 이유
    private static func unrestorableReason(_ type: NSPasteboard.PasteboardType) -> LeftOutReason? {
        if promisedTypes.contains(type.rawValue) { return .promised }
        if type.rawValue.hasPrefix("dyn.") { return .dynamicType }
        return nil
    }

    /// 항목마다 남긴 형식 (보드 순서). 테스트용.
    var types: [[NSPasteboard.PasteboardType]] {
        items.map { $0.map(\.type) }
    }

    /// 첫 항목의 평문 (UTF-8). `{clipboard}` 치환에 쓴다.
    var string: String? {
        guard let data = items.first?.first(where: { $0.type == .string })?.data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 보드를 스냅샷 내용으로 되돌린다. 항목마다 톡톡 자기 쓰기 표식을 붙인다 (다른 톡톡 인스턴스도 되돌린 내용을 새 복사로 기록하지 않게).
    /// 되돌린 내용은 사용자가 원래 복사한 것이라 다른 클립보드 앱이 버리는 TransientType 은 붙이지 않는다.
    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: entry.type) }
            item.setData(Data(), forType: ToktokSelfWrite.type)
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
