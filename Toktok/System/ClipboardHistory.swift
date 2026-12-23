import AppKit
import Observation
import ToktokCore

/// 클립보드 기록 기능의 조립 지점 (F-13): 설정 + 저장소 + 감시 + 보드에 다시 쓰기 + 붙여넣기.
///
/// 계약:
/// - 저장소는 처음 필요할 때 연다. 열지 못하면 기록·검색만 꺼지고(`entries` 가 빈 배열) 앱은 계속 돈다.
/// - `start` 는 감시를 시작한다. 앱 테스트의 host 로 떠 있을 때는 감시하지 않는다 (실제 보드를 기록하지 않게).
/// - 타이머 감시는 설정의 켜기/끄기를 따라간다: 끄면 폴링 타이머를 멈추고 켜면 다시 돈다 (감시 객체는 유지).
/// - `write` 는 항목을 보드에 다시 쓰고 맨 앞으로 올린다 (감시는 이 쓰기를 새 복사로 세지 않는다. 보드에 톡톡 자기 쓰기 표식을 붙여
///   같은 기록 DB 를 쓰는 다른 톡톡 인스턴스도 세지 않는다).
/// - `paste` 는 `write` 뒤에 런처를 닫고 ⌘V 를 합성한다. 손쉬운 사용 권한이 없으면 복사만 하고 안내 오류를 던진다.
@MainActor
final class ClipboardHistory {
    static let shared = ClipboardHistory()

    let settings: ClipboardSettings
    let directory: URL
    private let pasteboard: NSPasteboard
    private let currentSource: @MainActor () -> ClipboardSource?

    /// 붙여넣기 전에 런처 패널을 닫는 방법 (AppDelegate 가 넣는다)
    var hideLauncher: (() -> Void)?
    /// 붙여넣기의 손쉬운 사용 권한 확인과 ⌘V 합성 (테스트는 기록하는 클로저를 넣어 실제 키를 보내지 않는다, 리뷰 D 22)
    var isTrusted: @MainActor () -> Bool = { AccessibilityPermission.isTrusted }
    var postPaste: @MainActor () -> Void = { PasteKeystroke.send() }
    /// 이 기록의 클립을 Quick Look·→ 미리보기용 임시 파일로 쓰는 곳. 항목을 지우면 그 파일도 지운다 (`ClipboardPreviewFiles` 가 만들 때 자기를 건다).
    weak var previewFiles: ClipboardPreviewFiles?

    private(set) var monitor: ClipboardMonitor?
    private var didOpenStore = false
    private var openedStore: ClipboardStore?
    /// 항목 ID → 정규화된 검색 문자열 (내용은 바뀌지 않으므로 지울 때까지 유지).
    /// 감시의 정리(prune)로 지워진 항목의 키는 다음 검색 때 걸러낸다.
    private var searchKeys: [String: String] = [:]
    /// 테스트용: 검색 키 캐시 크기
    var searchKeyCountForTesting: Int { searchKeys.count }

    /// 인자를 비우면 실제 설정·저장 위치·일반 보드·맨 앞 앱을 쓴다. 테스트는 임시 폴더와 이름 붙은 보드를 넘긴다.
    init(
        settings: ClipboardSettings? = nil,
        directory: URL? = nil,
        pasteboard: NSPasteboard = .general,
        currentSource: (@MainActor () -> ClipboardSource?)? = nil
    ) {
        self.settings = settings ?? ClipboardSettings()
        self.directory = directory ?? Self.defaultDirectory
        self.pasteboard = pasteboard
        self.currentSource = currentSource ?? ClipboardMonitor.frontmostSource
    }

    /// ~/Library/Application Support/Toktok/clipboard. 개발용으로 `-clipboard.directory <경로>` 실행 인자(UserDefaults)로 바꿀 수 있다.
    /// 테스트 host 에서는 실행 인자를 보지 않는다: 설치본과 같은 UserDefaults 도메인에 남은 값이 실제 기록 폴더를 가리킬 수 있다 (리뷰 G 15).
    nonisolated static var defaultDirectory: URL {
        if !AppDataLocation.isHostingTests,
           let override = UserDefaults.standard.string(forKey: "clipboard.directory"), !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return AppDataLocation.applicationSupport.appending(path: "clipboard", directoryHint: .isDirectory)
    }

    /// 앱 테스트(XCTest/Swift Testing)의 host 로 떠 있는지
    nonisolated static var isHostingTests: Bool {
        AppDataLocation.isHostingTests
    }

    var store: ClipboardStore? {
        if !didOpenStore {
            didOpenStore = true
            do {
                openedStore = try ClipboardStore(directory: directory)
            } catch {
                DebugLog.log("clipboard store open failed: \(error.localizedDescription)")
            }
        }
        return openedStore
    }

