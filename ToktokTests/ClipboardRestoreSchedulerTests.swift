import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 스니펫 붙여넣기의 클립보드 임시 쓰기·복원 테스트 공용 도우미. 이름 붙은 보드만 쓰고 끝나면 놓는다 (일반 클립보드는 건드리지 않는다).
@MainActor
enum SnippetClipboardFixture {
    static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    static func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("toktok.test.\(UUID().uuidString)"))
    }

    /// 사용자의 복사처럼 보드를 바꾼다
    static func copy(_ text: String, to pasteboard: NSPasteboard, extraTypes: [NSPasteboard.PasteboardType] = []) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        for type in extraTypes {
            pasteboard.setData(Data(), forType: type)
        }
    }

    static func types(of pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        pasteboard.types ?? []
    }
}

// MARK: - 복원 예약

/// ClipboardRestoreScheduler: 이어진 임시 쓰기, 그 사이 사용자 복사, 숨김 표식, `{clipboard}` 조회 (SNIP-2, SNIP-10)
@Suite("ClipboardRestoreScheduler", .serialized)
@MainActor
final class ClipboardRestoreSchedulerTests {
    private let pasteboard = SnippetClipboardFixture.makePasteboard()
    private let scheduler: ClipboardRestoreScheduler
    private var restoredCount = 0

    init() {
        scheduler = ClipboardRestoreScheduler(pasteboard: pasteboard, delay: .milliseconds(200))
    }

    deinit {
        pasteboard.releaseGlobally()
    }

    /// 스니펫 경로와 같은 순서: 원래 내용 받기 → 임시 쓰기 → 복원 예약
    private func temporaryWrite(_ text: String) {
        let saved = scheduler.beginTemporaryWrite()
        let changeCount = SnippetText.writeTemporary(text, to: pasteboard)
        scheduler.scheduleRestore(saved, changeCount: changeCount) { [weak self] in self?.restoredCount += 1 }
    }

    @Test func consecutiveTemporaryWritesRestoreOriginal() async throws {
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        temporaryWrite("snip1")
        try await Task.sleep(for: .milliseconds(50))
        temporaryWrite("snip2")
        #expect(pasteboard.string(forType: .string) == "snip2")
        try await Task.sleep(for: .milliseconds(400))
        #expect(pasteboard.string(forType: .string) == "orig", "앞 스니펫이 원래 내용으로 남지 않는다")
        #expect(!SnippetClipboardFixture.types(of: pasteboard).contains(SnippetClipboardFixture.transient))
        #expect(restoredCount == 1, "복원은 한 번만")
        #expect(!scheduler.hasPendingRestore)
    }

    /// 앱이 끝날 때 기다리는 복원은 바로 한다 (leftovers-8): 원래 내용으로 되돌리고 afterRestore 를 부르며, 시간이 다 돼도 두 번 하지 않는다
    @Test func restorePendingNowRestoresImmediatelyOnce() async throws {
        let waits = ManualSleep()
        let scheduler = ClipboardRestoreScheduler(pasteboard: pasteboard, delayProvider: { .seconds(60) }, sleep: { _ in await waits.wait() })
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        let saved = scheduler.beginTemporaryWrite()
        let changeCount = SnippetText.writeTemporary("snip", to: pasteboard)
        var restored = 0
        scheduler.scheduleRestore(saved, changeCount: changeCount) { restored += 1 }
        #expect(scheduler.hasPendingRestore)

        scheduler.restorePendingNow()
        #expect(pasteboard.string(forType: .string) == "orig")
        #expect(restored == 1)
        #expect(!scheduler.hasPendingRestore)

        await waits.release()
        await Task.yield()
        #expect(restored == 1, "기다리던 작업은 끝나도 다시 되돌리지 않는다")
        scheduler.restorePendingNow()
        #expect(restored == 1, "기다리는 것이 없으면 아무 일도 없다")
    }

    /// 사용자가 그 사이 복사했으면 종료 때도 되돌리지 않는다 (시간이 다 된 복원과 같은 규칙)
    @Test func restorePendingNowRespectsUserCopy() {
        let scheduler = ClipboardRestoreScheduler(pasteboard: pasteboard, delayProvider: { .seconds(60) }, sleep: { _ in })
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        let saved = scheduler.beginTemporaryWrite()
        let changeCount = SnippetText.writeTemporary("snip", to: pasteboard)
        var restored = 0
        scheduler.scheduleRestore(saved, changeCount: changeCount) { restored += 1 }
        SnippetClipboardFixture.copy("user", to: pasteboard)
        scheduler.restorePendingNow()
        #expect(pasteboard.string(forType: .string) == "user")
        #expect(restored == 0)
    }

