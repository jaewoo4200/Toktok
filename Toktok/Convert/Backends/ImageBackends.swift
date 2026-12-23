import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ToktokCore
import UniformTypeIdentifiers

/// 이미지 백엔드 공용: 형식 → UTType, SVG 래스터화(NSImage), 바로 세운 PNG 만들기.
enum ImageRaster {
    /// 이미지 형식의 UTType (ImageIO 식별자)
    static func utType(for format: FileFormat) -> UTType? {
        switch format {
        case .avif: return UTType("public.avif")
        case .svg: return .svg
        default: return ImageEngine.utType(for: format)
        }
    }

    /// 이 Mac 의 ImageIO 가 그 형식을 쓸 수 있는지
    static func canWrite(_ format: FileFormat) -> Bool {
        guard let type = utType(for: format) else { return false }
        return ImageEngine.canWrite(type)
    }

    /// SVG 를 비트맵으로 (NSImage 가 그린다). 긴 변이 최소 1024px, 원래 크기의 2배, 최대 8192px. 투명 배경 유지.
    static func rasterizeSVG(_ url: URL) throws -> CGImage {
        guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else {
            throw ActionError.failed("SVG 를 읽을 수 없습니다: \(url.lastPathComponent)")
        }
        let size = image.size
        let long = max(size.width, size.height)
        let targetLong = min(max(long * 2, 1024), 8192)
        let scale = targetLong / long
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw ActionError.failed("SVG 를 그릴 수 없습니다") }
        context.interpolationQuality = .high
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let raster = context.makeImage() else { throw ActionError.failed("SVG 를 그릴 수 없습니다") }
        return raster
    }

    /// 비트맵 하나를 파일로 (손실 형식은 품질, 알파를 못 담는 형식은 흰 바탕)
    static func write(_ image: CGImage, to url: URL, type: UTType, quality: Double) throws {
        var image = image
        if ImageEngine.lacksAlpha(type), image.alphaInfo != .none, image.alphaInfo != .noneSkipLast, image.alphaInfo != .noneSkipFirst {
            image = try ImageEngine.flattenedOnWhite(image)
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ActionError.failed("\(type.localizedDescription ?? type.identifier) 형식으로 쓸 수 없습니다")
        }
        var properties: [CFString: Any] = [:]
        if ImageEngine.isLossy(type) { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ActionError.failed("이미지를 저장하지 못했습니다") }
    }

    /// 어떤 입력이든 방향을 바로 세운 PNG 로 (cwebp·ImageMagick 에 넘길 중간 파일)
    static func writeUprightPNG(_ input: URL, format: FileFormat, to output: URL) throws {
        if format == .svg {
            try write(try rasterizeSVG(input), to: output, type: .png, quality: 1)
        } else {
            try ImageEngine.convert(input, to: output, type: .png, quality: 1)
        }
    }

    /// 이미지 하나 → PDF 한 쪽. SVG 는 벡터 그대로 그린다 (1pt = SVG 의 1 단위).
    static func makePDF(_ input: URL, format: FileFormat, to output: URL, title: String) throws {
        guard format == .svg else {
            _ = try ImageEngine.makePDF(from: [input], to: output, title: title, onPage: { _ in })
            return
        }
        guard let image = NSImage(contentsOf: input), image.size.width > 0, image.size.height > 0 else {
            throw ActionError.failed("SVG 를 읽을 수 없습니다: \(input.lastPathComponent)")
        }
        var box = CGRect(origin: .zero, size: image.size)
        let info: [CFString: Any] = [kCGPDFContextCreator: "톡톡", kCGPDFContextTitle: title]
        guard let context = CGContext(output as CFURL, mediaBox: &box, info as CFDictionary) else {
            throw ActionError.failed("PDF 를 만들 수 없습니다")
        }
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
    }
}

/// ImageIO 백엔드 (내장): JPG/PNG/HEIC/TIFF/BMP/GIF/AVIF 읽기·쓰기, WebP·RAW 읽기, SVG 는 NSImage 로 래스터화, 이미지 → PDF.
@MainActor
final class ImageIOBackend: ConverterBackend {
    let kind = ConverterKind.imageIO

    /// 이 Mac 의 ImageIO 가 쓰지 못하는 형식은 뺀다 (AVIF 쓰기는 macOS 버전에 따라 다르다)
    var edges: [ConversionEdge] {
        ConversionCatalog.edges(for: kind).filter { $0.to == .pdf || ImageRaster.canWrite($0.to) }
    }

