import AVFoundation
import CoreGraphics
import Foundation
import ToktokCore

/// 영상 도구 (SPEC F-32): 드래그 휠·액션 목록의 "도구" 분류.
/// MOV/MP4/M4V 는 AVFoundation 으로 처리하고, 그 밖의 영상(MKV/WebM/AVI/WMV …)과 GIF 는 ffmpeg 가 있을 때만.
/// 결과는 원본 옆에 새 이름으로 만들고 원본은 건드리지 않는다.
@MainActor
enum VideoTools {
    /// 표시 순서대로
    static func makeAll(settings: DragWheelSettings? = nil) -> [ItemAction] {
        [
            VideoTrimTool(settings: settings),
            VideoSplitTool(settings: settings),
            VideoGIFTool(settings: settings),
            VideoMuteTool(settings: settings),
            VideoFramesTool(settings: settings),
            FileActionGroup(
                id: "tool.video.compress", title: "크기 줄이기", symbol: "rectangle.compress.vertical", category: .tool,
                members: VideoCompressTool.Preset.allCases.map { VideoCompressTool(preset: $0, settings: settings) }
            ),
            VideoSpeedTool.makeGroup(settings: settings),
            MediaStripMetadataTool(family: .video, settings: settings),
            VideoConcatTool(settings: settings),
        ]
    }
}

// MARK: - 구간 잘라 쓰기 (자르기·나누기 공용)

extension MediaToolEngine {
    /// 영상 구간 [start, end] 를 `output` 에 쓴다.
    /// - QuickTime(MOV/MP4/M4V): AVAssetExportSession 에 구간을 준다. 빠르게 = 패스스루(다시 인코딩 없음), 정확하게 = 최고 화질 재인코딩.
    ///   내장으로 안 되는 코덱이면 ffmpeg 가 있을 때 ffmpeg 로 다시 한다.
    /// - 그 밖: ffmpeg `-ss START -to END`. 빠르게 = `-c copy` (키프레임에서 시작해 조금 앞당겨질 수 있다), 정확하게 = 컨테이너에 맞는 코덱으로 다시 인코딩.
    static func cutVideo(
        _ url: URL, builtin: Bool, start: Double, end: Double, precise: Bool, output: URL, ffmpeg: URL?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        if builtin {
            do {
                let range = CMTimeRange(
                    start: CMTime(seconds: start, preferredTimescale: 600),
                    end: CMTime(seconds: end, preferredTimescale: 600)
                )
                let presets = precise
                    ? [AVAssetExportPresetHighestQuality]
                    : [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
                try await export(
                    AVURLAsset(url: url), to: output, fileType: videoFileType(forExtension: output.pathExtension),
                    presets: presets, timeRange: range, onProgress: onProgress
                )
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard ffmpeg != nil else { throw error }
                try? FileManager.default.removeItem(at: output)
            }
        }
        guard let ffmpeg else { throw ActionError.failed(ffmpegRequired) }
        var args = ["-ss", Timecode.ffmpeg(start), "-to", Timecode.ffmpeg(end), "-i", url.path, "-map", "0:V?", "-map", "0:a?"]
        if precise {
            args += videoEncodeArguments(forExtension: output.pathExtension)
        } else {
            args += ["-c", "copy", "-avoid_negative_ts", "make_zero"]
        }
        try await runFFmpeg(ffmpeg, args, output: output, duration: end - start, onProgress: onProgress)
    }
}

extension MediaTool {
    /// 자른 결과의 확장자: 내장·빠르게는 원본 그대로, ffmpeg 로 다시 인코딩하면 아는 컨테이너만 그대로 (모르면 mp4)
    func cutExtension(for url: URL, descriptor: FileDescriptor, precise: Bool) -> String {
        let ext = FileNaming.split(url.lastPathComponent).extension
        if ext.isEmpty { return "mp4" }
        if isBuiltin(descriptor) || !precise { return ext }
        return MediaToolEngine.encodedVideoExtension(for: ext)
    }
}

// MARK: - 1. 자르기

/// 영상 자르기: 시작·끝(비우면 끝까지)과 "정확하게 (다시 인코딩)" → "이름 트림.ext" (같은 형식)
@MainActor
final class VideoTrimTool: MediaTool {
    /// 이번 실행의 구간 (prepare 에서 정해 처리 함수가 붙잡는다)
    typealias Request = (start: Double, end: Double?, precise: Bool)

