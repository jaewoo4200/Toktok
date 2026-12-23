import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import ToktokCore
import UniformTypeIdentifiers

// MARK: - 영상·오디오 도구의 공용 바탕

/// 영상·오디오 도구(SPEC F-32)의 공용 바탕.
/// - 분류(`family`)가 모두 같은 입력에만 적용한다. `minimumCount` 개 이상이어야 한다 (이어붙이기는 2).
/// - `builtinFormats` 밖의 입력이 하나라도 있으면 ffmpeg 가 필요하다. 비어 있으면 늘 ffmpeg (GIF, 음량 맞추기, 페이드).
///   ffmpeg 가 필요한데 없으면 `blockingReason` 이 "ffmpeg 필요 · brew install ffmpeg" (휠에서 흐리게 보인다).
/// - 시트를 띄우기 전에 길이를 구해(`loadDurations`) 시트 문구("길이 1:23.4")와 입력 검사에 쓴다.
///   길이를 못 읽은 입력은 배치를 멈추지 않고 건너뛰었다가 처리할 때 그 파일만 실패한다 (모두 못 읽으면 바로 오류).
///   구한 길이(`MediaDurations`)는 인스턴스에 두지 않고 `prepare` 가 돌려주는 처리 함수가 붙잡는다 (겹친 실행이 서로 덮지 않게).
/// - 결과는 원본 옆에 새 이름으로 (StagedOutput). 취소하면 ffmpeg 를 끝내고 내보내기를 멈추며 임시 파일을 지운다.
@MainActor
class MediaTool: ConversionAction {
    let family: MediaFamily
    /// ffmpeg 없이 처리할 수 있는 입력 형식 (AVFoundation)
    let builtinFormats: Set<FileFormat>
    let minimumCount: Int

    init(
        id: String, title: String, symbol: String, family: MediaFamily,
        builtinFormats: Set<FileFormat>, minimumCount: Int = 1, settings: DragWheelSettings?
    ) {
        self.family = family
        self.builtinFormats = builtinFormats
        self.minimumCount = minimumCount
        super.init(id: id, title: title, symbol: symbol, category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        descriptors.count >= minimumCount && descriptors.allSatisfy { !$0.isDirectory && $0.family == family }
    }

    override func blockingReason(for urls: [URL], descriptors: [FileDescriptor]) -> String? {
        needsFFmpeg(descriptors) && settings.ffmpegURL == nil ? MediaToolEngine.ffmpegRequired : nil
    }

    /// AVFoundation 으로 처리할 수 있는 입력인지
    func isBuiltin(_ descriptor: FileDescriptor) -> Bool {
        descriptor.format.map(builtinFormats.contains) ?? false
    }

    func needsFFmpeg(_ descriptors: [FileDescriptor]) -> Bool {
        descriptors.contains { !isBuiltin($0) }
    }

    /// 설정의 ffmpeg. 없으면 설치 안내 오류.
    func requireFFmpeg() throws -> URL {
        guard let url = settings.ffmpegURL else { throw ActionError.failed(MediaToolEngine.ffmpegRequired) }
        return url
    }

    /// 모든 입력의 길이를 구한다. 읽은 입력의 길이는 입력 순서대로 `lengths` 에 있다.
    /// 한 파일이라도 읽으면 나머지 실패는 `failures` 에 모아 두고 계속한다 (한 파일 때문에 배치 전체를 멈추지 않는다).
    /// 하나도 못 읽었으면 첫 오류를 그대로 던진다 (시트를 띄울 근거가 없다).
    func loadDurations(_ urls: [URL]) async throws -> MediaDurations {
        let ffmpeg = settings.ffmpegURL
        var durations = MediaDurations()
        var firstFailure: Error?
        for url in urls {
            do {
                let seconds = try await MediaToolEngine.duration(of: url, ffmpeg: ffmpeg)
                durations.known[url] = seconds
                durations.lengths.append(seconds)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                durations.failures[url] = error
                firstFailure = firstFailure ?? error
            }
        }
        if durations.lengths.isEmpty, let firstFailure { throw firstFailure }
        return durations
    }

    /// 입력 하나의 길이 (`durations` 에서 구했으면 그 값, 거기서 못 읽었으면 그때의 오류, 없으면 지금 잰다)
    func duration(of url: URL, in durations: MediaDurations) async throws -> Double {
        if let known = durations.known[url] { return known }
        if let failure = durations.failures[url] { throw failure }
        return try await MediaToolEngine.duration(of: url, ffmpeg: settings.ffmpegURL)
    }

    /// 시트 문구: 하나면 "길이 1:23.4", 여럿이면 "파일 3개 · 가장 짧은 길이 0:10".
    /// 길이를 못 읽은 입력이 있으면 " · 1개는 길이를 읽지 못해 건너뜁니다" 를 덧붙인다.
    func lengthMessage(_ durations: MediaDurations) -> String {
        Self.lengthMessage(lengths: durations.lengths, skipped: durations.failures.count)
    }

    /// `lengths` 는 읽은 입력의 길이, `skipped` 는 읽지 못해 건너뛰는 입력 수
    static func lengthMessage(lengths: [Double], skipped count: Int) -> String {
        let skipped = count == 0 ? "" : " · \(count)개는 길이를 읽지 못해 건너뜁니다"
        guard lengths.count > 1, let shortest = lengths.min() else {
            return "길이 \(Timecode.display(lengths.first ?? 0))" + skipped
        }
        return "파일 \(lengths.count)개 · 가장 짧은 길이 \(Timecode.display(shortest))" + skipped
    }

    /// 원본과 같은 확장자로 "이름 접미사.ext"
    func sameFormatName(_ url: URL, suffix: String) -> String {
        FileNaming.outputName(from: url.lastPathComponent, suffix: suffix, extension: FileNaming.split(url.lastPathComponent).extension)
    }
}

/// 실행 하나에서 구한 입력별 길이 (MediaTool.loadDurations). 처리 함수가 붙잡아 쓴다.
struct MediaDurations {
    /// 읽은 입력의 길이(초)
    var known: [URL: Double] = [:]
    /// 길이를 읽지 못한 입력과 그 오류: 그 파일만 이 오류로 실패한다 (다시 재지 않는다)
    var failures: [URL: Error] = [:]
    /// 읽은 입력의 길이 (입력 순서)
    var lengths: [Double] = []