    @Test func userCopyBetweenWritesIsRespected() async throws {
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        temporaryWrite("snip1")
        SnippetClipboardFixture.copy("user", to: pasteboard)
        temporaryWrite("snip2")
        try await Task.sleep(for: .milliseconds(400))
        #expect(pasteboard.string(forType: .string) == "user", "사이에 복사한 내용이 새 원래 내용이다")
        #expect(restoredCount == 1)
    }

    @Test func userCopyAfterWriteIsNotOverwritten() async throws {
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        temporaryWrite("snip1")
        SnippetClipboardFixture.copy("user", to: pasteboard)
        try await Task.sleep(for: .milliseconds(400))
        #expect(pasteboard.string(forType: .string) == "user")
        #expect(restoredCount == 0)
        #expect(!scheduler.hasPendingRestore)
    }

    /// SNIP-10: 비밀번호 관리자가 숨김 표시한 내용은 되살리지 않는다 (관리자의 자동 지우기를 무력화하지 않게). 임시 내용이 그대로 남는다.
    @Test func concealedOriginalIsNotRestored() async throws {
        SnippetClipboardFixture.copy("hunter2", to: pasteboard, extraTypes: [SnippetClipboardFixture.concealed])
        let snapshot = try #require(PasteboardSnapshot.capture(pasteboard))
        #expect(snapshot.isConcealed)
        temporaryWrite("-- sig")
        try await Task.sleep(for: .milliseconds(400))
        #expect(pasteboard.string(forType: .string) == "-- sig", "비밀값을 다시 쓰지 않는다")
        #expect(SnippetClipboardFixture.types(of: pasteboard).contains(SnippetClipboardFixture.transient))
        #expect(!SnippetClipboardFixture.types(of: pasteboard).contains(SnippetClipboardFixture.concealed))
        #expect(restoredCount == 0)

        // 이어진 붙여넣기도 숨김 내용을 이어받아 되돌리지 않는다
        SnippetClipboardFixture.copy("hunter2", to: pasteboard, extraTypes: [SnippetClipboardFixture.concealed])
        temporaryWrite("a")
        temporaryWrite("b")
        try await Task.sleep(for: .milliseconds(400))
        #expect(pasteboard.string(forType: .string) == "b")
        #expect(restoredCount == 0)
    }

    @Test func clipboardPlaceholderSeesOriginalWhileRestoreIsPending() async throws {
        SnippetClipboardFixture.copy("https://orig.example", to: pasteboard)
        #expect(scheduler.currentUserString() == "https://orig.example")
        temporaryWrite("NAME-SNIPPET")
        #expect(scheduler.hasPendingRestore)
        #expect(scheduler.currentUserString() == "https://orig.example", "두 번째 스니펫의 {clipboard} 는 앞 스니펫이 아니다")
        SnippetClipboardFixture.copy("user", to: pasteboard)
        #expect(!scheduler.hasPendingRestore)
        #expect(scheduler.currentUserString() == "user")
    }