    init(settings: DragWheelSettings? = nil) {
        super.init(
            id: "tool.video.trim", title: "자르기…", symbol: "scissors", family: .video,
            builtinFormats: MediaToolEngine.quickTimeVideo, settings: settings
        )
    }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let durations = try await loadDurations(urls)
        let shortest = durations.shortest
        let values = try await ToolInputSheet.present(
            title: "영상 자르기",
            message: lengthMessage(durations),
            fields: [
                ToolField(id: "start", label: "시작", kind: .time(placeholder: "0:00"), value: "0:00"),
                ToolField(id: "end", label: "끝", kind: .time(placeholder: "끝까지"), help: "비우면 끝까지"),
                ToolField(
                    id: "precise", label: "정확하게 (다시 인코딩)", kind: .toggle, value: "0",
                    help: "끄면 다시 인코딩하지 않아 빠릅니다. 형식에 따라 시작이 키프레임에 맞춰 조금 앞당겨질 수 있습니다."
                ),
            ],
            confirmTitle: "자르기",
            validate: { values in
                if case .failure(let error) = MediaToolEngine.trimRange(values, duration: shortest) { return error.message }
                return nil
            }
        )
        let range = try MediaToolEngine.trimRange(values, duration: shortest).get()
        let request: Request = (range.start, range.end, values["precise"] == "1")
        return { [self] url, descriptor, progress in
            try await process(url, descriptor: descriptor, progress: progress, request: request, durations: durations)
        }
    }

    private func process(
        _ url: URL, descriptor: FileDescriptor, progress: ConversionProgress, request: Request, durations: MediaDurations
    ) async throws -> [URL] {
        let range = try MediaToolEngine.clamp(start: request.start, end: request.end, duration: try await duration(of: url, in: durations))
        let precise = request.precise
        let builtin = isBuiltin(descriptor)
        let ffmpeg = settings.ffmpegURL
        let report = fractionReporter(progress)
        let name = FileNaming.outputName(
            from: url.lastPathComponent, suffix: " 트림", extension: cutExtension(for: url, descriptor: descriptor, precise: precise)
        )
        return [try await writeOutput(nextTo: url, name: name) { output in
            try await MediaToolEngine.cutVideo(
                url, builtin: builtin, start: range.start, end: range.end, precise: precise, output: output, ffmpeg: ffmpeg,
                onProgress: report
            )
        }]
    }
}

// MARK: - 2. 나누기

/// 영상 나누기: "길이마다"(1:00) 또는 "N등분"(3) → 폴더 "이름 나눔" 안에 "이름 1.ext", "이름 2.ext" …
/// 조각마다 자르기와 같은 경로를 쓴다 (기본은 다시 인코딩 없이 빠르게).
@MainActor
final class VideoSplitTool: MediaTool {
    /// 이번 실행의 나누는 방식 (prepare 에서 정해 처리 함수가 붙잡는다)
    typealias Request = (mode: String, value: String, precise: Bool)

    init(settings: DragWheelSettings? = nil) {
        super.init(
            id: "tool.video.split", title: "나누기…", symbol: "square.split.2x1", family: .video,
            builtinFormats: MediaToolEngine.quickTimeVideo, settings: settings
        )
    }

    /// 방식("length"/"count")과 값 → 구간들. 조각이 하나뿐이거나 너무 많거나 짧으면 오류.
    static func plan(mode: String, value: String, duration: Double) -> Result<[(start: Double, end: Double)], MediaToolInputError> {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let segments: [(start: Double, end: Double)]
        if mode == "count" {
            guard let count = Int(trimmed), count >= 2 else {
                return .failure(MediaToolInputError("2 이상의 개수를 입력하세요 (예: 3)"))
            }
            segments = SegmentPlan.byCount(count, total: duration)
        } else {
            guard let length = Timecode.parse(trimmed), length > 0 else {
                return .failure(MediaToolInputError("조각 길이를 읽을 수 없습니다 (예: 1:00 · 30 · 2분)"))
            }
            segments = SegmentPlan.bySegmentLength(length, total: duration)
            if segments.count == 1 {
                return .failure(MediaToolInputError("길이(\(Timecode.display(duration)))보다 짧게 입력하세요"))
            }
        }
        guard !segments.isEmpty else {
            return .failure(MediaToolInputError("조각이 너무 많습니다 (최대 \(SegmentPlan.maximumSegments)개)"))
        }
        guard segments.allSatisfy({ $0.end - $0.start >= 0.1 }) else {
            return .failure(MediaToolInputError("조각이 너무 짧습니다 (0.1초 이상)"))
        }
        return .success(segments)
    }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let durations = try await loadDurations(urls)
        let shortest = durations.shortest
        let suggested = shortest > 120 ? "1:00" : Timecode.display(shortest / 2)
        let values = try await ToolInputSheet.present(
            title: "영상 나누기",
            message: lengthMessage(durations),
            fields: [
                ToolField(id: "mode", label: "나누는 방식", kind: .choice([("길이마다", "length"), ("N등분", "count")]), value: "length"),
                ToolField(
                    id: "value", label: "길이 또는 개수", kind: .text(placeholder: "1:00 또는 3"), value: suggested,
                    help: "길이마다: 1:00 처럼 · N등분: 3 처럼"
                ),
                ToolField(id: "precise", label: "정확하게 (다시 인코딩)", kind: .toggle, value: "0"),
            ],
            confirmTitle: "나누기",
            validate: { values in
                if case .failure(let error) = Self.plan(mode: values["mode"] ?? "length", value: values["value"] ?? "", duration: shortest) {
                    return error.message
                }
                return nil
            }
        )
        let request: Request = (values["mode"] ?? "length", values["value"] ?? "", values["precise"] == "1")
        return { [self] url, descriptor, progress in
            try await process(url, descriptor: descriptor, progress: progress, request: request, durations: durations)
        }
    }

    private func process(
        _ url: URL, descriptor: FileDescriptor, progress: ConversionProgress, request: Request, durations: MediaDurations
    ) async throws -> [URL] {
        let segments = try Self.plan(mode: request.mode, value: request.value, duration: try await duration(of: url, in: durations)).get()
        let precise = request.precise
        let builtin = isBuiltin(descriptor)
        let ffmpeg = settings.ffmpegURL
        let report = fractionReporter(progress)
        let ext = cutExtension(for: url, descriptor: descriptor, precise: precise)
        let base = FileNaming.split(url.lastPathComponent).base
        let count = Double(segments.count)
        return [try await writeOutput(nextTo: url, name: "\(base) 나눔") { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for (index, segment) in segments.enumerated() {
                try Task.checkCancellation()
                let part = folder.appending(path: "\(base) \(index + 1).\(ext)", directoryHint: .notDirectory)
                try await MediaToolEngine.cutVideo(
                    url, builtin: builtin, start: segment.start, end: segment.end, precise: precise, output: part, ffmpeg: ffmpeg
                ) { fraction in
                    report((Double(index) + fraction) / count)
                }
            }
        }]
    }
}

