import AppKit
import AVFoundation
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 영상·오디오 덧붙임 도구 (MediaExtraTools.swift): 채널 바꾸기, 영상 속도, 메타데이터 지우기.
/// 모두 ffmpeg 가 있어야 하므로 실제 처리 테스트는 ffmpeg 가 없으면 건너뛴다. 표본과 도우미는 VideoToolTests.swift 의 MediaToolFixtures.
@Suite("영상·오디오 덧붙임 도구", .serialized, .isolatedToolSheets)
@MainActor
struct MediaExtraToolTests {
    typealias Fixtures = MediaToolFixtures
    let required = "ffmpeg 필요 · brew install ffmpeg"

    // MARK: - 목록·적용

    @Test func groupsIDsTitlesAndSymbols() {
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let channels = AudioChannelsTool.makeGroup(settings: settings)
        #expect(channels.id == "tool.audio.channels" && channels.title == "채널 바꾸기")
        #expect(channels.members.map(\.id) == ["tool.audio.channels.mono", "tool.audio.channels.stereo"])
        #expect(channels.members.map(\.title) == ["모노로", "스테레오로"])
        let speed = VideoSpeedTool.makeGroup(settings: settings)
        #expect(speed.id == "tool.video.speed" && speed.title == "속도")
        #expect(speed.members.map(\.id) == ["tool.video.speed.50", "tool.video.speed.150", "tool.video.speed.200", "tool.video.speed.custom"])
        #expect(speed.members.map(\.title) == ["0.5×", "1.5×", "2×", "속도 지정…"])
        let video = MediaStripMetadataTool(family: .video, settings: settings)
        let audio = MediaStripMetadataTool(family: .audio, settings: settings)
        #expect(video.id == "tool.video.stripMetadata" && audio.id == "tool.audio.stripMetadata")

        let all: [any FileAction] = ([channels, speed, video, audio] as [any FileAction]) + channels.members + speed.members
        #expect(Set(all.map(\.id)).count == all.count, "ID 가 겹친다")
        for action in all {
            #expect(action.category == .tool, "\(action.id)")
            #expect(action.title.count <= 10, "\(action.title) 이 길다")
            #expect(NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) != nil, "\(action.symbol) 없음")
        }
    }

