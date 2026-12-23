import Foundation
import ToktokCore

/// 영상·오디오 도구 (SPEC F-32) 덧붙임: 오디오 채널 바꾸기(모노로 · 스테레오로), 영상 속도(0.5× · 1.5× · 2× · 속도 지정…),
/// 메타데이터 지우기(영상·오디오).
/// - 모두 ffmpeg 로 처리한다 (`builtinFormats: []`): ffmpeg 가 없으면 휠에서 흐리게 "ffmpeg 필요 · brew install ffmpeg".
/// - 결과는 원본 옆에 새 이름으로 (StagedOutput), 원본은 건드리지 않는다 (F-31). 취소하면 ffmpeg 를 끝내고 임시 파일을 지운다.

// MARK: - 인자 도우미

extension MediaToolEngine {
    /// 인자 목록에서 `option` 과 그 값을 뺀다 (같은 옵션을 다시 줄 때 앞의 값이 남지 않게: "-ac 2", "-vf …")
    static func removingOption(_ option: String, from arguments: [String]) -> [String] {
        var result: [String] = []
        var skipValue = false
        for argument in arguments {
            if skipValue {
                skipValue = false
            } else if argument == option {
                skipValue = true
            } else {
                result.append(argument)
            }
        }
        return result
    }

    /// 필터 인자용 짧은 수 ("2", "1.5", "0.6")
    static func filterNumber(_ value: Double) -> String {
        String(format: "%.6g", value)
    }
}

// MARK: - 오디오 채널 바꾸기

/// 채널 바꾸기 한 항목 (모노로 · 스테레오로): ffmpeg `-ac 1|2` 로 섞거나 늘린다 → 같은 형식 "이름 모노.ext" / "이름 스테레오.ext".
/// 이미 그 채널 수면 그 파일만 실패한다 ("이미 모노입니다"). OGG 는 ffmpeg 내장 Vorbis 인코더가 스테레오만 쓰므로 모노로 바꿀 수 없다.
@MainActor
final class AudioChannelsTool: MediaTool {
    enum Layout: Int, CaseIterable {
        case mono = 1
        case stereo = 2

        var channels: Int { rawValue }
        var key: String { self == .mono ? "mono" : "stereo" }
        var title: String { self == .mono ? "모노로" : "스테레오로" }
        /// 이름·문구에 쓰는 말
        var label: String { self == .mono ? "모노" : "스테레오" }
        var symbol: String { self == .mono ? "speaker" : "hifispeaker.2" }
    }

    static let oggMonoMessage = "OGG 는 모노로 쓸 수 없습니다"

    /// 묶음 "채널 바꾸기 › 모노로 · 스테레오로"
    static func makeGroup(settings: DragWheelSettings?) -> FileActionGroup {
        FileActionGroup(
            id: "tool.audio.channels", title: "채널 바꾸기", symbol: "speaker.wave.2", category: .tool,
            members: Layout.allCases.map { AudioChannelsTool(layout: $0, settings: settings) }
        )
    }

    let layout: Layout

    init(layout: Layout, settings: DragWheelSettings? = nil) {
        self.layout = layout
        super.init(
            id: "tool.audio.channels.\(layout.key)", title: layout.title, symbol: layout.symbol, family: .audio,
            builtinFormats: [], settings: settings
        )
    }

    /// 이 확장자로는 이 채널 수를 쓸 수 없는지 (OGG 모노)
    static func cannotWrite(_ layout: Layout, extension ext: String) -> Bool {
        layout == .mono && FileFormat(fileExtension: ext) == .ogg
    }

    /// 같은 형식으로 다시 쓰는 코덱 인자 + 채널 수. 코덱 인자에 이미 있는 "-ac" (OGG 의 "-ac 2") 는 뺀다.
    static func codecArguments(forExtension ext: String, layout: Layout) -> [String] {
        MediaToolEngine.removingOption("-ac", from: MediaToolEngine.audioCodecArguments(forExtension: ext))
            + ["-ac", String(layout.channels)]
    }

