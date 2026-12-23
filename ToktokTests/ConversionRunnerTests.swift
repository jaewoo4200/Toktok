import AppKit
import Foundation
import ImageIO
import Testing
import ToktokCore
@testable import Toktok

// 변환 실행 수명주기 (WHEEL-1 / SEC-B-2 겹친 실행, SEC-B-3 / SEC-A-6 취소·종료 정리, SEC-B-9 검색창 실행 피드백).
// HUD 는 띄우지 않는다: ConversionRunner.$presenterFactory 로 기록용 표시 수단을 끼운다. 파일은 테스트마다 새 임시 폴더에만 만든다.

// MARK: - 테스트 도우미

/// HUD 대신 무엇이 보였는지 기록한다
@MainActor
final class RecordingPresenter: ConversionRunPresenter {
    enum Event: Equatable {
        case success(String, [URL])
        case failure(String, [URL])
        case cancelled(String, [URL])
        case dismissed
    }

    let title: String
    var onCancel: (() -> Void)?
    private(set) var events: [Event] = []

    init(title: String) {
        self.title = title
    }

    var isDone: Bool { !events.isEmpty }

    func finish(success message: String, outputs: [URL]) { events.append(.success(message, outputs)) }
    func finish(failure message: String, outputs: [URL]) { events.append(.failure(message, outputs)) }
    func finish(cancelled message: String, outputs: [URL]) { events.append(.cancelled(message, outputs)) }
    func dismiss() { events.append(.dismissed) }

    var failureMessages: [String] {
        events.compactMap { if case .failure(let message, _) = $0 { return message } else { return nil } }
    }
}

/// 만든 표시 수단들
@MainActor
final class PresenterLog {
    private(set) var presenters: [RecordingPresenter] = []

    var factory: ConversionPresenterFactory {
        ConversionPresenterFactory { [unowned self] title, _, _, _ in
            let presenter = RecordingPresenter(title: title)
            self.presenters.append(presenter)
            return presenter
        }
    }

    /// 표시 수단을 끼운 채 `body` 를 돌린다 (그 안에서 시작한 실행 Task 도 이 표시 수단을 쓴다)
    func run<T>(_ body: () throws -> T) rethrows -> T {
        try ConversionRunner.$presenterFactory.withValue(factory) {
            try body()
        }
    }
}

/// 임시 결과(StagedOutput)를 쓰다가 오래 기다리는 액션. 취소되면 무엇을 받았는지 남긴다.
@MainActor
final class SlowStagedAction: FileAction, ProgressReportingFileAction {
    let id: String
    let title = "느린 도구"
    let symbol = "hourglass"
    let category: ActionCategory = .tool
    let directory: URL
    private(set) var started = false
    private(set) var thrown: Error?

    init(id: String = "test.slow", directory: URL) {
        self.id = id
        self.directory = directory
    }

    func canHandle(_ urls: [URL]) -> Bool { true }

    func perform(_ urls: [URL], progress: ConversionProgress) async throws -> [URL] {
        do {
            let output = try await StagedOutput.write(in: directory, name: "slow.txt") { temporary in
                try Data("반쯤".utf8).write(to: temporary)
                self.started = true
                try await Task.sleep(for: .seconds(30))
            }
            return [output]
        } catch {
            thrown = error
            throw error
        }
    }
}

/// 외부 프로세스(/bin/sleep 30)를 띄우고 끝나기를 기다리는 액션
@MainActor
final class ShellSleepAction: FileAction, ProgressReportingFileAction {
    let id = "test.shellSleep"
    let title = "잠자기"
    let symbol = "moon"
    let category: ActionCategory = .tool
    private(set) var thrown: Error?

    func canHandle(_ urls: [URL]) -> Bool { true }

    func perform(_ urls: [URL], progress: ConversionProgress) async throws -> [URL] {
        do {
            _ = try await Shell.run(URL(fileURLWithPath: "/bin/sleep"), ["30"])
            return []
        } catch {
            thrown = error
            throw error
        }
    }
}

/// 첫 파일의 convert 에서 멈춰 서는 도구 (겹친 실행을 확실히 만든다). 파일은 건드리지 않고 이름만 기록한다.
@MainActor
final class PausingTool: ConversionAction {
    private var waiting: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var isPaused = false
    private(set) var processed: [String] = []
    private(set) var prepareCount = 0

    init(id: String = "test.pausing", settings: DragWheelSettings) {
        super.init(id: id, title: "멈추는 도구", symbol: "pause", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool { true }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        prepareCount += 1
        return try await super.prepare(for: urls)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        if !released {
            isPaused = true
            await withCheckedContinuation { waiting = $0 }
            isPaused = false
        }
        processed.append(url.lastPathComponent)
        return [url]
    }

    func release() {
        released = true
        waiting?.resume()
        waiting = nil
    }
}

/// 실행마다 `answers` 에서 값 하나를 받아(시트에서 고른 값 흉내) 처리 함수에 붙잡아 두는 도구.
/// 이름이 `pauseName` 인 파일에서는 풀어 줄 때까지 멈춘다. 처리한 (값, 파일 이름) 을 기록한다.
@MainActor
final class OptionTool: ConversionAction {
    var answers: [String]
    let pauseName: String
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var isPaused = false
    private(set) var processed: [String] = []

