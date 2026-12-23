import AVFoundation
import Foundation
import ToktokCore

/// 오디오 도구 (SPEC F-32): 드래그 휠·액션 목록의 "도구" 분류.
/// ffmpeg 가 있으면 원본과 같은 형식으로 다시 쓰고, 없으면 AVFoundation 이 읽는 형식(MP3/M4A/WAV/AIFF/AAC/FLAC)만 M4A 로 처리한다.
/// 음량 맞추기와 페이드는 ffmpeg 가 있어야 한다. 원본은 건드리지 않는다.
@MainActor
enum AudioTools {
    /// 표시 순서대로
    static func makeAll(settings: DragWheelSettings? = nil) -> [ItemAction] {
        [
            AudioTrimTool(settings: settings),
            AudioNormalizeTool(settings: settings),
            AudioConcatTool(settings: settings),
            AudioFadeTool(settings: settings),
            AudioChannelsTool.makeGroup(settings: settings),
            MediaStripMetadataTool(family: .audio, settings: settings),
        ]
    }
}

// MARK: - 8. 자르기

/// 오디오 자르기: 시작·끝(비우면 끝까지).
/// - ffmpeg 가 있으면 같은 형식으로 → "이름 트림.ext" (확장자에 맞는 코덱으로 다시 인코딩).
/// - 없으면 AVAssetExportSession(AppleM4A) 로 → "이름 트림.m4a" (형식이 M4A 로 바뀐다). AVFoundation 이 못 읽는 형식은 비활성.
@MainActor
final class AudioTrimTool: MediaTool {

    init(settings: DragWheelSettings? = nil) {
        super.init(
            id: "tool.audio.trim", title: "자르기…", symbol: "scissors", family: .audio,
            builtinFormats: MediaToolEngine.coreAudioReadable, settings: settings
        )
    }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let durations = try await loadDurations(urls)
        let shortest = durations.shortest
        let note = settings.ffmpegURL == nil ? " · 결과는 M4A" : ""
        let values = try await ToolInputSheet.present(
            title: "오디오 자르기",
            message: lengthMessage(durations) + note,
            fields: [
                ToolField(id: "start", label: "시작", kind: .time(placeholder: "0:00"), value: "0:00"),
                ToolField(id: "end", label: "끝", kind: .time(placeholder: "끝까지"), help: "비우면 끝까지"),
            ],
            confirmTitle: "자르기",
            validate: { values in
                if case .failure(let error) = MediaToolEngine.trimRange(values, duration: shortest) { return error.message }
                return nil
            }
        )
        let range = try MediaToolEngine.trimRange(values, duration: shortest).get()
        return { [self] url, descriptor, progress in
            try await trim(url, descriptor: descriptor, start: range.start, end: range.end, durations: durations, progress: progress)
        }
    }

    private func trim(
        _ url: URL, descriptor: FileDescriptor, start: Double, end: Double?, durations: MediaDurations, progress: ConversionProgress
    ) async throws -> [URL] {
        let range = try MediaToolEngine.clamp(start: start, end: end, duration: try await duration(of: url, in: durations))
        let report = fractionReporter(progress)
        if let ffmpeg = settings.ffmpegURL {
            let ext = FileNaming.split(url.lastPathComponent).extension
            return [try await writeOutput(nextTo: url, name: sameFormatName(url, suffix: " 트림")) { output in
                let args = ["-ss", Timecode.ffmpeg(range.start), "-to", Timecode.ffmpeg(range.end), "-i", url.path, "-map", "0:a"]
                    + MediaToolEngine.audioCodecArguments(forExtension: ext)
                try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: output, duration: range.end - range.start, onProgress: report)
            }]
        }
        guard isBuiltin(descriptor) else { throw ActionError.failed(MediaToolEngine.ffmpegRequired) }
        let name = FileNaming.outputName(from: url.lastPathComponent, suffix: " 트림", extension: "m4a")
        return [try await writeOutput(nextTo: url, name: name) { output in
            let timeRange = CMTimeRange(
                start: CMTime(seconds: range.start, preferredTimescale: 44_100),
                end: CMTime(seconds: range.end, preferredTimescale: 44_100)
            )
            try await MediaToolEngine.export(
                AVURLAsset(url: url), to: output, fileType: .m4a, presets: [AVAssetExportPresetAppleM4A],
                timeRange: timeRange, onProgress: report
            )
        }]
    }
}

// MARK: - 9. 음량 맞추기

/// 음량 맞추기 (ffmpeg loudnorm, -16 LUFS / 참 피크 -1.5 dB): 1차로 재고 2차에 측정값으로 선형 보정한다.
/// 측정값을 읽지 못하면(무음 등) 한 번에 처리한다. 같은 형식·샘플레이트로 → "이름 정규화.ext"
@MainActor
final class AudioNormalizeTool: MediaTool {
    static let target = "I=-16:TP=-1.5:LRA=11"

    init(settings: DragWheelSettings? = nil) {
        super.init(
            id: "tool.audio.normalize", title: "음량 맞추기", symbol: "speaker.wave.3", family: .audio,
            builtinFormats: [], settings: settings
        )
    }

