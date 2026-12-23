import AVFoundation
import Foundation
import ImageIO
import Testing
import ToktokCore
@testable import Toktok

/// 영상 도구 (SPEC F-32): 자르기·나누기·GIF·소리 없애기·프레임 추출·크기 줄이기·이어붙이기.
/// 모든 파일은 테스트마다 새 임시 폴더에만 만든다. 시트 값은 ToolInputSheet.scriptedAnswers 로 준다.
@Suite("영상 도구", .serialized, .isolatedToolSheets)
@MainActor
struct VideoToolTests {
    typealias Fixtures = MediaToolFixtures

    // MARK: - 목록·적용

    @Test func makeAllOrderIDsAndApplicability() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let actions = VideoTools.makeAll(settings: settings)
        #expect(actions.map(\.id) == [
            "tool.video.trim", "tool.video.split", "tool.video.gif", "tool.video.mute",
            "tool.video.frames", "tool.video.compress", "tool.video.speed", "tool.video.stripMetadata", "tool.video.concat",
        ])
        #expect(actions.map(\.title) == [
            "자르기…", "나누기…", "GIF 만들기…", "소리 없애기", "프레임 추출…", "크기 줄이기", "속도", "메타데이터 지우기", "이어붙이기",
        ])
        #expect(actions.allSatisfy { $0.category == .tool })
        #expect(actions.allSatisfy { $0.title.count <= 10 }, "휠 칸에 맞는 짧은 이름")
        let group = try #require(actions[5] as? FileActionGroup)
        #expect(group.members.map(\.id) == ["tool.video.compress.1080p", "tool.video.compress.720p", "tool.video.compress.480p"])
        #expect(group.members.map(\.title) == ["1080p", "720p", "480p"])
        #expect(group.members.allSatisfy { $0.category == .tool })

        let mov = try await Fixtures.makeMOV(in: directory, seconds: 1)
        let wav = try Fixtures.makeWAV(in: directory, seconds: 1)
        let fileActions = actions.compactMap { $0 as? any FileAction }
        #expect(fileActions.count == 9)
        #expect(fileActions.filter { $0.canHandle([mov]) }.map(\.id) == Array(actions.map(\.id).dropLast()), "이어붙이기는 2개부터")
        #expect(fileActions.last?.canHandle([mov, mov]) == true)
        #expect(fileActions.allSatisfy { !$0.canHandle([wav]) }, "오디오에는 영상 도구가 없다")
        #expect(fileActions.allSatisfy { !$0.canHandle([mov, wav]) }, "섞인 입력에는 없다")
        #expect(group.children(for: [mov]).count == 3)
    }

    @Test func ffmpegItemsAreGreyedWithInstallHint() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 1)
        // 내용은 상관없다: 적용 판정은 형식(확장자)으로
        let mkv = directory.appending(path: "other.mkv")
        try Data([0x1A, 0x45, 0xDF, 0xA3]).write(to: mkv)
        let actions = VideoTools.makeAll(settings: settings).compactMap { $0 as? any FileAction }
        let reasons = Dictionary(uniqueKeysWithValues: actions.map { ($0.id, $0.unavailableReason(for: [mov])) })
        let required = "ffmpeg 필요 · brew install ffmpeg"
        #expect(reasons["tool.video.gif"] == required, "GIF 는 늘 ffmpeg")
        for id in ["tool.video.trim", "tool.video.split", "tool.video.mute", "tool.video.frames", "tool.video.compress"] {
            #expect(reasons[id] == .some(nil), "\(id): MOV 는 내장")
        }
        for action in actions.dropLast() {
            #expect(action.canHandle([mkv]), "\(action.id): MKV 에도 보인다")
            #expect(action.unavailableReason(for: [mkv]) == required, "\(action.id): MKV 는 ffmpeg 가 있어야")
        }
        let concat = try #require(actions.last)
        #expect(concat.unavailableReason(for: [mov, mov]) == nil)
        #expect(concat.unavailableReason(for: [mov, mkv]) == required)

        // 비활성 항목은 실행하지 않는다
        let gif = VideoGIFTool(settings: settings)
        await #expect(throws: (any Error).self) { _ = try await gif.perform([mov], progress: ConversionProgress()) }
        #expect(Fixtures.names(in: directory) == ["clip.mov", "other.mkv"])
    }

    // MARK: - 1. 자르기

    @Test func trimBuiltinFastAndPreciseWithNameCollision() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg") // 내장 경로만
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 3)
        let before = try Fixtures.signature(mov)
        let tool = VideoTrimTool(settings: settings)
        #expect(tool.unavailableReason(for: [mov]) == nil)

        let progress = ConversionProgress()
        let fast = try await MediaToolSheetScript.run([["start": "1", "end": "2.5"]]) {
            try await tool.perform([mov], progress: progress)
        }
        #expect(fast.map(\.lastPathComponent) == ["clip 트림.mov"])
        #expect(abs(try await Fixtures.duration(fast[0]) - 1.5) < 0.15)
        #expect(try await Fixtures.trackCount(fast[0], .video) == 1)
        #expect(try await Fixtures.trackCount(fast[0], .audio) == 1)
        #expect(progress.completed == 1)

        // 정확하게 + 끝 비움(끝까지). 같은 이름이 있으므로 "트림 2"
        let precise = try await MediaToolSheetScript.run([["start": "0:00.5", "end": "", "precise": "1"]]) {
            try await tool.perform([mov], progress: ConversionProgress())
        }
        #expect(precise.map(\.lastPathComponent) == ["clip 트림 2.mov"])
        #expect(abs(try await Fixtures.duration(precise[0]) - 2.5) < 0.15)

        #expect(try Fixtures.signature(mov) == before, "원본은 그대로")
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test func invalidTimesShowKoreanErrors() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 3)
        let trim = VideoTrimTool(settings: settings)
        let cases: [([String: String], String)] = [
            (["start": "5"], "시작이 길이(0:03)를 넘습니다"),
            (["start": "2", "end": "1"], "끝은 시작보다 뒤여야 합니다"),
            (["start": "abc"], "시작 시각을 읽을 수 없습니다 (예: 1:23.5 · 90 · 1분 30초)"),
            (["start": "0", "end": "1:60"], "끝 시각을 읽을 수 없습니다 (예: 1:23.5 · 90 · 1분 30초)"),
        ]
        for (answer, message) in cases {
            let error = await Fixtures.error {
                try await MediaToolSheetScript.run([answer]) { try await trim.perform([mov], progress: ConversionProgress()) }
            }
            #expect(error?.localizedDescription == message, "\(answer)")
        }
        let split = VideoSplitTool(settings: settings)
        let splitCases: [([String: String], String)] = [
            (["mode": "count", "value": "1"], "2 이상의 개수를 입력하세요 (예: 3)"),
            (["mode": "length", "value": "5"], "길이(0:03)보다 짧게 입력하세요"),
            (["mode": "length", "value": "x"], "조각 길이를 읽을 수 없습니다 (예: 1:00 · 30 · 2분)"),
        ]
        for (answer, message) in splitCases {
            let error = await Fixtures.error {
                try await MediaToolSheetScript.run([answer]) { try await split.perform([mov], progress: ConversionProgress()) }
            }
            #expect(error?.localizedDescription == message, "\(answer)")
        }
        let frames = VideoFramesTool(settings: settings)
        let framesError = await Fixtures.error {
            try await MediaToolSheetScript.run([["mode": "single", "time": "3"]]) {
                try await frames.perform([mov], progress: ConversionProgress())
            }
        }
        #expect(framesError?.localizedDescription == "시각이 길이(0:03)를 넘습니다")
        #expect(Fixtures.names(in: directory) == ["clip.mov"], "실패하면 아무것도 만들지 않는다")
    }

    @Test func sheetCancelThrowsCancellationAndLeavesNothing() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 1)
        let tools: [ConversionAction] = [VideoTrimTool(settings: settings), VideoSplitTool(settings: settings), VideoFramesTool(settings: settings)]
        for tool in tools {
            await #expect(throws: CancellationError.self, "\(tool.id)") {
                try await MediaToolSheetScript.run([nil]) { try await tool.perform([mov], progress: ConversionProgress()) }
            }
        }
        #expect(Fixtures.names(in: directory) == ["clip.mov"])
    }

    // MARK: - 길이를 못 읽는 입력 (SEC-B-7)

    /// 길이를 못 읽는 파일이 섞여도 나머지는 처리하고, 그 파일만 실패로 모아 알린다 (ConversionError.partial).
    @Test func unreadableDurationFailsOnlyThatFile() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg") // 내장 경로만
        defer { cleanup() }
        let first = try await Fixtures.makeMOV(in: directory, name: "a.mov", seconds: 2)
        let second = try await Fixtures.makeMOV(in: directory, name: "b.mov", seconds: 3)
        let broken = directory.appending(path: "broken.mp4")
        #expect(FileManager.default.createFile(atPath: broken.path, contents: Data()), "0바이트 영상")
        let signatures = try [first, second].map(Fixtures.signature)
        let tool = VideoTrimTool(settings: settings)
        #expect(tool.canHandle([first, broken, second]))

        let progress = ConversionProgress()
        let error = await Fixtures.error {
            try await MediaToolSheetScript.run([["start": "0.5", "end": "1.5"]]) {
                try await tool.perform([first, broken, second], progress: progress)
            }
        }
        let partial = try #require(error as? ConversionError, "\(String(describing: error))")
        #expect(partial.produced.map(\.lastPathComponent) == ["a 트림.mov", "b 트림.mov"])
        for output in partial.produced {
            #expect(abs(try await Fixtures.duration(output) - 1) < 0.15, "\(output.lastPathComponent)")
        }
        #expect(partial.failures.map(\.url) == [broken])
        #expect(partial.failures.first?.error.localizedDescription == "길이를 알 수 없습니다: broken.mp4")
        #expect(partial.localizedDescription == "3개 중 1개 실패: 길이를 알 수 없습니다: broken.mp4")
        #expect(progress.completed == 3)
        #expect(progress.produced == partial.produced)
        // 시트 문구와 범위 검사는 읽은 파일로만 (가장 짧은 길이 0:02), 건너뛰는 개수를 알린다
        let durations = try await tool.loadDurations([first, broken, second])
        #expect(durations.lengths.count == 2 && durations.failures.keys.contains(broken))
        #expect(abs(durations.shortest - 2) < 0.15)
        #expect(MediaTool.lengthMessage(lengths: [2, 3], skipped: 1) == "파일 2개 · 가장 짧은 길이 0:02 · 1개는 길이를 읽지 못해 건너뜁니다")
        #expect(try [first, second].map(Fixtures.signature) == signatures, "원본은 그대로")
        #expect(!Fixtures.names(in: directory).contains("broken 트림.mp4"))
        Fixtures.expectNoLeftovers(in: directory)

        // 하나도 못 읽으면 시트를 띄우지 않고 그 오류를 바로 던진다
        var unusedAnswers = -1
        let lone = await Fixtures.error {
            try await MediaToolSheetScript.run([["start": "0"]]) {
                do {
                    return try await tool.perform([broken], progress: ConversionProgress())
                } catch {
                    unusedAnswers = ToolInputSheet.scriptedAnswers.count
                    throw error
                }
            }
        }
        #expect(lone?.localizedDescription == "길이를 알 수 없습니다: broken.mp4")
        #expect(!(lone is ConversionError), "prepare 에서 바로")
        #expect(unusedAnswers == 1, "시트 답을 쓰지 않는다")
    }

    // MARK: - 2. 나누기

    @Test func splitByLengthAndByCount() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 3)
        let before = try Fixtures.signature(mov)
        let tool = VideoSplitTool(settings: settings)

        let byLength = try await MediaToolSheetScript.run([["mode": "length", "value": "1"]]) {
            try await tool.perform([mov], progress: ConversionProgress())
        }
        #expect(byLength.map(\.lastPathComponent) == ["clip 나눔"])
        let parts = Fixtures.names(in: byLength[0]).sorted()
        #expect(parts == ["clip 1.mov", "clip 2.mov", "clip 3.mov"])
        for part in parts {
            #expect(abs(try await Fixtures.duration(byLength[0].appending(path: part)) - 1) < 0.15, "\(part)")
        }

        let byCount = try await MediaToolSheetScript.run([["mode": "count", "value": "2"]]) {
            try await tool.perform([mov], progress: ConversionProgress())
        }
        #expect(byCount.map(\.lastPathComponent) == ["clip 나눔 2"], "폴더 이름도 겹치지 않는다")
        let halves = Fixtures.names(in: byCount[0]).sorted()
        #expect(halves == ["clip 1.mov", "clip 2.mov"])
        for half in halves {
            #expect(abs(try await Fixtures.duration(byCount[0].appending(path: half)) - 1.5) < 0.15, "\(half)")
        }
        #expect(try Fixtures.signature(mov) == before)
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test func splitPlanRules() throws {
        #expect(try VideoSplitTool.plan(mode: "length", value: "1:00", duration: 150).get().count == 3)
        #expect(try VideoSplitTool.plan(mode: "count", value: "4", duration: 10).get().map(\.end) == [2.5, 5, 7.5, 10])
        #expect((try? VideoSplitTool.plan(mode: "count", value: "100000", duration: 10).get()) == nil)
        #expect((try? VideoSplitTool.plan(mode: "length", value: "0.01", duration: 10).get()) == nil)
    }

    // MARK: - 4. 소리 없애기

    @Test func muteKeepsVideoOnly() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 3)
        let before = try Fixtures.signature(mov)
        let tool = VideoMuteTool(settings: settings)
        let muted = try await tool.perform([mov], progress: ConversionProgress())
        #expect(muted.map(\.lastPathComponent) == ["clip 무음.mov"])
        #expect(try await Fixtures.trackCount(muted[0], .audio) == 0)
        #expect(try await Fixtures.trackCount(muted[0], .video) == 1)
        #expect(abs(try await Fixtures.duration(muted[0]) - 3) < 0.15)
        // 이미 소리가 없으면 오류
        let error = await Fixtures.error { try await tool.perform([muted[0]], progress: ConversionProgress()) }
        #expect(error?.localizedDescription == "소리가 없는 영상입니다: clip 무음.mov")
        #expect(try Fixtures.signature(mov) == before)
        Fixtures.expectNoLeftovers(in: directory)
    }

    // MARK: - 5. 프레임 추출

    @Test func framesSingleAndInterval() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 3)
        let tool = VideoFramesTool(settings: settings)

        let png = try await MediaToolSheetScript.run([["mode": "single", "time": "1.5"]]) {
            try await tool.perform([mov], progress: ConversionProgress())
        }
        #expect(png.map(\.lastPathComponent) == ["clip 1.5s.png"])
        #expect(Fixtures.imageSize(png[0]) == CGSize(width: 320, height: 240))

        // 기본값: 가운데(1.5초), JPG
        let jpg = try await MediaToolSheetScript.run([["format": "jpg"]]) {
            try await tool.perform([mov], progress: ConversionProgress())
        }
        #expect(jpg.map(\.lastPathComponent) == ["clip 1.5s.jpg"])
        #expect(Fixtures.imageSize(jpg[0]) == CGSize(width: 320, height: 240))

        let folder = try await MediaToolSheetScript.run([["mode": "interval", "interval": "1"]]) {
            try await tool.perform([mov], progress: ConversionProgress())
        }
        #expect(folder.map(\.lastPathComponent) == ["clip 프레임"])
        #expect(Fixtures.names(in: folder[0]).sorted() == ["clip 001.png", "clip 002.png", "clip 003.png"])
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test func frameNamingAndTimes() {
        #expect(VideoFramesTool.timeLabel(83) == "1m23s")
        #expect(VideoFramesTool.timeLabel(83.4) == "1m23.4s")
        #expect(VideoFramesTool.timeLabel(0.5) == "0.5s")
        #expect(VideoFramesTool.timeLabel(3723) == "1h2m3s")
        #expect(VideoFramesTool.frameTimes(duration: 3, interval: 1) == [0, 1, 2])
        #expect(VideoFramesTool.frameTimes(duration: 3.2, interval: 1.5) == [0, 1.5, 3])
        if case .success = VideoFramesTool.parse(["mode": "interval", "interval": "0.001"], duration: 60) {
            Issue.record("프레임이 너무 많으면 막아야 한다")
        }
    }

    /// 간격마다의 장 수와 상한 경계 (SEC-B-6): 상한은 정확히 maximumFrames 장
    @Test func frameCountLimitBoundaries() {
        let limit = VideoFramesTool.maximumFrames
        #expect(limit == 1000)
        #expect(VideoFramesTool.frameCount(duration: 3, interval: 1) == 3)
        #expect(VideoFramesTool.frameCount(duration: 3.2, interval: 1.5) == 3)
        #expect(VideoFramesTool.frameCount(duration: 1000, interval: 1) == 1000, "길이 미만: 0…999초")
        #expect(VideoFramesTool.frameCount(duration: 1000.5, interval: 1) == 1001)
        #expect(VideoFramesTool.frameCount(duration: 5000, interval: 1) == 5000)
        #expect(VideoFramesTool.frameCount(duration: 0, interval: 1) == 0)
        #expect(VideoFramesTool.frameCount(duration: 10, interval: 0) == 0)
        #expect(VideoFramesTool.frameCount(duration: 1e12, interval: 1e-9) > limit, "아주 커도 넘치지 않는다")
        // 시각 목록은 상한을 넘지 않는다 (예전에는 1001장)
        #expect(VideoFramesTool.frameTimes(duration: 1000, interval: 1).count == limit)
        #expect(VideoFramesTool.frameTimes(duration: 5000, interval: 1).count == limit)
        #expect(VideoFramesTool.frameTimes(duration: 5000, interval: 1).last == Double(limit - 1))
        // 시트 검사도 같은 식: 1000장은 되고 1001장은 안 된다
        #expect((try? VideoFramesTool.parse(["mode": "interval", "interval": "1"], duration: 1000).get()) != nil)
        let over = VideoFramesTool.parse(["mode": "interval", "interval": "1"], duration: 1000.5)
        if case .failure(let error) = over {
            #expect(error.message == "프레임이 너무 많습니다 (최대 1000장). 간격을 늘리세요")
        } else {
            Issue.record("1001장은 막아야 한다")
        }
    }

    /// 여러 파일을 간격마다 뽑으면 파일마다 실제 길이로 상한을 다시 검사한다: 넘는 파일만 실패, 나머지는 결과가 남는다 (SEC-B-6)
    @Test func framesIntervalChecksEachFile() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg") // 내장 경로만
        defer { cleanup() }
        let short = try await Fixtures.makeMOV(in: directory, name: "short.mov", seconds: 1)
        let long = try await Fixtures.makeMOV(in: directory, name: "long.mov", seconds: 11)
        let tool = VideoFramesTool(settings: settings)
        // 0.01초 간격: short 100장 (시트 검사는 가장 짧은 파일로 통과), long 1100장 (상한 1000 초과)
        let progress = ConversionProgress()
        let error = await Fixtures.error {
            try await MediaToolSheetScript.run([["mode": "interval", "interval": "0.01", "format": "jpg"]]) {
                try await tool.perform([short, long], progress: progress)
            }
        }
        let partial = try #require(error as? ConversionError, "\(String(describing: error))")
        #expect(partial.produced.map(\.lastPathComponent) == ["short 프레임"])
        #expect(Fixtures.names(in: partial.produced[0]).count == 100)
        #expect(partial.failures.map(\.url) == [long])
        #expect(partial.failures.first?.error.localizedDescription == "프레임이 너무 많습니다 (최대 1000장): long.mov. 간격을 늘리세요")
        #expect(progress.completed == 2)
        #expect(!Fixtures.names(in: directory).contains("long 프레임"), "넘는 파일은 폴더도 만들지 않는다")
        Fixtures.expectNoLeftovers(in: directory)
    }

    /// ffmpeg 경로(MKV)도 파일마다 검사한다 (SEC-B-6)
    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func framesIntervalChecksEachFileWithFFmpeg() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let shortMOV = try await Fixtures.makeMOV(in: directory, name: "short-source.mov", seconds: 1)
        let longMOV = try await Fixtures.makeMOV(in: directory, name: "long-source.mov", seconds: 11)
        let short = try await Fixtures.ffmpeg(["-i", shortMOV.path, "-c", "copy"], output: directory.appending(path: "short.mkv"))
        let long = try await Fixtures.ffmpeg(["-i", longMOV.path, "-c", "copy"], output: directory.appending(path: "long.mkv"))
        let tool = VideoFramesTool(settings: settings)
        let error = await Fixtures.error {
            try await MediaToolSheetScript.run([["mode": "interval", "interval": "0.01", "format": "jpg"]]) {
                try await tool.perform([short, long], progress: ConversionProgress())
            }
        }
        let partial = try #require(error as? ConversionError, "\(String(describing: error))")
        #expect(partial.produced.map(\.lastPathComponent) == ["short 프레임"])
        let count = Fixtures.names(in: partial.produced[0]).count
        #expect(count >= 95 && count <= VideoFramesTool.maximumFrames, "1초 × 100장 남짓 (\(count))")
        #expect(partial.failures.map(\.url) == [long])
        #expect(!Fixtures.names(in: directory).contains("long 프레임"))
        Fixtures.expectNoLeftovers(in: directory)
    }

    // MARK: - 6. 크기 줄이기

    @Test func compressBuiltinSkipsLargerPresets() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let wide = try await Fixtures.makeMOV(in: directory, name: "wide.mov", seconds: 2, width: 1280, height: 720)
        let before = try Fixtures.signature(wide)
        let group = try #require(VideoTools.makeAll(settings: settings)[5] as? FileActionGroup)
        let tools = group.children(for: [wide]).compactMap { $0 as? VideoCompressTool }
        #expect(tools.map(\.preset) == [.p1080, .p720, .p480])

        let small = try await tools[2].perform([wide], progress: ConversionProgress())
        #expect(small.map(\.lastPathComponent) == ["wide 480p.mp4"])
        let size = try await Fixtures.videoSize(small[0])
        #expect(size.height <= 480 && size.height > 0)
        #expect(size.width < 1280)
        #expect(abs(try await Fixtures.duration(small[0]) - 2) < 0.15)

        for tool in tools.prefix(2) {
            let error = await Fixtures.error { try await tool.perform([wide], progress: ConversionProgress()) }
            #expect(error?.localizedDescription == "이미 \(tool.preset.label) 이하입니다: wide.mov")
        }
        #expect(try Fixtures.signature(wide) == before)
        Fixtures.expectNoLeftovers(in: directory)
    }

    // MARK: - 7. 이어붙이기

    @Test func concatBuiltinUsesFirstVideoSize() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let clip = try await Fixtures.makeMOV(in: directory, seconds: 3)
        let other = try await Fixtures.makeMOV(in: directory, name: "other.mp4", seconds: 1, width: 640, height: 360, audio: false, fileType: .mp4)
        let tool = VideoConcatTool(settings: settings)
        #expect(!tool.canHandle([clip]))
        #expect(tool.unavailableReason(for: [clip, other]) == nil)

        let progress = ConversionProgress()
        let joined = try await tool.perform([clip, other], progress: progress)
        #expect(joined.map(\.lastPathComponent) == ["clip 이어붙임.mov"])
        #expect(abs(try await Fixtures.duration(joined[0]) - 4) < 0.2)
        #expect(try await Fixtures.videoSize(joined[0]) == CGSize(width: 320, height: 240))
        #expect(try await Fixtures.trackCount(joined[0], .audio) == 1)
        #expect(progress.completed == 1)

        // 입력 순서를 따른다: 첫 영상이 MP4 면 mp4, 크기도 첫 영상
        let reversed = try await tool.perform([other, clip], progress: ConversionProgress())
        #expect(reversed.map(\.lastPathComponent) == ["other 이어붙임.mp4"])
        #expect(try await Fixtures.videoSize(reversed[0]) == CGSize(width: 640, height: 360))
        #expect(abs(try await Fixtures.duration(reversed[0]) - 4) < 0.2)
        Fixtures.expectNoLeftovers(in: directory)
    }

    // MARK: - ffmpeg

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func mkvToolsWithFFmpeg() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 3)
        let mkv = try await Fixtures.ffmpeg(["-i", mov.path, "-c", "copy"], output: directory.appending(path: "clip.mkv"))
        try FileManager.default.removeItem(at: mov)
        let before = try Fixtures.signature(mkv)

        let trim = VideoTrimTool(settings: settings)
        #expect(trim.unavailableReason(for: [mkv]) == nil)
        let fast = try await MediaToolSheetScript.run([["start": "1", "end": "2"]]) {
            try await trim.perform([mkv], progress: ConversionProgress())
        }
        #expect(fast.map(\.lastPathComponent) == ["clip 트림.mkv"])
        let fastLength = try await Fixtures.duration(fast[0])
        #expect(fastLength > 0.9 && fastLength < 2.3, "빠르게: 키프레임에서 시작할 수 있다 (\(fastLength))")
        let precise = try await MediaToolSheetScript.run([["start": "1", "end": "2", "precise": "1"]]) {
            try await trim.perform([mkv], progress: ConversionProgress())
        }
        #expect(precise.map(\.lastPathComponent) == ["clip 트림 2.mkv"])
        #expect(abs(try await Fixtures.duration(precise[0]) - 1) < 0.15)

        let split = try await MediaToolSheetScript.run([["mode": "count", "value": "3"]]) {
            try await VideoSplitTool(settings: settings).perform([mkv], progress: ConversionProgress())
        }
        #expect(Fixtures.names(in: split[0]).sorted() == ["clip 1.mkv", "clip 2.mkv", "clip 3.mkv"])

        let muted = try await VideoMuteTool(settings: settings).perform([mkv], progress: ConversionProgress())
        #expect(muted.map(\.lastPathComponent) == ["clip 무음.mkv"])
        let mutedInfo = try await MediaToolEngine.probe(muted[0], ffmpeg: Fixtures.ffmpegURL)
        #expect(mutedInfo.hasVideo && !mutedInfo.hasAudio)

        let frames = VideoFramesTool(settings: settings)
        let single = try await MediaToolSheetScript.run([["mode": "single", "time": "2", "format": "jpg"]]) {
            try await frames.perform([mkv], progress: ConversionProgress())
        }
        #expect(single.map(\.lastPathComponent) == ["clip 2s.jpg"])
        #expect(Fixtures.imageSize(single[0]) == CGSize(width: 320, height: 240))
        let interval = try await MediaToolSheetScript.run([["mode": "interval", "interval": "1"]]) {
            try await frames.perform([mkv], progress: ConversionProgress())
        }
        #expect(Fixtures.names(in: interval[0]).sorted() == ["clip 001.png", "clip 002.png", "clip 003.png"])

        #expect(try Fixtures.signature(mkv) == before)
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func gifWithFFmpeg() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 3, width: 640, height: 360)
        try Data("이미 있는 파일".utf8).write(to: directory.appending(path: "clip.gif"))
        let tool = VideoGIFTool(settings: settings)
        #expect(tool.unavailableReason(for: [mov]) == nil)
        let gif = try await MediaToolSheetScript.run([["start": "0.5", "length": "2", "fps": "10", "width": "320"]]) {
            try await tool.perform([mov], progress: ConversionProgress())
        }
        #expect(gif.map(\.lastPathComponent) == ["clip 2.gif"], "있는 파일은 덮어쓰지 않는다")
        let source = try #require(CGImageSourceCreateWithURL(gif[0] as CFURL, nil))
        let count = CGImageSourceGetCount(source)
        #expect(count >= 17 && count <= 23, "2초 × 10fps ≈ 20장 (\(count))")
        #expect(Fixtures.imageSize(gif[0])?.width == 320)

        let error = await Fixtures.error {
            try await MediaToolSheetScript.run([["start": "0", "length": "0"]]) { try await tool.perform([mov], progress: ConversionProgress()) }
        }
        #expect(error?.localizedDescription == "길이를 입력하세요 (예: 5)")
        await #expect(throws: CancellationError.self) {
            try await MediaToolSheetScript.run([nil]) { try await tool.perform([mov], progress: ConversionProgress()) }
        }
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func compressAndConcatWithFFmpeg() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let wideMOV = try await Fixtures.makeMOV(in: directory, name: "wide-source.mov", seconds: 2, width: 1280, height: 720)
        let wide = try await Fixtures.ffmpeg(["-i", wideMOV.path, "-c", "copy"], output: directory.appending(path: "wide.mkv"))
        let compress480 = VideoCompressTool(preset: .p480, settings: settings)
        let small = try await compress480.perform([wide], progress: ConversionProgress())
        #expect(small.map(\.lastPathComponent) == ["wide 480p.mp4"])
        #expect(try await Fixtures.videoSize(small[0]) == CGSize(width: 854, height: 480))
        #expect(abs(try await Fixtures.duration(small[0]) - 2) < 0.2)
        let error = await Fixtures.error {
            try await VideoCompressTool(preset: .p720, settings: settings).perform([wide], progress: ConversionProgress())
        }
        #expect(error?.localizedDescription == "이미 720p 이하입니다: wide.mkv")

        // MKV(소리 있음) + MP4(소리 없음, 다른 크기) → ffmpeg concat, 첫 영상 크기
        let clipMOV = try await Fixtures.makeMOV(in: directory, name: "clip-source.mov", seconds: 3)
        let clip = try await Fixtures.ffmpeg(["-i", clipMOV.path, "-c", "copy"], output: directory.appending(path: "clip.mkv"))
        let silent = try await Fixtures.makeMOV(in: directory, name: "silent.mp4", seconds: 1, width: 640, height: 360, audio: false, fileType: .mp4)
        let joined = try await VideoConcatTool(settings: settings).perform([clip, silent], progress: ConversionProgress())
        #expect(joined.map(\.lastPathComponent) == ["clip 이어붙임.mp4"])
        #expect(abs(try await Fixtures.duration(joined[0]) - 4) < 0.3)
        #expect(try await Fixtures.videoSize(joined[0]) == CGSize(width: 320, height: 240))
        #expect(try await Fixtures.trackCount(joined[0], .audio) == 1)
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func cancellationStopsFFmpegAndExportWithoutLeftovers() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let lavfi = [
            "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=90",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=90",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest",
        ]
        let mkv = try await Fixtures.ffmpeg(lavfi, output: directory.appending(path: "long.mkv"))
        let mp4 = try await Fixtures.ffmpeg(["-i", mkv.path, "-c", "copy"], output: directory.appending(path: "long.mp4"))
        let trim = VideoTrimTool(settings: settings)
        // ffmpeg 재인코딩(MKV)과 AVAssetExportSession 재인코딩(MP4) 모두. 진행률이 보이기 시작하면 바로 취소한다.
        for source in [mkv, mp4] {
            try await MediaToolSheetScript.run([["start": "0", "precise": "1"]]) {
                let progress = ConversionProgress()
                let task = Task { try await trim.perform([source], progress: progress) }
                await TestSupport.waitUntil(timeout: .seconds(30), "\(source.lastPathComponent) 진행 시작") { (progress.fraction ?? 0) > 0 }
                let cancelled = ContinuousClock.now
                task.cancel()
                await #expect(throws: CancellationError.self, "\(source.lastPathComponent)") { _ = try await task.value }
                #expect(ContinuousClock.now - cancelled < .seconds(5), "취소하면 곧 멈춘다")
            }
        }
        #expect(Fixtures.names(in: directory) == ["long.mkv", "long.mp4"], "임시 파일·반쯤 쓴 결과가 남지 않는다")
    }
}