    init(answers: [String], pauseName: String, settings: DragWheelSettings) {
        self.answers = answers
        self.pauseName = pauseName
        super.init(id: "test.option", title: "값 도구", symbol: "slider.horizontal.3", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool { true }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        guard !answers.isEmpty else { throw CancellationError() }
        let chosen = answers.removeFirst()
        return { [self] url, _, _ in
            if url.lastPathComponent == pauseName {
                isPaused = true
                await withCheckedContinuation { waiting = $0 }
                isPaused = false
            }
            processed.append("\(chosen):\(url.lastPathComponent)")
            return [url]
        }
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}

/// prepare 에서 훅을 부르고(시트가 key 를 가져가 검색창이 닫힌 상황), convert 에서 정해진 대로 끝나는 도구
@MainActor
final class ScriptedTool: ConversionAction {
    enum Outcome {
        case fail(String)
        case succeed
        case cancelInPrepare
    }

    var outcome: Outcome
    var onPrepare: (() -> Void)?

    init(outcome: Outcome, settings: DragWheelSettings) {
        self.outcome = outcome
        super.init(id: "test.scripted", title: "시험 도구", symbol: "wrench", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool { true }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        onPrepare?()
        if case .cancelInPrepare = outcome { throw CancellationError() }
        return try await super.prepare(for: urls)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        switch outcome {
        case .fail(let message):
            throw ActionError.failed(message)
        case .succeed, .cancelInPrepare:
            let name = url.deletingPathExtension().lastPathComponent + " 결과.txt"
            return [try await writeOutput(nextTo: url, name: name) { temporary in
                try Data("ok".utf8).write(to: temporary)
            }]
        }
    }
}

/// 파일마다 원본 옆에 결과를 만들되, `pauseAt` 번째(0부터) 파일에서는 취소될 때까지 (협조적으로) 기다리는 도구
@MainActor
final class StepTool: ConversionAction {
    let pauseAt: Int
    private(set) var isWaiting = false
    private var index = 0

    init(pauseAt: Int, settings: DragWheelSettings) {
        self.pauseAt = pauseAt
        super.init(id: "test.step", title: "단계 도구", symbol: "list.number", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool { true }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        index = 0
        return try await super.prepare(for: urls)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        defer { index += 1 }
        if index == pauseAt {
            isWaiting = true
            try await Task.sleep(for: .seconds(30))
        }
        let name = url.deletingPathExtension().lastPathComponent + " 결과.txt"
        return [try await writeOutput(nextTo: url, name: name) { temporary in
            try Data("ok".utf8).write(to: temporary)
        }]
    }
}

/// 메인 액터 밖(detached)에서 도는 작업과 테스트가 주고받는 신호 (잠금으로 보호)
final class DetachedGate: @unchecked Sendable {
    private let lock = NSLock()
    private var startedFlag = false
    private var releasedFlag = false
    private var cancellationSeen: Bool?

    var started: Bool { lock.withLock { startedFlag } }
    /// 풀린 뒤 작업이 본 취소 여부 (아직 안 풀렸으면 nil)
    var sawCancellation: Bool? { lock.withLock { cancellationSeen } }

    func release() { lock.withLock { releasedFlag = true } }

    /// 작업 쪽: 시작을 알리고, 풀릴 때까지(최대 5초) 취소를 무시하고 기다린다 (끊기지 않는 동기 호출 흉내)
    func block() {
        lock.withLock { startedFlag = true }
        let deadline = Date().addingTimeInterval(5)
        while !lock.withLock({ releasedFlag }), Date() < deadline { usleep(1000) }
        let cancelled = Task.isCancelled
        lock.withLock { cancellationSeen = cancelled }
    }
}

/// 결과를 runDetached(취소가 전달되지 않음) 안에서 쓰고, 그 안에서 취소를 무시하고 오래 걸리는 도구 (ImageIO·PDFKit 흉내)
@MainActor
final class UncooperativeWriteTool: ConversionAction {
    let gate: DetachedGate

    init(gate: DetachedGate, settings: DragWheelSettings) {
        self.gate = gate
        super.init(id: "test.uncooperative", title: "끊기지 않는 도구", symbol: "tortoise", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool { true }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let gate = gate
        let name = url.deletingPathExtension().lastPathComponent + " 결과.txt"
        return [try await writeOutput(nextTo: url, name: name) { temporary in
            try await runDetached {
                try Data("ok".utf8).write(to: temporary)
                gate.block()
            }
        }]
    }
}

/// 부를 때마다 세고, `cancelFrom` 번째 호출부터 취소됐다고 답한다
final class CancelAfterCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    let cancelFrom: Int

    init(cancelFrom: Int) {
        self.cancelFrom = cancelFrom
    }

    var calls: Int { lock.withLock { count } }

    func check() -> Bool {
        lock.withLock {
            count += 1
            return count >= cancelFrom
        }
    }
}

@MainActor
enum RunnerTestSupport {
    static func makeSettings() -> (settings: DragWheelSettings, cleanup: () -> Void) {
        let suite = TestSupport.makeDefaults("runner")
        return (DragWheelSettings(defaults: suite.defaults), { suite.cleanup() })
    }

    static func names(in directory: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    static func expectNoLeftovers(in directory: URL, sourceLocation: SourceLocation = #_sourceLocation) {
        let all = (FileManager.default.subpaths(atPath: directory.path) ?? []).filter { $0.contains("toktok-tmp") }
        #expect(all.isEmpty, "임시 파일이 남음: \(all)", sourceLocation: sourceLocation)
    }

    static func touch(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appending(path: name)
        try Data(name.utf8).write(to: url)
        return url
    }
}

// MARK: - 실행 경로

/// ConversionRunner 는 전역 상태(runningTasks)를 쓰므로 차례로 돈다.
@Suite("변환 실행 수명주기", .serialized)
@MainActor
struct ConversionRunnerTests {
    // MARK: 겹친 실행 (WHEEL-1 / SEC-B-2, leftovers-6)

    /// 같은 '폴더로 이동…' 인스턴스를 겹쳐 실행해도 각 실행은 자기가 고른 폴더로 옮긴다 (막지 않는다)
    @Test func overlappingMoveRunsKeepTheirOwnFolders() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let source = directory.appending(path: "src", directoryHint: .isDirectory)
        let folderX = directory.appending(path: "X", directoryHint: .isDirectory)
        let folderY = directory.appending(path: "Y", directoryHint: .isDirectory)
        for folder in [source, folderX, folderY] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let batchA = try ["f1.txt", "f2.txt", "f3.txt"].map { try RunnerTestSupport.touch($0, in: source) }
        let batchB = [try RunnerTestSupport.touch("g1.txt", in: source)]

        let move = MoveToFolderAction(settings: settings)
        var asked = 0
        // B(파일 하나)는 Y, A(세 개)는 X 를 고른다: 어느 실행이 먼저 묻든 답이 정해진다
        move.chooseFolder = { _, message in
            asked += 1
            return message.contains("g1.txt") ? folderY : folderX
        }
        let log = PresenterLog()
        var completions: [Error?] = []
        let (taskA, taskB) = log.run {
            let a = ConversionRunner.run(move, on: batchA, near: .zero) { completions.append($0) }
            // A 가 끝나기 전에 같은 인스턴스를 다시 실행한다
            let b = ConversionRunner.run(move, on: batchB, near: .zero) { completions.append($0) }
            return (a, b)
        }
        #expect(taskA != nil && taskB != nil)
        await taskA?.value
        await taskB?.value

        #expect(asked == 2)
        #expect(RunnerTestSupport.names(in: folderX) == ["f1.txt", "f2.txt", "f3.txt"])
        #expect(RunnerTestSupport.names(in: folderY) == ["g1.txt"])
        #expect(RunnerTestSupport.names(in: source).isEmpty)
        #expect(log.presenters.count == 2)
        #expect(log.presenters.allSatisfy { $0.failureMessages.isEmpty })
        #expect(completions.count == 2)
        #expect(completions.allSatisfy { $0 == nil })
        #expect(ConversionRunner.runningTasks.isEmpty)
    }

    /// 앞 실행이 파일 처리 중에 멈춰 있을 때 같은 도구를 다시 실행해도: 뒤 실행이 바로 돌고, 앞 실행의 남은 파일은 앞 실행이 고른 값으로 처리된다
    @Test func secondRunWhileFirstIsMidConvertUsesItsOwnOptions() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let files = try ["a1.txt", "a2.txt", "a3.txt"].map { try RunnerTestSupport.touch($0, in: directory) }
        let other = try RunnerTestSupport.touch("b1.txt", in: directory)
        let tool = OptionTool(answers: ["A", "B"], pauseName: "a1.txt", settings: settings)
        let log = PresenterLog()
        let taskA = log.run { ConversionRunner.run(tool, on: files, near: .zero) }
        await TestSupport.waitUntil("A 가 첫 파일에서 멈춤") { tool.isPaused }
        let taskB = log.run { ConversionRunner.run(tool, on: [other], near: .zero) }
        #expect(taskB != nil)
        await taskB?.value
        #expect(tool.processed == ["B:b1.txt"], "B 는 A 를 기다리지 않는다")
        tool.release()
        await taskA?.value
        #expect(tool.processed == ["B:b1.txt", "A:a1.txt", "A:a2.txt", "A:a3.txt"], "A 의 남은 파일은 A 의 값으로")
        #expect(log.presenters.first?.events == [.success("완료 · a1.txt 외 2개", files)])
        #expect(log.presenters.last?.events == [.success("완료 · b1.txt", [other])])
    }

    /// 시트 값을 쓰는 실제 도구(크기 지정…, 자막 시간 옮기기)를 겹쳐 실행해도 실행마다 자기 시트 값으로 모든 파일을 처리한다 (리뷰 H 17).
    /// 앞 실행이 첫 파일을 처리하는 동안(메인 밖 작업) 뒤 실행의 시트 답이 들어온다. 값이 인스턴스로 돌아가면 앞 실행의 남은 파일이 뒤 값으로 처리된다.
    @Test(.isolatedToolSheets) func overlappingRealToolsKeepTheirOwnSheetValues() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let box = try #require(ToolInputSheet.scriptBox)
        func outputs(_ presenter: RecordingPresenter) -> [URL] {
            if case .success(_, let urls) = presenter.events.first { return urls }
            Issue.record("성공으로 끝나지 않음: \(presenter.events)")
            return []
        }

        // 이미지 크기 지정…: 640×480 세 장과 한 장, 시트 답 300 · 200
        let images = try (1...3).map { try SampleFiles.makePNG(in: directory, name: "a\($0).png") }
        let single = try SampleFiles.makePNG(in: directory, name: "b.png")
        box.queue = [["size": "300"], ["size": "200"]]
        let resize = ImageResizeTool(longEdge: nil, settings: settings)
        let imageLog = PresenterLog()
        let (resizeA, resizeB) = imageLog.run {
            (ConversionRunner.run(resize, on: images, near: .zero), ConversionRunner.run(resize, on: [single], near: .zero))
        }
        await resizeA?.value
        await resizeB?.value
        func longEdge(_ url: URL) -> Int {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else { return -1 }
            return max(width, height)
        }
        let edgesA = outputs(imageLog.presenters[0]).map(longEdge)
        let edgesB = outputs(imageLog.presenters[1]).map(longEdge)
        #expect(edgesA.count == 3 && edgesB.count == 1)
        #expect(Set(edgesA).count == 1, "앞 실행의 세 파일은 모두 같은 값: \(edgesA)")
        #expect(Set(edgesA).union(edgesB) == [300, 200], "\(edgesA) \(edgesB)")
        #expect(box.queue.isEmpty)

        // 자막 시간 옮기기: 두 파일과 한 파일, 시트 답 +1초 · +2초
        func subtitle(_ name: String) throws -> URL {
            let url = directory.appending(path: name)
            try Data("1\n00:00:01,000 --> 00:00:02,000\n가\n".utf8).write(to: url)
            return url
        }
        let subtitles = try [subtitle("s1.srt"), subtitle("s2.srt")]
        let other = try subtitle("t.srt")
        box.queue = [["offset": "1"], ["offset": "2"]]
        let shift = SubtitleShiftTool(settings: settings)
        let textLog = PresenterLog()
        let (shiftA, shiftB) = textLog.run {
            (ConversionRunner.run(shift, on: subtitles, near: .zero), ConversionRunner.run(shift, on: [other], near: .zero))
        }
        await shiftA?.value
        await shiftB?.value
        func startTime(_ url: URL) -> String {
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            return text.components(separatedBy: "\n").first { $0.contains("-->") }.map { String($0.prefix(12)) } ?? "?"
        }
        let startsA = outputs(textLog.presenters[0]).map(startTime)
        let startsB = outputs(textLog.presenters[1]).map(startTime)
        #expect(startsA.count == 2 && startsB.count == 1)
        #expect(Set(startsA).count == 1, "앞 실행의 두 파일은 모두 같은 값: \(startsA)")
        #expect(Set(startsA).union(startsB) == ["00:00:02,000", "00:00:03,000"], "\(startsA) \(startsB)")
    }

    @Test func separateInstancesRunTogether() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let url = try RunnerTestSupport.touch("one.txt", in: directory)
        let first = PausingTool(id: "test.pausing.1", settings: settings)
        let second = PausingTool(id: "test.pausing.2", settings: settings)
        let log = PresenterLog()
        let taskA = log.run { ConversionRunner.run(first, on: [url], near: .zero) }
        let taskB = log.run { ConversionRunner.run(second, on: [url], near: .zero) }
        #expect(taskA != nil && taskB != nil)
        await TestSupport.waitUntil("둘 다 멈춤") { first.isPaused && second.isPaused }
        first.release()
        second.release()
        await taskA?.value
        await taskB?.value
        #expect(log.presenters.allSatisfy { $0.failureMessages.isEmpty })
    }

    /// 도구 시트가 떠 있는 동안 HUD 로 취소하면 시트도 닫히고, 실행은 조용히 끝난다 (leftovers-6, tangerine-12)
    @Test(.isolatedToolSheets) func cancellingFromHUDClosesTheWaitingSheet() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let box = try #require(ToolInputSheet.scriptBox)
        box.holdsNextSheet = true
        let tool = ImageResizeTool(longEdge: nil, settings: settings)   // "크기 지정…": 실행 전에 시트로 묻는다
        let log = PresenterLog()
        var completion: [Error?] = []
        let task = log.run { ConversionRunner.run(tool, on: [png], near: .zero) { completion.append($0) } }
        await TestSupport.waitUntil("시트가 떠서 기다림") { box.heldSheets == 1 }
        let presenter = try #require(log.presenters.first)
        presenter.onCancel?()
        await task?.value
        #expect(box.heldSheets == 0, "시트가 닫혔다")
        #expect(presenter.events == [.dismissed])
        #expect(completion.first.flatMap { $0 } is CancellationError)
        #expect(RunnerTestSupport.names(in: directory) == [png.lastPathComponent], "아무것도 만들지 않았다")
        #expect(ConversionRunner.runningTasks.isEmpty)
    }