    @Test func applicabilityAndFFmpegRequirement() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings(ffmpeg: "/nonexistent/ffmpeg")
        defer { cleanup() }
        let wav = try Fixtures.makeWAV(in: directory, seconds: 1)
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 1)
        let channels = AudioChannelsTool.makeGroup(settings: settings)
        let speed = VideoSpeedTool.makeGroup(settings: settings)
        let audioStrip = MediaStripMetadataTool(family: .audio, settings: settings)
        let videoStrip = MediaStripMetadataTool(family: .video, settings: settings)

        #expect(channels.canHandle([wav]) && audioStrip.canHandle([wav, wav]))
        #expect(speed.canHandle([mov]) && videoStrip.canHandle([mov, mov]))
        #expect(!channels.canHandle([mov]) && !audioStrip.canHandle([mov]), "영상에는 오디오 도구가 없다")
        #expect(!speed.canHandle([wav]) && !videoStrip.canHandle([wav]), "오디오에는 영상 도구가 없다")
        #expect(!videoStrip.canHandle([mov, wav]), "섞인 입력에는 없다")
        #expect(channels.children(for: [wav]).count == 2)
        #expect(speed.children(for: [mov]).count == 4)

        // 내장으로 처리하는 형식(MOV·WAV)도 늘 ffmpeg 가 있어야 한다
        let cases: [(action: any FileAction, input: URL)] = [(channels, wav), (audioStrip, wav), (speed, mov), (videoStrip, mov)]
        for (action, input) in cases {
            #expect(action.unavailableReason(for: [input]) == required, "\(action.id)")
        }
        await #expect(throws: (any Error).self) { _ = try await audioStrip.perform([wav], progress: ConversionProgress()) }
        await #expect(throws: (any Error).self) {
            _ = try await VideoSpeedTool(factor: 2, settings: settings).perform([mov], progress: ConversionProgress())
        }
        #expect(Fixtures.names(in: directory) == ["tone.wav", "clip.mov"], "실행하지 않으면 아무것도 만들지 않는다")
    }

    // MARK: - 인자 (ffmpeg 없이)

    @Test func atempoChainSplitsFactorsOutsideOneStage() {
        #expect(VideoSpeedTool.atempoChain(2) == "atempo=2")
        #expect(VideoSpeedTool.atempoChain(1.5) == "atempo=1.5")
        #expect(VideoSpeedTool.atempoChain(0.5) == "atempo=0.5")
        #expect(VideoSpeedTool.atempoChain(4) == "atempo=2,atempo=2")
        #expect(VideoSpeedTool.atempoChain(3) == "atempo=2,atempo=1.5")
        #expect(VideoSpeedTool.atempoChain(0.25) == "atempo=0.5,atempo=0.5")
        #expect(VideoSpeedTool.atempoChain(0.3) == "atempo=0.5,atempo=0.6")
    }

    @Test func speedTextParsingAndNames() {
        func parsed(_ text: String) -> Double? {
            if case .success(let value) = VideoSpeedTool.parse(text) { return value }
            return nil
        }
        func message(_ text: String) -> String? {
            if case .failure(let error) = VideoSpeedTool.parse(text) { return error.message }
            return nil
        }
        #expect(parsed("1.25") == 1.25)
        #expect(parsed(" 2x ") == 2)
        #expect(parsed("1.5×") == 1.5)
        #expect(parsed("3배") == 3)
        #expect(parsed("125%") == 1.25)
        #expect(parsed("0.25") == 0.25 && parsed("4") == 4, "범위 끝은 받는다")
        #expect(message("1") == "1배속은 원본과 같습니다")
        #expect(message("100%") == "1배속은 원본과 같습니다")
        for bad in ["5", "0.2", "abc", "", "-2", "nan"] {
            #expect(message(bad) == VideoSpeedTool.rangeMessage, "\(bad)")
        }
        #expect(VideoSpeedTool.factorText(0.5) == "0.5")
        #expect(VideoSpeedTool.factorText(2) == "2")
        #expect(VideoSpeedTool.factorText(1.25) == "1.25")
    }

    @Test func speedArgumentsUseOneFilterPerStream() {
        let input = URL(fileURLWithPath: "/tmp/in.mov")
        #expect(VideoSpeedTool.videoFilter(2, frameRate: "30000/1001") == "setpts=PTS/2,fps=30000/1001,scale=trunc(iw/2)*2:trunc(ih/2)*2")
        #expect(VideoSpeedTool.videoFilter(0.5, frameRate: nil) == "setpts=PTS/0.5,scale=trunc(iw/2)*2:trunc(ih/2)*2")

        let withAudio = VideoSpeedTool.arguments(input: input, factor: 4, hasAudio: true, frameRate: "25", extension: "mov")
        #expect(withAudio.filter { $0 == "-vf" }.count == 1, "컨테이너 코덱 인자의 -vf 는 빼고 하나만")
        #expect(withAudio.contains("-af") && withAudio.contains("atempo=2,atempo=2"))
        #expect(withAudio.contains("libx264") && withAudio.contains("aac"))
        #expect(!withAudio.contains("-an"))

        let silent = VideoSpeedTool.arguments(input: input, factor: 2, hasAudio: false, frameRate: nil, extension: "webm")
        #expect(silent.contains("-an") && !silent.contains("-af"))
        #expect(silent.contains("libvpx-vp9"))
        #expect(MediaToolEngine.removingOption("-vf", from: ["-vf", "a", "-c:v", "x", "-vf", "b"]) == ["-c:v", "x"])
    }

    @Test func channelAndMetadataArguments() {
        #expect(AudioChannelsTool.codecArguments(forExtension: "ogg", layout: .stereo) == ["-c:a", "vorbis", "-strict", "-2", "-ac", "2"])
        #expect(AudioChannelsTool.codecArguments(forExtension: "MP3", layout: .mono) == ["-c:a", "libmp3lame", "-q:a", "2", "-ac", "1"])
        #expect(AudioChannelsTool.codecArguments(forExtension: "xyz", layout: .stereo) == ["-ac", "2"], "모르는 형식은 ffmpeg 기본 코덱")
        #expect(AudioChannelsTool.cannotWrite(.mono, extension: "OGG"))
        #expect(!AudioChannelsTool.cannotWrite(.stereo, extension: "ogg"))

        let args = MediaStripMetadataTool.arguments(input: URL(fileURLWithPath: "/tmp/in.mp4"))
        for expected in [["-map_metadata", "-1"], ["-map_chapters", "-1"], ["-fflags", "+bitexact"], ["-c", "copy"]] {
            #expect(args.indices.dropLast().contains { Array(args[$0...($0 + 1)]) == expected }, "\(expected)")
        }
        #expect(!args.contains("0") && !args.contains { $0.hasPrefix("0:d") || $0.hasPrefix("0:t") }, "데이터·첨부 스트림은 옮기지 않는다")
    }

    // MARK: - 채널 바꾸기 (ffmpeg)

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func channelsMixDownAndUp() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let stereo = try Fixtures.makeWAV(in: directory, name: "stereo.wav", seconds: 2, channels: 2)
        let mono = try Fixtures.makeWAV(in: directory, name: "mono.wav", seconds: 2)
        let mp3 = try await Fixtures.ffmpeg(["-i", stereo.path, "-c:a", "libmp3lame", "-q:a", "2"], output: directory.appending(path: "song.mp3"))
        let before = try [stereo, mono, mp3].map(Fixtures.signature)
        let toMono = AudioChannelsTool(layout: .mono, settings: settings)
        let toStereo = AudioChannelsTool(layout: .stereo, settings: settings)

        let monos = try await toMono.perform([stereo, mp3], progress: ConversionProgress())
        #expect(monos.map(\.lastPathComponent) == ["stereo 모노.wav", "song 모노.mp3"], "같은 형식 그대로")
        #expect(try AVAudioFile(forReading: monos[0]).fileFormat.channelCount == 1)
        #expect(try await MediaToolEngine.probe(monos[1], ffmpeg: Fixtures.ffmpegURL).channels == 1)
        #expect(abs(try await Fixtures.duration(monos[0]) - 2) < 0.05)
        #expect(try Fixtures.rms(monos[0], from: 0.5, length: 0.5) > 0.2, "섞어도 소리는 남는다")

        let stereos = try await toStereo.perform([mono], progress: ConversionProgress())
        #expect(stereos.map(\.lastPathComponent) == ["mono 스테레오.wav"])
        #expect(try AVAudioFile(forReading: stereos[0]).fileFormat.channelCount == 2)

        let already = await Fixtures.error { try await toMono.perform([mono], progress: ConversionProgress()) }
        #expect(already?.localizedDescription == "이미 모노입니다: mono.wav")
        #expect(try [stereo, mono, mp3].map(Fixtures.signature) == before, "원본은 그대로")
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func oggCannotBecomeMono() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let wav = try Fixtures.makeWAV(in: directory, seconds: 1, channels: 2)
        let ogg = try await Fixtures.ffmpeg(["-i", wav.path, "-c:a", "vorbis", "-strict", "-2", "-ac", "2"], output: directory.appending(path: "voice.ogg"))
        let toMono = AudioChannelsTool(layout: .mono, settings: settings)
        #expect(toMono.unavailableReason(for: [ogg]) == AudioChannelsTool.oggMonoMessage, "OGG 만이면 흐리게")
        #expect(toMono.unavailableReason(for: [ogg, wav]) == nil, "섞여 있으면 OGG 만 실패")
        let error = await Fixtures.error { try await toMono.perform([ogg, wav], progress: ConversionProgress()) }
        let partial = try #require(error as? ConversionError)
        #expect(partial.produced.map(\.lastPathComponent) == ["tone 모노.wav"])
        #expect(partial.failures.map(\.url) == [ogg])
        #expect(partial.failures.first?.error.localizedDescription == "OGG 는 모노로 쓸 수 없습니다: voice.ogg")
        Fixtures.expectNoLeftovers(in: directory)
    }

    // MARK: - 영상 속도 (ffmpeg)

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func speedPresetsChangeLengthAndKeepContainer() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 4)
        let silent = try await Fixtures.makeMOV(in: directory, name: "silent.mov", seconds: 2, audio: false)
        let before = try [mov, silent].map(Fixtures.signature)

        let fast = try await VideoSpeedTool(factor: 2, settings: settings).perform([mov, silent], progress: ConversionProgress())
        #expect(fast.map(\.lastPathComponent) == ["clip 2x.mov", "silent 2x.mov"])
        #expect(abs(try await Fixtures.duration(fast[0]) - 2) < 0.15)
        #expect(try await Fixtures.trackCount(fast[0], .audio) == 1)
        #expect(abs(try await Fixtures.duration(fast[1]) - 1) < 0.15)
        #expect(try await Fixtures.trackCount(fast[1], .audio) == 0, "소리가 없는 영상은 소리 없이")
        #expect(try await Fixtures.videoSize(fast[0]) == CGSize(width: 320, height: 240))

        let slow = try await VideoSpeedTool(factor: 0.5, settings: settings).perform([mov], progress: ConversionProgress())
        #expect(slow.map(\.lastPathComponent) == ["clip 0.5x.mov"])
        #expect(abs(try await Fixtures.duration(slow[0]) - 8) < 0.2)
        #expect(try await Fixtures.trackCount(slow[0], .audio) == 1)

        #expect(try [mov, silent].map(Fixtures.signature) == before, "원본은 그대로")
        Fixtures.expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func customSpeedAsksAndChainsAtempo() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let mov = try await Fixtures.makeMOV(in: directory, seconds: 4)
        let custom = VideoSpeedTool(factor: nil, settings: settings)

        let outputs = try await MediaToolSheetScript.run([["speed": "4x"]]) {
            try await custom.perform([mov], progress: ConversionProgress())
        }
        #expect(outputs.map(\.lastPathComponent) == ["clip 4x.mov"])
        #expect(abs(try await Fixtures.duration(outputs[0]) - 1) < 0.15)
        #expect(try await Fixtures.trackCount(outputs[0], .audio) == 1, "atempo 두 단으로 4배")

        let invalid = await Fixtures.error {
            try await MediaToolSheetScript.run([["speed": "1"]]) { try await custom.perform([mov], progress: ConversionProgress()) }
        }
        #expect(invalid?.localizedDescription == "1배속은 원본과 같습니다")
        await #expect(throws: CancellationError.self) {
            try await MediaToolSheetScript.run([nil]) { try await custom.perform([mov], progress: ConversionProgress()) }
        }
        #expect(Fixtures.names(in: directory) == ["clip.mov", "clip 4x.mov"], "실패·취소하면 아무것도 만들지 않는다")
    }

    // MARK: - 메타데이터 지우기 (ffmpeg)

    @Test(.enabled(if: MediaToolFixtures.hasFFmpeg, "ffmpeg 가 없으면 건너뜀 (/opt/homebrew/bin/ffmpeg)"))
    func stripMetadataRemovesTagsWithoutReencoding() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { Fixtures.remove(directory) }
        let (settings, cleanup) = Fixtures.makeSettings()
        defer { cleanup() }
        let tags = [
            "-metadata", "title=Secret Title", "-metadata", "comment=Secret Comment", "-metadata", "artist=Secret Artist",
            "-metadata", "location=+37.5665+126.9780/", "-metadata", "creation_time=2020-01-02T03:04:05Z",
        ]
        let mp4 = try await Fixtures.ffmpeg(
            ["-f", "lavfi", "-i", "testsrc=size=160x120:rate=10:duration=2", "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
             "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+use_metadata_tags"] + tags,
            output: directory.appending(path: "trip.mp4")
        )
        let mp3 = try await Fixtures.ffmpeg(
            ["-f", "lavfi", "-i", "sine=frequency=440:duration=2", "-c:a", "libmp3lame"] + tags,
            output: directory.appending(path: "song.mp3")
        )
        #expect(try await Self.tagValues(mp4).contains("Secret Title"), "표본에 태그가 있어야 검사가 뜻이 있다")
        let before = try [mp4, mp3].map(Fixtures.signature)

        let video = try await MediaStripMetadataTool(family: .video, settings: settings).perform([mp4], progress: ConversionProgress())
        let audio = try await MediaStripMetadataTool(family: .audio, settings: settings).perform([mp3], progress: ConversionProgress())
        #expect(video.map(\.lastPathComponent) == ["trip 메타데이터 없음.mp4"])
        #expect(audio.map(\.lastPathComponent) == ["song 메타데이터 없음.mp3"])
        for output in video + audio {
            let values = try await Self.tagValues(output)
            for secret in ["Secret", "37.5665", "2020-01-02", "Lavf"] {
                #expect(!values.contains(secret), "\(output.lastPathComponent): \(secret) 가 남음 — \(values)")
            }
            let raw = try Data(contentsOf: output)
            #expect(raw.range(of: Data("Secret".utf8)) == nil, "\(output.lastPathComponent): 파일 안에도 남지 않는다")
        }
        // 다시 인코딩하지 않는다: 스트림 구성과 길이가 같다
        let original = try await MediaToolEngine.probe(mp4, ffmpeg: Fixtures.ffmpegURL)
        let stripped = try await MediaToolEngine.probe(video[0], ffmpeg: Fixtures.ffmpegURL)
        #expect(stripped.hasVideo && stripped.hasAudio && stripped.width == original.width)
        #expect(abs((stripped.duration ?? 0) - (original.duration ?? -1)) < 0.05)
        #expect(try await Self.tagValues(mp4).contains("Secret Title"), "원본의 태그는 그대로")
        #expect(try [mp4, mp3].map(Fixtures.signature) == before)
        Fixtures.expectNoLeftovers(in: directory)
    }

    /// ffprobe 로 읽은 전체·스트림 태그 값을 한 글로 (검사용)
    private static func tagValues(_ url: URL) async throws -> String {
        let ffprobe = try #require(ExternalTools.ffprobe(nextTo: Fixtures.ffmpegURL))
        let lines = MediaToolLines()
        let result = try await Shell.run(
            ffprobe, ["-v", "error", "-show_entries", "format_tags:stream_tags", "-of", "json", url.path],
            onStdoutLine: { lines.append($0) }
        )
        try Shell.check(result, tool: "ffprobe")
        return lines.text
    }
}