    /// 가장 짧은 길이 (시트 값 검사의 기준)
    var shortest: Double { lengths.min() ?? 0 }
}

// MARK: - 시트 입력 오류

/// 시트 값이 맞지 않을 때 사람에게 보일 문구
struct MediaToolInputError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - 엔진

/// 영상·오디오 도구가 함께 쓰는 도우미: 길이·스트림 정보, AVAssetExportSession 내보내기, ffmpeg 실행과 인자.
enum MediaToolEngine {
    static let ffmpegRequired = "ffmpeg 필요 · \(ConverterKind.ffmpeg.installHint ?? "brew install ffmpeg")"

    static let quickTimeVideo = Set(ConversionCatalog.quickTimeVideo)
    static let coreAudioReadable = Set(ConversionCatalog.coreAudioReadable)

    // MARK: 시트 값

    static let timeExample = "예: 1:23.5 · 90 · 1분 30초"

    /// 시각 칸. 비었으면 `empty`, 읽을 수 없으면 오류.
    static func time(_ text: String?, label: String, empty: Double?) -> Result<Double?, MediaToolInputError> {
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .success(empty) }
        guard let seconds = Timecode.parse(trimmed), seconds.isFinite else {
            return .failure(MediaToolInputError("\(particle(label, "을", "를")) 읽을 수 없습니다 (\(timeExample))"))
        }
        return .success(seconds)
    }

    /// 자르기 구간 오류 문구
    static func rangeMessage(_ error: TimeRangeError, duration: Double, startLabel: String = "시작") -> String {
        switch error {
        case .startBeyondDuration: return "\(particle(startLabel, "이", "가")) 길이(\(Timecode.display(duration)))를 넘습니다"
        case .startNotBeforeEnd: return "끝은 시작보다 뒤여야 합니다"
        }
    }

