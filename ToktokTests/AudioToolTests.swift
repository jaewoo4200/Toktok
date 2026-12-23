import AVFoundation
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 오디오 도구 (SPEC F-32): 자르기·음량 맞추기·이어붙이기·페이드 인·아웃.
/// 표본과 도우미는 VideoToolTests.swift 의 MediaToolFixtures·MediaToolSheetScript 를 쓴다.
@Suite("오디오 도구", .serialized, .isolatedToolSheets)
@MainActor
struct AudioToolTests {
    typealias Fixtures = MediaToolFixtures
    let required = "ffmpeg 필요 · brew install ffmpeg"

    // MARK: - 목록·적용

    @Test func makeAllOrderIDsAndApplicability() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let actions = AudioTools.makeAll(settings: settings)
        #expect(actions.map(\.id) == [
            "tool.audio.trim", "tool.audio.normalize", "tool.audio.concat", "tool.audio.fade", "tool.audio.channels", "tool.audio.stripMetadata",
        ])
        #expect(actions.map(\.title) == ["자르기…", "음량 맞추기", "이어붙이기", "페이드 인·아웃…", "채널 바꾸기", "메타데이터 지우기"])
        #expect(actions.allSatisfy { $0.category == .tool && $0.title.count <= 10 })

        let wav = try Fixtures.makeWAV(in: directory, seconds: 1)
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 1)
        let fileActions = actions.compactMap { $0 as? any FileAction }
        #expect(fileActions.filter { $0.canHandle([wav]) }.map(\.id) == [
            "tool.audio.trim", "tool.audio.normalize", "tool.audio.fade", "tool.audio.channels", "tool.audio.stripMetadata",
        ])
        #expect(fileActions.filter { $0.canHandle([wav, wav]) }.map(\.id) == actions.map(\.id))
        #expect(fileActions.allSatisfy { !$0.canHandle([mov]) }, "영상에는 오디오 도구가 없다")
        #expect(fileActions.allSatisfy { !$0.canHandle([wav, mov]) })
    }

    @Test func ffmpegItemsAreGreyedWithInstallHint() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let wav = try Fixtures.makeWAV(in: directory, seconds: 1)
        let ogg = directory.appending(path: "voice.ogg")
        try Data("OggS".utf8).write(to: ogg)
        let trim = AudioTrimTool(settings: settings)
        let normalize = AudioNormalizeTool(settings: settings)
        let concat = AudioConcatTool(settings: settings)
        let fade = AudioFadeTool(settings: settings)
        #expect(trim.unavailableReason(for: [wav]) == nil, "WAV 자르기는 내장(M4A)")
        #expect(trim.canHandle([ogg]))
        #expect(trim.unavailableReason(for: [ogg]) == required)
        #expect(normalize.unavailableReason(for: [wav]) == required)
        #expect(fade.unavailableReason(for: [wav]) == required)
        #expect(concat.unavailableReason(for: [wav, wav]) == nil)
        #expect(concat.unavailableReason(for: [wav, ogg]) == required)
        await #expect(throws: (any Error).self) { _ = try await normalize.perform([wav], progress: ConversionProgress()) }
        #expect(Fixtures.names(in: directory) == ["tone.wav", "voice.ogg"])
    }

    // MARK: - 내장 (ffmpeg 없음)

    @Test func trimWithoutFFmpegWritesM4A() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let wav = try Fixtures.makeWAV(in: directory, seconds: 3)
        let before = try Fixtures.signature(wav)
        let tool = AudioTrimTool(settings: settings)
        let progress = ConversionProgress()
        let first = try await MediaToolSheetScript.run([["start": "0.5", "end": "2"]]) {
            try await tool.perform([wav], progress: progress)
        }
        #expect(first.map(\.lastPathComponent) == ["tone 트림.m4a"])
        #expect(abs(try await Fixtures.duration(first[0]) - 1.5) < 0.1)
        #expect(progress.completed == 1)
        let second = try await MediaToolSheetScript.run([["start": "1"]]) {
            try await tool.perform([wav], progress: ConversionProgress())
        }
        #expect(second.map(\.lastPathComponent) == ["tone 트림 2.m4a"], "있는 이름은 덮어쓰지 않는다")
        #expect(abs(try await Fixtures.duration(second[0]) - 2) < 0.1)
        #expect(try Fixtures.signature(wav) == before)
        Fixtures.expectNoLeftovers(in: directory)
    }

    /// 길이를 못 읽는 파일이 섞여도 나머지는 처리하고, 그 파일만 실패로 모아 알린다 (SEC-B-7). 내장·ffmpeg 경로 모두.
    @Test func unreadableDurationFailsOnlyThatFile() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let a = try Fixtures.makeWAV(in: directory, name: "a.wav", seconds: 2)
        let b = try Fixtures.makeWAV(in: directory, name: "b.wav", seconds: 3)
        let broken = directory.appending(path: "broken.m4a")
        #expect(FileManager.default.createFile(atPath: broken.path, contents: Data()), "0바이트 오디오")
        let signatures = try [a, b].map(Fixtures.signature)

        var paths = ["/nonexistent/ffmpeg": "m4a"]
        if Fixtures.hasFFmpeg { paths[Fixtures.ffmpegPath] = "wav" }
        for (ffmpeg, ext) in paths.sorted(by: { $0.key < $1.key }) {
            let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: ffmpeg)
            defer { cleanup() }
            let tool = AudioTrimTool(settings: settings)
            #expect(tool.canHandle([a, broken, b]))
            #expect(tool.unavailableReason(for: [a, broken, b]) == nil)
            let progress = ConversionProgress()
            let error = await Fixtures.error {
                try await MediaToolSheetScript.run([["start": "0.5", "end": "1.5"]]) {
                    try await tool.perform([a, broken, b], progress: progress)
                }
            }
            let partial = try #require(error as? ConversionError, "\(ffmpeg): \(String(describing: error))")
            #expect(partial.produced.map(\.lastPathComponent) == ["a 트림.\(ext)", "b 트림.\(ext)"], "\(ffmpeg)")
            for output in partial.produced {
                #expect(abs(try await Fixtures.duration(output) - 1) < 0.1, "\(output.lastPathComponent)")
                try FileManager.default.removeItem(at: output)
            }
            #expect(partial.failures.map(\.url) == [broken], "\(ffmpeg)")
            #expect(partial.failures.first?.error.localizedDescription == "길이를 알 수 없습니다: broken.m4a", "\(ffmpeg)")
            #expect(progress.completed == 3)
        }
        #expect(try [a, b].map(Fixtures.signature) == signatures, "원본은 그대로")
        #expect(Fixtures.names(in: directory) == ["a.wav", "b.wav", "broken.m4a"])
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test func concatWithoutFFmpegWritesM4A() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let a = try Fixtures.makeWAV(in: directory, name: "a.wav", seconds: 1)
        let b = try Fixtures.makeWAV(in: directory, name: "b.wav", seconds: 2, frequency: 660)
        let tool = AudioConcatTool(settings: settings)
        #expect(!tool.canHandle([a]))
        let joined = try await tool.perform([a, b], progress: ConversionProgress())
        #expect(joined.map(\.lastPathComponent) == ["a 이어붙임.m4a"])
        #expect(abs(try await Fixtures.duration(joined[0]) - 3) < 0.1)
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test func invalidRangeAndCancel() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let wav = try Fixtures.makeWAV(in: directory, seconds: 3)
        let tool = AudioTrimTool(settings: settings)
        let beyond = await Fixtures.error {
            try await MediaToolSheetScript.run([["start": "4"]]) { try await tool.perform([wav], progress: ConversionProgress()) }
        }
        #expect(beyond?.localizedDescription == "시작이 길이(0:03)를 넘습니다")
        await #expect(throws: CancellationError.self) {
            try await MediaToolSheetScript.run([nil]) { try await tool.perform([wav], progress: ConversionProgress()) }
        }
        let backwards = await Fixtures.error {
            try await MediaToolSheetScript.run([["start": "2", "end": "1"]]) { try await tool.perform([wav], progress: ConversionProgress()) }
        }
        #expect(backwards?.localizedDescription == "끝은 시작보다 뒤여야 합니다")
        #expect(Fixtures.names(in: directory) == ["tone.wav"], "실패·취소하면 아무것도 만들지 않는다")
    }

    @Test func fadeAndLoudnessRules() {
        switch AudioFadeTool.parse(["in": "2", "out": "2"], duration: 3) {
        case .success: Issue.record("합이 길이보다 길면 막아야 한다")
        case .failure(let error): #expect(error.message == "페이드 길이의 합이 길이(0:03)보다 깁니다")
        }
        if case .failure(let error) = AudioFadeTool.parse(["in": "0", "out": ""], duration: 3) {
            #expect(error.message == "페이드 길이를 입력하세요 (예: 2)")
        } else {
            Issue.record("둘 다 0 이면 막아야 한다")
        }
        #expect(AudioFadeTool.filter(fadeIn: 1, fadeOut: 0.5, duration: 3) == "afade=t=in:st=0:d=1.000,afade=t=out:st=2.500:d=0.500")
        #expect(AudioFadeTool.filter(fadeIn: 0, fadeOut: 1, duration: 3) == "afade=t=out:st=2.000:d=1.000")

        let stderr = """
        [Parsed_loudnorm_0 @ 0x1]
        {
        \t"input_i" : "-21.82",
        \t"input_tp" : "-17.70",
        \t"input_lra" : "0.10",
        \t"input_thresh" : "-31.82",
        \t"output_i" : "-15.98",
        \t"target_offset" : "-0.02"
        }
        [out#0/null @ 0x2] video:0KiB
        """
        let measured = MediaToolEngine.parseLoudness(stderr)
        #expect(measured == MediaToolEngine.LoudnessMeasurement(integrated: -21.82, truePeak: -17.70, range: 0.10, threshold: -31.82, offset: -0.02))
        #expect(AudioNormalizeTool.secondPassFilter(measured).contains("measured_I=-21.82:measured_TP=-17.70"))
        #expect(AudioNormalizeTool.secondPassFilter(measured).contains("linear=true"))
        #expect(MediaToolEngine.parseLoudness(stderr.replacingOccurrences(of: "\"-21.82\"", with: "\"-inf\"")) == nil, "무음이면 한 번에 처리")
        #expect(AudioNormalizeTool.secondPassFilter(nil) == "loudnorm=I=-16:TP=-1.5:LRA=11")
        #expect(MediaToolEngine.audioCodecArguments(forExtension: "ogg") == ["-c:a", "vorbis", "-strict", "-2", "-ac", "2"])
        #expect(MediaToolEngine.audioCodecArguments(forExtension: "MP3") == ["-c:a", "libmp3lame", "-q:a", "2"])
        #expect(MediaToolEngine.outputSampleRate(forExtension: "opus", source: 44_100) == 48_000)
        #expect(MediaToolEngine.outputSampleRate(forExtension: "wav", source: 44_100) == 44_100)
    }

    // MARK: - ffmpeg

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func trimKeepsFormatWithFFmpeg() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let wav = try Fixtures.makeWAV(in: directory, seconds: 3)
        let mp3 = try await Fixtures.ffmpeg(["-i", wav.path, "-c:a", "libmp3lame", "-q:a", "2"], output: directory.appending(path: "song.mp3"))
        let ogg = try await Fixtures.ffmpeg(["-i", wav.path, "-c:a", "vorbis", "-strict", "-2", "-ac", "2"], output: directory.appending(path: "voice.ogg"))
        let before = try [wav, mp3, ogg].map(Fixtures.signature)
        let tool = AudioTrimTool(settings: settings)
        let outputs = try await MediaToolSheetScript.run([["start": "0.5", "end": "2"]]) {
            try await tool.perform([wav, mp3, ogg], progress: ConversionProgress())
        }
        #expect(outputs.map(\.lastPathComponent) == ["tone 트림.wav", "song 트림.mp3", "voice 트림.ogg"], "같은 형식 그대로")
        #expect(abs(try await Fixtures.duration(outputs[0]) - 1.5) < 0.05)
        #expect(abs(try await Fixtures.duration(outputs[1]) - 1.5) < 0.1)
        #expect(abs(try await Fixtures.duration(outputs[2]) - 1.5) < 0.1)
        #expect(try [wav, mp3, ogg].map(Fixtures.signature) == before)
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func normalizeRaisesQuietAudioAndKeepsSampleRate() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let quiet = try Fixtures.makeWAV(in: directory, name: "quiet.wav", seconds: 3, amplitude: 0.02)
        let before = try Fixtures.signature(quiet)
        let progress = ConversionProgress()
        let outputs = try await AudioNormalizeTool(settings: settings).perform([quiet], progress: progress)
        #expect(outputs.map(\.lastPathComponent) == ["quiet 정규화.wav"])
        let file = try AVAudioFile(forReading: outputs[0])
        #expect(file.fileFormat.sampleRate == 44_100, "loudnorm 의 192kHz 가 아니라 원래 샘플레이트")
        #expect(abs(try await Fixtures.duration(outputs[0]) - 3) < 0.05)
        let original = try Fixtures.rms(quiet, from: 1, length: 1)
        let louder = try Fixtures.rms(outputs[0], from: 1, length: 1)
        #expect(louder > original * 3, "조용한 소리가 커진다 (\(original) → \(louder))")
        #expect(progress.completed == 1)
        #expect(try Fixtures.signature(quiet) == before)
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func concatKeepsFirstFormatWithFFmpeg() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let a = try Fixtures.makeWAV(in: directory, name: "a.wav", seconds: 1)
        let source = try Fixtures.makeWAV(in: directory, name: "b-source.wav", seconds: 2, frequency: 660, sampleRate: 48_000, channels: 2)
        let b = try await Fixtures.ffmpeg(["-i", source.path, "-c:a", "libmp3lame", "-q:a", "2"], output: directory.appending(path: "b.mp3"))
        let joined = try await AudioConcatTool(settings: settings).perform([a, b], progress: ConversionProgress())
        #expect(joined.map(\.lastPathComponent) == ["a 이어붙임.wav"])
        let file = try AVAudioFile(forReading: joined[0])
        #expect(file.fileFormat.sampleRate == 44_100)
        #expect(file.fileFormat.channelCount == 1, "첫 파일의 채널 수")
        #expect(abs(try await Fixtures.duration(joined[0]) - 3) < 0.1)
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func fadeInAndOutWithFFmpeg() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let tone = try Fixtures.makeWAV(in: directory, seconds: 3)
        let tool = AudioFadeTool(settings: settings)
        let outputs = try await MediaToolSheetScript.run([["in": "1", "out": "1"]]) {
            try await tool.perform([tone], progress: ConversionProgress())
        }
        #expect(outputs.map(\.lastPathComponent) == ["tone 페이드.wav"])
        #expect(abs(try await Fixtures.duration(outputs[0]) - 3) < 0.05)
        let middle = try Fixtures.rms(outputs[0], from: 1.2, length: 0.5)
        let head = try Fixtures.rms(outputs[0], from: 0, length: 0.1)
        let tail = try Fixtures.rms(outputs[0], from: 2.9, length: 0.1)
        #expect(middle > 0.2)
        #expect(head < middle * 0.2, "처음은 작게 (\(head) / \(middle))")
        #expect(tail < middle * 0.2, "끝은 작게 (\(tail) / \(middle))")

        let error = await Fixtures.error {
            try await MediaToolSheetScript.run([["in": "2", "out": "2"]]) { try await tool.perform([tone], progress: ConversionProgress()) }
        }
        #expect(error?.localizedDescription == "페이드 길이의 합이 길이(0:03)보다 깁니다")
        await #expect(throws: CancellationError.self) {
            try await MediaToolSheetScript.run([nil]) { try await tool.perform([tone], progress: ConversionProgress()) }
        }
        #expect(Fixtures.names(in: directory) == ["tone.wav", "tone 페이드.wav"])
    }

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func cancellationStopsFFmpegWithoutLeftovers() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let long = try await Fixtures.ffmpeg(
            ["-f", "lavfi", "-i", "sine=frequency=440:duration=900", "-ac", "2", "-c:a", "flac"],
            output: directory.appending(path: "long.flac")
        )
        let progress = ConversionProgress()
        let task = Task { try await AudioNormalizeTool(settings: settings).perform([long], progress: progress) }
        await TestSupport.waitUntil(timeout: .seconds(30), "음량 측정 시작") { (progress.fraction ?? 0) > 0 }
        let cancelled = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(ContinuousClock.now - cancelled < .seconds(5), "취소하면 곧 멈춘다")
        #expect(Fixtures.names(in: directory) == ["long.flac"])
    }
}