    /// 2차 필터 (측정값이 없으면 한 번에 처리하는 동적 보정)
    static func secondPassFilter(_ measured: MediaToolEngine.LoudnessMeasurement?) -> String {
        guard let measured else { return "loudnorm=\(target)" }
        func value(_ number: Double) -> String { String(format: "%.2f", number) }
        return "loudnorm=\(target):measured_I=\(value(measured.integrated)):measured_TP=\(value(measured.truePeak))"
            + ":measured_LRA=\(value(measured.range)):measured_thresh=\(value(measured.threshold))"
            + ":offset=\(value(measured.offset)):linear=true:print_format=summary"
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let ffmpeg = try requireFFmpeg()
        let info = try await MediaToolEngine.probe(url, ffmpeg: ffmpeg)
        guard info.hasAudio else { throw MediaError.noAudioTrack(url.lastPathComponent) }
        let total = info.duration
        let ext = FileNaming.split(url.lastPathComponent).extension
        // loudnorm 은 192kHz 로 내보내므로 원래 샘플레이트로 되돌린다
        let sampleRate = MediaToolEngine.outputSampleRate(forExtension: ext, source: info.sampleRate)
        let report = fractionReporter(progress)

        // 1차: 측정 (출력 없음). JSON 은 info 수준 로그로 나온다.
        let firstPass = try await MediaToolEngine.runFFmpeg(
            ffmpeg,
            ["-i", url.path, "-map", "0:a:0", "-af", "loudnorm=\(Self.target):print_format=json", "-f", "null", "-"],
            output: nil, duration: total, logLevel: "info"
        ) { fraction in report(fraction * 0.5) }
        let filter = Self.secondPassFilter(MediaToolEngine.parseLoudness(firstPass))

        return [try await writeOutput(nextTo: url, name: sameFormatName(url, suffix: " 정규화")) { output in
            let args = ["-i", url.path, "-map", "0:a", "-af", filter, "-ar", String(sampleRate)]
                + MediaToolEngine.audioCodecArguments(forExtension: ext)
            try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: output, duration: total) { fraction in
                report(0.5 + fraction * 0.5)
            }
        }]
    }
}

// MARK: - 10. 이어붙이기

/// 이어붙이기 (오디오 2개 이상, 입력 순서) → "첫이름 이어붙임.ext".
/// ffmpeg 가 있으면 concat 필터로 첫 파일의 형식·샘플레이트·채널에 맞춰 다시 인코딩한다.
/// 없으면(모두 AVFoundation 이 읽는 형식일 때) AVMutableComposition 을 AppleM4A 로 → .m4a.
@MainActor
final class AudioConcatTool: MediaTool {
    init(settings: DragWheelSettings? = nil) {
        super.init(
            id: "tool.audio.concat", title: "이어붙이기", symbol: "waveform.badge.plus", family: .audio,
            builtinFormats: MediaToolEngine.coreAudioReadable, minimumCount: 2, settings: settings
        )
    }

    override func perform(_ urls: [URL], progress: ConversionProgress) async throws -> [URL] {
        _ = try begin(urls)
        progress.begin(total: 1)
        progress.start(file: urls[0].lastPathComponent)
        let report = fractionReporter(progress)
        let first = urls[0]
        let output: URL
        if let ffmpeg = settings.ffmpegURL {
            output = try await writeOutput(nextTo: first, name: sameFormatName(first, suffix: " 이어붙임")) { output in
                try await Self.concatFFmpeg(urls, ffmpeg: ffmpeg, output: output, onProgress: report)
            }
        } else {
            let name = FileNaming.outputName(from: first.lastPathComponent, suffix: " 이어붙임", extension: "m4a")
            output = try await writeOutput(nextTo: first, name: name) { output in
                try await Self.concatBuiltin(urls, output: output, onProgress: report)
            }
        }
        progress.finishFile()
        return try finish(produced: [output], failures: [], total: 1)
    }