    /// 다른 인스턴스가 기록을 맡고 있을 때(InstanceOwnership) 그쪽이 새로 쓴 행도 보이게, 읽기 전에 DB 변경을 확인한다
    var entries: [ClipboardEntry] {
        guard let store else { return [] }
        store.reloadIfChangedElsewhere()
        return store.entries
    }

    func start(hideLauncher: @escaping () -> Void) {
        self.hideLauncher = hideLauncher
        guard !Self.isHostingTests else { return }
        startMonitoring()
    }

    /// 감시 시작 (테스트는 타이머 없이 `monitor?.poll()` 을 직접 부른다).
    /// 타이머를 쓰면 기록이 켜져 있을 때만 돌리고, 이후 설정의 켜기/끄기를 따라 멈추고 다시 돌린다.
    @discardableResult
    func startMonitoring(timer: Bool = true) -> ClipboardMonitor? {
        guard monitor == nil, let store else { return monitor }
        let monitor = ClipboardMonitor(pasteboard: pasteboard, store: store, settings: settings, currentSource: currentSource)
        monitor.prune()
        self.monitor = monitor
        if timer {
            if settings.isEnabled { monitor.start() }
            observeEnabled()
        }
        return monitor
    }

    /// 설정의 켜기/끄기를 따라 폴링 타이머를 멈추고 다시 돌린다.
    /// 감시 객체는 그대로 두므로 `write` 뒤의 `skipCurrentContents` 는 꺼져 있어도 동작한다.
    /// 다시 켤 때 `start` 가 보드의 현재 변경 번호부터 보므로, 꺼져 있던 동안 복사한 내용은 기록하지 않는다.
    private func observeEnabled() {
        withObservationTracking {
            _ = settings.isEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let monitor = self.monitor else { return }
                if self.settings.isEnabled { monitor.start() } else { monitor.stop() }
                self.observeEnabled()
            }
        }
    }

    // MARK: - 검색

    func entry(id: String) -> ClipboardEntry? {
        store?.reloadIfChangedElsewhere()
        return store?.entry(id: id)
    }

    /// 최신순으로 질의에 맞는 항목. 빈 질의면 최신 `limit` 개.
    func search(_ query: String, limit: Int) -> [ClipboardEntry] {
        // 기록이 꺼져 타이머가 멈춘 동안에도 보관 기간이 지난 항목은 보이기 전에 지운다.
        monitor?.pruneIfDue()
        // 검색이 끝난 뒤 정리하면 검색 직후에는 늘 키 수 <= 항목 수 가 된다.
        defer { dropStaleSearchKeys() }
        let tokens = ClipboardSearch.tokens(of: query)
        guard !tokens.isEmpty else { return Array(entries.prefix(limit)) }
        var matches: [ClipboardEntry] = []
        for entry in entries {
            if ClipboardSearch.matches(tokens: tokens, searchKey: searchKey(for: entry)) {
                matches.append(entry)
                if matches.count >= limit { break }
            }
        }
        return matches
    }

    /// 감시의 정리(prune)는 저장소에서 바로 지우므로 캐시에 지워진 항목의 키가 남는다.
    /// 키가 항목보다 많으면 반드시 지워진 항목의 키가 섞여 있으므로 살아 있는 항목의 키만 남긴다.
    /// (그렇지 않은 동안 남는 키는 항목 수를 넘지 못하므로 캐시는 보관 개수 안에서 머문다.)
    private func dropStaleSearchKeys() {
        let current = entries
        guard searchKeys.count > current.count else { return }
        let alive = Set(current.map(\.id))
        searchKeys = searchKeys.filter { alive.contains($0.key) }
    }

    private func searchKey(for entry: ClipboardEntry) -> String {
        if let key = searchKeys[entry.id] { return key }
        let key = ClipboardSearch.searchKey(for: entry)
        searchKeys[entry.id] = key
        return key
    }

    // MARK: - 보드에 쓰기

    enum WriteError: LocalizedError {
        case missing
        case filesGone
        case unreadable

        var errorDescription: String? {
            switch self {
            case .missing: return "클립보드 기록에서 항목을 찾을 수 없습니다."
            case .filesGone: return "기록된 파일이 더 이상 없습니다."
            case .unreadable: return "기록된 내용을 읽을 수 없습니다."
            }
        }
    }

    /// 항목을 보드에 다시 쓴다. `plainText` 면 텍스트는 서식 없이, 파일은 경로를 줄 단위 텍스트로 쓴다.
    @discardableResult
    func write(entryID: String, plainText: Bool = false) throws -> ClipboardEntry {
        guard let store, let entry = store.entry(id: entryID) else { throw WriteError.missing }
        switch entry.kind {
        case .text:
            guard let text = store.text(for: entry.id) else { throw WriteError.unreadable }
            pasteboard.clearContents()
            if !plainText, let rtf = store.richText(for: entry.id) {
                pasteboard.setData(rtf, forType: .rtf)
            }
            pasteboard.setString(text, forType: .string)

        case .image:
            guard let png = try? Data(contentsOf: store.imageURL(id: entry.id)) else { throw WriteError.unreadable }
            pasteboard.clearContents()
            pasteboard.setData(png, forType: .png)
            // PNG 를 읽지 못하는 오래된 앱을 위해 TIFF 도 함께 둔다.
            if let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation {
                pasteboard.setData(tiff, forType: .tiff)
            }

        case .files:
            let urls = entry.filePaths.map { URL(fileURLWithPath: $0) }
            if plainText {
                pasteboard.clearContents()
                pasteboard.setString(entry.filePaths.joined(separator: "\n"), forType: .string)
            } else {
                let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
                guard !existing.isEmpty else { throw WriteError.filesGone }
                pasteboard.clearContents()
                pasteboard.writeObjects(existing as [NSURL])
            }
        }
        // 다른 톡톡 인스턴스의 감시도 이 쓰기를 새 복사로 세지 않게 (이 인스턴스는 아래에서 건너뛴다. 항목은 위 touch 로 맨 앞에 온다)
        ToktokSelfWrite.mark(pasteboard)
        noteSelfWrite()
        return store.touch(id: entry.id, at: Date()) ?? entry
    }

    /// 톡톡이 일반 보드에 직접 쓴 직후(스니펫 임시 쓰기와 그 복원, 선택 텍스트 ⌘C 복원 등)에 부른다:
    /// 이 프로세스의 감시가 그 쓰기를 새 복사로 세지 않게 한다. 안 부르면 되돌린 원래 내용이 지금 앞 앱 출처의 새 항목으로 기록된다
    /// (제외 앱에서 복사한 비밀값이 기록에 들어가는 길). 다른 톡톡 인스턴스의 감시는 보드의 자기 쓰기 표식(`ToktokSelfWrite`)으로 거른다.
    /// 진행 중인 선택 텍스트 ⌘C 의 늦은 복원 감시도 멈춘다 (`SelectedTextCapture.cancelLateRestore`: 이 쓰기를 늦은 ⌘C 로 오인해 되돌리지 않게).
    /// 감시가 없으면(기록 꺼짐·테스트) 기록 쪽은 아무 일도 하지 않는다.
    func noteSelfWrite() {
        SelectedTextCapture.cancelLateRestore(on: pasteboard)
        monitor?.skipCurrentContents()
    }

    /// 항목을 보드에 쓰고 런처를 닫은 뒤 직전 앱에 ⌘V 를 보낸다.
    func paste(entryID: String, plainText: Bool) async throws {
        try write(entryID: entryID, plainText: plainText)
        guard isTrusted() else {
            throw ActionError.failed("손쉬운 사용 권한이 없어 클립보드에 복사만 했습니다. ⌘V 로 붙여넣으세요.")
        }
        hideLauncher?()
        // 패널이 내려가고 직전 앱이 키 입력을 다시 받을 때까지 잠깐 기다린다.
        try? await Task.sleep(for: .milliseconds(120))
        postPaste()
    }

    // MARK: - 지우기

    func delete(entryID: String) {
        store?.delete(ids: [entryID])
        searchKeys[entryID] = nil
        previewFiles?.remove(id: entryID)
    }

    func deleteAll() {
        store?.deleteAll()
        searchKeys = [:]
        previewFiles?.removeAll()
    }

    /// `since` 이후에 복사한 항목을 지운다 (런처 `clear` 의 최근 5분·15분). 지운 개수.
    @discardableResult
    func deleteEntries(copiedSince date: Date) -> Int {
        guard let store else { return 0 }
        let ids = store.delete(copiedSince: date)
        for id in ids {
            searchKeys[id] = nil
            previewFiles?.remove(id: id)
        }
        return ids.count
    }

    /// 지금 보드의 변경 번호 (⌘C⌘C 가 첫 ⌘C 때 기억해 두었다가 보드가 실제로 바뀌었는지 본다)
    var pasteboardChangeCount: Int { pasteboard.changeCount }

    /// ⌘C⌘C 이어 붙이기 (clipboard-snippets-ui-8): 지금 보드의 텍스트(두 번째 ⌘C 의 결과)를 `firstPressAt` 이전에 복사한
    /// 마지막 텍스트 클립 뒤에 이어 붙여 보드에 쓰고, 기록에서는 그 둘(직전 클립과 첫 ⌘C 가 만든 항목)을 합친 항목 하나로 바꾼다.
    /// 보드에 텍스트가 없거나, 숨김 표식이 있거나, 이을 직전 클립이 없으면 아무것도 하지 않고 nil.
    /// 합친 내용을 보드에 쓴 것은 자기 쓰기로 표시하고(다른 톡톡 인스턴스 포함) 기록에는 직접 넣는다.
    /// 합치지 않는 경우 (리뷰 D 2·4·9·10·30): 첫 ⌘C 뒤 보드가 그대로(선택 없음·느린 앱), 기록 정책이 텍스트 기록을 허락하지 않음
    /// (톡톡 자기 쓰기·transient·숨김 표식·제외 앱 출처·텍스트 기록 끔), 새 텍스트나 합친 결과가 최대 텍스트 크기를 넘음, 이을 직전 클립 없음.
    @discardableResult
    func mergeCurrentCopy(intoClipCopiedBefore firstPressAt: Date, changedSince changeCount: Int, now: Date = Date()) -> ClipboardEntry? {
        guard let store else { return nil }
        guard pasteboard.changeCount != changeCount else {
            DebugLog.log("clipboard merge: pasteboard unchanged since the first ⌘C, not merged")
            return nil
        }
        let types = pasteboard.types?.map(\.rawValue) ?? []
        let decision = ClipboardPolicy.decide(types: types, sourceBundleID: currentSource()?.bundleID, options: settings.recordingOptions)
        guard case .record(.text) = decision, !PasteboardSnapshot.isConcealed(types: types),
              let current = pasteboard.string(forType: .string), !current.isEmpty else {
            DebugLog.log("clipboard merge: skipped by policy (\(decision))")
            return nil
        }
        // 두 번째 ⌘C 의 결과를 먼저 기록에 반영한다 (타이머 폴링을 기다리지 않게)
        monitor?.poll(now: now)
        store.reloadIfChangedElsewhere()
        guard let previous = CopyMerge.previousTextEntry(in: store.entries, copiedBefore: firstPressAt),
              let previousText = store.text(for: previous.id) else { return nil }
        let merged = CopyMerge.merged(previous: previousText, current: current)
        guard current.utf8.count <= settings.maxTextBytes, merged.utf8.count <= settings.maxTextBytes else {
            DebugLog.log("clipboard merge: \(merged.utf8.count)B exceeds the max text size, not merged")
            return nil
        }
        // 첫 ⌘C(와 두 번째)가 만든 항목: 같은 내용으로 첫 눌림 뒤에 기록된 것
        let currentFingerprint = ClipboardFingerprint.text(current)
        let selectionIDs = store.entries.filter { $0.copiedAt >= firstPressAt && $0.fingerprint == currentFingerprint }.map(\.id)

        pasteboard.clearContents()
        pasteboard.setString(merged, forType: .string)
        ToktokSelfWrite.mark(pasteboard)
        noteSelfWrite()
        let entry = store.add(
            ClipboardStore.NewEntry(kind: .text, fingerprint: ClipboardFingerprint.text(merged), source: currentSource(), text: merged),
            at: now
        )
        let replaced = ([previous.id] + selectionIDs).filter { $0 != entry?.id }
        store.delete(ids: replaced)
        for id in replaced {
            searchKeys[id] = nil
            previewFiles?.remove(id: id)
        }
        return entry
    }

    /// `since` 이후에 복사한 항목 수 (`clear` 결과 줄의 부제)
    func entryCount(copiedSince date: Date) -> Int {
        ClipboardRules.idsCopied(since: date, in: entries).count
    }

    /// 설정(개수·기간)이 바뀌었을 때 바로 정리한다
    func applyRetention() {
        guard let store else { return }
        store.prune(maxCount: settings.maxEntries, maxAge: settings.maxAge(for:), now: Date())
        let alive = Set(store.entries.map(\.id))
        searchKeys = searchKeys.filter { alive.contains($0.key) }
    }
}

/// ⌘V 키 입력 합성 (손쉬운 사용 권한 필요)
enum PasteKeystroke {
    /// kVK_ANSI_V
    private static let keyCodeV: CGKeyCode = 9

    static func send() {
        let source = CGEventSource(stateID: .combinedSessionState)
        // 합성하는 동안 사용자가 누르고 있는 키(⌥↩ 의 ⌥ 등)가 섞이지 않게 한다.
        source?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCodeV, keyDown: isDown)
            event?.flags = .maskCommand
            event?.post(tap: .cgSessionEventTap)
        }
    }
}