// MARK: - 3. GIF 만들기

/// GIF 만들기 (ffmpeg): 시작, 길이(기본 10초), 초당 프레임 10/15/24, 가로 320/480/640/원본 → 팔레트 GIF "이름.gif"
@MainActor
final class VideoGIFTool: MediaTool {
    /// 이번 실행의 구간·프레임·크기 (prepare 에서 정해 처리 함수가 붙잡는다)
    typealias Request = (start: Double, length: Double, fps: Int, width: Int)

    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.video.gif", title: "GIF 만들기…", symbol: "photo.stack", family: .video, builtinFormats: [], settings: settings)
    }

    /// 시작·길이 칸 검사
    static func range(_ values: [String: String], duration: Double) -> Result<(start: Double, length: Double), MediaToolInputError> {
        let start: Double
        switch MediaToolEngine.time(values["start"], label: "시작 시각", empty: 0) {
        case .success(let value): start = value ?? 0
        case .failure(let error): return .failure(error)
        }
        let length: Double
        switch MediaToolEngine.time(values["length"], label: "길이", empty: nil) {
        case .success(let value):
            guard let value, value > 0 else { return .failure(MediaToolInputError("길이를 입력하세요 (예: 5)")) }
            length = value
        case .failure(let error): return .failure(error)
        }
        if case .failure(let error) = TimeRangeRule.clamp(start: start, end: start + length, duration: duration) {
            return .failure(MediaToolInputError(MediaToolEngine.rangeMessage(error, duration: duration)))
        }
        return .success((start, length))
    }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let durations = try await loadDurations(urls)
        let shortest = durations.shortest
        let values = try await ToolInputSheet.present(
            title: "GIF 만들기",
            message: lengthMessage(durations),
            fields: [
                ToolField(id: "start", label: "시작", kind: .time(placeholder: "0:00"), value: "0:00"),
                ToolField(
                    id: "length", label: "길이", kind: .time(placeholder: "10"), value: MediaToolEngine.secondsText(min(shortest, 10)),
                    help: "초 또는 0:10 처럼"
                ),
                ToolField(id: "fps", label: "초당 프레임", kind: .choice([("10", "10"), ("15", "15"), ("24", "24")]), value: "15"),
                ToolField(
                    id: "width", label: "가로 크기", kind: .choice([("320", "320"), ("480", "480"), ("640", "640"), ("원본", "0")]),
                    value: "480", help: "원본보다 크게 늘리지는 않습니다"
                ),
            ],
            confirmTitle: "만들기",
            validate: { values in
                if case .failure(let error) = Self.range(values, duration: shortest) { return error.message }
                return nil
            }
        )
        let range = try Self.range(values, duration: shortest).get()
        let request: Request = (range.start, range.length, Int(values["fps"] ?? "") ?? 15, Int(values["width"] ?? "") ?? 480)
        return { [self] url, descriptor, progress in
            try await process(url, descriptor: descriptor, progress: progress, request: request, durations: durations)
        }
    }

    /// palettegen/paletteuse 필터 (가로 0 = 원본)
    static func filter(fps: Int, width: Int) -> String {
        let scale = width > 0 ? "scale='min(\(width),iw)':-1:flags=lanczos," : ""
        return "fps=\(fps),\(scale)split[a][b];[a]palettegen[p];[b][p]paletteuse"
    }

    private func process(
        _ url: URL, descriptor: FileDescriptor, progress: ConversionProgress, request: Request, durations: MediaDurations
    ) async throws -> [URL] {
        let ffmpeg = try requireFFmpeg()
        let range = try MediaToolEngine.clamp(
            start: request.start, end: request.start + request.length, duration: try await duration(of: url, in: durations)
        )
        let filter = Self.filter(fps: request.fps, width: request.width)
        let report = fractionReporter(progress)
        let name = FileNaming.outputName(from: url.lastPathComponent, extension: "gif")
        return [try await writeOutput(nextTo: url, name: name) { output in
            let args = [
                "-ss", Timecode.ffmpeg(range.start), "-to", Timecode.ffmpeg(range.end), "-i", url.path,
                "-an", "-sn", "-vf", filter, "-loop", "0",
            ]
            try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: output, duration: range.end - range.start, onProgress: report)
        }]
    }
}