    /// 스냅샷을 뜨지 못한 붙여넣기(약속형 등)도 대기 상태는 남겨, 이어진 붙여넣기가 앞 스니펫을 원래 내용으로 되살리지 않게 한다
    @Test func failedSnapshotStillBlocksRestoringPreviousSnippet() async throws {
        pasteboard.clearContents()
        pasteboard.setData(Data([1]), forType: NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"))
        temporaryWrite("snip1")
        temporaryWrite("snip2")
        try await Task.sleep(for: .milliseconds(400))
        #expect(pasteboard.string(forType: .string) == "snip2", "snip1 을 되살리지 않는다")
        #expect(restoredCount == 0)
    }

    /// D-snippets-3: 되살릴 수 없는 형식(dyn.)이 섞여 있어도 그 형식만 빼고 평문·URL 은 되돌린다 (전에는 복원을 통째로 포기했다)
    @Test func dynamicTypeDoesNotStopRestoringTextAndURL() async throws {
        let dynamic = NSPasteboard.PasteboardType("dyn.ah62d4rv4gu8ytoktoktest")
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString("https://example.com/a", forType: .string)
        item.setString("https://example.com/a", forType: .URL)
        item.setData(Data([1, 2, 3]), forType: dynamic)
        pasteboard.writeObjects([item])
        temporaryWrite("-- sig")
        await TestSupport.waitUntil("복원") { self.pasteboard.string(forType: .string) == "https://example.com/a" }
        #expect(pasteboard.string(forType: .URL) == "https://example.com/a")
        #expect(!SnippetClipboardFixture.types(of: pasteboard).contains(dynamic), "dyn. 형식만 뺀다")
        #expect(restoredCount == 1)
    }

    /// D-snippets-3: 상한(32MB)을 넘는 형식이 있어도 그 형식만 빼고 평문은 되돌린다
    @Test func oversizedTypeDoesNotStopRestoringText() async throws {
        let big = NSPasteboard.PasteboardType("com.example.toktok-big")
        pasteboard.clearContents()
        pasteboard.setString("caption", forType: .string)
        pasteboard.setData(Data(count: 40 << 20), forType: big)
        temporaryWrite("-- sig")
        await TestSupport.waitUntil("복원") { self.pasteboard.string(forType: .string) == "caption" }
        #expect(!SnippetClipboardFixture.types(of: pasteboard).contains(big), "상한을 넘는 형식만 뺀다")
        #expect(restoredCount == 1)
    }

    @Test func cancelPendingDropsRestore() async throws {
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        temporaryWrite("snip1")
        scheduler.cancelPending()
        #expect(!scheduler.hasPendingRestore)
        try await Task.sleep(for: .milliseconds(400))
        #expect(pasteboard.string(forType: .string) == "snip1")
        #expect(restoredCount == 0)
    }
}

// MARK: - 스냅샷

/// PasteboardSnapshot: 되살릴 수 없는 형식·상한을 넘는 형식만 빼고 뜬다 (D-snippets-3), 숨김 판정 (SNIP-10)
@Suite("PasteboardSnapshot")
@MainActor
final class PasteboardSnapshotTests {
    private let pasteboard = SnippetClipboardFixture.makePasteboard()

    deinit {
        pasteboard.releaseGlobally()
    }

    @Test func ordinaryContentsRoundTrip() throws {
        let custom = NSPasteboard.PasteboardType("com.example.toktok-test")
        pasteboard.clearContents()
        pasteboard.setString("abc", forType: .string)
        pasteboard.setData(Data([1, 2, 3]), forType: custom)
        let snapshot = try #require(PasteboardSnapshot.capture(pasteboard))
        #expect(!snapshot.isConcealed)
        #expect(snapshot.string == "abc")

        SnippetClipboardFixture.copy("other", to: pasteboard)
        snapshot.restore(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "abc")
        #expect(pasteboard.data(forType: custom) == Data([1, 2, 3]))
    }

    @Test(arguments: ["com.apple.NSFilePromiseItemMetaData", "com.apple.pasteboard.promised-file-url", "com.apple.pasteboard.promised-file-content-type"])
    func promisedFileTypesAreLeftOut(type: String) throws {
        let promised = NSPasteboard.PasteboardType(type)
        pasteboard.clearContents()
        pasteboard.setString("name.txt", forType: .string)
        pasteboard.setData(Data([0]), forType: promised)
        let snapshot = try #require(PasteboardSnapshot.capture(pasteboard), "약속형 형식만 빼고 뜬다")
        #expect(snapshot.leftOut == [.promised: 1])
        #expect(snapshot.string == "name.txt")
        SnippetClipboardFixture.copy("other", to: pasteboard)
        snapshot.restore(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "name.txt")
        #expect(!SnippetClipboardFixture.types(of: pasteboard).contains(promised))

        // 남길 형식이 하나도 없으면 뜨지 않는다 (되돌리지 않는다)
        pasteboard.clearContents()
        pasteboard.setData(Data([0]), forType: promised)
        #expect(PasteboardSnapshot.capture(pasteboard) == nil)
    }