    /// 낱말 뒤에 받침에 맞는 조사를 붙인다 ("시각" + 을/를 → "시각을", "길이" → "길이를")
    static func particle(_ word: String, _ afterConsonant: String, _ afterVowel: String) -> String {
        guard let last = word.unicodeScalars.last, (0xAC00...0xD7A3).contains(last.value) else { return word + afterConsonant }
        return word + ((last.value - 0xAC00) % 28 == 0 ? afterVowel : afterConsonant)
    }

    /// 시작·끝 칸 → (시작, 끝). 끝이 비었으면 nil (끝까지). `duration` 에 맞춰 검사한다 (TimeRangeRule).
    static func trimRange(
        _ values: [String: String], startKey: String = "start", endKey: String = "end", duration: Double
    ) -> Result<(start: Double, end: Double?), MediaToolInputError> {
        let start: Double
        switch time(values[startKey], label: "시작 시각", empty: 0) {
        case .success(let value): start = value ?? 0
        case .failure(let error): return .failure(error)
        }
        let end: Double?
        switch time(values[endKey], label: "끝 시각", empty: nil) {
        case .success(let value): end = value
        case .failure(let error): return .failure(error)
        }
        switch TimeRangeRule.clamp(start: start, end: end, duration: duration) {
        case .success: return .success((start, end))
        case .failure(let error): return .failure(MediaToolInputError(rangeMessage(error, duration: duration)))
        }
    }

    /// 요청 구간을 파일 하나의 길이에 맞춘다
    static func clamp(start: Double, end: Double?, duration: Double) throws -> (start: Double, end: Double) {
        switch TimeRangeRule.clamp(start: start, end: end, duration: duration) {
        case .success(let range): return range
        case .failure(let error): throw ActionError.failed(rangeMessage(error, duration: duration))
        }
    }

    /// 초 → 사람이 읽기 쉬운 짧은 수 ("2", "0.8")
    static func secondsText(_ seconds: Double) -> String {
        let tenths = (max(0, seconds) * 10).rounded() / 10
        return tenths == tenths.rounded() ? String(Int(tenths)) : String(format: "%.1f", tenths)
    }

    /// ffmpeg 필터 인자용 수 ("1.500")
    static func number(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    // MARK: 길이·정보

    /// 길이(초). QuickTime 계열은 AVFoundation, 그 밖은 ffprobe(없으면 ffmpeg 출력). 모르면 오류.
    static func duration(of url: URL, ffmpeg: URL?) async throws -> Double {
        let format = FileFormat(typeIdentifier: nil, fileName: url.lastPathComponent)
        let builtin = format.map(ConversionRules.quickTimeReadable.contains) ?? false
        if builtin, let seconds = await avDuration(url) { return seconds }
        if let ffmpeg, let seconds = try await probe(url, ffmpeg: ffmpeg).duration, seconds > 0 { return seconds }
        if !builtin, let seconds = await avDuration(url) { return seconds }
        try Task.checkCancellation()
        throw ActionError.failed("길이를 알 수 없습니다: \(url.lastPathComponent)")
    }

    private static func avDuration(_ url: URL) async -> Double? {
        guard let time = try? await AVURLAsset(url: url).load(.duration), time.isNumeric else { return nil }
        let seconds = time.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    /// ffprobe(없으면 `ffmpeg -i` 출력)로 읽은 길이와 첫 영상·음성 스트림 정보. 읽지 못한 값은 nil.
    static func probe(_ url: URL, ffmpeg: URL) async throws -> MediaToolInfo {
        if let ffprobe = ExternalTools.ffprobe(nextTo: ffmpeg) {
            let collector = MediaToolLines()
            let args = ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path]
            let result = try await Shell.run(ffprobe, args, onStdoutLine: { collector.append($0) })
            if result.status == 0, let info = MediaToolInfo(ffprobeJSON: collector.text) { return info }
        }
        let result = try await Shell.run(ffmpeg, ["-hide_banner", "-nostdin", "-i", url.path])
        return MediaToolInfo(ffmpegBanner: result.stderr)
    }

    /// AVFoundation 으로 읽은 영상 정보: 회전을 반영한 화면 크기, 프레임 속도, 소리 유무
    static func quickTimeVideoInfo(_ url: URL) async throws -> (displaySize: CGSize, frameRate: Float, hasAudio: Bool) {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ActionError.failed("영상 트랙이 없습니다: \(url.lastPathComponent)")
        }
        let (naturalSize, transform, frameRate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        return (displaySize(naturalSize, transform), frameRate, hasAudio)
    }

    /// 회전을 반영한 화면 크기
    static func displaySize(_ naturalSize: CGSize, _ transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: naturalSize).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    // MARK: AVFoundation 내보내기

    /// AVAssetExportSession 으로 내보낸다. `presets` 를 차례로 시도한다 (예: 패스스루 → 최고 화질).
    /// 작업이 취소되면 내보내기를 멈추고 CancellationError (반쯤 쓴 파일은 지운다).
    static func export(
        _ asset: AVAsset, to output: URL, fileType: AVFileType, presets: [String],
        timeRange: CMTimeRange? = nil, videoComposition: AVVideoComposition? = nil,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        var lastError: Error?
        for preset in presets {
            try Task.checkCancellation()
            guard await AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: fileType),
                  let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            if let timeRange { session.timeRange = timeRange }
            // 패스스루는 영상 합성을 쓰지 못한다
            if let videoComposition, preset != AVAssetExportPresetPassthrough { session.videoComposition = videoComposition }
            session.shouldOptimizeForNetworkUse = true
            let monitor = Task.detached {
                for await state in session.states(updateInterval: 0.2) {
                    if case .exporting(let progress) = state { onProgress(progress.fractionCompleted) }
                }
            }
            defer { monitor.cancel() }
            do {
                try? FileManager.default.removeItem(at: output)
                try await session.export(to: output, as: fileType)
                onProgress(1)
                return
            } catch {
                try? FileManager.default.removeItem(at: output)
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                lastError = error
            }
        }
        throw lastError ?? ActionError.failed("이 파일은 \(output.pathExtension.uppercased()) 로 내보낼 수 없습니다")
    }