// MARK: - 4. 소리 없애기

/// 소리 없애기: 영상 트랙만 남긴다 (다시 인코딩 없음) → "이름 무음.ext"
@MainActor
final class VideoMuteTool: MediaTool {
    init(settings: DragWheelSettings? = nil) {
        super.init(
            id: "tool.video.mute", title: "소리 없애기", symbol: "speaker.slash", family: .video,
            builtinFormats: MediaToolEngine.quickTimeVideo, settings: settings
        )
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let builtin = isBuiltin(descriptor)
        let ffmpeg = settings.ffmpegURL
        let report = fractionReporter(progress)
        // 소리가 없으면 만들 것이 없다
        var hasAudio = true
        var total: Double?
        if builtin, let info = try? await MediaToolEngine.quickTimeVideoInfo(url) {
            hasAudio = info.hasAudio
        } else if let ffmpeg, let info = try? await MediaToolEngine.probe(url, ffmpeg: ffmpeg), info.hasVideo {
            hasAudio = info.hasAudio
            total = info.duration
        }
        try Task.checkCancellation()
        guard hasAudio else { throw ActionError.failed("소리가 없는 영상입니다: \(url.lastPathComponent)") }
        let name = sameFormatName(url, suffix: " 무음")
        return [try await writeOutput(nextTo: url, name: name) { output in
            if builtin {
                do {
                    try await Self.muteBuiltin(url, output: output, onProgress: report)
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard ffmpeg != nil else { throw error }
                    try? FileManager.default.removeItem(at: output)
                }
            }
            guard let ffmpeg else { throw ActionError.failed(MediaToolEngine.ffmpegRequired) }
            try await MediaToolEngine.runFFmpeg(
                ffmpeg, ["-i", url.path, "-map", "0:V", "-c:v", "copy", "-an", "-sn", "-dn"],
                output: output, duration: total, onProgress: report
            )
        }]
    }

    /// 영상 트랙만 담은 AVMutableComposition (회전 정보 유지) → 패스스루 내보내기
    static func muteBuiltin(_ url: URL, output: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: url)
        let composition = AVMutableComposition()
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard !tracks.isEmpty else { throw ActionError.failed("영상 트랙이 없습니다: \(url.lastPathComponent)") }
        for track in tracks {
            let (range, transform) = try await track.load(.timeRange, .preferredTransform)
            guard let target = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                continue
            }
            try target.insertTimeRange(range, of: track, at: range.start)
            target.preferredTransform = transform
        }
        withExtendedLifetime(asset) {}
        try await MediaToolEngine.export(
            composition, to: output, fileType: MediaToolEngine.videoFileType(forExtension: output.pathExtension),
            presets: [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality], onProgress: onProgress
        )
    }
}

// MARK: - 5. 프레임 추출

/// 프레임 추출: "한 장"(그 시각, 기본 가운데) → "이름 1m23s.png", "간격마다"(초) → 폴더 "이름 프레임" 안에 "이름 001.png" …
/// QuickTime 은 AVAssetImageGenerator(정확한 시각, 회전 반영), 그 밖은 ffmpeg.
@MainActor
final class VideoFramesTool: MediaTool {
    struct Request: Equatable {
        var single: Bool
        var time: Double
        var interval: Double
        var jpeg: Bool
    }

    static let maximumFrames = 1000

    init(settings: DragWheelSettings? = nil) {
        super.init(
            id: "tool.video.frames", title: "프레임 추출…", symbol: "photo.on.rectangle", family: .video,
            builtinFormats: MediaToolEngine.quickTimeVideo, settings: settings
        )
    }

    /// 간격마다 뽑을 장 수: 0, 간격, 2×간격 … 중 길이 미만인 시각의 수 (상한 없이 센 값. 아주 크면 10^15 에서 멈춘다).
    /// 시트 검사(parse)와 파일마다의 검사(convert)가 같은 식을 쓴다.
    static func frameCount(duration: Double, interval: Double) -> Int {
        guard interval > 0, duration > 0, interval.isFinite, duration.isFinite else { return 0 }
        let steps = ((duration - 1e-6) / interval).rounded(.down)
        return Int(max(0, min(steps + 1, 1e15)))
    }