    @Test func dynamicTypesAreLeftOut() throws {
        let dynamic = NSPasteboard.PasteboardType("dyn.ah62d4rv4gu8ytoktoktest")
        pasteboard.clearContents()
        pasteboard.setString("text", forType: .string)
        pasteboard.setData(Data([0]), forType: dynamic)
        try #require(SnippetClipboardFixture.types(of: pasteboard).contains(dynamic), "이름 붙은 보드가 dyn. 형식을 그대로 둔다")
        let snapshot = try #require(PasteboardSnapshot.capture(pasteboard))
        #expect(snapshot.leftOut == [.dynamicType: 1])
        #expect(!snapshot.types.joined().contains(dynamic))
        SnippetClipboardFixture.copy("other", to: pasteboard)
        snapshot.restore(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "text")
        #expect(!SnippetClipboardFixture.types(of: pasteboard).contains(dynamic))

        pasteboard.clearContents()
        pasteboard.setData(Data([0]), forType: dynamic)
        #expect(PasteboardSnapshot.capture(pasteboard) == nil, "dyn. 형식뿐이면 뜨지 않는다")
    }

    @Test func typesOverByteLimitAreLeftOutButTextIsKept() throws {
        let first = NSPasteboard.PasteboardType("com.example.toktok-first")
        let second = NSPasteboard.PasteboardType("com.example.toktok-second")
        pasteboard.clearContents()
        pasteboard.setString("x", forType: .string)
        pasteboard.setData(Data(count: 600), forType: first)
        pasteboard.setData(Data(count: 600), forType: second)
        let snapshot = try #require(PasteboardSnapshot.capture(pasteboard, byteLimit: 1_000))
        let kept = snapshot.types.joined()
        #expect(kept.contains(.string))
        #expect(kept.contains(first), "상한 안에 드는 형식은 남긴다")
        #expect(!kept.contains(second), "상한을 넘기는 형식만 뺀다")
        #expect(snapshot.leftOut == [.tooLarge: 1])

        // 표준 텍스트 형식은 상한보다 커도 남긴다
        let long = String(repeating: "가", count: 100)
        pasteboard.clearContents()
        pasteboard.setString(long, forType: .string)
        pasteboard.setData(Data(count: 5), forType: first)
        let small = try #require(PasteboardSnapshot.capture(pasteboard, byteLimit: 10))
        #expect(small.string == long)
        #expect(!small.types.joined().contains(first))
        #expect(PasteboardSnapshot.defaultByteLimit == 32 * 1024 * 1024)
    }

    @Test func typeOrderIsKeptOnRestore() throws {
        let first = NSPasteboard.PasteboardType("com.example.toktok-first")
        let second = NSPasteboard.PasteboardType("com.example.toktok-second")
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(Data([1]), forType: first)
        item.setString("text", forType: .string)
        item.setData(Data([2]), forType: second)
        pasteboard.writeObjects([item])
        let snapshot = try #require(PasteboardSnapshot.capture(pasteboard))
        #expect(snapshot.types.first?.filter { [first, .string, second].contains($0) } == [first, .string, second], "보드 순서 그대로 뜬다")
        SnippetClipboardFixture.copy("other", to: pasteboard)
        snapshot.restore(to: pasteboard)
        let restored = pasteboard.pasteboardItems?.first?.types.filter { [first, .string, second].contains($0) }
        #expect(restored == [first, .string, second], "첫 형식(원본에 가장 가까운 표현)이 바뀌지 않는다")
        #expect(pasteboard.data(forType: second) == Data([2]))
    }

    /// D-snippets-4: 자동 확장용 스냅샷은 표준 텍스트·URL 형식만 읽는다 (지연 제공일 수 있는 서식·이미지·사설 형식은 읽지 않고 뺀다)
    @Test func standardOnlyScopeReadsOnlyTextAndURLs() throws {
        let custom = NSPasteboard.PasteboardType("com.example.toktok-test")
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString("https://example.com/b", forType: .string)
        item.setString("https://example.com/b", forType: .URL)
        item.setData(ClipboardFixture.rtf("b"), forType: .rtf)
        item.setData(Data([1]), forType: custom)
        pasteboard.writeObjects([item])
        let snapshot = try #require(PasteboardSnapshot.capture(pasteboard, scope: .standardOnly))
        let kept = Set(snapshot.types.joined())
        #expect(kept.isSubset(of: Set(PasteboardSnapshot.standardTypes)))
        #expect(kept.isSuperset(of: [.string, .URL]))
        #expect(Set(snapshot.leftOut.keys) == [.mayBeLazy])
        #expect((snapshot.leftOut[.mayBeLazy] ?? 0) >= 2, "서식·사설 형식 (시스템이 바꿔 주는 UTF-16 평문도) 은 읽지 않는다")
        #expect(try #require(PasteboardSnapshot.capture(pasteboard)).types.joined().contains(.rtf), "기본 범위는 서식도 뜬다")

        pasteboard.clearContents()
        pasteboard.setData(ClipboardFixture.pngData(width: 4, height: 4), forType: .png)
        #expect(PasteboardSnapshot.capture(pasteboard, scope: .standardOnly) == nil, "표준 형식이 없으면 뜨지 않는다")
    }

