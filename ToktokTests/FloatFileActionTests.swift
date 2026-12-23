import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 임시 폴더의 표본: notes.txt, photo.png(640×480), doc.pdf(US Letter 한 쪽), folder/. 모두 테스트가 만든 파일이다.
private struct FloatFixtures {
    let root: URL
    let text: URL
    let image: URL
    let pdf: URL
    let folder: URL

    init() throws {
        root = try TestSupport.makeTemporaryDirectory()
        text = try SampleFiles.makeText(in: root)
        image = try SampleFiles.makePNG(in: root)
        pdf = try SampleFiles.makePDF(in: root, name: "doc.pdf", pages: 1)
        folder = try SampleFiles.makeFolder(in: root)
    }

    var missing: URL { root.appending(path: "없는 파일.txt") }

    /// 서로 다른 텍스트 파일 `count` 개
    func makeTexts(_ count: Int) throws -> [URL] {
        try (1...count).map { try SampleFiles.makeText(in: root, name: "note-\($0).txt") }
    }

    func item(_ url: URL) -> SearchItem {
        SearchItem(id: "file:" + url.path, title: url.lastPathComponent, kind: .file, path: url.path)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

/// 창을 띄우는 대신 받은 URL 과 미리 읽은 크기만 기록하는 가짜
@MainActor
private final class PresentRecorder {
    private(set) var urls: [URL] = []
    private(set) var sizes: [NSSize?] = []

    var present: FloatFileAction.Presenter {
        { url, size in
            self.urls.append(url)
            self.sizes.append(size)
        }
    }
}

/// HUD 대신 안내 문구만 기록하는 가짜
@MainActor
private final class NoticeRecorder {
    private(set) var messages: [String] = []

    var notify: FloatFileAction.Notifier {
        { self.messages.append($0) }
    }
}

/// 크기 읽기가 어느 스레드에서 불렸는지 (읽기는 메인 밖에서 불린다)
private final class ThreadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Bool] = []

    var onMainThread: [Bool] { lock.withLock { storage } }

    func record() {
        let isMain = Thread.isMainThread
        lock.withLock { storage.append(isMain) }
    }
}

/// 파일 내용·크기·수정 시각 (실행 전후 비교용. URL 의 리소스 값 캐시를 피해 FileManager 로 읽는다)
private struct FileSnapshot: Equatable {
    let data: Data
    let size: Int?
    let modified: Date?

    init(_ url: URL) throws {
        data = try Data(contentsOf: url)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        size = (attributes[.size] as? NSNumber)?.intValue
        modified = attributes[.modificationDate] as? Date
    }
}

/// 실행이 던진 오류의 문구 (던지지 않으면 nil)
@MainActor
private func floatFailureMessage(_ body: () async throws -> Void) async -> String? {
    do {
        try await body()
        return nil
    } catch {
        return error.localizedDescription
    }
}

// MARK: - 액션

@Suite("띄워 두기 액션")
@MainActor
struct FloatFileActionTests {
    @Test func identityAndRegistration() throws {
        let action = FloatFileAction(present: PresentRecorder().present)
        #expect(action.id == "action.float")
        #expect(action.id == FloatFileAction.actionID)
        #expect(action.title == "띄워 두기")
        #expect(action.symbol == "pin.square")
        #expect(action.category == .action)
        #expect(action.shortcutHint == nil)

        // 휠(⌃)과 → 목록이 쓰는 레지스트리에 '폴더로 이동…' 바로 뒤로 등록된다
        let suite = TestSupport.makeDefaults("float")
        defer { suite.cleanup() }
        let ids = ConversionActions.makeAll(settings: DragWheelSettings(defaults: suite.defaults)).map(\.id)
        let moveIndex = try #require(ids.firstIndex(of: "action.moveTo"))
        #expect(ids.firstIndex(of: "action.float") == moveIndex + 1)
        #expect(ids.filter { $0 == "action.float" }.count == 1)
    }