    /// 모든 입력이 OGG 인데 모노로 바꾸려 하면 휠에서 흐리게 (섞여 있으면 OGG 만 실패한다)
    override func blockingReason(for urls: [URL], descriptors: [FileDescriptor]) -> String? {
        if let reason = super.blockingReason(for: urls, descriptors: descriptors) { return reason }
        let allOGG = !urls.isEmpty && urls.allSatisfy { Self.cannotWrite(layout, extension: $0.pathExtension) }
        return allOGG ? Self.oggMonoMessage : nil
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let ffmpeg = try requireFFmpeg()
        let name = url.lastPathComponent
        let ext = FileNaming.split(name).extension
        if Self.cannotWrite(layout, extension: ext) { throw ActionError.failed("\(Self.oggMonoMessage): \(name)") }
        let info = try await MediaToolEngine.probe(url, ffmpeg: ffmpeg)
        guard info.hasAudio else { throw MediaError.noAudioTrack(name) }
        if info.channels == layout.channels { throw ActionError.failed("이미 \(layout.label)입니다: \(name)") }
        let args = ["-i", url.path, "-map", "0:a"] + Self.codecArguments(forExtension: ext, layout: layout)
        let report = fractionReporter(progress)
        return [try await writeOutput(nextTo: url, name: sameFormatName(url, suffix: " \(layout.label)")) { output in
            try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: output, duration: info.duration, onProgress: report)
        }]
    }
}

// MARK: - 영상 속도

/// 영상 속도: 프리셋(0.5× · 1.5× · 2×) 또는 "속도 지정…" (시트: 0.25–4배) → "이름 2x.ext".
/// 영상은 `setpts=PTS/배속` 에 원본 프레임 속도를 지키는 `fps`, 소리는 `atempo`(높낮이는 그대로) 를 이어 단다.
/// 소리가 없는 영상은 소리 없이 만든다. 다시 인코딩하며 컨테이너·코덱은 다른 영상 도구와 같다 (아는 컨테이너는 그대로, 모르면 mp4).
@MainActor
final class VideoSpeedTool: MediaTool {
    /// 휠의 프리셋 배속 (표시 순서)
    static let presets: [Double] = [0.5, 1.5, 2]
    /// "속도 지정…" 이 받는 범위
    static let allowedRange: ClosedRange<Double> = 0.25...4
    /// atempo 한 단이 받는 범위
    static let atempoRange: ClosedRange<Double> = 0.5...2
    static let rangeMessage = "0.25에서 4 사이의 배속을 입력하세요 (예: 1.25)"
    /// 지난번 시트 값 (앱이 떠 있는 동안 기억)
    private static var lastText = "1.25"

    /// 묶음 "속도 › 0.5× · 1.5× · 2× · 속도 지정…"
    static func makeGroup(settings: DragWheelSettings?) -> FileActionGroup {
        FileActionGroup(
            id: "tool.video.speed", title: "속도", symbol: "speedometer", category: .tool,
            members: presets.map { VideoSpeedTool(factor: $0, settings: settings) } + [VideoSpeedTool(factor: nil, settings: settings)]
        )
    }

    /// nil 이면 실행 때 묻는다
    let factor: Double?

    init(factor: Double?, settings: DragWheelSettings? = nil) {
        self.factor = factor
        let symbol: String
        switch factor {
        case nil: symbol = "slider.horizontal.3"
        case let factor? where factor < 1: symbol = "tortoise"
        default: symbol = "hare"
        }
        super.init(
            id: factor.map { "tool.video.speed.\(Int(($0 * 100).rounded()))" } ?? "tool.video.speed.custom",
            title: factor.map { "\(VideoSpeedTool.factorText($0))×" } ?? "속도 지정…",
            symbol: symbol, family: .video, builtinFormats: [], settings: settings
        )
    }

