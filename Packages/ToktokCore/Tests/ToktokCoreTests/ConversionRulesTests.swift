import Foundation
import Testing
@testable import ToktokCore

private func file(_ name: String, _ format: FileFormat? = nil, family: MediaFamily? = nil) -> FileDescriptor {
    FileDescriptor(name: name, format: format ?? FileFormat(fileExtension: FileNaming.split(name).extension), family: family)
}

private func folder(_ name: String) -> FileDescriptor {
    FileDescriptor(name: name, isDirectory: true)
}

@Suite("ConversionRules")
struct ConversionRulesTests {
    // MARK: 이미지

    @Test func imageTargetsExcludeCommonSourceFormat() {
        #expect(ConversionRules.imageTargets(for: [file("a.heic")]) == [.jpeg, .png, .webp, .tiff])
        #expect(ConversionRules.imageTargets(for: [file("a.jpg"), file("b.jpg")]) == [.png, .heic, .webp, .tiff])
        // 일부만 JPG 면 JPG 대상도 남는다 (나머지를 JPG 로 맞추는 용도)
        #expect(ConversionRules.imageTargets(for: [file("a.jpg"), file("b.png")]) == ConversionRules.imageTargets)
    }

    @Test func imageRulesRejectMixedOrEmptyInput() {
        #expect(ConversionRules.imageTargets(for: []).isEmpty)
        #expect(ConversionRules.imageTargets(for: [file("a.png"), file("b.pdf")]).isEmpty)
        #expect(ConversionRules.imageTargets(for: [file("a.png"), folder("Pics")]).isEmpty)
        #expect(!ConversionRules.canResizeImages([file("a.pdf")]))
        #expect(ConversionRules.canResizeImages([file("a.png"), file("b.heic")]))
        #expect(ConversionRules.canCompressImages([file("a.png")]))
        #expect(ConversionRules.canImagesToPDF([file("a.png"), file("b.jpg")]))
    }

    @Test func rawImageWithoutKnownFormatStillCountsAsImage() {
        // 확장자는 모르지만 UTType 이 public.image 에 적합한 파일 (RAW 등)
        let raw = file("shot.cr2", family: .image)
        #expect(ConversionRules.allImages([raw]))
        #expect(ConversionRules.imageTargets(for: [raw]) == ConversionRules.imageTargets)
    }

    // MARK: PDF

    @Test func pdfRules() {
        let one = [file("a.pdf")]
        let two = [file("a.pdf"), file("b.pdf")]
        #expect(ConversionRules.canRasterizePDF(one))
        #expect(ConversionRules.canCompressPDF(two))
        #expect(!ConversionRules.canMergePDF(one))
        #expect(ConversionRules.canMergePDF(two))
        #expect(ConversionRules.canSplitPDF(one))
        #expect(!ConversionRules.canSplitPDF(two))
        #expect(!ConversionRules.canMergePDF([file("a.pdf"), file("b.png")]))
        #expect(!ConversionRules.canRasterizePDF([]))
    }

    // MARK: 영상·음성

    @Test func videoTargetsBuiltinForQuickTimeInputs() {
        let targets = ConversionRules.videoTargets(for: [file("clip.mov")], tools: .builtinOnly)
        #expect(targets.map(\.format) == [.mp4, .gif])
        #expect(targets[0].isAvailable && !targets[0].requiresFFmpeg)
        #expect(!targets[1].isAvailable && targets[1].requiresFFmpeg)
    }

    @Test func videoTargetsNeedFFmpegForForeignContainers() {
        let without = ConversionRules.videoTargets(for: [file("a.mkv")], tools: .builtinOnly)
        #expect(without.map(\.format) == [.mp4, .mov, .gif])
        #expect(without.allSatisfy { $0.requiresFFmpeg && !$0.isAvailable })

        let with = ConversionRules.videoTargets(for: [file("a.webm"), file("b.avi")], tools: ToolAvailability(ffmpeg: true))
        #expect(with.allSatisfy { $0.isAvailable })
        // 하나라도 QuickTime 밖이면 전체가 ffmpeg 경로
        let mixed = ConversionRules.videoTargets(for: [file("a.mov"), file("b.mkv")], tools: .builtinOnly)
        #expect(mixed.first { $0.format == .mp4 }?.requiresFFmpeg == true)
    }