    /// 확장자 → AVFoundation 파일 형식 (영상)
    static func videoFileType(forExtension ext: String) -> AVFileType {
        switch ext.lowercased() {
        case "mp4", "mpeg4": return .mp4
        case "m4v": return .m4v
        default: return .mov
        }
    }

    // MARK: ffmpeg

    /// ffmpeg 를 돌린다. `arguments` 는 입력(-i …)과 처리 인자, `output` 은 맨 끝에 붙는 출력 경로
    /// (nil 이면 `arguments` 에 출력이 들어 있다: "-f null -").
    /// 진행률은 `-progress` 의 out_time_us 를 `duration`(결과 길이, 초)으로 나눈 값. 표준 오류 전체를 돌려준다.
    /// 작업이 취소되면 프로세스를 끝내고 CancellationError (Shell.run).
    @discardableResult
    static func runFFmpeg(
        _ ffmpeg: URL, _ arguments: [String], output: URL?, duration: Double?,
        logLevel: String = "error", onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        let args = ["-hide_banner", "-nostdin", "-y", "-progress", "pipe:1", "-nostats", "-loglevel", logLevel]
            + arguments + (output.map { [$0.path] } ?? [])
        let result = try await Shell.run(ffmpeg, args) { line in
            if line == "progress=end" {
                onProgress(1)
            } else if let duration, duration > 0, line.hasPrefix("out_time_us="),
                      let micros = Double(line.dropFirst("out_time_us=".count)) {
                onProgress(min(max(micros / 1_000_000 / duration, 0), 1))
            }
        }
        try Shell.check(result, tool: "ffmpeg")
        return result.stderr
    }