    @Test func handlesExistingFilesAndFoldersOnly() throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let action = FloatFileAction(present: PresentRecorder().present)

        #expect(action.canHandle([files.text]))
        #expect(action.canHandle([files.text, files.image, files.pdf]))
        // 폴더도 받는다 (Quick Look 이 아이콘과 정보를 보인다)
        #expect(action.canHandle([files.folder]))
        #expect(!action.canHandle([]))
        #expect(!action.canHandle([files.missing]))
        #expect(!action.canHandle([files.text, files.missing]))
        #expect(!action.canHandle([try #require(URL(string: "https://example.com/notes.txt"))]))
        // 검색 결과 항목: 경로가 있으면 그 파일로, 없으면 처리하지 않는다
        #expect(action.canHandle(files.item(files.text)))
        #expect(!action.canHandle(SearchItem(id: "web", title: "웹", kind: .file)))
    }

    @Test func performPresentsEachFileInOrderAndProducesNothing() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let recorder = PresentRecorder()
        let action = FloatFileAction(present: recorder.present)

        let outputs = try await action.perform([files.text, files.image])

        #expect(outputs.isEmpty)
        #expect(recorder.urls == [files.text, files.image])
    }

    /// 상한을 넘기면 앞의 8개만 띄우고, 오류를 던지지 않고 안내를 한 번 보인다 (리뷰 H-14·25)
    @Test func performOpensOnlyTheFirstPanelsAboveTheCapAndNoticesOnceWithoutThrowing() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let recorder = PresentRecorder()
        let notices = NoticeRecorder()
        let action = FloatFileAction(present: recorder.present, notify: notices.notify)
        let many = try files.makeTexts(FloatFileAction.maximumPanels + 2)

        let outputs = try await action.perform(many)

        #expect(FloatFileAction.maximumPanels == 8)
        #expect(outputs.isEmpty)
        #expect(recorder.urls == Array(many.prefix(FloatFileAction.maximumPanels)))
        #expect(notices.messages == [FloatFileAction.overflowMessage(total: many.count)])
        #expect(notices.messages == ["10개 중 처음 8개만 띄웠습니다 (한 번에 최대 8개)"])
    }

    @Test func performAtExactlyTheCapSucceedsWithoutNotice() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let recorder = PresentRecorder()
        let notices = NoticeRecorder()
        let action = FloatFileAction(present: recorder.present, notify: notices.notify)
        let exactly = try files.makeTexts(FloatFileAction.maximumPanels)

        let outputs = try await action.perform(exactly)

        #expect(outputs.isEmpty)
        #expect(recorder.urls == exactly)
        #expect(notices.messages.isEmpty)
    }

    /// 창 처음 크기는 메인 스레드 밖에서 읽어 창에 넘긴다 (리뷰 H-13: 느린 볼륨에서 앱이 멈추지 않게)
    @Test func performReadsNaturalSizesOffTheMainThreadAndPassesThemOn() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let recorder = PresentRecorder()
        let threads = ThreadLog()
        let action = FloatFileAction(present: recorder.present, readSize: { url in
            threads.record()
            return FloatContentSize.preferredSize(for: url)
        })

        _ = try await action.perform([files.image, files.pdf, files.text])

        #expect(recorder.urls == [files.image, files.pdf, files.text])
        #expect(recorder.sizes == [NSSize(width: 640, height: 480), NSSize(width: 612, height: 792), nil])
        #expect(threads.onMainThread == [false, false, false])
    }

    /// 크기를 제한 시간 안에 못 읽은 파일은 기다리지 않고 기본 크기(nil)로 띄운다. 나머지 파일은 읽은 크기로.
    @Test func slowSizeReadFallsBackToTheDefaultSizeWithinTheTimeLimit() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let recorder = PresentRecorder()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }   // 막아 둔 읽기를 놓아준다 (결과는 버려진다)
        let slow = files.pdf
        let action = FloatFileAction(
            present: recorder.present,
            readSize: { url in
                guard url == slow else { return FloatContentSize.preferredSize(for: url) }
                _ = gate.wait(timeout: .now() + 10)   // 내려받지 않은 iCloud 파일처럼 오래 걸린다
                return NSSize(width: 1, height: 1)
            },
            sizeTimeout: .milliseconds(500)
        )
        let clock = ContinuousClock()
        let started = clock.now

        _ = try await action.perform([files.image, slow])

        #expect(clock.now - started < .seconds(5), "제한 시간 뒤에는 기다리지 않는다")
        #expect(recorder.urls == [files.image, slow])
        #expect(recorder.sizes == [NSSize(width: 640, height: 480), nil])
    }

    /// 크기를 읽는 동안 취소(HUD 클릭)되면 창을 띄우지 않는다
    @Test func cancellingWhileReadingSizesPresentsNothing() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let recorder = PresentRecorder()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let action = FloatFileAction(
            present: recorder.present,
            readSize: { _ in
                _ = gate.wait(timeout: .now() + 10)
                return nil
            },
            sizeTimeout: .milliseconds(200)
        )

        let task = Task { try await action.perform([files.text]) }
        task.cancel()
        let result = await task.result

        switch result {
        case .success:
            Issue.record("취소돼야 한다")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        #expect(recorder.urls.isEmpty)
    }

    @Test func performRejectsMissingOrEmptyInputWithoutPresenting() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let recorder = PresentRecorder()
        let action = FloatFileAction(present: recorder.present)

        let missing = await floatFailureMessage { _ = try await action.perform([files.text, files.missing]) }
        let empty = await floatFailureMessage { _ = try await action.perform([]) }

        #expect(missing == "파일을 찾을 수 없습니다: 없는 파일.txt")
        #expect(empty == "띄울 파일이 없습니다")
        #expect(recorder.urls.isEmpty)
    }

    @Test func performOnSearchItemPresentsItsFile() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let recorder = PresentRecorder()
        let action = FloatFileAction(present: recorder.present)

        try await action.perform(files.item(files.pdf))

        #expect(recorder.urls == [files.pdf])
    }

    /// 실제 창으로: 파일마다 창 하나, 제목은 파일 이름, 같은 파일은 다시 띄우지 않는다. 원본은 그대로. 띄운 창은 이 테스트 안에서 모두 닫는다.
    /// 창을 키 창으로 만들지 않는다 (`becomesKey: false`): 테스트가 도는 동안 사용자가 치는 키를 가져가지 않게 (리뷰 H-21).
    /// 크기 읽기는 Swift 협력 스레드가 아니라 전용 큐에서 돈다 (막혀도 변환·타이머를 밀지 않게, 리뷰 H V5)
    @Test func sizeReadsRunOnTheDedicatedQueue() async {
        let labels = LabelBox()
        let urls = [URL(fileURLWithPath: "/tmp/a.png"), URL(fileURLWithPath: "/tmp/b.pdf")]
        let sizes = await FloatContentSize.preferredSizes(for: urls, within: .seconds(5)) { _ in
            labels.append(String(cString: __dispatch_queue_get_label(nil)))
            return NSSize(width: 10, height: 20)
        }
        #expect(sizes == [NSSize(width: 10, height: 20), NSSize(width: 10, height: 20)])
        #expect(labels.all == [FloatContentSize.readQueueLabel, FloatContentSize.readQueueLabel])
    }

    @Test func performWithRealPanelsOpensOnePerFileAndLeavesFilesUntouched() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let before = try [FileSnapshot(files.text), FileSnapshot(files.image)]
        let action = FloatFileAction(present: { url, size in
            FloatPanelController.present(url, preferredSize: size, becomesKey: false)
        })
        let ours: () -> [FloatPanelController] = {
            FloatPanelController.openControllers.filter { [files.text, files.image].contains($0.url) }
        }
        defer { ours().forEach { $0.close() } }

        _ = try await action.perform([files.text, files.image])
        _ = try await action.perform([files.text])

        let opened = ours()
        #expect(opened.map(\.url) == [files.text, files.image])
        #expect(opened.map(\.panel.title) == ["notes.txt", "photo.png"])
        #expect(opened.allSatisfy({ $0.panel.isVisible }), "키 창이 되지 않아도 창은 보인다")
        // 이어 띄운 창은 겹치지 않게 비켜 놓인다
        if opened.count == 2 {
            #expect(opened[0].panel.frame.origin != opened[1].panel.frame.origin)
        }
        #expect(!opened.contains(where: { $0.panel.isKeyWindow }))

        opened.forEach { $0.close() }

        #expect(ours().isEmpty)
        #expect(opened.allSatisfy({ $0.isClosed && !$0.panel.isVisible }))
        #expect(try [FileSnapshot(files.text), FileSnapshot(files.image)] == before)
    }
}

