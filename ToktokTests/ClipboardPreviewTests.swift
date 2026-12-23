import AppKit
import Darwin
import Foundation
import Testing
import ToktokCore
@testable import Toktok

// 클립 전체 내용 미리보기 (F-13, 백로그 clipboard-snippets-ui-2): ⌘L 전체 텍스트, Quick Look·→ 미리보기 파일, 부제 줄 수.
// 임시 폴더의 기록 저장소와 임시 미리보기 폴더만 쓴다 (실제 클립보드·기록·$TMPDIR/toktok-quicklook 은 건드리지 않는다).

@Suite("Clipboard 미리보기")
@MainActor
struct ClipboardPreviewTests {
    let history: ClipboardHistory
    let previewDirectory: URL
    let files: ClipboardPreviewFiles
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        history = ClipboardHistory(
            settings: ClipboardFixture.makeSettings(),
            directory: try TestSupport.makeTemporaryDirectory(),
            pasteboard: ClipboardFixture.makePasteboard(),
            currentSource: { nil }
        )
        previewDirectory = try TestSupport.makeTemporaryDirectory().appending(path: "quicklook/4242", directoryHint: .isDirectory)
        files = ClipboardPreviewFiles(history: history, directory: previewDirectory)
    }

    private func item(for entry: ClipboardEntry) -> SearchItem {
        ClipboardProvider.item(for: entry, now: t0, homeDirectory: nil)
    }

    private func addText(_ text: String) throws -> ClipboardEntry {
        let store = try #require(history.store)
        return try #require(store.add(ClipboardFixture.textEntry(text), at: t0))
    }

    // MARK: - payload 와 ⌘L

    @Test func shortTextCarriesFullTextForLargeType() throws {
        let entry = try addText("첫 줄\n둘째 줄\n셋째 줄")
        let clip = item(for: entry)
        #expect(clip.title == "첫 줄")
        #expect(clip.payload[LargeTypePayload.text] == "첫 줄\n둘째 줄\n셋째 줄")
        #expect(LargeTypeAction.text(for: clip) == "첫 줄\n둘째 줄\n셋째 줄", "⌘L 이 첫 줄만이 아니라 전체를 보인다")
        #expect(clip.subtitle?.hasSuffix(" · 3줄 · 13자") == true, "부제: \(clip.subtitle ?? "")")
    }

    @Test func longTextIsReadLazilyOnlyWhenLargeTypeRuns() throws {
        let long = String(repeating: "가나다라마바사\n", count: 3000) + "끝" // 24,001자 > 요약 20,000자
        let entry = try addText(long)
        #expect(!entry.hasFullTextPreview)
        let clip = item(for: entry)
        #expect(clip.payload[LargeTypePayload.text] == nil, "검색 결과에는 전체 텍스트를 싣지 않는다")
        #expect(clip.subtitle?.contains("줄 이상") == true)

        var reads: [String] = []
        let store = try #require(history.store)
        let action = LargeTypeAction(features: FeatureSettings(defaults: TestSupport.makeDefaults("largetype").defaults)) { id in
            reads.append(id)
            return store.text(for: id)
        }
        #expect(action.canHandle(clip))
        #expect(reads.isEmpty, "canHandle 은 저장소를 읽지 않는다")
        let shown = action.displayText(for: clip)
        #expect(reads == [entry.id])
        #expect(shown.hasPrefix("가나다라마바사\n가나다라마바사"))
        #expect(shown.hasSuffix("… (전체 24,001자)"), "아주 긴 텍스트는 앞부분만")
        #expect(shown.count < LargeTypeAction.clipboardCharacterLimit + 40)
    }

    @Test func largeTypeDisplayTextRules() {
        let action = LargeTypeAction(features: FeatureSettings(defaults: TestSupport.makeDefaults("largetype2").defaults)) { _ in "  전체 내용\n두 줄  " }
        let lazy = SearchItem(id: "clip:x", title: "전체 내용", kind: .clipboard, payload: [
            ClipboardPayload.entryID: "x", ClipboardPayload.kind: ClipboardContentKind.text.rawValue,
        ])
        #expect(action.displayText(for: lazy) == "전체 내용\n두 줄")
        // 이미지·파일 클립은 제목 (저장소를 읽지 않는다)
        let image = SearchItem(id: "clip:i", title: "이미지 10×10", kind: .clipboard, payload: [
            ClipboardPayload.entryID: "i", ClipboardPayload.kind: ClipboardContentKind.image.rawValue,
        ])
        #expect(action.displayText(for: image) == "이미지 10×10")
        // 클립이 아닌 항목은 예전 규칙 그대로
        #expect(action.displayText(for: SearchItem(id: "a", title: "제목", kind: .other, payload: [LargeTypePayload.text: " 7 "])) == "7")
        // 저장소에서 못 읽으면 제목
        let missing = LargeTypeAction(features: FeatureSettings(defaults: TestSupport.makeDefaults("largetype3").defaults)) { _ in nil }
        #expect(missing.displayText(for: lazy) == "전체 내용")
        #expect(LargeTypeAction.limited("abc", limit: 2) == "ab\n… (전체 3자)")
        #expect(LargeTypeAction.limited("ab", limit: 2) == "ab")
    }

    // MARK: - Quick Look·→ 미리보기 파일

    @Test func textClipIsWrittenOnceToPrivateTempFile() throws {
        let entry = try addText("비밀 메모\n두 번째 줄")
        let clip = item(for: entry)
        let url = try #require(files.url(for: clip))
        #expect(url.deletingLastPathComponent().standardizedFileURL == previewDirectory.standardizedFileURL)
        #expect(url.lastPathComponent == "\(entry.id).txt")
        #expect(try String(contentsOf: url, encoding: .utf8) == "비밀 메모\n두 번째 줄")
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "사용자만 읽는다")

        // 같은 항목은 다시 쓰지 않고 같은 파일을 준다
        try Data("표식".utf8).write(to: url)
        #expect(files.url(for: clip) == url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "표식")

        // 런처를 숨기면(removeAll) 폴더째 지운다. 다시 부르면 새로 쓴다.
        files.removeAll()
        #expect(!FileManager.default.fileExists(atPath: previewDirectory.path))
        let again = try #require(files.url(for: clip))
        #expect(try String(contentsOf: again, encoding: .utf8) == "비밀 메모\n두 번째 줄")
        files.removeAll()
        files.removeAll() // 없으면 아무 일도 하지 않는다
    }

    @Test func longTextClipFileHasTheWholeText() throws {
        let long = String(repeating: "0123456789\n", count: 2500) // 27,500자
        let entry = try addText(long)
        let url = try #require(files.url(for: item(for: entry)))
        #expect(try String(contentsOf: url, encoding: .utf8) == long, "요약(2만 자)이 아니라 전체")
        files.removeAll()
    }

    @Test func imageAndFileClipsUseExistingFiles() throws {
        let store = try #require(history.store)
        let png = ClipboardFixture.pngData(width: 8, height: 8)
        let image = try #require(store.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:1", imagePNG: png, imageWidth: 8, imageHeight: 8), at: t0))
        #expect(files.url(for: item(for: image)) == store.imageURL(id: image.id))

        let folder = try TestSupport.makeTemporaryDirectory()
        let existing = folder.appending(path: "있음.txt")
        try Data("x".utf8).write(to: existing)
        let fileClip = try #require(store.add(ClipboardStore.NewEntry(
            kind: .files, fingerprint: "f:1", filePaths: [folder.appending(path: "없음.txt").path, existing.path]
        ), at: t0.addingTimeInterval(1)))
        #expect(files.url(for: item(for: fileClip))?.path == existing.path, "처음으로 있는 파일")

        let gone = try #require(store.add(ClipboardStore.NewEntry(kind: .files, fingerprint: "f:2", filePaths: ["/nonexistent/toktok/a"]), at: t0.addingTimeInterval(2)))
        #expect(files.url(for: item(for: gone)) == nil)
        #expect(!FileManager.default.fileExists(atPath: previewDirectory.path), "이미지·파일 클립은 임시 파일을 쓰지 않는다")
    }

    @Test func nonClipItemsAndGuideRowHaveNoClipboardFile() {
        #expect(files.url(for: SearchItem(id: "clip:empty", title: "비어 있음", kind: .clipboard, payload: [ClipboardPayload.info: "empty"])) == nil)
        #expect(files.url(for: TestSupport.fileItem("a.txt")) == nil)
        let unsafeID = SearchItem(id: "clip:../x", title: "x", kind: .clipboard, payload: [
            ClipboardPayload.entryID: "../x", ClipboardPayload.kind: ClipboardContentKind.text.rawValue, LargeTypePayload.text: "x",
        ])
        #expect(files.url(for: unsafeID) == nil, "파일 이름으로 쓸 수 없는 ID")
        #expect(ClipboardPreviewFiles.fileName(for: "3F2504E0-4F89-11D3-9A0C-0305E82C3301") == "3F2504E0-4F89-11D3-9A0C-0305E82C3301.txt")
        #expect(ClipboardPreviewFiles.fileName(for: "a/b") == nil)
    }

    @Test func quickLookAndThumbnailUseTheClipboardFile() throws {
        let entry = try addText("미리보기")
        let clip = item(for: entry)
        let url = try #require(QuickLookController.previewURL(for: clip, clipboardFiles: files))
        #expect(url.lastPathComponent == "\(entry.id).txt")
        #expect(FilePreviewThumbnail.previewPath(for: clip, clipboardFiles: files) == url.path)
        // 파일 항목은 예전처럼 경로
        let folder = try TestSupport.makeTemporaryDirectory()
        let path = folder.appending(path: "a.txt")
        try Data("a".utf8).write(to: path)
        let file = SearchItem(id: "file:\(path.path)", title: "a.txt", kind: .textFile, path: path.path)
        #expect(QuickLookController.previewURL(for: file, clipboardFiles: files)?.path == path.path)
        #expect(FilePreviewThumbnail.previewPath(for: file, clipboardFiles: files) == path.path)
        files.removeAll()
    }

    @Test func actionListPreviewAppliesToClipItems() throws {
        let text = item(for: try addText("t"))
        let image = item(for: ClipboardEntry(id: "i", kind: .image, copiedAt: t0, fingerprint: "i"))
        let filesClip = item(for: ClipboardEntry(id: "f", kind: .files, copiedAt: t0, fingerprint: "f", filePaths: ["/tmp/a"]))
        #expect(LauncherViewModel.canPreview(text))
        #expect(LauncherViewModel.canPreview(image))
        #expect(LauncherViewModel.canPreview(filesClip))
        #expect(!LauncherViewModel.canPreview(SearchItem(id: "clip:empty", title: "비어 있음", kind: .clipboard, payload: [ClipboardPayload.info: "empty"])))
    }

    @Test func sweepRemovesFoldersNotOwnedByARunningToktok() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        for name in ["100", "200", "notapid"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }
        ClipboardPreviewFiles.sweepStale(root: root) { $0 == 200 }
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        #expect(left == ["200", "notapid"])
    }

    /// 살아 있어도 톡톡이 아니면(끝난 뒤 PID 가 다른 프로세스에 다시 쓰였다) 남은 폴더로 본다
    @Test func toktokProcessRule() {
        let me = getpid()
        #expect(ClipboardPreviewFiles.isToktokProcess(me, bundleID: { _ in ClipboardPreviewFiles.toktokBundleID }))
        #expect(!ClipboardPreviewFiles.isToktokProcess(me, bundleID: { _ in "com.example.other" }), "PID 재사용")
        #expect(!ClipboardPreviewFiles.isToktokProcess(me, bundleID: { _ in nil }), "앱이 아닌 프로세스")
        // 없는 PID 는 번들 ID 를 묻지 않고 아니다
        var asked = false
        #expect(!ClipboardPreviewFiles.isToktokProcess(99_999_999, bundleID: { _ in asked = true; return ClipboardPreviewFiles.toktokBundleID }))
        #expect(!asked)
        // 테스트 host 는 톡톡 앱이다
        #expect(ClipboardPreviewFiles.isToktokProcess(me))
    }

    /// 런처를 숨긴 뒤(setActive(false))에 늦게 도는 썸네일·미리보기 작업은 텍스트 파일을 다시 쓰지 않는다
    @Test func noTextFileIsWrittenWhileLauncherIsHidden() throws {
        let entry = try addText("숨긴 뒤")
        let clip = item(for: entry)
        _ = try #require(files.url(for: clip))
        files.setActive(false)
        #expect(!FileManager.default.fileExists(atPath: previewDirectory.path), "숨길 때 지운다")
        #expect(files.url(for: clip) == nil)
        #expect(FilePreviewThumbnail.previewPath(for: clip, clipboardFiles: files) == nil)
        #expect(!FileManager.default.fileExists(atPath: previewDirectory.path), "숨은 동안 다시 쓰지 않는다")
        files.setActive(true)
        let url = try #require(files.url(for: clip))
        #expect(FileManager.default.fileExists(atPath: url.path), "다시 보이면 쓴다")
        files.removeAll()
    }

    /// 기록에서 지우면(⌘⌫·전체 삭제) 그 클립의 미리보기 임시 파일도 지운다
    @Test func deletingFromHistoryRemovesPreviewFiles() throws {
        let first = try addText("첫째")
        let second = try addText("둘째")
        let firstURL = try #require(files.url(for: item(for: first)))
        let secondURL = try #require(files.url(for: item(for: second)))
        #expect(history.previewFiles === files)

        history.delete(entryID: first.id)
        #expect(!FileManager.default.fileExists(atPath: firstURL.path))
        #expect(FileManager.default.fileExists(atPath: secondURL.path))
        files.remove(id: first.id) // 이미 없으면 아무 일도 하지 않는다

        history.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: previewDirectory.path))
    }
}