    @Test func videoTargetsHideIdentityConversion() {
        let mp4 = ConversionRules.videoTargets(for: [file("a.mp4")], tools: .builtinOnly)
        #expect(mp4.map(\.format) == [.mov, .gif])
        #expect(ConversionRules.videoTargets(for: [file("a.mp3")], tools: .builtinOnly).isEmpty)
        #expect(ConversionRules.videoTargets(for: [file("a.png")], tools: .builtinOnly).isEmpty)
    }

    @Test func audioTargets() {
        let fromVideo = ConversionRules.audioTargets(for: [file("a.mov")], tools: .builtinOnly)
        #expect(fromVideo.map(\.format) == [.m4a, .mp3])
        #expect(fromVideo[0].isAvailable)
        #expect(!fromVideo[1].isAvailable)

        let fromM4A = ConversionRules.audioTargets(for: [file("a.m4a")], tools: ToolAvailability(ffmpeg: true))
        #expect(fromM4A.map(\.format) == [.mp3])
        #expect(fromM4A[0].isAvailable)

        // 영상 + 음성 섞여도 음성 추출은 된다
        #expect(!ConversionRules.audioTargets(for: [file("a.mov"), file("b.wav")], tools: .builtinOnly).isEmpty)
        #expect(ConversionRules.audioTargets(for: [file("a.mov"), file("b.png")], tools: .builtinOnly).isEmpty)
        // FLAC 은 AVFoundation 이 읽는다
        #expect(ConversionRules.audioTargets(for: [file("a.flac")], tools: .builtinOnly).first?.isAvailable == true)
    }

    // MARK: 문서

    @Test func documentTargets() {
        #expect(ConversionRules.documentTargets(for: [file("a.docx")]) == [.rtf, .html, .txt])
        #expect(ConversionRules.documentTargets(for: [file("a.txt"), file("b.rtf")]) == [.docx, .rtf, .html, .txt])
        #expect(ConversionRules.documentTargets(for: [file("README.md")]) == [.html, .docx, .rtf])
        // Markdown 과 textutil 문서가 섞이면 둘 다 되는 대상만 (DOCX 는 일부만 그 형식이므로 남는다)
        #expect(ConversionRules.documentTargets(for: [file("a.md"), file("b.docx")]) == [.docx, .rtf, .html])
        #expect(ConversionRules.documentTargets(for: [file("a.md"), file("b.rtf"), file("c.rtf")]) == [.docx, .rtf, .html])
        #expect(ConversionRules.documentTargets(for: [file("a.pdf")]).isEmpty)
        #expect(ConversionRules.documentTargets(for: [file("a.txt"), file("b.png")]).isEmpty)
        #expect(ConversionRules.documentTargets(for: []).isEmpty)
    }

    // MARK: 압축

    @Test func archiveRules() {
        #expect(ConversionRules.canZip([folder("Project")]))
        #expect(ConversionRules.canZip([file("a.png"), folder("b")]))
        #expect(!ConversionRules.canZip([]))
        #expect(ConversionRules.canUnzip([file("a.zip"), file("b.zip")]))
        #expect(!ConversionRules.canUnzip([file("a.zip"), file("b.png")]))
        #expect(ConversionRules.archiveBaseName(for: [folder("Project")]) == "Project")
        #expect(ConversionRules.archiveBaseName(for: [file("a.png")]) == "a")
        #expect(ConversionRules.archiveBaseName(for: [file("a.png"), file("b.png"), folder("c")]) == "a 외 2개")
    }
}