// MARK: - 창 크기·위치

@Suite("띄워 두기 창 배치")
struct FloatPanelLayoutTests {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func largeContentShrinksIntoTheScreenFractionKeepingAspect() {
        let frame = FloatPanelLayout.contentFrame(preferredSize: NSSize(width: 4000, height: 3000), visibleFrame: screen, cascadeIndex: 0)

        #expect(frame.width <= screen.width * FloatPanelLayout.maximumScreenFraction)
        #expect(frame.height <= screen.height * FloatPanelLayout.maximumScreenFraction)
        #expect(frame.size == NSSize(width: 720, height: 540))
        #expect(screen.contains(frame))
        #expect(frame.maxY <= screen.maxY - FloatPanelLayout.titlebarAllowance)
    }

    @Test func smallContentKeepsItsSizeAndTinyContentGrowsToTheMinimum() {
        #expect(FloatPanelLayout.contentSize(fitting: NSSize(width: 300, height: 200), in: screen) == NSSize(width: 300, height: 200))
        #expect(FloatPanelLayout.contentSize(fitting: NSSize(width: 50, height: 40), in: screen) == FloatPanelLayout.minimumContentSize)
        #expect(FloatPanelLayout.contentSize(fitting: NSSize(width: 1000, height: 10), in: screen).height == FloatPanelLayout.minimumContentSize.height)
    }