    /// 배속 → 이름·제목용 글 (0.5 → "0.5", 2 → "2", 1.25 → "1.25")
    static func factorText(_ factor: Double) -> String {
        let rounded = (factor * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%g", rounded)
    }

    /// 시트 글 → 배속 ("1.25", "1.25x", "1.25×", "1.25배", "125%"). 0.01 단위로 맞춘다. 범위 밖이거나 1 이면 오류.
    static func parse(_ text: String) -> Result<Double, MediaToolInputError> {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var scale = 1.0
        if trimmed.hasSuffix("%") {
            trimmed.removeLast()
            scale = 0.01
        } else if let last = trimmed.last, ["x", "×", "배"].contains(last) {
            trimmed.removeLast()
        }
        guard let value = Double(trimmed.trimmingCharacters(in: .whitespaces)), value.isFinite else {
            return .failure(MediaToolInputError(rangeMessage))
        }
        let factor = (value * scale * 100).rounded() / 100
        guard allowedRange.contains(factor) else { return .failure(MediaToolInputError(rangeMessage)) }
        guard factor != 1 else { return .failure(MediaToolInputError("1배속은 원본과 같습니다")) }
        return .success(factor)
    }

    /// 소리 빠르기 필터. atempo 한 단은 0.5…2 배만 받으므로 범위 밖은 여러 단으로 나눈다 (4 → "atempo=2,atempo=2").
    static func atempoChain(_ factor: Double) -> String {
        var remaining = factor
        var stages: [Double] = []
        while remaining > atempoRange.upperBound {
            stages.append(atempoRange.upperBound)
            remaining /= atempoRange.upperBound
        }
        while remaining < atempoRange.lowerBound {
            stages.append(atempoRange.lowerBound)
            remaining /= atempoRange.lowerBound
        }
        if stages.isEmpty || abs(remaining - 1) > 1e-6 { stages.append(remaining) }
        return stages.map { "atempo=\(MediaToolEngine.filterNumber($0))" }.joined(separator: ",")
    }

    /// 영상 필터: 시각을 배속만큼 당기고(늘리고) 원본 프레임 속도로 다시 맞춘 뒤 (모르면 그대로) 짝수 크기로
    static func videoFilter(_ factor: Double, frameRate: String?) -> String {
        var parts = ["setpts=PTS/\(MediaToolEngine.filterNumber(factor))"]
        if let frameRate { parts.append("fps=\(frameRate)") }
        parts.append("scale=trunc(iw/2)*2:trunc(ih/2)*2")
        return parts.joined(separator: ",")
    }

    /// ffmpeg 인자 (출력 경로 제외). 첫 영상·첫 소리 스트림만 쓴다 (자막·데이터는 시각이 맞지 않으므로 뺀다).
    /// 컨테이너별 코덱 인자의 "-vf"(짝수 크기)는 `videoFilter` 에 들어 있으므로 뺀다.
    static func arguments(input: URL, factor: Double, hasAudio: Bool, frameRate: String?, extension ext: String) -> [String] {
        var args = ["-i", input.path, "-map", "0:V:0"]
        args += hasAudio ? ["-map", "0:a:0", "-af", atempoChain(factor)] : ["-an"]
        args += ["-vf", videoFilter(factor, frameRate: frameRate)]
        return args + MediaToolEngine.removingOption("-vf", from: MediaToolEngine.videoEncodeArguments(forExtension: ext))
    }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let chosen = try await chooseFactor(for: urls)
        return { [self] url, _, progress in try await change(url, factor: chosen, progress: progress) }
    }