// MARK: - 공용 도우미 (영상·오디오 도구 테스트)

/// 시트 답(ToolInputSheet.scriptedAnswers)은 전역이므로, 답을 넣고 쓰는 동안 다른 테스트가 끼어들지 않게 차례로 돌린다.
@MainActor
enum MediaToolSheetScript {
    private static var busy = false
    private static var waiters: [CheckedContinuation<Void, Never>] = []

    static func run<T>(_ answers: [[String: String]?], _ body: () async throws -> T) async throws -> T {
        while busy {
            await withCheckedContinuation { waiters.append($0) }
        }
        busy = true
        ToolInputSheet.scriptedAnswers = answers
        defer {
            ToolInputSheet.scriptedAnswers = []
            busy = false
            if !waiters.isEmpty { waiters.removeFirst().resume() }
        }
        return try await body()
    }
}

/// 영상·오디오 도구 테스트의 표본과 검사 도우미. 모두 주어진 폴더 안에만 쓴다.
enum MediaToolFixtures {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static let ffmpegPath = DragWheelSettings.defaultFFmpegPath
    static let hasFFmpeg = FileManager.default.isExecutableFile(atPath: ffmpegPath)
    static var ffmpegURL: URL { URL(fileURLWithPath: ffmpegPath) }

    /// 테스트 전용 UserDefaults 도메인의 설정 (끝에 cleanup 으로 값과 plist 파일을 지운다, TestSupport.makeDefaults)
    @MainActor
    static func makeSettings(ffmpeg: String = ffmpegPath) -> (settings: DragWheelSettings, cleanup: () -> Void) {
        let suite = TestSupport.makeDefaults("mediatools")
        let settings = DragWheelSettings(defaults: suite.defaults)
        settings.ffmpegPath = ffmpeg
        return (settings, suite.cleanup)
    }