/// 제품 경로: 클립보드 핫키가 부르는 `LauncherController.show(source:query:)` 와 숨길 때의 미리보기 파일 정리.
/// 패널이 잠깐 화면에 떴다가 바로 숨는다.
@Suite("LauncherController 클립보드 뷰어 열기")
@MainActor
struct LauncherClipboardShowTests {
    @Test func showWithQueryOpensViewerWithoutRestoringAndCleansUpOnHide() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = TestSupport.makeSettings()
        settings.storeQueryHistory = true
        settings.restoreLastQuery = true
        settings.queryHistory.record("지난 검색")
        let usage = TestSupport.makeUsageStore(in: directory)
        let statistics = UsageStatistics(fileURL: directory.appending(path: "stats.json"))
        let coordinator = SearchCoordinator(providers: [], usageStore: usage, settings: settings)
        var previewStates: [Bool] = []
        let controller = LauncherController(
            coordinator: coordinator, actions: ActionRegistry(), usageStore: usage, settings: settings,
            statistics: statistics, setPreviewFilesActive: { previewStates.append($0) }
        )
        defer { controller.hide() }

        controller.show(source: .clipboardHotkey, query: "clip ")
        #expect(controller.isVisible)
        #expect(controller.currentQuery == "clip ", "5분 안의 마지막 입력을 되살리지 않고 뷰어 키워드로 연다")
        #expect(controller.searchFieldText == "clip ")
        #expect(statistics.ledger.totals()[.panelClipboardHotkey] == 1)

        // 보이는 중에 다시 부르면 질의만 바뀐다 (통계는 열 때 한 번)
        controller.setQuery("safari")
        controller.show(source: .clipboardHotkey, query: "kb ")
        #expect(controller.currentQuery == "kb ")
        #expect(controller.searchFieldText == "kb ")
        #expect(statistics.ledger.totals()[.panelClipboardHotkey] == 1)

        #expect(previewStates == [true], "보일 때 한 번 쓰기 허용 (보이는 중 재호출은 다시 부르지 않는다)")
        controller.hide()
        #expect(!controller.isVisible)
        #expect(previewStates == [true, false], "숨길 때 클립 미리보기 임시 파일을 막고 지운다")
        controller.hide()
        #expect(previewStates == [true, false], "이미 숨었으면 다시 부르지 않는다")

        // 질의 없이 열면 예전처럼 마지막 입력을 되살린다 (위에서 닫을 때 남은 기록 대신 새로 하나 남긴다)
        settings.queryHistory.record("지난 검색")
        controller.show(source: .doubleTap)
        #expect(controller.currentQuery == "지난 검색")
        controller.hide()
        #expect(previewStates == [true, false, true, false])
    }
}