    /// 간격마다 뽑을 시각들: 0, 간격, 2×간격 … (길이 미만, 많아야 `maximumFrames` 장)
    static func frameTimes(duration: Double, interval: Double) -> [Double] {
        let count = min(frameCount(duration: duration, interval: interval), maximumFrames)
        return (0..<count).map { Double($0) * interval }
    }

    /// 간격마다 뽑으면 상한을 넘을 때의 문구
    static func tooManyFramesMessage(_ suffix: String = "") -> String {
        "프레임이 너무 많습니다 (최대 \(maximumFrames)장)\(suffix). 간격을 늘리세요"
    }

    static func parse(_ values: [String: String], duration: Double) -> Result<Request, MediaToolInputError> {
        let jpeg = values["format"] == "jpg"
        if values["mode"] != "interval" {
            switch MediaToolEngine.time(values["time"], label: "시각", empty: nil) {
            case .failure(let error):
                return .failure(error)
            case .success(let time):
                guard let time else { return .failure(MediaToolInputError("시각을 입력하세요 (\(MediaToolEngine.timeExample))")) }
                if case .failure(let error) = TimeRangeRule.clamp(start: time, end: nil, duration: duration) {
                    return .failure(MediaToolInputError(MediaToolEngine.rangeMessage(error, duration: duration, startLabel: "시각")))
                }
                return .success(Request(single: true, time: max(0, time), interval: 1, jpeg: jpeg))
            }
        }
        switch MediaToolEngine.time(values["interval"], label: "간격", empty: nil) {
        case .failure(let error):
            return .failure(error)
        case .success(let interval):
            guard let interval, interval > 0 else { return .failure(MediaToolInputError("간격을 입력하세요 (예: 5 → 5초마다)")) }
            guard frameCount(duration: duration, interval: interval) <= maximumFrames else {
                return .failure(MediaToolInputError(tooManyFramesMessage()))
            }
            return .success(Request(single: false, time: 0, interval: interval, jpeg: jpeg))
        }
    }

