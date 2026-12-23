import Foundation

/// 외부 도구가 있는지. 없는 도구가 필요한 변환은 비활성화한다 (SPEC F-31: 없으면 항목 비활성화 + 설치 안내).
public struct ToolAvailability: Sendable, Hashable {
    public var ffmpeg: Bool

    public init(ffmpeg: Bool) {
        self.ffmpeg = ffmpeg
    }

    /// 내장 API 만 있는 상태
    public static let builtinOnly = ToolAvailability(ffmpeg: false)
}

/// 영상·음성 변환 대상 하나. `requiresFFmpeg` 가 참인데 ffmpeg 가 없으면 `isAvailable` 이 거짓이다 (항목은 보이되 비활성).
public struct MediaTarget: Sendable, Hashable {
    public var format: FileFormat
    public var requiresFFmpeg: Bool
    public var isAvailable: Bool

    public init(format: FileFormat, requiresFFmpeg: Bool, isAvailable: Bool) {
        self.format = format
        self.requiresFFmpeg = requiresFFmpeg
        self.isAvailable = isAvailable
    }
}

/// 변환·도구 액션의 적용 가능 판정 (SPEC F-31/F-32/F-40: 입력 파일 유형으로 판단). 값 입력 → 값 출력.
///
/// 공통 규칙:
/// - 입력이 비어 있으면 아무것도 적용되지 않는다.
/// - 여러 파일은 **모두** 같은 분류여야 한다 (이미지 셋 → JPG 변환은 되지만 이미지+PDF 섞임은 안 된다).
/// - "A → A" 는 숨긴다: 모든 입력이 이미 대상 형식이면 그 대상은 뺀다 (일부만 그 형식이면 남긴다).
public enum ConversionRules {
    // MARK: - 이미지 (ImageIO)

    /// 이미지 변환 대상 형식 (표시 순서)
    public static let imageTargets: [FileFormat] = [.jpeg, .png, .heic, .webp, .tiff]

    /// 긴 변 리사이즈 프리셋 (픽셀)
    public static let resizePresets: [Int] = [1920, 1280]

    public static func allImages(_ files: [FileDescriptor]) -> Bool {
        !files.isEmpty && files.allSatisfy { $0.family == .image }
    }

    /// 모든 파일이 이미지일 때 바꿀 수 있는 형식들. 모든 입력이 이미 그 형식이면 뺀다.
    public static func imageTargets(for files: [FileDescriptor]) -> [FileFormat] {
        guard allImages(files) else { return [] }
        return imageTargets.filter { target in !files.allSatisfy { $0.format == target } }
    }

    public static func canResizeImages(_ files: [FileDescriptor]) -> Bool { allImages(files) }

    /// JPEG 품질 압축: 결과는 항상 JPG. 모든 이미지에 적용된다 (PNG 도 JPG 로 압축해 준다).
    public static func canCompressImages(_ files: [FileDescriptor]) -> Bool { allImages(files) }

    /// 이미지들을 PDF 한 장(여러 장이면 여러 쪽)으로
    public static func canImagesToPDF(_ files: [FileDescriptor]) -> Bool { allImages(files) }

    // MARK: - PDF (PDFKit)

    public static func allPDF(_ files: [FileDescriptor]) -> Bool {
        !files.isEmpty && files.allSatisfy { $0.family == .pdf }
    }

    /// 쪽을 이미지로 (PNG/JPG)
    public static func canRasterizePDF(_ files: [FileDescriptor]) -> Bool { allPDF(files) }

    /// 합치기: PDF 두 개 이상
    public static func canMergePDF(_ files: [FileDescriptor]) -> Bool { allPDF(files) && files.count >= 2 }

    /// 나누기: PDF 하나 (쪽 수가 2 이상인지는 파일을 열어야 알므로 어댑터가 추가로 확인한다)
    public static func canSplitPDF(_ files: [FileDescriptor]) -> Bool { allPDF(files) && files.count == 1 }

    /// 압축 (이미지 재인코딩)
    public static func canCompressPDF(_ files: [FileDescriptor]) -> Bool { allPDF(files) }

    // MARK: - 영상·음성 (AVFoundation, 범위 밖은 ffmpeg)

    /// AVFoundation 이 읽는 컨테이너·코덱 (QuickTime 계열). 이 밖의 형식은 ffmpeg 로만 처리한다.
    public static let quickTimeReadable: Set<FileFormat> = [.mov, .mp4, .m4v, .mp3, .m4a, .wav, .aiff, .aac, .flac]

    public static func allVideo(_ files: [FileDescriptor]) -> Bool {
        !files.isEmpty && files.allSatisfy { $0.family == .video }
    }

    public static func allAudio(_ files: [FileDescriptor]) -> Bool {
        !files.isEmpty && files.allSatisfy { $0.family == .audio }
    }

    /// 영상 또는 음성 (섞여도 된다: 음성 추출은 둘 다에 적용)
    public static func allMedia(_ files: [FileDescriptor]) -> Bool {
        !files.isEmpty && files.allSatisfy { $0.family == .video || $0.family == .audio }
    }