    private func chooseFactor(for urls: [URL]) async throws -> Double {
        if let factor { return factor }
        let subject = urls.count == 1 ? urls[0].lastPathComponent : "영상 \(urls.count)개"
        let values = try await ToolInputSheet.present(
            title: "속도 바꾸기",
            message: "\(subject)의 빠르기를 바꿉니다. 소리의 높낮이는 그대로입니다.",
            fields: [ToolField(
                id: "speed", label: "배속", kind: .text(placeholder: "1.25"), value: Self.lastText,
                help: "0.25–4. 1보다 작으면 느리게, 크면 빠르게 (예: 0.75, 1.25, 3)"
            )],
            confirmTitle: "바꾸기",
            validate: { values in
                if case .failure(let error) = Self.parse(values["speed"] ?? "") { return error.message }
                return nil
            }
        )
        let factor = try Self.parse(values["speed"] ?? "").get()
        Self.lastText = values["speed"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? Self.lastText
        return factor
    }

    private func change(_ url: URL, factor: Double, progress: ConversionProgress) async throws -> [URL] {
        let ffmpeg = try requireFFmpeg()
        let info = try await MediaToolEngine.probe(url, ffmpeg: ffmpeg)
        guard info.hasVideo else { throw ActionError.failed("영상 트랙이 없습니다: \(url.lastPathComponent)") }
        let source = FileNaming.split(url.lastPathComponent).extension
        let ext = source.isEmpty ? "mp4" : MediaToolEngine.encodedVideoExtension(for: source)
        let name = FileNaming.outputName(from: url.lastPathComponent, suffix: " \(Self.factorText(factor))x", extension: ext)
        let args = Self.arguments(input: url, factor: factor, hasAudio: info.hasAudio, frameRate: info.frameRate, extension: ext)
        // 진행률은 결과 시각 기준
        let total = info.duration.map { $0 / factor }
        let report = fractionReporter(progress)
        return [try await writeOutput(nextTo: url, name: name) { output in
            try await MediaToolEngine.runFFmpeg(ffmpeg, args, output: output, duration: total, onProgress: report)
        }]
    }
}

// MARK: - 메타데이터 지우기 (영상·오디오)

/// 메타데이터 지우기 (ffmpeg, 다시 인코딩 없음) → 같은 형식 "이름 메타데이터 없음.ext".
/// - 지우는 것: 전체·스트림별 태그(제목·작가·설명·위치·만든 날짜·기기 정보·인코더 등), 챕터, 데이터 스트림(GoPro GPS·타임코드 등),
///   첨부(MKV 글꼴)와 표지 그림. "-fflags +bitexact" 로 ffmpeg 이 자기 버전("Lavf…")을 새로 적지 않게 한다.
/// - 남는 것: 영상·소리·자막 스트림 자체와 그 안의 값(인코더가 영상 비트스트림에 넣은 설정 문자열 등),
///   컨테이너가 늘 쓰는 구조 값(major_brand, handler_name 같은 이름표, 언어 코드).
@MainActor
final class MediaStripMetadataTool: MediaTool {
    init(family: MediaFamily, settings: DragWheelSettings? = nil) {
        super.init(
            id: "tool.\(family.rawValue).stripMetadata", title: "메타데이터 지우기", symbol: "eye.slash", family: family,
            builtinFormats: [], settings: settings
        )
    }

    /// ffmpeg 인자 (출력 경로 제외)
    static func arguments(input: URL) -> [String] {
        [
            "-i", input.path,
            // 영상(표지 그림 제외)·소리·자막만. 데이터·첨부 스트림은 옮기지 않는다
            "-map", "0:V?", "-map", "0:a?", "-map", "0:s?",
            "-map_metadata", "-1", "-map_chapters", "-1", "-fflags", "+bitexact",
            "-c", "copy",
        ]
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let ffmpeg = try requireFFmpeg()
        // 길이는 진행률에만 쓴다 (못 읽어도 진행)
        let total = (try? await MediaToolEngine.probe(url, ffmpeg: ffmpeg))?.duration
        try Task.checkCancellation()
        let report = fractionReporter(progress)
        return [try await writeOutput(nextTo: url, name: sameFormatName(url, suffix: " 메타데이터 없음")) { output in
            try await MediaToolEngine.runFFmpeg(ffmpeg, Self.arguments(input: url), output: output, duration: total, onProgress: report)
        }]
    }
}
