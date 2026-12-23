import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import ToktokCore
import UniformTypeIdentifiers
import Vision

/// 이미지 회전·뒤집기 (도구 "회전" 의 하위 항목)
enum ImageTurn: String, CaseIterable, Sendable {
    /// 반시계 방향 90°
    case left
    /// 시계 방향 90°
    case right
    case half = "180"
    /// 좌우 뒤집기 (거울)
    case flipHorizontal
    /// 상하 뒤집기
    case flipVertical

    var isFlip: Bool { self == .flipHorizontal || self == .flipVertical }
    /// 가로와 세로가 바뀌는지
    var swapsSides: Bool { self == .left || self == .right }
}

/// 크기 줄이기 요청: 긴 변 픽셀 수 또는 비율
enum ImageResizeRequest: Equatable, Sendable {
    case longEdge(Int)
    case percent(Int)

    /// 입력 칸의 글: "1600", "1600px", "1600 픽셀" → 긴 변 (16…100000), "50%" → 비율 (1…99). 그 밖은 nil.
    static func parse(_ text: String) -> ImageResizeRequest? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasSuffix("%") {
            trimmed.removeLast()
            guard let value = Int(trimmed.trimmingCharacters(in: .whitespaces)), (1...99).contains(value) else { return nil }
            return .percent(value)
        }
        for unit in ["px", "픽셀"] where trimmed.hasSuffix(unit) {
            trimmed.removeLast(unit.count)
        }
        guard let value = Int(trimmed.trimmingCharacters(in: .whitespaces)), (16...100_000).contains(value) else { return nil }
        return .longEdge(value)
    }

    /// 결과 이름에 붙이는 말: " 1920", " 50%"
    var suffix: String {
        switch self {
        case .longEdge(let value): return " \(value)"
        case .percent(let value): return " \(value)%"
        }
    }

    /// 긴 변이 `long` 인 이미지의 새 긴 변 (적어도 1)
    func target(forLongEdge long: Int) -> Int {
        switch self {
        case .longEdge(let value): return value
        case .percent(let value): return max(1, Int((Double(long) * Double(value) / 100).rounded()))
        }
    }

    /// 줄일 수 없을 때(이미 그보다 작다)의 문구
    var alreadySmallMessage: String {
        switch self {
        case .longEdge(let value): return "이미 \(value)px 이하"
        case .percent: return "더 줄일 수 없을 만큼 작은 이미지입니다"
        }
    }
}

/// 이미지 도구(ImageTools.swift)의 처리 (SPEC F-31, F-32). 모두 동기 함수라 메인 액터 밖(runDetached)에서 부른다.
///
/// - 픽셀을 새로 쓰는 도구는 방향(EXIF Orientation)을 먼저 반영해 바로 세운 픽셀에 작업하고 방향 태그는 1 로 쓴다.
/// - 메타데이터는 "메타데이터 지우기" 말고는 그대로 옮긴다 (크기 값과 방향만 새 이미지 기준으로).
/// - 움직이는 GIF·PNG(APNG)·HEICS 는 같은 형식으로 쓸 때 모든 프레임을 같은 방식으로 처리하고 프레임 시간·반복 횟수를 지킨다.
///   다른 형식(JPEG 압축 등)으로 쓰면 첫 프레임만 쓴다.
/// - SVG 는 ImageIO 가 읽지 못하므로 NSImage 로 원래 크기의 2배로 그려서 쓴다 (알파 있음 → 결과는 PNG).
enum ImageToolEngine {
    /// SVG 를 래스터로 그리는 배율
    static let svgScale: Double = 2

    /// 배경을 찾지 못했을 때의 문구
    static let noForegroundMessage = "배경과 구분되는 대상을 찾지 못했습니다"

    /// 열어 둔 입력
    struct Input {
        /// ImageIO 원본 (SVG 면 nil)
        let source: CGImageSource?
        /// SVG (원하는 크기로 그때그때 래스터화)
        let vector: NSImage?
        /// 처리할 프레임 번호. 움직이는 이미지는 모든 프레임, 그 밖에는 대표 이미지 하나.
        let frames: [Int]
        /// 대표 이미지의 속성
        let properties: [CFString: Any]
        /// 방향을 반영한(화면에 보이는) 크기
        let width: Int
        let height: Int
        /// EXIF 방향 1…8
        let orientation: Int
        let hasAlpha: Bool
        let typeIdentifier: String?

        var longEdge: Int { max(width, height) }
    }

    /// 프레임을 모두 처리하는 (움직일 수 있는) 형식
    private static let animatedTypes: Set<String> = [UTType.gif.identifier, UTType.png.identifier, "public.heics"]