    /// 입력 중 하나라도 AVFoundation 이 못 읽으면 ffmpeg 가 필요하다
    public static func needsFFmpegToRead(_ files: [FileDescriptor]) -> Bool {
        files.contains { file in
            guard let format = file.format else { return true }
            return !quickTimeReadable.contains(format)
        }
    }

    /// 영상 변환 대상. MP4 는 내장(입력을 AVFoundation 이 읽을 때), GIF 와 그 밖의 입력(MKV/WebM/AVI)은 ffmpeg 가 있을 때만.
    public static func videoTargets(for files: [FileDescriptor], tools: ToolAvailability) -> [MediaTarget] {
        guard allVideo(files) else { return [] }
        let needsFFmpeg = needsFFmpegToRead(files)
        var targets: [MediaTarget] = []
        if !files.allSatisfy({ $0.format == .mp4 }) {
            targets.append(MediaTarget(format: .mp4, requiresFFmpeg: needsFFmpeg, isAvailable: !needsFFmpeg || tools.ffmpeg))
        }
        if !files.allSatisfy({ $0.format == .mov }) {
            targets.append(MediaTarget(format: .mov, requiresFFmpeg: needsFFmpeg, isAvailable: !needsFFmpeg || tools.ffmpeg))
        }
        targets.append(MediaTarget(format: .gif, requiresFFmpeg: true, isAvailable: tools.ffmpeg))
        return targets
    }

    /// 음성 추출/변환 대상. M4A(AAC) 는 내장, MP3 는 ffmpeg (AVFoundation 은 MP3 인코딩을 못 한다).
    public static func audioTargets(for files: [FileDescriptor], tools: ToolAvailability) -> [MediaTarget] {
        guard allMedia(files) else { return [] }
        let needsFFmpeg = needsFFmpegToRead(files)
        var targets: [MediaTarget] = []
        if !files.allSatisfy({ $0.format == .m4a }) {
            targets.append(MediaTarget(format: .m4a, requiresFFmpeg: needsFFmpeg, isAvailable: !needsFFmpeg || tools.ffmpeg))
        }
        if !files.allSatisfy({ $0.format == .mp3 }) {
            targets.append(MediaTarget(format: .mp3, requiresFFmpeg: true, isAvailable: tools.ffmpeg))
        }
        return targets
    }

    // MARK: - 문서 (textutil, Markdown 은 자체 렌더러)

    /// textutil 이 읽고 쓰는 형식
    public static let textutilFormats: Set<FileFormat> = [.txt, .rtf, .rtfd, .html, .doc, .docx, .odt, .webarchive]

    /// textutil 로 **쓰는** 대상 (표시 순서)
    public static let documentTargets: [FileFormat] = [.docx, .rtf, .html, .txt]

    /// Markdown → (자체 렌더러로 HTML) → textutil 로 더 바꿀 수 있는 대상
    public static let markdownTargets: [FileFormat] = [.html, .docx, .rtf]

    public static func allDocuments(_ files: [FileDescriptor]) -> Bool {
        !files.isEmpty && files.allSatisfy { file in
            guard let format = file.format else { return false }
            return textutilFormats.contains(format) || format == .markdown
        }
    }

    /// 문서 변환 대상. 모두 textutil 형식이면 `documentTargets`, 모두 Markdown 이면 `markdownTargets`, 섞이면 교집합. 모든 입력이 이미 그 형식이면 뺀다.
    public static func documentTargets(for files: [FileDescriptor]) -> [FileFormat] {
        guard allDocuments(files) else { return [] }
        let hasMarkdown = files.contains { $0.format == .markdown }
        let hasTextutil = files.contains { $0.format.map(textutilFormats.contains) ?? false }
        let candidates: [FileFormat]
        switch (hasMarkdown, hasTextutil) {
        case (true, false): candidates = markdownTargets
        case (false, true): candidates = documentTargets
        default: candidates = documentTargets.filter(markdownTargets.contains)
        }
        return candidates.filter { target in !files.allSatisfy { $0.format == target } }
    }

    // MARK: - 압축 (ditto)

    /// 무엇이든 ZIP 으로 (여러 개면 하나의 ZIP)
    public static func canZip(_ files: [FileDescriptor]) -> Bool { !files.isEmpty }

    /// ZIP 풀기: 모두 ZIP
    public static func canUnzip(_ files: [FileDescriptor]) -> Bool {
        !files.isEmpty && files.allSatisfy { $0.format == .zip }
    }

    /// 여러 파일을 하나의 ZIP 으로 묶을 때의 이름: 하나면 그 이름, 여러 개면 첫 이름 + " 외 N개"
    public static func archiveBaseName(for files: [FileDescriptor]) -> String {
        guard let first = files.first else { return "Archive" }
        let base = first.isDirectory ? first.name : first.baseName
        return files.count == 1 ? base : "\(base) 외 \(files.count - 1)개"
    }
}