    /// 다시 인코딩할 때 확장자(컨테이너)에 맞는 영상·음성 코덱 인자
    static func videoEncodeArguments(forExtension ext: String) -> [String] {
        let evenSize = ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2"]
        let h264 = evenSize + ["-c:v", "libx264", "-crf", "18", "-preset", "medium", "-pix_fmt", "yuv420p"]
        switch ext.lowercased() {
        case "webm":
            return ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-row-mt", "1", "-c:a", "libopus", "-b:a", "128k"]
        case "avi":
            return ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "libmp3lame", "-q:a", "2"]
        case "wmv":
            return ["-c:v", "wmv2", "-q:v", "3", "-c:a", "wmav2", "-b:a", "192k"]
        case "mkv":
            return h264 + ["-c:a", "aac", "-b:a", "192k"]
        default:
            return h264 + ["-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"]
        }
    }

    /// 다시 인코딩한 결과의 확장자: 아는 컨테이너는 그대로, 모르는 것(.ts, .mpg …)은 mp4
    static func encodedVideoExtension(for sourceExtension: String) -> String {
        let known: Set<String> = ["mov", "mp4", "m4v", "mkv", "webm", "avi", "wmv"]
        return known.contains(sourceExtension.lowercased()) ? sourceExtension : "mp4"
    }

    /// 확장자에 맞는 오디오 코덱 인자 (같은 형식으로 다시 쓸 때). 모르는 확장자는 ffmpeg 기본값.
    static func audioCodecArguments(forExtension ext: String) -> [String] {
        switch FileFormat(fileExtension: ext) {
        case .mp3: return ["-c:a", "libmp3lame", "-q:a", "2"]
        case .m4a, .aac: return ["-c:a", "aac", "-b:a", "192k"]
        case .wav: return ["-c:a", "pcm_s16le"]
        case .flac: return ["-c:a", "flac"]
        case .aiff: return ["-c:a", "pcm_s16be"]
        // libvorbis 가 없는 빌드가 많다: 내장 vorbis 인코더(실험적, 스테레오만)
        case .ogg: return ["-c:a", "vorbis", "-strict", "-2", "-ac", "2"]
        case .opus: return ["-c:a", "libopus", "-b:a", "128k"]
        case .wma: return ["-c:a", "wmav2", "-b:a", "192k"]
        default: return []
        }
    }

    /// 결과 샘플레이트: Opus 는 48k 만, 그 밖은 원본 (모르면 48k)
    static func outputSampleRate(forExtension ext: String, source: Int?) -> Int {
        if FileFormat(fileExtension: ext) == .opus { return 48_000 }
        guard let source, source >= 8_000, source <= 192_000 else { return 48_000 }
        return source
    }

    // MARK: 이미지

    /// CGImage 를 PNG 또는 JPG 로 쓴다
    static func writeImage(_ image: CGImage, to url: URL, jpeg: Bool, quality: Double) throws {
        let type = jpeg ? UTType.jpeg : UTType.png
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ActionError.failed("이미지를 쓸 수 없습니다: \(url.lastPathComponent)")
        }
        let properties: [CFString: Any] = jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ActionError.failed("이미지 저장 실패: \(url.lastPathComponent)")
        }
    }

    // MARK: 음량 (loudnorm)

    /// loudnorm 1차 측정값
    struct LoudnessMeasurement: Equatable, Sendable {
        var integrated: Double
        var truePeak: Double
        var range: Double
        var threshold: Double
        var offset: Double
    }

    /// `print_format=json` 출력(표준 오류의 마지막 { … })에서 측정값을 읽는다. 무음(-inf) 등으로 읽지 못하면 nil.
    static func parseLoudness(_ stderr: String) -> LoudnessMeasurement? {
        guard let open = stderr.range(of: "{", options: .backwards),
              let close = stderr.range(of: "}", range: open.upperBound..<stderr.endIndex),
              let data = String(stderr[open.lowerBound..<close.upperBound]).data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        func value(_ key: String) -> Double? {
            let raw: Double?
            if let text = object[key] as? String { raw = Double(text.trimmingCharacters(in: .whitespaces)) }
            else { raw = (object[key] as? NSNumber)?.doubleValue }
            guard let raw, raw.isFinite else { return nil }
            return raw
        }
        guard let integrated = value("input_i"), let truePeak = value("input_tp"), let range = value("input_lra"),
              let threshold = value("input_thresh"), let offset = value("target_offset") else { return nil }
        return LoudnessMeasurement(integrated: integrated, truePeak: truePeak, range: range, threshold: threshold, offset: offset)
    }
}

// MARK: - 스트림 정보

/// ffprobe / ffmpeg 로 읽은 미디어 정보 (첫 영상·음성 스트림 기준)
struct MediaToolInfo: Sendable, Equatable {
    var duration: Double?
    /// 회전을 반영한 화면 크기
    var width: Int?
    var height: Int?
    /// "30000/1001", "25" 처럼 ffmpeg 가 그대로 받는 프레임 속도
    var frameRate: String?
    var hasVideo = false
    var hasAudio = false
    var sampleRate: Int?
    var channels: Int?

