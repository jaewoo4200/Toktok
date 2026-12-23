import AVFoundation
import Foundation
import ToktokCore

/// 영상·음성 변환 (SPEC F-31). AVFoundation 이 읽는 형식은 AVAssetExportSession, 그 밖(MKV/WebM/AVI, GIF, MP3)은 ffmpeg.
enum MediaEngine {
    static let ffmpegMissing = "ffmpeg 필요 · brew install ffmpeg"

    /// AVAssetExportSession 으로 내보낸다. `presets` 를 차례로 시도한다 (예: 패스스루 → 최고 화질 재인코딩).
    /// 진행률은 0.2초마다 `onProgress` 로 알린다.
    static func export(
        _ input: URL, to output: URL, fileType: AVFileType, presets: [String],
        requiresAudio: Bool = false, onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: input)
        if requiresAudio, try await asset.loadTracks(withMediaType: .audio).isEmpty {
            throw MediaError.noAudioTrack(input.lastPathComponent)
        }
        var lastError: Error?
        for preset in presets {
            guard await AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: fileType),
                  let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            session.shouldOptimizeForNetworkUse = true
            let monitor = Task.detached {
                for await state in session.states(updateInterval: 0.2) {
                    if case .exporting(let progress) = state { onProgress(progress.fractionCompleted) }
                }
            }
            defer { monitor.cancel() }
            do {
                // 앞선 프리셋이 실패하며 남긴 파일이 있으면 지운다 (내보내기는 기존 파일이 있으면 실패한다)
                try? FileManager.default.removeItem(at: output)
                try await session.export(to: output, as: fileType)
                onProgress(1)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError ?? ActionError.failed("이 파일은 \(output.pathExtension.uppercased()) 로 내보낼 수 없습니다: \(input.lastPathComponent)")
    }

    /// ffmpeg 를 돌린다. ffprobe 로 길이를 알면 `-progress` 출력(out_time_us)으로 진행률을 계산한다.
    static func runFFmpeg(
        _ ffmpeg: URL, input: URL, output: URL, arguments: [String], onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let duration = await probeDuration(ffmpeg: ffmpeg, input: input)
        let args = ["-hide_banner", "-nostdin", "-y", "-i", input.path]
            + arguments
            + ["-progress", "pipe:1", "-nostats", "-loglevel", "error", output.path]
        let result = try await Shell.run(ffmpeg, args) { line in
            if line == "progress=end" {
                onProgress(1)
            } else if let duration, duration > 0, line.hasPrefix("out_time_us="),
                      let micros = Double(line.dropFirst("out_time_us=".count)) {
                onProgress(micros / 1_000_000 / duration)
            }
        }
        try Shell.check(result, tool: "ffmpeg")
    }

    /// 길이(초). ffprobe 가 없거나 모르면 nil (진행률 없이 돌린다).
    static func probeDuration(ffmpeg: URL, input: URL) async -> Double? {
        guard let ffprobe = ExternalTools.ffprobe(nextTo: ffmpeg) else { return nil }
        let collector = LineCollector()
        let args = ["-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", input.path]
        guard let result = try? await Shell.run(ffprobe, args, onStdoutLine: { collector.append($0) }), result.status == 0 else { return nil }
        return collector.lines.lazy.compactMap { Double($0) }.first
    }

    /// 대상 형식별 ffmpeg 인자 (입력·출력 경로 제외)
    static func ffmpegArguments(for target: FileFormat) -> [String] {
        // libx264 + yuv420p 는 짝수 크기만 받는다
        let evenSize = "scale=trunc(iw/2)*2:trunc(ih/2)*2"
        switch target {
        case .mp4:
            return ["-sn", "-vf", evenSize, "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart"]
        case .mov:
            return ["-sn", "-vf", evenSize, "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac"]
        case .gif:
            // 팔레트를 영상에서 뽑아 색 띠를 줄인다. 640px 보다 작으면 늘리지 않는다.
            return ["-an", "-sn", "-vf", "fps=12,scale='min(640,iw)':-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse", "-loop", "0"]
        case .mp3:
            return ["-vn", "-sn", "-c:a", "libmp3lame", "-q:a", "2"]
        case .m4a:
            return ["-vn", "-sn", "-c:a", "aac", "-b:a", "192k"]
        default:
            return []
        }
    }
}

/// 다른 도구로 다시 시도해도 소용없는 오류
enum MediaError: LocalizedError {
    case noAudioTrack(String)

    var errorDescription: String? {
        switch self {
        case .noAudioTrack(let name): return "오디오 트랙이 없습니다: \(name)"
        }
    }
}

/// ffprobe 출력 줄 모으기 (읽기 스레드에서 불린다)
private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var lines: [String] { lock.withLock { storage } }

    func append(_ line: String) {
        lock.withLock { storage.append(line) }
    }
}