    @Test func unknownOrInvalidSizeUsesTheDefault() {
        for preferred in [nil, NSSize.zero, NSSize(width: -10, height: 20), NSSize(width: CGFloat.nan, height: 300)] {
            #expect(FloatPanelLayout.contentSize(fitting: preferred, in: screen) == FloatPanelLayout.defaultContentSize)
        }
    }

    @Test func firstPanelIsCenteredBelowTheTitlebarAllowance() {
        let frame = FloatPanelLayout.contentFrame(preferredSize: NSSize(width: 300, height: 200), visibleFrame: screen, cascadeIndex: 0)
        let top = screen.maxY - FloatPanelLayout.titlebarAllowance

        #expect(frame.origin == NSPoint(x: 570, y: ((screen.minY + top) / 2 - 100).rounded(.down)))
    }

    @Test func successivePanelsCascadeDownRightAndWrapAfterACycle() {
        let size = NSSize(width: 300, height: 200)
        let first = FloatPanelLayout.contentFrame(preferredSize: size, visibleFrame: screen, cascadeIndex: 0)
        let second = FloatPanelLayout.contentFrame(preferredSize: size, visibleFrame: screen, cascadeIndex: 1)
        let third = FloatPanelLayout.contentFrame(preferredSize: size, visibleFrame: screen, cascadeIndex: 2)
        let wrapped = FloatPanelLayout.contentFrame(preferredSize: size, visibleFrame: screen, cascadeIndex: FloatPanelLayout.cascadeCycle)

        #expect(second.origin == NSPoint(x: first.minX + FloatPanelLayout.cascadeStep, y: first.minY - FloatPanelLayout.cascadeStep))
        #expect(third.origin == NSPoint(x: first.minX + 2 * FloatPanelLayout.cascadeStep, y: first.minY - 2 * FloatPanelLayout.cascadeStep))
        #expect(wrapped == first)
        #expect(FloatPanelLayout.cascadeSteps(for: -1) == FloatPanelLayout.cascadeCycle - 1)
    }