    @Test func emptyClipboardSnapshotClearsOnRestore() throws {
        pasteboard.clearContents()
        let snapshot = try #require(PasteboardSnapshot.capture(pasteboard), "빈 보드는 빈 스냅샷")
        SnippetClipboardFixture.copy("other", to: pasteboard)
        snapshot.restore(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func concealedMarkerIsDetected() throws {
        #expect(PasteboardSnapshot.isConcealed(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
        #expect(!PasteboardSnapshot.isConcealed(types: ["public.utf8-plain-text"]))
        #expect(!PasteboardSnapshot.isConcealed(types: ["org.nspasteboard.TransientType"]), "임시 표식은 숨김이 아니다")
        SnippetClipboardFixture.copy("hunter2", to: pasteboard, extraTypes: [SnippetClipboardFixture.concealed])
        #expect(PasteboardSnapshot(pasteboard).isConcealed)
        #expect(try #require(PasteboardSnapshot.capture(pasteboard)).isConcealed)
    }
}

// MARK: - 런처 ↩ 붙여넣기

/// PasteSnippetAction: 보드에 쓴 뒤 ⌘V(·{cursor} 의 ←), 자기 쓰기 알림, 이어진 붙여넣기의 복원, 서식 있는 스니펫의 .rtf + .string.
/// 실제 키는 만들지 않고 `post` 로 기록만 한다. 쉬기(`sleep`)도 기록만 하고 바로 돌아온다. 클립보드 기록은 비어 있는 가짜.
@Suite("PasteSnippetAction", .serialized)
@MainActor
final class PasteSnippetActionTests {
    private let directory: URL
    private let defaults = TestSupport.makeDefaults("pasteSnippet")
    private let features: FeatureSettings
    private let settings: SnippetSettings
    private let store: SnippetStore
    private let pasteboard = SnippetClipboardFixture.makePasteboard()
    private let scheduler: ClipboardRestoreScheduler
    private var events: [String] = []
    private var sleeps: [Duration] = []

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        features = FeatureSettings(defaults: defaults.defaults)
        settings = SnippetSettings(defaults: defaults.defaults)
        store = SnippetStore(fileURL: directory.appending(path: "snippets.json", directoryHint: .notDirectory))
        store.snippets = [
            Snippet(id: "sig", keyword: "sig", name: "서명", text: "-- 톡톡"),
            Snippet(id: "quote", keyword: "quote", name: "인용", text: "> {clipboard}"),
            Snippet(id: "wrap", keyword: "wrap", name: "감싸기", text: "<b>{cursor}</b>"),
        ]
        scheduler = ClipboardRestoreScheduler(pasteboard: pasteboard, delay: .milliseconds(150))
    }

    deinit {
        pasteboard.releaseGlobally()
        defaults.cleanup()
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeAction() -> PasteSnippetAction {
        let pasteboard = self.pasteboard
        return PasteSnippetAction(
            store: store,
            features: features,
            settings: settings,
            restoreScheduler: scheduler,
            isTrusted: { true },
            post: { [weak self] keyCode, flags in
                self?.events.append("\(Self.keyName(keyCode, flags)):\(pasteboard.string(forType: .string) ?? "")")
            },
            sleep: { [weak self] duration in self?.sleeps.append(duration) },
            clipboardHistory: .empty,
            onSelfWrite: { [weak self] in self?.events.append("selfWrite:\(pasteboard.string(forType: .string) ?? "")") }
        )
    }

    private static func keyName(_ keyCode: CGKeyCode, _ flags: CGEventFlags) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_V where flags.contains(.maskCommand): "paste"
        case kVK_LeftArrow: "left"
        default: "key\(keyCode)"
        }
    }