    init() {}

    /// `ffprobe -print_format json -show_format -show_streams`
    init?(ffprobeJSON text: String) {
        guard let data = text.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let format = root["format"] as? [String: Any], let duration = format["duration"] as? String {
            self.duration = Double(duration)
        }
        for stream in root["streams"] as? [[String: Any]] ?? [] {
            switch stream["codec_type"] as? String {
            case "video":
                // MP3·MKV 표지 그림(attached_pic)은 영상이 아니다
                let disposition = stream["disposition"] as? [String: Any]
                if (disposition?["attached_pic"] as? Int) == 1 || hasVideo { continue }
                hasVideo = true
                var width = stream["width"] as? Int
                var height = stream["height"] as? Int
                if Self.isQuarterTurn(stream) { swap(&width, &height) }
                self.width = width
                self.height = height
                if let rate = stream["avg_frame_rate"] as? String, Self.isUsableRate(rate) {
                    frameRate = rate
                } else if let rate = stream["r_frame_rate"] as? String, Self.isUsableRate(rate) {
                    frameRate = rate
                }
            case "audio":
                if hasAudio { continue }
                hasAudio = true
                sampleRate = (stream["sample_rate"] as? String).flatMap { Int($0) }
                channels = stream["channels"] as? Int
            default:
                continue
            }
        }
    }

    /// `ffmpeg -i 입력` 의 표준 오류 (ffprobe 가 없을 때)
    init(ffmpegBanner text: String) {
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Duration:"), duration == nil {
                let value = trimmed.dropFirst("Duration:".count).split(separator: ",").first.map(String.init) ?? ""
                duration = Timecode.parse(value.trimmingCharacters(in: .whitespaces))
            } else if trimmed.hasPrefix("Stream #"), trimmed.contains("Video:"), !trimmed.contains("attached pic"), !hasVideo {
                hasVideo = true
                if let size = Self.firstMatch(#"[ ,](\d{2,5})x(\d{2,5})[ ,\[]"#, in: trimmed), size.count == 2 {
                    width = Int(size[0])
                    height = Int(size[1])
                }
                if let fps = Self.firstMatch(#"([\d.]+) fps"#, in: trimmed)?.first { frameRate = fps }
            } else if trimmed.hasPrefix("Stream #"), trimmed.contains("Audio:"), !hasAudio {
                hasAudio = true
                sampleRate = Self.firstMatch(#"(\d+) Hz"#, in: trimmed)?.first.flatMap { Int($0) }
                if trimmed.contains(" mono") { channels = 1 } else if trimmed.contains(" stereo") { channels = 2 }
            } else if trimmed.contains("rotation of"), hasVideo,
                      let degrees = Self.firstMatch(#"rotation of (-?[\d.]+) degrees"#, in: trimmed)?.first.flatMap(Double.init),
                      Int(abs(degrees).rounded()) % 180 == 90 {
                (width, height) = (height, width)
            }
        }
    }

    private static func isQuarterTurn(_ stream: [String: Any]) -> Bool {
        var degrees: Double?
        for side in stream["side_data_list"] as? [[String: Any]] ?? [] {
            if let rotation = side["rotation"] as? Double { degrees = rotation }
            else if let rotation = side["rotation"] as? Int { degrees = Double(rotation) }
        }
        if degrees == nil, let tags = stream["tags"] as? [String: Any], let rotate = tags["rotate"] as? String {
            degrees = Double(rotate)
        }
        guard let degrees else { return false }
        return Int(abs(degrees).rounded()) % 180 == 90
    }

    private static func isUsableRate(_ rate: String) -> Bool {
        let parts = rate.split(separator: "/").compactMap { Double($0) }
        guard let first = parts.first, first > 0 else { return false }
        return parts.count == 1 || (parts.count == 2 && parts[1] > 0)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}

/// 표준 출력 줄 모으기 (읽기 스레드에서 불린다)
final class MediaToolLines: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var text: String { lock.withLock { storage.joined(separator: "\n") } }

    func append(_ line: String) {
        lock.withLock { storage.append(line) }
    }
}