    @Test func everyCascadeStaysInsideAnOffsetScreen() {
        // 왼쪽 아래가 원점이 아닌 두 번째 화면, 화면을 거의 채우는 내용
        let secondary = NSRect(x: 1440, y: -300, width: 1280, height: 800)
        for index in 0..<FloatPanelLayout.cascadeCycle {
            let frame = FloatPanelLayout.contentFrame(preferredSize: NSSize(width: 5000, height: 5000), visibleFrame: secondary, cascadeIndex: index)
            #expect(secondary.contains(frame), "순번 \(index)")
            #expect(frame.maxY <= secondary.maxY - FloatPanelLayout.titlebarAllowance, "순번 \(index)")
        }
    }

    @Test func opacityIsClampedToItsRange() {
        #expect(FloatPanelLayout.clampedOpacity(0.1) == 0.3)
        #expect(FloatPanelLayout.clampedOpacity(0.55) == 0.55)
        #expect(FloatPanelLayout.clampedOpacity(1.5) == 1.0)
        #expect(FloatPanelLayout.clampedOpacity(.nan) == 1.0)
    }

    @Test func escapeAndCommandWCloseButOtherKeysDoNot() {
        #expect(FloatPanelKeys.closes(keyCode: 53, modifiers: [], characters: "\u{1b}"))
        #expect(FloatPanelKeys.closes(keyCode: 13, modifiers: .command, characters: "w"))
        // 한글 입력 중의 ⌘W (문자는 ㅈ, 키 자리는 W)
        #expect(FloatPanelKeys.closes(keyCode: 13, modifiers: .command, characters: "ㅈ"))
        #expect(!FloatPanelKeys.closes(keyCode: 53, modifiers: .option, characters: "\u{1b}"))
        #expect(!FloatPanelKeys.closes(keyCode: 13, modifiers: [], characters: "w"))
        #expect(!FloatPanelKeys.closes(keyCode: 13, modifiers: [.command, .shift], characters: "w"))
        #expect(!FloatPanelKeys.closes(keyCode: 0, modifiers: .command, characters: "a"))
    }
}

// MARK: - 내용 크기·창·끌어 내보내기

@Suite("띄워 두기 창")
@MainActor
struct FloatPanelControllerTests {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func preferredSizeComesFromFileMetadata() throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let movie = files.root.appending(path: "clip.mov")
        try Data().write(to: movie)

