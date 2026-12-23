import CoreGraphics
import Foundation
import ImageIO
import ToktokCore
import UniformTypeIdentifiers

/// ImageIO 로 하는 이미지 처리 (SPEC F-31, F-32). 모두 동기 함수라 메인 액터 밖(runDetached)에서 부른다.
///
/// 방향(EXIF Orientation) 처리: 방향이 1 이 아닌 사진은 픽셀을 바로 세워 쓰고 방향 태그를 1 로 둔다.
/// 방향이 1 이면 원본에서 바로 옮겨(CGImageDestinationAddImageFromSource) 메타데이터와 색 정보를 최대한 보존한다.
enum ImageEngine {
    /// 이 Mac 의 ImageIO 가 쓸 수 있는 형식. WebP 는 읽기만 된다 (cwebp 로 따로 쓴다).
    static let writableTypeIdentifiers: Set<String> = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])

    static func canWrite(_ type: UTType) -> Bool {
        writableTypeIdentifiers.contains(type.identifier)
    }

    /// 형식 → UTType (이미지 형식만)
    static func utType(for format: FileFormat) -> UTType? {
        switch format {
        case .jpeg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .webp: return .webP
        case .tiff: return .tiff
        case .gif: return .gif
        case .bmp: return .bmp
        default: return nil
        }
    }

    /// 손실 압축 품질(kCGImageDestinationLossyCompressionQuality)을 받는 형식
    static func isLossy(_ type: UTType) -> Bool {
        ["public.jpeg", "public.heic", "public.heif", "public.heics", "public.avif", "org.webmproject.webp", "public.jpeg-2000"]
            .contains(type.identifier)
    }

    /// 알파를 담지 못하는 형식 (투명한 곳은 흰 바탕으로 채운다)
    static func lacksAlpha(_ type: UTType) -> Bool {
        type == .jpeg
    }

    /// 열어 둔 원본 이미지와 그 속성
    struct Source {
        let source: CGImageSource
        let index: Int
        let properties: [CFString: Any]
        let pixelWidth: Int
        let pixelHeight: Int
        /// EXIF 방향 1…8
        let orientation: Int
        let hasAlpha: Bool
        let typeIdentifier: String?

        /// 방향을 반영한(화면에 보이는) 크기
        var displaySize: (width: Int, height: Int) {
            orientation >= 5 ? (pixelHeight, pixelWidth) : (pixelWidth, pixelHeight)
        }
    }

    static func open(_ url: URL) throws -> Source {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else {
            throw ActionError.failed("이미지를 읽을 수 없습니다: \(url.lastPathComponent)")
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return Source(
            source: source,
            index: index,
            properties: properties,
            pixelWidth: (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
            pixelHeight: (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0,
            orientation: (1...8).contains(orientation) ? orientation : 1,
            hasAlpha: (properties[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue ?? false,
            typeIdentifier: CGImageSourceGetType(source) as String?
        )
    }

    /// 방향을 반영해 바로 세운 이미지. `maxPixelSize` 를 주면 긴 변이 그 크기가 되게 줄인다 (늘리지는 않는다).
    static func uprightImage(_ s: Source, maxPixelSize: Int? = nil) throws -> CGImage {
        let longEdge = maxPixelSize ?? max(s.pixelWidth, s.pixelHeight)
        if longEdge <= 0 {
            // 크기 정보가 없는 드문 경우: 그대로 디코딩
            guard let image = CGImageSourceCreateImageAtIndex(s.source, s.index, nil) else { throw decodeError }
            return image
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(s.source, s.index, options as CFDictionary) else { throw decodeError }
        return image
    }

    /// 방향이 1 이면 원본 그대로 디코딩한 이미지(JPEG 은 PDF 에 그대로 실릴 수 있다), 아니면 바로 세운 이미지
    static func displayImage(_ s: Source) throws -> CGImage {
        if s.orientation == 1, let image = CGImageSourceCreateImageAtIndex(s.source, s.index, nil) {
            return image
        }
        return try uprightImage(s)
    }

    /// 투명한 곳을 흰색으로 채운 불투명 이미지
    static func flattenedOnWhite(_ image: CGImage) throws -> CGImage {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw decodeError }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        guard let flattened = context.makeImage() else { throw decodeError }
        return flattened
    }

    /// 픽셀을 바로 세워 새로 쓸 때의 속성: 원본 메타데이터를 옮기되 방향은 1, 크기 값은 새 이미지 기준으로 둔다.
    static func uprightProperties(from properties: [CFString: Any], quality: Double?) -> CFDictionary {
        var out = properties
        out.removeValue(forKey: kCGImagePropertyPixelWidth)
        out.removeValue(forKey: kCGImagePropertyPixelHeight)
        out.removeValue(forKey: kCGImagePropertyHasAlpha)
        out[kCGImagePropertyOrientation] = 1
        if var tiff = out[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            out[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = out[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            out[kCGImagePropertyExifDictionary] = exif
        }
        if let quality { out[kCGImageDestinationLossyCompressionQuality] = quality }
        return out as CFDictionary
    }

    /// 다른 형식으로 저장 (원본 크기 그대로). 손실 형식은 `quality` 로.
    static func convert(_ input: URL, to output: URL, type: UTType, quality: Double) throws {
        let s = try open(input)
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else {
            throw ActionError.failed("\(type.localizedDescription ?? type.identifier) 형식으로 쓸 수 없습니다")
        }
        let lossyQuality = isLossy(type) ? quality : nil
        let flatten = s.hasAlpha && lacksAlpha(type)
        if s.orientation == 1 && !flatten {
            var options: [CFString: Any] = [:]
            if let lossyQuality { options[kCGImageDestinationLossyCompressionQuality] = lossyQuality }
            CGImageDestinationAddImageFromSource(destination, s.source, s.index, options as CFDictionary)
        } else {
            var image = try uprightImage(s)
            if flatten { image = try flattenedOnWhite(image) }
            CGImageDestinationAddImage(destination, image, uprightProperties(from: s.properties, quality: lossyQuality))
        }
        guard CGImageDestinationFinalize(destination) else {
            throw ActionError.failed("이미지를 저장하지 못했습니다: \(input.lastPathComponent)")
        }
    }

    /// 크기 줄이기의 출력 형식: 원본 형식을 ImageIO 가 쓸 수 있으면 그대로(확장자도 그대로), 아니면 알파가 있으면 PNG, 없으면 JPG.
    /// 긴 변이 이미 `longEdge` 이하면 "이미 …px 이하" 로 실패한다 (늘리지 않는다).
    static func resizePlan(for input: URL, longEdge: Int) throws -> (type: UTType, fileExtension: String) {
        let s = try open(input)
        guard max(s.pixelWidth, s.pixelHeight) > longEdge else {
            throw ActionError.failed("이미 \(longEdge)px 이하")
        }
        if let identifier = s.typeIdentifier, let type = UTType(identifier), canWrite(type) {
            let ext = input.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "png") : input.pathExtension
            return (type, ext)
        }
        return s.hasAlpha ? (.png, "png") : (.jpeg, "jpg")
    }

    /// 긴 변을 `longEdge` 로 줄여 저장 (방향 반영)
    static func resize(_ input: URL, to output: URL, type: UTType, longEdge: Int, quality: Double) throws {
        let s = try open(input)
        guard max(s.pixelWidth, s.pixelHeight) > longEdge else {
            throw ActionError.failed("이미 \(longEdge)px 이하")
        }
        var image = try uprightImage(s, maxPixelSize: longEdge)
        if s.hasAlpha && lacksAlpha(type) { image = try flattenedOnWhite(image) }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else {
            throw ActionError.failed("\(type.localizedDescription ?? type.identifier) 형식으로 쓸 수 없습니다")
        }
        CGImageDestinationAddImage(destination, image, uprightProperties(from: s.properties, quality: isLossy(type) ? quality : nil))
        guard CGImageDestinationFinalize(destination) else {
            throw ActionError.failed("이미지를 저장하지 못했습니다: \(input.lastPathComponent)")
        }
    }

    /// WebP 저장: ImageIO 로 바로 세운 PNG 를 임시로 만든 뒤 cwebp 로 인코딩한다.
    static func encodeWebP(_ input: URL, to output: URL, cwebp: URL, quality: Double) async throws {
        let workDirectory = FileManager.default.temporaryDirectory
            .appending(path: "toktok-webp-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }
        let png = workDirectory.appending(path: "upright.png")
        try await runDetached { try convert(input, to: png, type: .png, quality: 1) }
        let percent = String(Int((quality * 100).rounded()))
        let result = try await Shell.run(cwebp, ["-quiet", "-q", percent, "-metadata", "icc", png.path, "-o", output.path])
        try Shell.check(result, tool: "cwebp")
    }

    /// 이미지들을 PDF 하나로: 한 장에 한 쪽, 72dpi 기준(1px = 1pt)으로 쪽 크기를 정하되 긴 변이 `maxLongEdge` 를 넘으면 줄인다.
    /// 읽지 못한 이미지는 건너뛰고 실패 목록으로 돌려준다. 한 쪽도 못 만들면 던진다.
    static func makePDF(
        from inputs: [URL],
        to output: URL,
        title: String,
        maxLongEdge: CGFloat = 1200,
        onPage: @Sendable (Int) -> Void
    ) throws -> [(url: URL, error: Error)] {
        var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let info: [CFString: Any] = [kCGPDFContextCreator: "톡톡", kCGPDFContextTitle: title]
        guard let context = CGContext(output as CFURL, mediaBox: &defaultBox, info as CFDictionary) else {
            throw ActionError.failed("PDF 를 만들 수 없습니다")
        }
        var failures: [(url: URL, error: Error)] = []
        var pages = 0
        for (index, input) in inputs.enumerated() {
            do {
                let image = try displayImage(try open(input))
                var size = CGSize(width: image.width, height: image.height)
                let long = max(size.width, size.height)
                if long > maxLongEdge {
                    let scale = maxLongEdge / long
                    size = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
                }
                var box = CGRect(origin: .zero, size: size)
                let boxData = withUnsafeBytes(of: &box) { Data($0) }
                context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
                context.interpolationQuality = .high
                context.draw(image, in: box)
                context.endPDFPage()
                pages += 1
            } catch {
                failures.append((input, error))
            }
            onPage(index + 1)
        }
        context.closePDF()
        guard pages > 0 else {
            throw failures.first?.error ?? ActionError.failed("PDF 에 넣을 이미지가 없습니다")
        }
        return failures
    }

    private static var decodeError: ActionError { .failed("이미지를 디코딩할 수 없습니다") }
}