    static func open(_ url: URL) throws -> Input {
        if FileFormat(fileExtension: url.pathExtension) == .svg { return try openSVG(url) }
        let s = try ImageEngine.open(url)
        var size = s.displaySize
        if size.width <= 0 || size.height <= 0 {
            // 크기 정보가 없는 드문 파일: 디코딩해서 잰다
            guard let image = CGImageSourceCreateImageAtIndex(s.source, s.index, nil) else { throw decodeError(url) }
            size = (image.width, image.height)
        }
        let count = CGImageSourceGetCount(s.source)
        let animated = count > 1 && animatedTypes.contains(s.typeIdentifier ?? "")
        return Input(
            source: s.source, vector: nil, frames: animated ? Array(0..<count) : [s.index],
            properties: s.properties, width: size.width, height: size.height,
            orientation: s.orientation, hasAlpha: s.hasAlpha, typeIdentifier: s.typeIdentifier
        )
    }

    private static func openSVG(_ url: URL) throws -> Input {
        guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else {
            throw ActionError.failed("SVG 를 읽을 수 없습니다: \(url.lastPathComponent)")
        }
        return Input(
            source: nil, vector: image, frames: [0], properties: [:],
            width: max(1, Int((image.size.width * svgScale).rounded())),
            height: max(1, Int((image.size.height * svgScale).rounded())),
            orientation: 1, hasAlpha: true, typeIdentifier: UTType.svg.identifier
        )
    }