        #expect(FloatContentSize.preferredSize(for: files.image) == NSSize(width: 640, height: 480))
        #expect(FloatContentSize.preferredSize(for: files.pdf) == NSSize(width: 612, height: 792))
        #expect(FloatContentSize.preferredSize(for: files.folder) == FloatContentSize.folderSize)
        #expect(FloatContentSize.preferredSize(for: movie) == FloatContentSize.movieSize)
        #expect(FloatContentSize.preferredSize(for: files.text) == nil)
    }

    /// 보이지 않는 창을 만들어 설정만 본다. 만든 창은 이 테스트 안에서 닫는다.
    @Test func panelFloatsOnAllSpacesWithTheFileNameAndFittedFrame() throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let before = try FileSnapshot(files.image)
        let controller = FloatPanelController(url: files.image, preferredSize: NSSize(width: 640, height: 480), visibleFrame: screen, cascadeIndex: 0)
        defer { controller.close() }
        let panel = controller.panel

        #expect(panel.title == "photo.png")
        #expect(panel.level == .floating)
        #expect(panel.isFloatingPanel)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(!panel.hidesOnDeactivate)
        #expect(!panel.isReleasedWhenClosed)
        #expect(panel.styleMask.isSuperset(of: [.titled, .closable, .resizable, .nonactivatingPanel]))
        #expect(panel.contentMinSize == FloatPanelLayout.minimumContentSize)
        #expect(panel.titlebarAccessoryViewControllers.count == 2)
        #expect(controller.showsQuickLookPreview)
        let expected = FloatPanelLayout.contentFrame(preferredSize: NSSize(width: 640, height: 480), visibleFrame: screen, cascadeIndex: 0)
        #expect(panel.contentRect(forFrameRect: panel.frame) == expected)
        // 보이기 전에는 떠 있는 창 목록에 없다
        #expect(!FloatPanelController.openControllers.contains(where: { $0 === controller }))

        controller.close()

        #expect(controller.isClosed)
        #expect(try FileSnapshot(files.image) == before)
    }

    @Test func opacityFollowsTheControlWithinItsRange() throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let controller = FloatPanelController(url: files.text, preferredSize: nil, visibleFrame: screen, cascadeIndex: 0)
        defer { controller.close() }

        #expect(controller.opacity == 1)
        controller.setOpacity(0.5)
        #expect(abs(controller.opacity - 0.5) < 0.001)
        controller.setOpacity(0.05)
        #expect(abs(controller.opacity - FloatPanelLayout.opacityRange.lowerBound) < 0.001)
    }

    @Test func escapeKeyClosesThePanel() throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let controller = FloatPanelController(url: files.text, preferredSize: nil, visibleFrame: screen, cascadeIndex: 0)
        defer { controller.close() }
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: controller.panel.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))

        controller.panel.sendEvent(escape)

        #expect(controller.isClosed)
    }

    @Test func dragHandleExportsTheFileURLAsCopyOnly() throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let handle = FloatDragHandleView(url: files.pdf)

        #expect((handle.makeDraggingItem().item as? URL) == files.pdf)
        #expect(FloatDragHandleView.operationMask(for: .outsideApplication) == .copy)
        #expect(FloatDragHandleView.operationMask(for: .withinApplication) == .copy)
        #expect(!handle.mouseDownCanMoveWindow)
    }
}

// MARK: - 상한 안내가 실행 경로마다 한 번만 보이는지

/// '처음 8개만 띄웠습니다' 는 검색창에서도 휠(ConversionRunner)에서도 한 번만 보인다 (리뷰 H-14·25).
/// HUD 는 띄우지 않는다: `ConversionRunner.$presenterFactory` 에 기록용 표시 수단을 끼우고, 창 대신 기록용 표시기를 쓴다.
/// 검색창 패널도 띄우지 않는다 (show 는 키 입력을 가져가므로): 첫 창이 key 를 가져가 검색창이 이미 닫힌 상태가 바로 문제의 상황이다.
@Suite("띄워 두기 상한 안내", .serialized)
@MainActor
struct FloatOverflowNoticeTests {
    /// 런처가 닫힌 채 끝난 실패가 가는 알림 통로의 기록 (`LauncherController.notifyFailure`)
    private final class FailureNoticeLog {
        var posted: [String] = []
    }

    private func makeLauncher(in directory: URL, notices: FailureNoticeLog) -> LauncherController {
        let store = TestSupport.makeSettings()
        let usage = TestSupport.makeUsageStore(in: directory)
        let coordinator = SearchCoordinator(providers: [], usageStore: usage, settings: store)
        return LauncherController(
            coordinator: coordinator, actions: ActionRegistry(), usageStore: usage, settings: store,
            notifyFailure: { title, message in notices.posted.append("\(title): \(message)") }
        )
    }