    static func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    static func names(in directory: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    /// 폴더(와 그 아래)에 임시 파일(.toktok-tmp)이 남지 않았는지
    static func expectNoLeftovers(in directory: URL, sourceLocation: SourceLocation = #_sourceLocation) {
        let all = (FileManager.default.subpaths(atPath: directory.path) ?? []).filter { $0.contains("toktok-tmp") }
        #expect(all.isEmpty, "임시 파일이 남음: \(all)", sourceLocation: sourceLocation)
    }

    /// 크기와 수정 시각 (원본이 그대로인지)
    static func signature(_ url: URL) throws -> [String] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return ["\(attributes[.size] ?? "")", "\(attributes[.modificationDate] ?? "")"]
    }

    /// 던진 오류 (안 던지면 nil)
    static func error(_ body: () async throws -> Any) async -> Error? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error
        }
    }

    // MARK: 검사

    /// 길이(초): QuickTime 계열은 AVFoundation, 그 밖은 ffprobe
    static func duration(_ url: URL) async throws -> Double {
        if let format = FileFormat(fileExtension: url.pathExtension), ConversionRules.quickTimeReadable.contains(format) {
            return try await AVURLAsset(url: url).load(.duration).seconds
        }
        return try await MediaToolEngine.probe(url, ffmpeg: ffmpegURL).duration ?? -1
    }

    static func trackCount(_ url: URL, _ type: AVMediaType) async throws -> Int {
        try await AVURLAsset(url: url).loadTracks(withMediaType: type).count
    }

    /// 회전을 반영한 영상 크기
    static func videoSize(_ url: URL) async throws -> CGSize {
        guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first else { return .zero }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        return MediaToolEngine.displaySize(size, transform)
    }

    static func imageSize(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    /// 0번 채널의 [start, start+length) RMS
    static func rms(_ url: URL, from start: Double, length: Double) throws -> Float {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        file.framePosition = AVAudioFramePosition(start * rate)
        let count = AVAudioFrameCount(length * rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else {
            throw Failure(description: "버퍼 실패")
        }
        try file.read(into: buffer, frameCount: count)
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += data[index] * data[index] }
        return (sum / Float(buffer.frameLength)).squareRoot()
    }

    // MARK: 표본

    /// ffmpeg 로 표본을 만든다 (ffmpeg 가 있는 테스트에서만)
    @discardableResult
    static func ffmpeg(_ arguments: [String], output: URL) async throws -> URL {
        let result = try await Shell.run(ffmpegURL, ["-hide_banner", "-nostdin", "-y", "-loglevel", "error"] + arguments + [output.path])
        try Shell.check(result, tool: "ffmpeg")
        return output
    }

    /// 사인파 WAV (16비트)
    @discardableResult
    static func makeWAV(
        in directory: URL, name: String = "tone.wav", seconds: Double = 3, amplitude: Float = 0.5,
        frequency: Double = 440, sampleRate: Double = 44_100, channels: AVAudioChannelCount = 1
    ) throws -> URL {
        let url = directory.appending(path: name)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              let channelData = buffer.floatChannelData else { throw Failure(description: "오디오 버퍼 실패") }
        buffer.frameLength = frames
        for channel in 0..<Int(channels) {
            for index in 0..<Int(frames) {
                channelData[channel][index] = amplitude * Float(sin(2 * .pi * frequency * Double(index) / sampleRate))
            }
        }
        try file.write(from: buffer)
        file.close()
        return url
    }

    /// H.264 영상 (+ 44.1kHz AAC 사인파). 1초마다 키프레임, 프레임마다 밝기가 다르다.
    @discardableResult
    static func makeMOV(
        in directory: URL, name: String = "clip.mov", seconds: Int = 3, width: Int = 320, height: Int = 240,
        fps: Int = 10, audio: Bool = true, fileType: AVFileType = .mov
    ) async throws -> URL {
        let url = directory.appending(path: name)
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: fps, AVVideoAllowFrameReorderingKey: false],
        ])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)
        var audioInput: AVAssetWriterInput?
        if audio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audioInput = input
        }
        guard writer.startWriting() else { throw writer.error ?? Failure(description: "영상 쓰기 시작 실패") }
        writer.startSession(atSourceTime: .zero)

        let sampleRate = 44_100
        let format = try pcmFormat(sampleRate: sampleRate)
        let frames = seconds * fps
        let samplesPerFrame = sampleRate / fps
        // 준비된 입력부터 채운다 (한쪽을 기다리며 멈추면 쓰기가 교차 배치를 기다리다 서로 막힌다)
        var nextFrame = 0
        var nextAudio = audioInput == nil ? frames : 0
        let deadline = Date().addingTimeInterval(30)
        while nextFrame < frames || nextAudio < frames {
            var appended = false
            if nextFrame < frames, video.isReadyForMoreMediaData {
                let shade = UInt8(30 + (nextFrame * 200) / max(1, frames - 1))
                guard adaptor.append(try pixelBuffer(width: width, height: height, shade: shade),
                                     withPresentationTime: CMTime(value: CMTimeValue(nextFrame), timescale: CMTimeScale(fps))) else {
                    throw writer.error ?? Failure(description: "프레임 추가 실패")
                }
                nextFrame += 1
                if nextFrame == frames { video.markAsFinished() }
                appended = true
            }
            if let audioInput, nextAudio < frames, audioInput.isReadyForMoreMediaData {
                let sample = try sineSample(format: format, start: nextAudio * samplesPerFrame, count: samplesPerFrame, sampleRate: sampleRate)
                guard audioInput.append(sample) else { throw writer.error ?? Failure(description: "소리 추가 실패") }
                nextAudio += 1
                if nextAudio == frames { audioInput.markAsFinished() }
                appended = true
            }
            if !appended {
                guard Date() < deadline, writer.status == .writing else {
                    throw writer.error ?? Failure(description: "AVAssetWriterInput 이 준비되지 않는다")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure(description: "영상 쓰기 실패") }
        return url
    }

    /// 한 가지 밝기의 BGRA 프레임 + 왼쪽 위 흰 띠 (방향 확인용)
    private static func pixelBuffer(width: Int, height: Int, shade: UInt8) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &created) == kCVReturnSuccess,
              let buffer = created else { throw Failure(description: "픽셀 버퍼 실패") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw Failure(description: "픽셀 주소 실패") }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        memset(base, Int32(shade), bytesPerRow * height)
        for row in 0..<max(1, height / 8) {
            memset(base.advanced(by: row * bytesPerRow), 255, (width / 4) * 4)
        }
        return buffer
    }

    private static func pcmFormat(sampleRate: Int) throws -> CMAudioFormatDescription {
        var description = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        )
        guard status == noErr, let format else { throw Failure(description: "오디오 형식 실패 \(status)") }
        return format
    }

    private static func sineSample(format: CMAudioFormatDescription, start: Int, count: Int, sampleRate: Int) throws -> CMSampleBuffer {
        var samples = [Int16](repeating: 0, count: count)
        for index in 0..<count {
            samples[index] = Int16(sin(2 * .pi * 440 * Double(start + index) / Double(sampleRate)) * 8_000)
        }
        let length = count * 2
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: 0, blockBufferOut: &block
        ) == noErr, let block else { throw Failure(description: "블록 버퍼 실패") }
        let copied = samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == noErr else { throw Failure(description: "소리 복사 실패") }
        var sample: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample
        )
        guard status == noErr, let sample else { throw Failure(description: "소리 표본 실패 \(status)") }
        return sample
    }
}
