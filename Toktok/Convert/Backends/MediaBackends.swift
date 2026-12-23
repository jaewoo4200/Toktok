import AVFoundation
import Foundation
import ToktokCore

/// AVFoundation·afconvert 백엔드 (내장): MOV/MP4/M4V 끼리(패스스루 → 안 되면 최고 화질 재인코딩), 영상·음성 → M4A(AAC),
/// 음성 → WAV/AIFF/FLAC (afconvert). MP3·OGG·Opus·WMA 쓰기와 MKV/WebM/AVI/WMV 는 ffmpeg 몫이다.
@MainActor
final class AVFoundationBackend: ConverterBackend {
    let kind = ConverterKind.avFoundation
    static let afconvert = URL(fileURLWithPath: "/usr/bin/afconvert")

    func status() -> ConverterStatus { .builtin("macOS AVFoundation·afconvert") }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        let output = request.output
        switch request.target {
        case .mov, .mp4, .m4v:
            let fileType: AVFileType = request.target == .mp4 ? .mp4 : (request.target == .m4v ? .m4v : .mov)
            try await MediaEngine.export(
                request.input, to: output, fileType: fileType,
                presets: [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality],
                onProgress: request.progress
            )
        case .m4a:
            try await MediaEngine.export(
                request.input, to: output, fileType: .m4a, presets: [AVAssetExportPresetAppleM4A],
                requiresAudio: true, onProgress: request.progress
            )
        case .wav, .aiff, .flac:
            let (fileFormat, dataFormat) = Self.afconvertFormat(for: request.target)
            let result = try await Shell.run(Self.afconvert, ["-f", fileFormat, "-d", dataFormat, request.input.path, output.path])
            try Shell.check(result, tool: "afconvert")
            request.progress(1)
        default:
            throw ActionError.failed("AVFoundation 으로 \(request.target.displayName) 을(를) 만들 수 없습니다")
        }
        return try BackendSupport.requireOutput(output, tool: "AVFoundation")
    }

    /// afconvert 의 파일 형식·데이터 형식 (16비트 PCM, FLAC)
    nonisolated static func afconvertFormat(for target: FileFormat) -> (file: String, data: String) {
        switch target {
        case .aiff: return ("AIFF", "BEI16")
        case .flac: return ("flac", "flac")
        default: return ("WAVE", "LEI16")
        }
    }
}

/// ffmpeg 백엔드: 모든 영상·음성 형식, GIF, 음성 추출. 이 ffmpeg 에 있는 인코더(libvorbis 등)를 한 번 확인해 인자를 고른다.
@MainActor
final class FFmpegBackend: ConverterBackend {
    let kind = ConverterKind.ffmpeg
    private let settings: DragWheelSettings
    /// 실행 파일 (링크를 푼 경로·파일 번호·수정 시각) → 인코더 이름들. brew upgrade 로 같은 경로의 ffmpeg 가 바뀌면 키가 달라진다.
    private static var encoderCache: [EncoderCacheKey: Set<String>] = [:]

    struct EncoderCacheKey: Hashable {
        let path: String
        let fileNumber: UInt64
        let modified: Date