    /// 실행 경로에서 보인 상한 안내의 수
    private func overflowNoticeCount(in log: PresenterLog, total: Int) -> Int {
        let message = FloatFileAction.overflowMessage(total: total)
        return log.presenters.flatMap(\.events).filter { event in
            switch event {
            case .success(let text, _), .failure(let text, _), .cancelled(let text, _): return text.contains(message)
            case .dismissed: return false
            }
        }.count
    }

    /// 파일 버퍼의 9개에 검색창에서 '띄워 두기' → 8개를 띄우고, 안내는 HUD 로 한 번 (검색창 오류 줄은 쓰지 않는다)
    @Test func launcherBufferOfNineFilesPresentsEightAndShowsTheNoticeOnce() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let notices = FailureNoticeLog()
        let controller = makeLauncher(in: files.root, notices: notices)
        let recorder = PresentRecorder()
        let float = FloatFileAction(present: recorder.present)   // 안내는 기본 경로(ConversionRunner 의 표시 수단)로
        let many = try files.makeTexts(FloatFileAction.maximumPanels + 1)
        let buffer = FileBuffer(entries: many.map { FileBuffer.Entry(path: $0.path, title: $0.lastPathComponent) })
        let action = BufferedFileAction.wrap(float, urls: buffer.urls)
        let log = PresenterLog()

        log.run { controller.perform(action, on: buffer.item) }
        await TestSupport.waitUntil("8개를 띄우고 안내") {
            recorder.urls.count == FloatFileAction.maximumPanels && !log.presenters.isEmpty
        }
        try await Task.sleep(for: .milliseconds(200))   // 늦게 오는 두 번째 안내·오류가 없는지 잠깐 더 본다

        #expect(recorder.urls == Array(many.prefix(FloatFileAction.maximumPanels)))
        #expect(log.presenters.count == 1)
        #expect(log.presenters.first?.title == FloatFileAction.actionTitle)
        #expect(log.presenters.first?.events == [.failure(FloatFileAction.overflowMessage(total: many.count), [])])
        #expect(overflowNoticeCount(in: log, total: many.count) == 1)
        #expect(controller.shownErrorMessage == nil)
        // 런처가 닫힌 뒤 끝난 실패는 알림으로 간다 (LauncherController.notifyFailure): 안내가 그 통로로 한 번 더 가지 않는다
        #expect(notices.posted.isEmpty)
    }

    /// 휠과 같은 실행 경로(ConversionRunner.run)에서는 안내가 그 실행 HUD 의 한 줄로 한 번만 보인다 (안내 HUD 를 따로 띄우지 않는다)
    @Test func runnerPathShowsTheNoticeExactlyOnce() async throws {
        let files = try FloatFixtures()
        defer { files.remove() }
        let recorder = PresentRecorder()
        let float = FloatFileAction(present: recorder.present)
        let many = try files.makeTexts(FloatFileAction.maximumPanels + 2)
        let log = PresenterLog()

        let task = log.run { ConversionRunner.run(float, on: many, near: .zero) }
        await task?.value

        #expect(recorder.urls == Array(many.prefix(FloatFileAction.maximumPanels)))
        #expect(overflowNoticeCount(in: log, total: many.count) == 1)
        // 휠처럼 진행 HUD 로 실행하면 안내는 그 HUD 한 줄에 붙는다 (안내 HUD 를 따로 띄우지 않는다)
        #expect(log.presenters.count == 1)
        #expect(log.presenters.flatMap(\.failureMessages).isEmpty)
        #expect(log.presenters.first?.events == [.success("완료 · \(many.count)개 · " + FloatFileAction.overflowMessage(total: many.count), [])])
    }
}

/// 여러 스레드에서 글을 모으는 상자 (잠금으로 보호)
private final class LabelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var labels: [String] = []
    var all: [String] { lock.withLock { labels } }
    func append(_ label: String) { lock.withLock { labels.append(label) } }
}