    // MARK: 취소 (SEC-B-3)

    @Test func cancellingFromHUDStopsTheRunAndLeavesNoTemporaryFile() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let action = SlowStagedAction(directory: directory)
        let log = PresenterLog()
        var completion: [Error?] = []
        let task = log.run {
            ConversionRunner.run(action, on: [directory], near: .zero) { completion.append($0) }
        }
        #expect(task != nil)
        #expect(ConversionRunner.runningTasks.count == 1)
        await TestSupport.waitUntil("임시 파일을 쓰기 시작") { action.started }
        #expect(RunnerTestSupport.names(in: directory).contains { $0.contains("toktok-tmp") })
        // HUD 클릭 = onCancel
        let presenter = try #require(log.presenters.first)
        try #require(presenter.onCancel != nil)
        presenter.onCancel?()
        await task?.value
        #expect(action.thrown is CancellationError)
        #expect(presenter.events == [.dismissed])
        #expect(completion.count == 1)
        #expect(completion.first.flatMap { $0 } is CancellationError)
        #expect(ConversionRunner.runningTasks.isEmpty)
        RunnerTestSupport.expectNoLeftovers(in: directory)
    }

    @Test func cancelAllStopsEveryRun() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = SlowStagedAction(id: "test.slow.1", directory: directory)
        let second = SlowStagedAction(id: "test.slow.2", directory: directory)
        let log = PresenterLog()
        let tasks = log.run {
            [ConversionRunner.run(first, on: [directory], near: .zero), ConversionRunner.run(second, on: [directory], near: .zero)]
        }
        await TestSupport.waitUntil("둘 다 시작") { first.started && second.started }
        #expect(ConversionRunner.runningTasks.count == 2)
        ConversionRunner.cancelAll()
        for task in tasks { await task?.value }
        #expect(first.thrown is CancellationError)
        #expect(second.thrown is CancellationError)
        #expect(log.presenters.map(\.events) == [[.dismissed], [.dismissed]])
        #expect(ConversionRunner.runningTasks.isEmpty)
        RunnerTestSupport.expectNoLeftovers(in: directory)
    }

    @Test func cancellingFromHUDEndsTheExternalProcess() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = ShellProcessRegistry()
        let action = ShellSleepAction()
        let log = PresenterLog()
        let task = log.run {
            Shell.$registry.withValue(registry) {
                ConversionRunner.run(action, on: [directory], near: .zero)
            }
        }
        await TestSupport.waitUntil("sleep 시작") { !registry.processIdentifiers.isEmpty }
        let pid = try #require(registry.processIdentifiers.first)
        log.presenters.first?.onCancel?()
        await task?.value
        #expect(action.thrown is CancellationError)
        await TestSupport.waitUntil(timeout: .seconds(2), "sleep 프로세스가 사라짐") { kill(pid, 0) == -1 && errno == ESRCH }
        #expect(registry.isEmpty)
        #expect(ConversionRunner.runningTasks.isEmpty)
    }

    /// 여러 파일 중 앞의 것을 처리한 뒤 HUD 로 취소하면, 조용히 닫지 않고 "취소됨 · N개는 이미 처리됨" 과 그 결과를 보인다 (F-runner-2)
    @Test func cancellingMidBatchReportsAlreadyProcessedResults() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let files = try ["a.txt", "b.txt", "c.txt"].map { try RunnerTestSupport.touch($0, in: directory) }
        let tool = StepTool(pauseAt: 1, settings: settings)
        let log = PresenterLog()
        var completion: [Error?] = []
        let task = log.run { ConversionRunner.run(tool, on: files, near: .zero) { completion.append($0) } }
        await TestSupport.waitUntil("두 번째 파일에서 기다림") { tool.isWaiting }
        let presenter = try #require(log.presenters.first)
        presenter.onCancel?()
        await task?.value
        let first = directory.appending(path: "a 결과.txt")
        #expect(presenter.events == [.cancelled("취소됨 · 1개는 이미 처리됨", [first])])
        #expect(presenter.failureMessages.isEmpty, "실패로 보이지 않는다")
        #expect(completion.count == 1)
        #expect(completion.first.flatMap { $0 } is CancellationError)
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(!RunnerTestSupport.names(in: directory).contains("b 결과.txt"))
        #expect(!RunnerTestSupport.names(in: directory).contains("c 결과.txt"))
        #expect(ConversionRunner.runningTasks.isEmpty)
        RunnerTestSupport.expectNoLeftovers(in: directory)
    }

    /// 취소를 눌렀는데 끊기지 않는 항목이 끝까지 처리돼 성공으로 돌아와도 '완료' 가 아니라 취소로, 그 결과와 함께 보인다
    @Test func cancelDuringUninterruptibleItemIsNotShownAsDone() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let file = try RunnerTestSupport.touch("one.txt", in: directory)
        let tool = PausingTool(settings: settings)
        let log = PresenterLog()
        var completion: [Error?] = []
        let task = log.run { ConversionRunner.run(tool, on: [file], near: .zero) { completion.append($0) } }
        await TestSupport.waitUntil("convert 에서 멈춤") { tool.isPaused }
        let presenter = try #require(log.presenters.first)
        presenter.onCancel?()
        tool.release()   // 취소를 무시하고 끝까지 간다
        await task?.value
        #expect(tool.processed == ["one.txt"])
        #expect(presenter.events == [.cancelled("취소됨 · 1개는 이미 처리됨", [file])])
        #expect(completion.first.flatMap { $0 } is CancellationError)
    }

    @Test func cancelledMessageCountsProcessedResults() {
        #expect(ConversionRunner.cancelledMessage(processed: 1) == "취소됨 · 1개는 이미 처리됨")
        #expect(ConversionRunner.cancelledMessage(processed: 7, notes: ["그림 1개는 넣지 않았습니다"]) == "취소됨 · 7개는 이미 처리됨 · 그림 1개는 넣지 않았습니다")
        let a = URL(fileURLWithPath: "/tmp/a.txt")
        let partial = ConversionError.partial(produced: [a], failures: [(a, ActionError.failed("x"))], total: 2)
        #expect(ConversionRunner.producedBeforeCancellation(progress: ConversionProgress(), error: partial) == [a])
        #expect(ConversionRunner.producedBeforeCancellation(progress: ConversionProgress(), error: CancellationError()).isEmpty)
        // 일부 실패가 아니면 이 실행의 진행 객체에 남긴 결과
        let progress = ConversionProgress()
        progress.produced = [a]
        #expect(ConversionRunner.producedBeforeCancellation(progress: progress, error: CancellationError()) == [a])
    }

    // MARK: 끊기지 않는 작업의 취소 (A-backends-3)

    /// '폴더에 복사…' 의 복사가 취소를 무시하고 끝까지 돌아도, 취소했으면 확정하지 않는다: CancellationError, 최종 이름·임시 항목 없음
    @Test func cancellingUncooperativeCopyDiscardsTheCopy() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let source = try RunnerTestSupport.touch("big.bin", in: directory)
        let destination = directory.appending(path: "dest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let copy = CopyToFolderAction(settings: settings)
        copy.chooseFolder = { _, _ in destination }
        let gate = DetachedGate()
        copy.copyItem = { from, to in
            try FileManager.default.copyItem(at: from, to: to)   // 임시 이름에 사본이 생긴다
            gate.block()                                         // 취소를 무시하고 오래 걸리는 복사
        }
        let log = PresenterLog()
        var completion: [Error?] = []
        let task = log.run { ConversionRunner.run(copy, on: [source], near: .zero) { completion.append($0) } }
        await TestSupport.waitUntil("복사 중") { gate.started }
        #expect(RunnerTestSupport.names(in: destination).contains { $0.contains("toktok-tmp") })
        let presenter = try #require(log.presenters.first)
        presenter.onCancel?()
        gate.release()
        await task?.value
        #expect(gate.sawCancellation == true, "detached 복사 작업에도 취소가 전달된다")
        #expect(presenter.events == [.dismissed], "완료로 보이지 않는다")
        #expect(completion.count == 1)
        #expect(completion.first.flatMap { $0 } is CancellationError)
        #expect(RunnerTestSupport.names(in: destination).isEmpty, "최종 이름도 임시 항목도 없다")
        #expect(FileManager.default.fileExists(atPath: source.path), "원본은 그대로")
    }

    /// 세 항목 중 첫째를 복사한 뒤 둘째 복사 중에 취소하면: 둘째는 확정하지 않고 셋째는 시작하지 않는다.
    /// HUD 는 실패가 아니라 "취소됨 · 1개는 이미 처리됨" 과 첫째 사본을 받는다.
    @Test func cancellingCopyBatchKeepsFinishedCopiesAndReportsThem() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let source = directory.appending(path: "src", directoryHint: .isDirectory)
        let destination = directory.appending(path: "dest", directoryHint: .isDirectory)
        for folder in [source, destination] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let files = try ["a.txt", "b.txt", "c.txt"].map { try RunnerTestSupport.touch($0, in: source) }
        let copy = CopyToFolderAction(settings: settings)
        copy.chooseFolder = { _, _ in destination }
        let gate = DetachedGate()
        copy.copyItem = { from, to in
            try CancellableCopy.copy(from, to: to)
            if from.lastPathComponent == "b.txt" { gate.block() }
        }
        let log = PresenterLog()
        let task = log.run { ConversionRunner.run(copy, on: files, near: .zero) }
        await TestSupport.waitUntil("둘째 복사 중") { gate.started }
        let presenter = try #require(log.presenters.first)
        presenter.onCancel?()
        gate.release()
        await task?.value
        let first = destination.appending(path: "a.txt")
        #expect(presenter.events == [.cancelled("취소됨 · 1개는 이미 처리됨", [first])])
        #expect(RunnerTestSupport.names(in: destination) == ["a.txt"])
        #expect(RunnerTestSupport.names(in: source) == ["a.txt", "b.txt", "c.txt"], "원본은 그대로")
    }

    /// 항목 단위 취소 복사: 취소되면 남은 항목을 건너뛰고 CancellationError (반쯤 된 사본은 호출자가 지운다)
    @Test func cancellableCopyStopsAtTheNextItem() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = directory.appending(path: "Folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        let names = ["a.txt", "b.txt", "c.txt", "sub/d.txt"]
        for name in names {
            try Data(name.utf8).write(to: folder.appending(path: name))
        }
        func copiedCount(in copied: URL) -> Int {
            names.filter { FileManager.default.fileExists(atPath: copied.appending(path: $0).path) }.count
        }

        // 취소되지 않으면 모두 복사한다
        let whole = directory.appending(path: "whole")
        try CancellableCopy.copy(folder, to: whole, isCancelled: { false })
        #expect(copiedCount(in: whole) == names.count)

        // 첫 항목(폴더 자신) 다음부터 취소: 남은 항목은 건너뛴다
        let counter = CancelAfterCalls(cancelFrom: 2)
        let partial = directory.appending(path: "partial")
        #expect(throws: CancellationError.self) {
            try CancellableCopy.copy(folder, to: partial, isCancelled: { counter.check() })
        }
        #expect(counter.calls >= 2)
        #expect(copiedCount(in: partial) < names.count, "남은 항목을 건너뛴다")

        // 처음부터 취소됐으면 아무것도 만들지 않는다
        let none = directory.appending(path: "none")
        #expect(throws: CancellationError.self) {
            try CancellableCopy.copy(folder, to: none, isCancelled: { true })
        }
        #expect(copiedCount(in: none) == 0)
    }

    /// runDetached 안의 끊기지 않는 작업(ImageIO 등)이 취소 뒤 끝나도, writeOutput 은 결과를 확정하지 않는다
    @Test func writeOutputDoesNotCommitAfterCancellation() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let file = try RunnerTestSupport.touch("memo.txt", in: directory)
        let gate = DetachedGate()
        let tool = UncooperativeWriteTool(gate: gate, settings: settings)
        let log = PresenterLog()
        let task = log.run { ConversionRunner.run(tool, on: [file], near: .zero) }
        await TestSupport.waitUntil("결과를 쓰는 중") { gate.started }
        let presenter = try #require(log.presenters.first)
        presenter.onCancel?()
        gate.release()
        await task?.value
        #expect(gate.sawCancellation == false, "runDetached 는 취소를 넘기지 않는다 (그래서 확정 전에 확인한다)")
        #expect(presenter.events == [.dismissed])
        #expect(RunnerTestSupport.names(in: directory) == ["memo.txt"])
        RunnerTestSupport.expectNoLeftovers(in: directory)
    }

    /// runDetachedCancellable: 기다리는 쪽을 취소하면 detached 작업도 취소된다 (작업이 끝날 때까지는 기다린다)
    @Test func runDetachedCancellablePassesCancellationToTheWork() async throws {
        let gate = DetachedGate()
        let outer = Task { try await runDetachedCancellable { gate.block(); return "끝" } }
        await TestSupport.waitUntil("작업 시작") { gate.started }
        outer.cancel()
        gate.release()
        #expect(try await outer.value == "끝")
        #expect(gate.sawCancellation == true)
    }

    @Test func failuresAndPartialResultsAreShown() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let file = try RunnerTestSupport.touch("memo.txt", in: directory)
        let log = PresenterLog()

        let failing = ScriptedTool(outcome: .fail("ffmpeg 실패"), settings: settings)
        await log.run { ConversionRunner.run(failing, on: [file], near: .zero) }?.value
        #expect(log.presenters.last?.events == [.failure("ffmpeg 실패", [])])

        let succeeding = ScriptedTool(outcome: .succeed, settings: settings)
        await log.run { ConversionRunner.run(succeeding, on: [file], near: .zero) }?.value
        let output = directory.appending(path: "memo 결과.txt")
        #expect(log.presenters.last?.events == [.success("완료 · memo 결과.txt", [output])])
        RunnerTestSupport.expectNoLeftovers(in: directory)
    }

    @Test func successMessageNamesFirstOutput() {
        let a = URL(fileURLWithPath: "/tmp/a.png")
        let b = URL(fileURLWithPath: "/tmp/b.png")
        #expect(ConversionRunner.successMessage(outputs: [], inputs: [a]) == "완료 · a.png")
        #expect(ConversionRunner.successMessage(outputs: [], inputs: [a, b]) == "완료 · 2개")
        #expect(ConversionRunner.successMessage(outputs: [b], inputs: [a]) == "완료 · b.png")
        #expect(ConversionRunner.successMessage(outputs: [a, b], inputs: [a]) == "완료 · a.png 외 1개")
    }

    // MARK: HUD 클릭

    @Test func hudClickCancelsOnlyWhileRunningAndOnce() {
        let state = ConversionHUD.State(title: "도구", symbol: "wrench", progress: ConversionProgress())
        // 취소 처리기가 없으면 실행 중 클릭은 무시
        #expect(state.handleClick() == .none)
        #expect(!state.showsCancelHint)
        state.canCancel = true
        #expect(state.showsCancelHint)
        #expect(state.handleClick() == .cancel)
        #expect(!state.showsCancelHint)
        #expect(state.handleClick() == .none)
        // 끝난 뒤에는 결과를 보여 주고 닫는다
        let output = URL(fileURLWithPath: "/tmp/out.png")
        state.outputs = [output]
        state.phase = .success("완료")
        #expect(state.handleClick() == .close(reveal: [output]))
        state.outputs = []
        state.phase = .failure("실패")
        #expect(state.handleClick() == .close(reveal: []))
        // 취소됐지만 일부는 처리됨: 클릭하면 그 결과를 보여 준다
        state.outputs = [output]
        state.phase = .cancelled("취소됨 · 1개는 이미 처리됨")
        #expect(state.handleClick() == .close(reveal: [output]))
    }
}