        /// 속성을 못 읽으면 nil (그때는 캐시하지 않는다)
        init?(_ executable: URL) {
            let resolved = executable.resolvingSymlinksInPath().path
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved),
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            path = resolved
            fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            self.modified = modified
        }
    }

    /// 테스트·설정 변경용
    static func clearEncoderCache() {
        encoderCache.removeAll()
    }

    init(settings: DragWheelSettings) {
        self.settings = settings
    }

    var executable: URL? {
        ToolLocator.executable(named: ["ffmpeg"], override: settings.ffmpegPath)
    }

    func status() -> ConverterStatus {
        ToolLocator.status(for: executable, override: settings.ffmpegPath)
    }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        guard let ffmpeg = executable else { throw ActionError.failed(ConverterRegistry.missingMessage([kind])) }
        let encoders = await Self.encoders(of: ffmpeg)
        let arguments = Self.arguments(for: request.target, encoders: encoders)
        try await MediaEngine.runFFmpeg(ffmpeg, input: request.input, output: request.output, arguments: arguments, onProgress: request.progress)
        return try BackendSupport.requireOutput(request.output, tool: "ffmpeg")
    }

    /// `ffmpeg -encoders` 의 이름 목록 (모르면 빈 집합: 기본 인코더를 쓴다). 실패한 결과는 기억하지 않아 다음에 다시 묻는다.
    static func encoders(of ffmpeg: URL) async -> Set<String> {
        let key = EncoderCacheKey(ffmpeg)
        if let key, let cached = encoderCache[key] { return cached }
        let collector = EncoderCollector()
        let result = try? await Shell.run(ffmpeg, ["-hide_banner", "-encoders"]) { line in collector.add(line) }
        guard result?.status == 0 else { return [] }
        let names = collector.names
        if let key { encoderCache[key] = names }
        return names
    }

    /// 대상 형식별 ffmpeg 인자 (입력·출력 경로 제외). 음성 대상은 영상 입력에서도 소리만 뽑는다.
    nonisolated static func arguments(for target: FileFormat, encoders: Set<String>) -> [String] {
        // libx264 + yuv420p 는 짝수 크기만 받는다
        let evenSize = ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2"]
        let h264 = ["-c:v", "libx264", "-preset", "medium", "-crf", "20", "-pix_fmt", "yuv420p"]
        let aac = ["-c:a", "aac", "-b:a", "192k"]
        switch target {
        case .mp4, .m4v:
            return ["-sn"] + evenSize + h264 + aac + ["-movflags", "+faststart"]
        case .mov:
            return ["-sn"] + evenSize + h264 + aac
        case .mkv:
            return ["-sn"] + evenSize + h264 + aac
        case .webm:
            return ["-sn", "-c:v", "libvpx-vp9", "-b:v", "0", "-crf", "32", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4",
                    "-pix_fmt", "yuv420p", "-c:a", "libopus", "-b:a", "128k"]
        case .avi:
            return ["-sn"] + evenSize + ["-c:v", "mpeg4", "-vtag", "xvid", "-q:v", "3", "-c:a", "libmp3lame", "-q:a", "3"]
        case .wmv:
            return ["-sn"] + evenSize + ["-c:v", "wmv2", "-b:v", "3M", "-c:a", "wmav2", "-b:a", "192k"]
        case .gif:
            return MediaEngine.ffmpegArguments(for: .gif)
        case .mp3:
            return ["-vn", "-sn", "-c:a", "libmp3lame", "-q:a", "2"]
        case .m4a:
            return ["-vn", "-sn"] + aac + ["-movflags", "+faststart"]
        case .aac:
            return ["-vn", "-sn"] + aac + ["-f", "adts"]
        case .wav:
            return ["-vn", "-sn", "-c:a", "pcm_s16le"]
        case .aiff:
            return ["-vn", "-sn", "-c:a", "pcm_s16be"]
        case .flac:
            return ["-vn", "-sn", "-c:a", "flac"]
        case .ogg:
            if encoders.contains("libvorbis") { return ["-vn", "-sn", "-c:a", "libvorbis", "-q:a", "5"] }
            // 내장 vorbis 인코더는 실험 단계라 -strict -2, 스테레오만 받는다
            if encoders.contains("vorbis") || encoders.isEmpty { return ["-vn", "-sn", "-c:a", "vorbis", "-strict", "-2", "-ac", "2", "-q:a", "5"] }
            return ["-vn", "-sn", "-c:a", "libopus", "-b:a", "128k"]
        case .opus:
            return ["-vn", "-sn", "-c:a", "libopus", "-b:a", "128k"]
        case .wma:
            return ["-vn", "-sn", "-c:a", "wmav2", "-b:a", "192k"]
        default:
            return []
        }
    }
}

/// `ffmpeg -encoders` 출력 줄에서 인코더 이름 모으기 (읽기 스레드에서 불린다)
private final class EncoderCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Set<String> = []

    var names: Set<String> { lock.withLock { storage } }

    /// " A....D libmp3lame  …" 형태의 줄
    func add(_ line: String) {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0].count == 6, parts[0].first.map({ "VAS".contains($0) }) == true else { return }
        lock.withLock { _ = storage.insert(String(parts[1])) }
    }
}