    private func item(_ id: String) -> SearchItem {
        SearchItem(id: "snippet:\(id)", title: id, kind: .other, payload: [SnippetPayload.id: id])
    }

    /// perform 뒤 예약한 ⌘V·← 게시가 끝나기를 기다린다
    private func perform(_ id: String, with action: PasteSnippetAction? = nil) async throws {
        let action = action ?? makeAction()
        try await action.perform(item(id))
        await action.keyTask?.value
    }

    @Test func pasteWritesBoardThenPostsAndRestoresOriginal() async throws {
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        try await perform("sig")
        #expect(events == ["selfWrite:-- 톡톡", "paste:-- 톡톡"], "보드를 쓴 뒤 자기 쓰기를 알리고 ⌘V")
        #expect(sleeps == [PasteSnippetAction.defaultPasteDelay], "런처가 닫히기를 기다린 뒤 ⌘V")
        await TestSupport.waitUntil("복원") { self.pasteboard.string(forType: .string) == "orig" }
        #expect(events.last == "selfWrite:orig", "복원 직후에도 자기 쓰기를 알린다")
        #expect(events.count == 3)
    }

    @Test func consecutivePastesRestoreOriginalAndClipboardPlaceholderUsesIt() async throws {
        SnippetClipboardFixture.copy("https://orig.example", to: pasteboard)
        let action = makeAction()
        try await perform("sig", with: action)
        try await perform("quote", with: action)
        #expect(pasteboard.string(forType: .string) == "> https://orig.example", "{clipboard} 는 앞 스니펫이 아니라 원래 내용")
        await TestSupport.waitUntil("복원") { self.pasteboard.string(forType: .string) == "https://orig.example" }
        #expect(!SnippetClipboardFixture.types(of: pasteboard).contains(SnippetClipboardFixture.transient))
    }

    @Test func restoreSettingOffLeavesSnippet() async throws {
        features.snippetRestoresClipboard = false
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        try await perform("sig")
        try await Task.sleep(for: .milliseconds(300))
        #expect(pasteboard.string(forType: .string) == "-- 톡톡")
        #expect(events == ["selfWrite:-- 톡톡", "paste:-- 톡톡"])
    }

    @Test func plainSnippetWritesOnlyStringWithMarkers() async throws {
        try await perform("sig")
        let types = SnippetClipboardFixture.types(of: pasteboard)
        #expect(types.contains(.string))
        #expect(!types.contains(.rtf), "평문 스니펫은 서식을 쓰지 않는다")
        #expect(types.contains(SnippetClipboardFixture.transient))
        #expect(types.contains(ToktokSelfWrite.type))
    }

    @Test func richSnippetWritesRTFAndStringWithPlaceholdersApplied() async throws {
        // RTF 로 오가도 이름이 그대로인 글꼴 (시스템 UI 글꼴은 RTF 에서 다른 이름이 될 수 있다)
        let regular = try #require(NSFont(name: "Helvetica", size: 13))
        let bold = try #require(NSFont(name: "Helvetica-Bold", size: 13))
        let source = NSMutableAttributedString(string: "Hi ", attributes: [.font: regular])
        source.append(NSAttributedString(string: "{clipboard}", attributes: [.font: bold]))
        let rtf = try #require(SnippetRichText.rtfData(source))
        store.snippets.append(Snippet(id: "rich", keyword: "rich", name: "서식", text: source.string, richText: rtf))
        // 글꼴 대체가 없게 ASCII 로 (한글은 Helvetica 에 없어 읽을 때 다른 글꼴로 바뀔 수 있다)
        SnippetClipboardFixture.copy("World", to: pasteboard)

        try await perform("rich")
        let types = SnippetClipboardFixture.types(of: pasteboard)
        #expect(types.contains(.rtf) && types.contains(.string), "서식 있는 스니펫은 .rtf 와 .string 을 함께 쓴다")
        #expect(types.contains(SnippetClipboardFixture.transient) && types.contains(ToktokSelfWrite.type), "임시 표식은 그대로")
        #expect(pasteboard.string(forType: .string) == "Hi World")
        let pasted = try #require(pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) })
        #expect(pasted.string == "Hi World")
        let font = try #require(pasted.attribute(.font, at: 3, effectiveRange: nil) as? NSFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.bold), "바뀐 글자는 자리 표시자 자리의 서식(굵게)을 받는다")
        let regularFont = try #require(pasted.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(!regularFont.fontDescriptor.symbolicTraits.contains(.bold), "앞 글자의 서식은 그대로")
        #expect(events == ["selfWrite:Hi World", "paste:Hi World"])
    }