    /// 파일 이름용 시각: 83 → "1m23s", 83.4 → "1m23.4s", 0.5 → "0.5s", 3723 → "1h2m3s"
    static func timeLabel(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        let hours = tenths / 36_000
        let minutes = (tenths / 600) % 60
        let secs = (tenths / 10) % 60
        let tenth = tenths % 10
        var label = ""
        if hours > 0 { label += "\(hours)h" }
        if hours > 0 || minutes > 0 { label += "\(minutes)m" }
        label += tenth > 0 ? "\(secs).\(tenth)s" : "\(secs)s"
        return label
    }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let durations = try await loadDurations(urls)
        let shortest = durations.shortest
        let values = try await ToolInputSheet.present(
            title: "프레임 추출",
            message: lengthMessage(durations),
            fields: [
                ToolField(id: "mode", label: "방식", kind: .choice([("한 장", "single"), ("간격마다", "interval")]), value: "single"),
                ToolField(id: "time", label: "시각 (한 장)", kind: .time(placeholder: "1:23.5"), value: Timecode.display(shortest / 2)),
                ToolField(
                    id: "interval", label: "간격 (간격마다)", kind: .time(placeholder: "5"),
                    value: MediaToolEngine.secondsText(max(1, (shortest / 10).rounded())), help: "초. 5 → 5초마다 한 장"
                ),
                ToolField(id: "format", label: "형식", kind: .choice([("PNG", "png"), ("JPG", "jpg")]), value: "png"),
            ],
            confirmTitle: "추출",
            validate: { values in
                if case .failure(let error) = Self.parse(values, duration: shortest) { return error.message }
                return nil
            }
        )
        let request = try Self.parse(values, duration: shortest).get()
        return { [self] url, descriptor, progress in
            try await process(url, descriptor: descriptor, progress: progress, request: request, durations: durations)
        }
    }

    private func process(
        _ url: URL, descriptor: FileDescriptor, progress: ConversionProgress, request: Request, durations: MediaDurations
    ) async throws -> [URL] {
        let total = try await duration(of: url, in: durations)
        let builtin = isBuiltin(descriptor)
        let ffmpeg = settings.ffmpegURL
        let quality = settings.jpegQuality
        let report = fractionReporter(progress)
        let ext = request.jpeg ? "jpg" : "png"
        let base = FileNaming.split(url.lastPathComponent).base

        if request.single {
            let time = min(request.time, total)
            return [try await writeOutput(nextTo: url, name: "\(base) \(Self.timeLabel(time)).\(ext)") { output in
                if builtin {
                    do {
                        let generator = Self.generator(for: url)
                        let image = try await Self.frame(at: time, with: generator)
                        try await runDetached { try MediaToolEngine.writeImage(image, to: output, jpeg: request.jpeg, quality: quality) }
                        report(1)
                        return
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        guard ffmpeg != nil else { throw error }
                        try? FileManager.default.removeItem(at: output)
                    }
                }
                guard let ffmpeg else { throw ActionError.failed(MediaToolEngine.ffmpegRequired) }
                // -update 1: 이름에 % 가 있어도 순번 패턴으로 보지 않는다
                let args = ["-ss", Timecode.ffmpeg(time), "-i", url.path, "-map", "0:V:0", "-frames:v", "1", "-update", "1"]
                    + (request.jpeg ? ["-q:v", "2"] : [])
                try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: output, duration: nil, onProgress: report)
            }]
        }

        // 시트는 가장 짧은 파일로만 검사했다. 파일마다 실제 길이로 다시 세어, 넘으면 그 파일만 실패한다 (만들기 전에).
        guard Self.frameCount(duration: total, interval: request.interval) <= Self.maximumFrames else {
            throw ActionError.failed(Self.tooManyFramesMessage(": \(url.lastPathComponent)"))
        }
        let times = Self.frameTimes(duration: total, interval: request.interval)
        return [try await writeOutput(nextTo: url, name: "\(base) 프레임") { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            if builtin {
                do {
                    let generator = Self.generator(for: url)
                    let width = max(3, String(times.count).count)
                    for (index, time) in times.enumerated() {
                        try Task.checkCancellation()
                        let image = try await Self.frame(at: time, with: generator)
                        let file = folder.appending(path: "\(base) \(Self.padded(index + 1, width)).\(ext)", directoryHint: .notDirectory)
                        try await runDetached { try MediaToolEngine.writeImage(image, to: file, jpeg: request.jpeg, quality: quality) }
                        report(Double(index + 1) / Double(times.count))
                    }
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard ffmpeg != nil else { throw error }
                    try Self.emptyFolder(folder)
                }
            }
            guard let ffmpeg else { throw ActionError.failed(MediaToolEngine.ffmpegRequired) }
            // 순번 패턴으로 쓴 뒤 "이름 001.ext" 로 바꾼다. 폴더 경로의 % 는 %% 로 (패턴 문자가 아님)
            let pattern = folder.path.replacingOccurrences(of: "%", with: "%%") + "/frame-%06d.\(ext)"
            // -frames:v: 길이를 잘못 읽었더라도 상한을 넘겨 쓰지 않는다
            let args = [
                "-i", url.path, "-map", "0:V:0", "-vf", "fps=1/\(MediaToolEngine.number(request.interval))", "-start_number", "1",
                "-frames:v", String(Self.maximumFrames),
            ] + (request.jpeg ? ["-q:v", "2"] : []) + [pattern]
            try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: nil, duration: total, onProgress: report)
            let frames = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .filter { $0.hasPrefix("frame-") }
                .sorted()
            guard !frames.isEmpty else { throw ActionError.failed("프레임을 뽑지 못했습니다: \(url.lastPathComponent)") }
            let width = max(3, String(frames.count).count)
            for (index, frame) in frames.enumerated() {
                try FileManager.default.moveItem(
                    at: folder.appending(path: frame, directoryHint: .notDirectory),
                    to: folder.appending(path: "\(base) \(Self.padded(index + 1, width)).\(ext)", directoryHint: .notDirectory)
                )
            }
        }]
    }

    private static func padded(_ number: Int, _ width: Int) -> String {
        let text = String(number)
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }

    private static func emptyFolder(_ folder: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    private static func generator(for url: URL) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return generator
    }

    /// 정확한 시각의 프레임. 끝 바로 앞처럼 정확한 프레임이 없으면 가장 가까운 프레임.
    private static func frame(at seconds: Double, with generator: AVAssetImageGenerator) async throws -> CGImage {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        do {
            return try await generator.image(at: time).image
        } catch {
            try Task.checkCancellation()
            let loose = AVAssetImageGenerator(asset: generator.asset)
            loose.appliesPreferredTrackTransform = true
            return try await loose.image(at: time).image
        }
    }
}

// MARK: - 6. 크기 줄이기 (1080p / 720p / 480p)

/// 크기 줄이기 한 단계 → "이름 720p.mp4". 원본이 이미 그 크기 이하면 오류 ("이미 720p 이하입니다").
/// QuickTime 은 AVAssetExportSession 크기 프리셋, 그 밖은 ffmpeg (짧은 변을 H 로, libx264 crf 23 + AAC).
@MainActor
final class VideoCompressTool: MediaTool {
    enum Preset: Int, CaseIterable {
        case p1080 = 1080
        case p720 = 720
        case p480 = 480

        var height: Int { rawValue }
        var label: String { "\(rawValue)p" }

        var exportPreset: String {
            switch self {
            case .p1080: return AVAssetExportPreset1920x1080
            case .p720: return AVAssetExportPreset1280x720
            case .p480: return AVAssetExportPreset640x480
            }
        }
    }

    let preset: Preset