// MARK: - 오래된 임시 항목 정리

@Suite("임시 항목 정리")
@MainActor
struct StagingCleanupTests {
    private func age(_ url: URL, hours: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-hours * 3600)], ofItemAtPath: url.path)
    }

    @Test func recognizesOnlyStagedOutputNames() {
        let directory = URL(fileURLWithPath: "/tmp/toktok-tests", isDirectory: true)
        for name in ["clip.mp4", "archive", "my.file.tar.gz", ".hidden"] {
            let staged = StagedOutput(directory: directory, preferredName: name).temporaryURL.lastPathComponent
            #expect(StagingCleanup.isStagingName(staged), "\(staged)")
        }
        #expect(StagingCleanup.isStagingName(".a-abc123.toktok-tmp.mp4"))
        #expect(StagingCleanup.isStagingName(".x-0f0f0f.toktok-tmp"))
        #expect(!StagingCleanup.isStagingName(".my.toktok-tmp-notes"))
        #expect(!StagingCleanup.isStagingName("a-abc123.toktok-tmp"))
        #expect(!StagingCleanup.isStagingName(".a-ABC123.toktok-tmp"))
        #expect(!StagingCleanup.isStagingName(".a-abc12.toktok-tmp"))
        #expect(!StagingCleanup.isStagingName(".a-abc123.toktok-tmp."))
        #expect(!StagingCleanup.isStagingName("photo.png"))
    }

    @Test func sweepRemovesOnlyStaleStagingItems() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let staleFile = try RunnerTestSupport.touch(".a-abc123.toktok-tmp.mp4", in: directory)
        let staleFolder = directory.appending(path: ".x-0f0f0f.toktok-tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staleFolder, withIntermediateDirectories: false)
        let inner = try RunnerTestSupport.touch("page 1.png", in: staleFolder)
        let otherFormat = try RunnerTestSupport.touch(".my.toktok-tmp-notes", in: directory)
        let recent = try RunnerTestSupport.touch(".b-abc124.toktok-tmp.mov", in: directory)
        let regular = try RunnerTestSupport.touch("photo.png", in: directory)
        let subfolder = directory.appending(path: "sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: false)
        let nested = try RunnerTestSupport.touch(".c-abc125.toktok-tmp.png", in: subfolder)
        for url in [staleFile, inner, staleFolder, otherFormat, regular, nested] {
            try age(url, hours: 25)
        }
        try age(recent, hours: 23)

        let removed = StagingCleanup.sweep(directory: directory)
        #expect(Set(removed.map(\.lastPathComponent)) == [".a-abc123.toktok-tmp.mp4", ".x-0f0f0f.toktok-tmp"])
        #expect(RunnerTestSupport.names(in: directory) == [".my.toktok-tmp-notes", ".b-abc124.toktok-tmp.mov", "photo.png", "sub"])
        // 하위 폴더로는 내려가지 않는다
        #expect(FileManager.default.fileExists(atPath: nested.path))
    }

    @Test func conversionSweepsItsOutputFolderBeforeWriting() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = RunnerTestSupport.makeSettings()
        defer { cleanup() }
        let leftover = try RunnerTestSupport.touch(".memo 결과-abcdef.toktok-tmp.txt", in: directory)
        try age(leftover, hours: 30)
        let file = try RunnerTestSupport.touch("memo.txt", in: directory)
        let tool = ScriptedTool(outcome: .succeed, settings: settings)
        let outputs = try await tool.perform([file], progress: ConversionProgress())
        #expect(outputs.map(\.lastPathComponent) == ["memo 결과.txt"])
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        RunnerTestSupport.expectNoLeftovers(in: directory)
    }
}