    @Test func cursorPlaceholderPostsLeftArrowsAfterPaste() async throws {
        try await perform("wrap")
        #expect(pasteboard.string(forType: .string) == "<b></b>", "{cursor} 는 글자로 남지 않는다")
        #expect(events == ["selfWrite:<b></b>", "paste:<b></b>"] + Array(repeating: "left:<b></b>", count: 4),
                "⌘V 뒤에 결과 끝에서부터 센 글자 수(</b> 4글자)만큼 ←")
        #expect(sleeps == [PasteSnippetAction.defaultPasteDelay], "키 이벤트 지연이 0 이면 ← 앞에서 쉬지 않는다")
    }

    @Test func keyEventDelayIsUsedBeforeLeftArrows() async throws {
        settings.keyEventDelayMilliseconds = 100
        try await perform("wrap")
        #expect(sleeps == [PasteSnippetAction.defaultPasteDelay, .milliseconds(100)])
        #expect(events.filter { $0.hasPrefix("left") }.count == 4)
    }

    @Test func withoutPermissionCopiesRenderedTextOnly() async throws {
        let pasteboard = self.pasteboard
        let action = PasteSnippetAction(
            store: store, features: features, settings: settings, restoreScheduler: scheduler,
            isTrusted: { false }, post: { [weak self] _, _ in self?.events.append("posted") },
            sleep: { _ in }, clipboardHistory: .empty,
            onSelfWrite: { [weak self] in self?.events.append("selfWrite:\(pasteboard.string(forType: .string) ?? "")") }
        )
        await #expect(throws: (any Error).self) { try await action.perform(self.item("wrap")) }
        #expect(pasteboard.string(forType: .string) == "<b></b>")
        #expect(events.isEmpty, "키를 보내지 않는다")
    }

    /// 복원 지연은 설정을 복원 예약마다 읽는다 (SnippetSettings.clipboardRestoreDelay).
    /// 실제로 자지 않는다: 가짜 sleep 이 요청받은 시간을 기록하고 바로 돌아온다 (기계가 바빠도 흔들리지 않게).
    @Test func restoreDelayFollowsSettingEachTime() async throws {
        settings.clipboardRestoreDelay = 2
        let settings = self.settings
        let requested = RequestedSleeps()
        let scheduler = ClipboardRestoreScheduler(
            pasteboard: pasteboard,
            delayProvider: { settings.clipboardRestoreDuration },
            sleep: { requested.values.append($0) }
        )
        #expect(scheduler.delay == .seconds(2))

        SnippetClipboardFixture.copy("orig", to: pasteboard)
        let firstSaved = scheduler.beginTemporaryWrite()
        let firstChange = SnippetText.writeTemporary("임시", to: pasteboard)
        scheduler.scheduleRestore(firstSaved, changeCount: firstChange) {}
        await TestSupport.waitUntil("첫 복원") { self.pasteboard.string(forType: .string) == "orig" }
        #expect(requested.values == [.seconds(2)])

        settings.clipboardRestoreDelay = 0.5
        #expect(scheduler.delay == .milliseconds(500), "바꾸면 다음 예약부터")
        let secondSaved = scheduler.beginTemporaryWrite()
        let secondChange = SnippetText.writeTemporary("두 번째", to: pasteboard)
        scheduler.scheduleRestore(secondSaved, changeCount: secondChange) {}
        await TestSupport.waitUntil("두 번째 복원") { self.pasteboard.string(forType: .string) == "orig" }
        #expect(requested.values == [.seconds(2), .milliseconds(500)], "예약마다 그때의 설정으로 기다린다")
    }
}

/// 가짜 sleep 이 요청받은 시간 (복원 예약 순서)
@MainActor
private final class RequestedSleeps {
    var values: [Duration] = []
}

/// 테스트가 풀어 줄 때까지 기다리는 가짜 sleep (실제 시간에 기대지 않게)
actor ManualSleep {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var released = false

    func wait() async {
        if released { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        released = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