    func status() -> ConverterStatus { .builtin("macOS ImageIO") }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        let input = request.input
        let output = request.output
        let format = request.inputFormat
        let quality = request.quality
        let title = request.baseName
        if request.target == .pdf {
            try await runDetached { try ImageRaster.makePDF(input, format: format, to: output, title: title) }
            return [output]
        }
        guard let type = ImageRaster.utType(for: request.target), ImageEngine.canWrite(type) else {
            throw ActionError.failed("이 Mac 에서 \(request.target.displayName) 저장을 지원하지 않습니다")
        }
        try await runDetached {
            if format == .svg {
                try ImageRaster.write(try ImageRaster.rasterizeSVG(input), to: output, type: type, quality: quality)
            } else {
                try ImageEngine.convert(input, to: output, type: type, quality: quality)
            }
        }
        request.progress(1)
        return [output]
    }
}

/// WebP 인코더 cwebp (brew install webp). ImageIO 가 WebP 를 쓰지 못해서 쓴다.
@MainActor
final class CWebPBackend: ConverterBackend {
    let kind = ConverterKind.cwebp
    private let settings: DragWheelSettings

    init(settings: DragWheelSettings) {
        self.settings = settings
    }

    /// 사용자 지정 경로 → ffmpeg 옆 → Homebrew 기본 위치
    var executable: URL? {
        let override = settings.toolPath(for: kind)
        if override.isEmpty, let nextToFFmpeg = ExternalTools.cwebp(ffmpegPath: settings.ffmpegURL?.path ?? "") { return nextToFFmpeg }
        return ToolLocator.executable(named: ["cwebp"], override: override)
    }

    func status() -> ConverterStatus {
        ToolLocator.status(for: executable, override: settings.toolPath(for: kind))
    }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        guard let cwebp = executable else { throw ActionError.failed(ConverterRegistry.missingMessage([kind])) }
        let work = try BackendSupport.makeWorkDirectory("webp")
        defer { try? FileManager.default.removeItem(at: work) }
        let png = work.appending(path: "upright.png")
        let input = request.input
        let format = request.inputFormat
        try await runDetached { try ImageRaster.writeUprightPNG(input, format: format, to: png) }
        request.progress(0.4)
        let percent = String(Int((request.quality * 100).rounded()))
        let result = try await Shell.run(cwebp, ["-quiet", "-q", percent, "-metadata", "icc", png.path, "-o", request.output.path])
        try Shell.check(result, tool: "cwebp")
        request.progress(1)
        return try BackendSupport.requireOutput(request.output, tool: "cwebp")
    }
}

/// ImageMagick (brew install imagemagick). WebP·AVIF 등 ImageIO 로 안 되는 저장의 대체. 입력은 ImageIO 로 바로 세운 PNG 로 넘긴다.
@MainActor
final class ImageMagickBackend: ConverterBackend {
    let kind = ConverterKind.imageMagick
    private let settings: DragWheelSettings

    init(settings: DragWheelSettings) {
        self.settings = settings
    }

    var executable: URL? {
        ToolLocator.executable(named: ["magick"], override: settings.toolPath(for: kind))
    }

    func status() -> ConverterStatus {
        ToolLocator.status(for: executable, override: settings.toolPath(for: kind))
    }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        guard let magick = executable else { throw ActionError.failed(ConverterRegistry.missingMessage([kind])) }
        let work = try BackendSupport.makeWorkDirectory("magick")
        defer { try? FileManager.default.removeItem(at: work) }
        let png = work.appending(path: "upright.png")
        let input = request.input
        let format = request.inputFormat
        try await runDetached { try ImageRaster.writeUprightPNG(input, format: format, to: png) }
        request.progress(0.4)
        let percent = String(Int((request.quality * 100).rounded()))
        var args = [png.path]
        if request.target == .jpeg || request.target == .bmp { args += ["-background", "white", "-alpha", "remove", "-alpha", "off"] }
        // magick 은 출력 경로(폴더 부분 포함)의 %d·%o·%x·%% 를 장면 번호 서식으로 바꾸고 "형식:" 접두를 읽는다.
        // 원본 이름이 그대로 들어가는 request.output 대신 작업 폴더의 고정 이름에 형식을 밝혀 쓰고 옮긴다.
        let staged = work.appending(path: "out.\(request.target.preferredExtension)")
        args += ["-quality", percent, "\(Self.magickFormat(for: request.target)):\(staged.path)"]
        let result = try await Shell.run(magick, args)
        try Shell.check(result, tool: "ImageMagick")
        _ = try BackendSupport.requireOutput(staged, tool: "ImageMagick")
        try FileManager.default.moveItem(at: staged, to: request.output)
        request.progress(1)
        return try BackendSupport.requireOutput(request.output, tool: "ImageMagick")
    }

    /// magick 의 출력 형식 이름 ("WEBP:경로")
    nonisolated static func magickFormat(for target: FileFormat) -> String {
        switch target {
        case .jpeg: return "JPEG"
        case .tiff: return "TIFF"
        default: return target.preferredExtension.uppercased()
        }
    }
}