    init(preset: Preset, settings: DragWheelSettings? = nil) {
        self.preset = preset
        super.init(
            id: "tool.video.compress.\(preset.label)", title: preset.label, symbol: "arrow.down.right.and.arrow.up.left",
            family: .video, builtinFormats: MediaToolEngine.quickTimeVideo, settings: settings
        )
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let preset = preset
        let builtin = isBuiltin(descriptor)
        let ffmpeg = settings.ffmpegURL
        let report = fractionReporter(progress)
        // 원본의 짧은 변 (가로 영상의 세로, 세로 영상의 가로)
        var shorterSide: Double?
        var total: Double?
        if builtin, let info = try? await MediaToolEngine.quickTimeVideoInfo(url) {
            shorterSide = Double(min(info.displaySize.width, info.displaySize.height))
        } else if let ffmpeg, let info = try? await MediaToolEngine.probe(url, ffmpeg: ffmpeg), let width = info.width, let height = info.height {
            shorterSide = Double(min(width, height))
            total = info.duration
        }
        try Task.checkCancellation()
        if let shorterSide, shorterSide <= Double(preset.height) {
            throw ActionError.failed("이미 \(preset.label) 이하입니다: \(url.lastPathComponent)")
        }
        let name = FileNaming.outputName(from: url.lastPathComponent, suffix: " \(preset.label)", extension: "mp4")
        return [try await writeOutput(nextTo: url, name: name) { output in
            if builtin {
                do {
                    try await MediaToolEngine.export(
                        AVURLAsset(url: url), to: output, fileType: .mp4, presets: [preset.exportPreset], onProgress: report
                    )
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard ffmpeg != nil else { throw error }
                    try? FileManager.default.removeItem(at: output)
                }
            }
            guard let ffmpeg else { throw ActionError.failed(MediaToolEngine.ffmpegRequired) }
            let height = preset.height
            let scale = "scale=w='if(gte(iw,ih),-2,\(height))':h='if(gte(iw,ih),\(height),-2)'"
            let args = [
                "-i", url.path, "-map", "0:V:0", "-map", "0:a?", "-vf", scale,
                "-c:v", "libx264", "-crf", "23", "-preset", "medium", "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart",
            ]
            try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: output, duration: total, onProgress: report)
        }]
    }
}

// MARK: - 7. 이어붙이기

/// 이어붙이기 (영상 2개 이상, 입력 순서): 모두 QuickTime 이면 AVMutableComposition(첫 영상의 화면 크기·방향에 맞춤)을
/// 최고 화질로 → "첫이름 이어붙임.mp4" (첫 영상이 MOV 면 .mov). 아니면 ffmpeg concat 필터로 첫 영상 크기에 맞춰 다시 인코딩 → mp4.
@MainActor
final class VideoConcatTool: MediaTool {
    init(settings: DragWheelSettings? = nil) {
        super.init(
            id: "tool.video.concat", title: "이어붙이기", symbol: "film.stack", family: .video,
            builtinFormats: MediaToolEngine.quickTimeVideo, minimumCount: 2, settings: settings
        )
    }

    override func perform(_ urls: [URL], progress: ConversionProgress) async throws -> [URL] {
        let descriptors = try begin(urls)
        progress.begin(total: 1)
        progress.start(file: urls[0].lastPathComponent)
        let report = fractionReporter(progress)
        let ffmpeg = settings.ffmpegURL
        let builtin = !needsFFmpeg(descriptors)
        let ext = builtin && descriptors[0].format == .mov ? "mov" : "mp4"
        let name = FileNaming.outputName(from: urls[0].lastPathComponent, suffix: " 이어붙임", extension: ext)
        let output = try await writeOutput(nextTo: urls[0], name: name) { output in
            if builtin {
                do {
                    try await Self.concatBuiltin(urls, output: output, onProgress: report)
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard ffmpeg != nil else { throw error }
                    try? FileManager.default.removeItem(at: output)
                }
            }
            guard let ffmpeg else { throw ActionError.failed(MediaToolEngine.ffmpegRequired) }
            try await Self.concatFFmpeg(urls, ffmpeg: ffmpeg, output: output, onProgress: report)
        }
        progress.finishFile()
        return try finish(produced: [output], failures: [], total: 1)
    }