    /// 바로 세운 프레임. `maxPixelSize` 를 주면 긴 변이 그 크기가 되게 줄인다 (늘리지는 않는다).
    static func frame(_ input: Input, at index: Int, maxPixelSize: Int? = nil) throws -> CGImage {
        let target = min(maxPixelSize ?? input.longEdge, input.longEdge)
        if let vector = input.vector {
            let scale = Double(target) / Double(input.longEdge)
            return try rasterize(
                vector,
                width: max(1, Int((Double(input.width) * scale).rounded())),
                height: max(1, Int((Double(input.height) * scale).rounded()))
            )
        }
        guard let source = input.source else { throw ActionError.failed("이미지를 디코딩할 수 없습니다") }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw ActionError.failed("이미지를 디코딩할 수 없습니다")
        }
        return image
    }

    /// NSImage(SVG)를 투명 바탕 비트맵으로
    static func rasterize(_ image: NSImage, width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw ActionError.failed("SVG 를 그릴 수 없습니다") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let raster = context.makeImage() else { throw ActionError.failed("SVG 를 그릴 수 없습니다") }
        return raster
    }

    /// 결과 형식: 원본 형식을 ImageIO 가 쓸 수 있으면 그대로(확장자도 원본 그대로), 아니면 알파가 있으면 PNG, 없으면 JPG.
    static func outputFormat(for input: Input, sourceURL: URL) -> (type: UTType, fileExtension: String) {
        if let identifier = input.typeIdentifier, let type = UTType(identifier), ImageEngine.canWrite(type) {
            let ext = sourceURL.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "png") : sourceURL.pathExtension
            return (type, ext)
        }
        return input.hasAlpha ? (.png, "png") : (.jpeg, "jpg")
    }

    // MARK: - 쓰기

    /// 프레임마다 `transform` 을 거쳐 `type` 으로 쓴다. 픽셀은 바로 세운 것이고 방향 태그는 1.
    /// - `quality`: 손실 형식일 때만 쓴다.
    /// - `keepMetadata`: 원본 메타데이터를 옮긴다. 거짓이면 프레임 시간과 반복 횟수만 남긴다.
    /// - `maxPixelSize`: 긴 변을 이 크기로 줄여 읽는다.
    /// - 알파가 있는데 JPEG 로 쓰면 투명한 곳을 흰색으로 채운다.
    static func write(
        _ input: Input,
        to output: URL,
        type: UTType,
        quality: Double,
        keepMetadata: Bool = true,
        maxPixelSize: Int? = nil,
        transform: (CGImage) throws -> CGImage = { $0 }
    ) throws {
        let frames = input.frames.count > 1 && input.typeIdentifier == type.identifier ? input.frames : [input.frames[0]]
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, frames.count, nil) else {
            throw ActionError.failed("\(type.localizedDescription ?? type.identifier) 형식으로 쓸 수 없습니다")
        }
        let lossyQuality = ImageEngine.isLossy(type) ? quality : nil
        if frames.count > 1, let source = input.source {
            CGImageDestinationSetProperties(destination, loopProperties(of: source))
        }
        for index in frames {
            try autoreleasepool {
                // 속성을 먼저 읽는다: ImageIO 는 그래야 PNG 의 방향(eXIf/XMP)을 썸네일에 반영한다
                let original = frameProperties(input, at: index)
                var image = try transform(try frame(input, at: index, maxPixelSize: maxPixelSize))
                if ImageEngine.lacksAlpha(type), hasAlpha(image) { image = try ImageEngine.flattenedOnWhite(image) }
                let properties = keepMetadata
                    ? ImageEngine.uprightProperties(from: original, quality: lossyQuality)
                    : timingProperties(from: original, quality: lossyQuality)
                CGImageDestinationAddImage(destination, image, properties)
            }
        }
        guard CGImageDestinationFinalize(destination) else {
            throw ActionError.failed("이미지를 저장하지 못했습니다")
        }
    }

    private static func frameProperties(_ input: Input, at index: Int) -> [CFString: Any] {
        guard let source = input.source, index != input.frames[0] else { return input.properties }
        return CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
    }

    /// 움직이는 이미지의 프레임 속성 사전들
    private static let animationContainers: [CFString] = [
        kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary, kCGImagePropertyHEICSDictionary,
    ]

    /// 프레임 시간만 남긴 속성 (메타데이터 지우기용)
    private static func timingProperties(from properties: [CFString: Any], quality: Double?) -> CFDictionary {
        let delayKeys: Set<String> = [kCGImagePropertyGIFDelayTime as String, kCGImagePropertyGIFUnclampedDelayTime as String]
        var out: [CFString: Any] = [:]
        for container in animationContainers {
            guard let values = properties[container] as? [String: Any] else { continue }
            let timing = values.filter { delayKeys.contains($0.key) }
            if !timing.isEmpty { out[container] = timing }
        }
        if let quality { out[kCGImageDestinationLossyCompressionQuality] = quality }
        return out as CFDictionary
    }

    /// 파일 전체 속성 중 반복 횟수만
    private static func loopProperties(of source: CGImageSource) -> CFDictionary {
        let file = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        var out: [CFString: Any] = [:]
        for container in animationContainers {
            guard let values = file[container] as? [String: Any],
                  let loop = values[kCGImagePropertyGIFLoopCount as String] else { continue }
            out[container] = [kCGImagePropertyGIFLoopCount as String: loop]
        }
        return out as CFDictionary
    }

    static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    // MARK: - 회전·자르기

    /// 픽셀을 90° 단위로 돌리거나 뒤집는다 (보간 없이 그대로 옮긴다)
    static func turned(_ image: CGImage, _ turn: ImageTurn) throws -> CGImage {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let size = turn.swapsSides ? (image.height, image.width) : (image.width, image.height)
        let context = try bitmapContext(width: size.0, height: size.1, like: image)
        // CG 좌표(왼쪽 아래 원점)에서 원래 픽셀 (x, y) 가 갈 곳
        let transform: CGAffineTransform
        switch turn {
        case .right: transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width)          // (y, w - x)
        case .left: transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0)          // (h - y, x)
        case .half: transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height)    // (w - x, h - y)
        case .flipHorizontal: transform = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: width, ty: 0) // (w - x, y)
        case .flipVertical: transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)  // (x, h - y)
        }
        context.interpolationQuality = .none
        context.concatenate(transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw ActionError.failed("이미지를 돌리지 못했습니다") }
        return result
    }

    /// `image` 와 같은 색 공간·깊이·알파의 빈 비트맵. 지원하지 않는 조합이면 8비트 sRGB.
    private static func bitmapContext(width: Int, height: Int, like image: CGImage) throws -> CGContext {
        let alpha = hasAlpha(image)
        let info = (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
        if let space = image.colorSpace, space.model == .rgb {
            let depth = image.bitsPerComponent > 8 ? 16 : 8
            if let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: depth, bytesPerRow: 0, space: space, bitmapInfo: info) {
                return context
            }
        }
        if let space = image.colorSpace, space.model == .monochrome, !alpha,
           let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                   bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            return context
        }
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info
        ) else { throw ActionError.failed("이미지를 그릴 수 없습니다") }
        return context
    }

    /// 바로 세운 이미지에서 가운데 맞춰 자를 사각형 (CGImage 픽셀 좌표). 이미 그 비율이면 nil.
    static func cropRect(width: Int, height: Int, ratio: AspectRatio) -> CGRect? {
        let crop = ratio.centeredCrop(width: width, height: height)
        guard crop.width != width || crop.height != height else { return nil }
        return CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height)
    }

    static func cropped(_ image: CGImage, to rect: CGRect) throws -> CGImage {
        guard let result = image.cropping(to: rect) else { throw ActionError.failed("이미지를 자르지 못했습니다") }
        return result
    }

    // MARK: - 배경 제거

    /// Vision 의 전경 마스크(모든 대상)로 배경을 투명하게 만든 PNG. 대상을 못 찾으면 `noForegroundMessage`.
    static func removeBackground(_ input: Input, to output: URL) throws {
        let image = try frame(input, at: input.frames[0])
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let mask: CVPixelBuffer
        do {
            try handler.perform([request])
            guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
                throw ActionError.failed(noForegroundMessage)
            }
            mask = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        } catch let error as ActionError {
            throw error
        } catch {
            throw ActionError.failed("배경을 지우지 못했습니다: \(error.localizedDescription)")
        }
        // 원본 픽셀과 색 공간은 그대로 두고 알파만 마스크로 (마스크는 이미지와 같은 크기의 한 채널 값)
        let original = CIImage(cgImage: image)
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = original
        blend.backgroundImage = CIImage.empty()
        blend.maskImage = CIImage(cvPixelBuffer: mask)
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let blended = blend.outputImage,
              let cutout = CIContext().createCGImage(blended, from: original.extent, format: .RGBA8, colorSpace: space),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ActionError.failed("배경을 지운 이미지를 만들지 못했습니다")
        }
        CGImageDestinationAddImage(destination, cutout, ImageEngine.uprightProperties(from: input.properties, quality: nil))
        guard CGImageDestinationFinalize(destination) else { throw ActionError.failed("이미지를 저장하지 못했습니다") }
    }

    // MARK: - 메타데이터 지우기

    /// EXIF·GPS·IPTC·XMP·제조사 정보를 지운다.
    /// - JPEG(한 장): 픽셀을 다시 압축하지 않고 그대로 복사하고 방향 태그 하나만 남긴다 (사진이 바로 보이게).
    ///   복사한 뒤에도 사적인 정보가 남아 있으면 아래 방법으로 다시 쓴다.
    /// - 그 밖: 방향을 반영해 바로 세운 픽셀을 속성 없이 다시 쓴다 (PNG·TIFF·GIF 는 픽셀 그대로, HEIC 등 손실 형식은 `quality`).
    static func stripMetadata(_ input: Input, to output: URL, type: UTType, quality: Double) throws {
        if type == .jpeg, input.typeIdentifier == UTType.jpeg.identifier, input.frames.count == 1, let source = input.source {
            if copyWithoutMetadata(source, to: output, type: type, orientation: input.orientation),
               privateMetadata(at: output).isEmpty {
                return
            }
            try? FileManager.default.removeItem(at: output)
        }
        try write(input, to: output, type: type, quality: quality, keepMetadata: false)
    }

    /// 픽셀을 그대로 복사하면서 메타데이터를 방향 하나로 바꾼다
    private static func copyWithoutMetadata(_ source: CGImageSource, to output: URL, type: UTType, orientation: Int) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else { return false }
        let metadata = CGImageMetadataCreateMutable()
        if orientation != 1 {
            _ = CGImageMetadataSetValueMatchingImageProperty(
                metadata, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, orientation as CFNumber
            )
        }
        let options: [CFString: Any] = [
            kCGImageDestinationMetadata: metadata,
            kCGImageDestinationMergeMetadata: false,
            kCGImageMetadataShouldExcludeGPS: true,
            kCGImageMetadataShouldExcludeXMP: true,
        ]
        return CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil)
    }

    /// 파일에 남은 사적인 메타데이터 ("{GPS}", "{Exif}.UserComment" …). 없으면 빈 배열.
    /// 크기·색 공간·방향·해상도·프레임 시간 같은 구조 정보는 세지 않는다 (ImageIO 가 쓸 때마다 넣는 값이다).
    static func privateMetadata(at url: URL) -> [String] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
        var found: [String] = []
        for index in 0..<CGImageSourceGetCount(source) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any] ?? [:]
            for (key, value) in properties where key.hasPrefix("{") {
                guard let allowed = structuralKeys[key] else {
                    found.append(key)
                    continue
                }
                let dictionary = value as? [String: Any] ?? [:]
                found += dictionary.keys.filter { !allowed.contains($0) }.map { "\(key).\($0)" }
            }
        }
        return found.sorted()
    }

    private static let timingKeys: Set<String> = ["DelayTime", "UnclampedDelayTime", "LoopCount", "FrameInfo", "CanvasPixelWidth", "CanvasPixelHeight"]

    private static let structuralKeys: [String: Set<String>] = [
        "{Exif}": ["ColorSpace", "PixelXDimension", "PixelYDimension"],
        "{TIFF}": ["Orientation", "Compression", "PhotometricInterpretation", "ResolutionUnit", "XResolution", "YResolution", "TileLength", "TileWidth"],
        "{JFIF}": ["DensityUnit", "JFIFVersion", "XDensity", "YDensity", "IsProgressive"],
        "{PNG}": timingKeys.union(["Chromaticities", "Gamma", "InterlaceType", "sRGBIntent", "XPixelsPerMeter", "YPixelsPerMeter"]),
        "{GIF}": timingKeys.union(["HasGlobalColorMap", "ImageColorMap"]),
        "{HEICS}": timingKeys,
    ]

    private static func decodeError(_ url: URL) -> ActionError {
        .failed("이미지를 디코딩할 수 없습니다: \(url.lastPathComponent)")
    }
}