    static func concatBuiltin(_ urls: [URL], output: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ActionError.failed("오디오를 이어붙일 수 없습니다")
        }
        var cursor = CMTime.zero
        for url in urls {
            try Task.checkCancellation()
            // 트랙은 애셋을 약하게 잡으므로 넣을 때까지 애셋을 붙들어 둔다
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else {
                throw MediaError.noAudioTrack(url.lastPathComponent)
            }
            let range = try await source.load(.timeRange)
            try track.insertTimeRange(range, of: source, at: cursor)
            cursor = cursor + range.duration
            withExtendedLifetime(asset) {}
        }
        try await MediaToolEngine.export(
            composition, to: output, fileType: .m4a, presets: [AVAssetExportPresetAppleM4A], onProgress: onProgress
        )
    }

    static func concatFFmpeg(_ urls: [URL], ffmpeg: URL, output: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        var infos: [MediaToolInfo] = []
        for url in urls {
            try Task.checkCancellation()
            let info = try await MediaToolEngine.probe(url, ffmpeg: ffmpeg)
            guard info.hasAudio else { throw MediaError.noAudioTrack(url.lastPathComponent) }
            infos.append(info)
        }
        let ext = output.pathExtension
        let sampleRate = MediaToolEngine.outputSampleRate(forExtension: ext, source: infos[0].sampleRate)
        let layout = infos[0].channels == 1 ? "mono" : "stereo"
        var inputs: [String] = []
        var filters: [String] = []
        var pads = ""
        for (index, url) in urls.enumerated() {
            inputs += ["-i", url.path]
            filters.append("[\(index):a:0]aresample=\(sampleRate),aformat=sample_fmts=fltp:sample_rates=\(sampleRate):channel_layouts=\(layout)[a\(index)]")
            pads += "[a\(index)]"
        }
        filters.append("\(pads)concat=n=\(urls.count):v=0:a=1[a]")
        let total = infos.compactMap(\.duration).reduce(0, +)
        let args = inputs + ["-filter_complex", filters.joined(separator: ";"), "-map", "[a]"]
            + MediaToolEngine.audioCodecArguments(forExtension: ext)
        try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: output, duration: total > 0 ? total : nil, onProgress: onProgress)
    }
}

// MARK: - 11. 페이드 인·아웃

/// 페이드 인·아웃 (ffmpeg afade): 처음 n초 동안 커지고 끝 n초 동안 작아진다 (기본 2초 / 2초, 짧은 파일은 길이의 1/4).
/// 같은 형식으로 → "이름 페이드.ext"
@MainActor
final class AudioFadeTool: MediaTool {

    init(settings: DragWheelSettings? = nil) {
        super.init(
            id: "tool.audio.fade", title: "페이드 인·아웃…", symbol: "waveform.path", family: .audio,
            builtinFormats: [], settings: settings
        )
    }

    static func parse(_ values: [String: String], duration: Double) -> Result<(fadeIn: Double, fadeOut: Double), MediaToolInputError> {
        let fadeIn: Double
        switch MediaToolEngine.time(values["in"], label: "페이드 인", empty: 0) {
        case .success(let value): fadeIn = value ?? 0
        case .failure(let error): return .failure(error)
        }
        let fadeOut: Double
        switch MediaToolEngine.time(values["out"], label: "페이드 아웃", empty: 0) {
        case .success(let value): fadeOut = value ?? 0
        case .failure(let error): return .failure(error)
        }
        guard fadeIn > 0 || fadeOut > 0 else { return .failure(MediaToolInputError("페이드 길이를 입력하세요 (예: 2)")) }
        guard fadeIn + fadeOut <= duration else {
            return .failure(MediaToolInputError("페이드 길이의 합이 길이(\(Timecode.display(duration)))보다 깁니다"))
        }
        return .success((fadeIn, fadeOut))
    }

    /// afade 필터 (0초인 쪽은 뺀다)
    static func filter(fadeIn: Double, fadeOut: Double, duration: Double) -> String {
        var parts: [String] = []
        if fadeIn > 0 { parts.append("afade=t=in:st=0:d=\(MediaToolEngine.number(fadeIn))") }
        if fadeOut > 0 {
            let start = max(0, duration - fadeOut)
            parts.append("afade=t=out:st=\(MediaToolEngine.number(start)):d=\(MediaToolEngine.number(fadeOut))")
        }
        return parts.joined(separator: ",")
    }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let durations = try await loadDurations(urls)
        let shortest = durations.shortest
        let suggested = MediaToolEngine.secondsText(min(2, shortest / 4))
        let values = try await ToolInputSheet.present(
            title: "페이드 인·아웃",
            message: lengthMessage(durations),
            fields: [
                ToolField(id: "in", label: "페이드 인 (초)", kind: .time(placeholder: "2"), value: suggested),
                ToolField(id: "out", label: "페이드 아웃 (초)", kind: .time(placeholder: "2"), value: suggested, help: "0 이면 하지 않습니다"),
            ],
            confirmTitle: "적용",
            validate: { values in
                if case .failure(let error) = Self.parse(values, duration: shortest) { return error.message }
                return nil
            }
        )
        let fades = try Self.parse(values, duration: shortest).get()
        return { [self] url, _, progress in
            try await fade(url, fadeIn: fades.fadeIn, fadeOut: fades.fadeOut, durations: durations, progress: progress)
        }
    }

    private func fade(
        _ url: URL, fadeIn: Double, fadeOut: Double, durations: MediaDurations, progress: ConversionProgress
    ) async throws -> [URL] {
        let ffmpeg = try requireFFmpeg()
        let total = try await duration(of: url, in: durations)
        let filter = Self.filter(fadeIn: fadeIn, fadeOut: fadeOut, duration: total)
        let ext = FileNaming.split(url.lastPathComponent).extension
        let report = fractionReporter(progress)
        return [try await writeOutput(nextTo: url, name: sameFormatName(url, suffix: " 페이드")) { output in
            let args = ["-i", url.path, "-map", "0:a", "-af", filter] + MediaToolEngine.audioCodecArguments(forExtension: ext)
            try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: output, duration: total, onProgress: report)
        }]
    }
}