    /// 영상·음성 트랙을 차례로 잇는다. 크기·방향이 다른 영상은 첫 영상의 화면에 맞춰(비율 유지, 가운데) 다시 그린다.
    static func concatBuiltin(_ urls: [URL], output: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ActionError.failed("영상을 이어붙일 수 없습니다") }
        var layer = AVVideoCompositionLayerInstruction.Configuration(trackID: videoTrack.trackID)
        var cursor = CMTime.zero
        var audioCursor = CMTime.zero
        var renderSize = CGSize.zero
        var frameRate: Float = 30
        var hasAudio = false

        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else {
                throw ActionError.failed("영상 트랙이 없습니다: \(url.lastPathComponent)")
            }
            let (range, naturalSize, transform, rate) = try await source.load(.timeRange, .naturalSize, .preferredTransform, .nominalFrameRate)
            let display = CGRect(origin: .zero, size: naturalSize).applying(transform)
            let size = CGSize(width: abs(display.width), height: abs(display.height))
            guard size.width > 0, size.height > 0, range.duration > .zero else {
                throw ActionError.failed("영상을 읽을 수 없습니다: \(url.lastPathComponent)")
            }
            if index == 0 {
                renderSize = CGSize(width: max(2, (size.width / 2).rounded() * 2), height: max(2, (size.height / 2).rounded() * 2))
                if rate > 0 { frameRate = rate }
            }
            try videoTrack.insertTimeRange(range, of: source, at: cursor)
            // 방향을 바로 세운 뒤 첫 영상의 화면 안에 비율을 지켜 가운데로
            let scale = min(renderSize.width / size.width, renderSize.height / size.height)
            let fitted = transform
                .concatenating(CGAffineTransform(translationX: -display.minX, y: -display.minY))
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(
                    translationX: (renderSize.width - size.width * scale) / 2,
                    y: (renderSize.height - size.height * scale) / 2
                ))
            layer.setTransform(fitted, at: cursor)

            if let audio = try await asset.loadTracks(withMediaType: .audio).first {
                let audioRange = try await audio.load(.timeRange)
                let length = CMTimeMinimum(audioRange.duration, range.duration)
                if audioCursor < cursor {
                    audioTrack.insertEmptyTimeRange(CMTimeRange(start: audioCursor, end: cursor))
                }
                if length > .zero {
                    try audioTrack.insertTimeRange(CMTimeRange(start: audioRange.start, duration: length), of: audio, at: cursor)
                    audioCursor = cursor + length
                    hasAudio = true
                }
            }
            cursor = cursor + range.duration
            // 트랙은 애셋을 약하게 잡으므로 넣을 때까지 애셋을 붙들어 둔다
            withExtendedLifetime(asset) {}
        }
        if !hasAudio { composition.removeTrack(audioTrack) }

        let instruction = AVVideoCompositionInstruction(configuration: .init(
            layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
            timeRange: CMTimeRange(start: .zero, duration: cursor)
        ))
        let videoComposition = AVVideoComposition(configuration: .init(
            frameDuration: CMTime(value: 1, timescale: CMTimeScale(max(1, frameRate.rounded()))),
            instructions: [instruction],
            renderSize: renderSize
        ))
        try await MediaToolEngine.export(
            composition, to: output, fileType: MediaToolEngine.videoFileType(forExtension: output.pathExtension),
            presets: [AVAssetExportPresetHighestQuality], videoComposition: videoComposition, onProgress: onProgress
        )
    }

    /// ffmpeg concat 필터: 모두 첫 영상 크기(비율 유지 + 여백)·프레임 속도로 맞추고, 소리는 48kHz 스테레오로.
    /// 소리가 없는 영상은 그 길이만큼 무음(anullsrc)을 넣는다.
    static func concatFFmpeg(_ urls: [URL], ffmpeg: URL, output: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        var infos: [MediaToolInfo] = []
        for url in urls {
            try Task.checkCancellation()
            infos.append(try await MediaToolEngine.probe(url, ffmpeg: ffmpeg))
        }
        guard let first = infos.first, let firstWidth = first.width, let firstHeight = first.height, firstWidth > 0, firstHeight > 0 else {
            throw ActionError.failed("영상 크기를 읽을 수 없습니다: \(urls[0].lastPathComponent)")
        }
        let width = max(2, firstWidth / 2 * 2)
        let height = max(2, firstHeight / 2 * 2)
        let fps = first.frameRate ?? "30"
        let audioFormat = "aformat=sample_fmts=fltp:sample_rates=48000:channel_layouts=stereo"
        var inputs: [String] = []
        var filters: [String] = []
        var pads = ""
        for (index, (url, info)) in zip(urls, infos).enumerated() {
            guard info.hasVideo else { throw ActionError.failed("영상 트랙이 없습니다: \(url.lastPathComponent)") }
            inputs += ["-i", url.path]
            filters.append(
                "[\(index):V:0]scale=\(width):\(height):force_original_aspect_ratio=decrease,"
                    + "pad=\(width):\(height):(ow-iw)/2:(oh-ih)/2,setsar=1,fps=\(fps),format=yuv420p[v\(index)]"
            )
            if info.hasAudio {
                filters.append("[\(index):a:0]aresample=48000,\(audioFormat)[a\(index)]")
            } else {
                let length = MediaToolEngine.number(max(info.duration ?? 0.1, 0.1))
                filters.append("anullsrc=r=48000:cl=stereo:d=\(length),\(audioFormat)[a\(index)]")
            }
            pads += "[v\(index)][a\(index)]"
        }
        filters.append("\(pads)concat=n=\(urls.count):v=1:a=1[v][a]")
        let total = infos.compactMap(\.duration).reduce(0, +)
        let args = inputs + [
            "-filter_complex", filters.joined(separator: ";"), "-map", "[v]", "-map", "[a]",
            "-c:v", "libx264", "-crf", "20", "-preset", "medium", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart",
        ]
        try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: output, duration: total > 0 ? total : nil, onProgress: onProgress)
    }
}
