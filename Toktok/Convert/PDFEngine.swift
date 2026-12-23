import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Quartz
import ToktokCore
import UniformTypeIdentifiers

/// PDFKit·Quartz 로 하는 PDF 처리 (SPEC F-31, F-32). 모두 동기 함수라 메인 액터 밖(runDetached)에서 부른다.
/// 쪽 크기는 보이는 영역(cropBox, 대개 mediaBox 와 같다)과 쪽 회전을 반영한다.
enum PDFEngine {
    /// PDF 압축(필터가 없을 때)·PDF → PPTX 가 쪽을 그림으로 그리는 배율 (2배 = 144dpi). PDF → JPG/PNG 는 설정의 해상도(`dpi:`)를 쓴다.
    static let rasterScale: CGFloat = 2
    /// PDF 의 1포인트 = 1/72인치
    static let pointsPerInch: CGFloat = 72

    /// DPI → 그리기 배율 (300 → 약 4.17)
    static func scale(forDPI dpi: Int) -> CGFloat {
        CGFloat(max(dpi, 1)) / pointsPerInch
    }

    static func open(_ url: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else {
            throw ActionError.failed("PDF 를 열 수 없습니다: \(url.lastPathComponent)")
        }
        if document.isLocked {
            throw ActionError.failed("암호가 걸린 PDF 입니다: \(url.lastPathComponent)")
        }
        return document
    }

    /// 쪽 수 (열 수 없으면 0). 적용 판정용으로 가볍게 CoreGraphics 로 연다.
    static func pageCount(of url: URL) -> Int {
        CGPDFDocument(url as CFURL)?.numberOfPages ?? 0
    }

    /// 화면에 보이는 쪽 크기 (포인트, 회전 반영)
    static func displaySize(of page: PDFPage) -> CGSize {
        let bounds = page.bounds(for: .cropBox)
        return page.rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
    }

    /// 쪽 하나를 흰 바탕 비트맵으로 (배율 `scale`. PDF 압축·PDF → PPTX 용, 144dpi 라 쪽 크기 상한을 따로 두지 않는다)
    static func render(_ page: PDFPage, scale: CGFloat = rasterScale) throws -> CGImage {
        let size = displaySize(of: page)
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        return try render(page, pixelWidth: width, pixelHeight: height)
    }

    /// 쪽 하나를 `pixelWidth`×`pixelHeight` 흰 바탕 비트맵으로
    static func render(_ page: PDFPage, pixelWidth width: Int, pixelHeight height: Int) throws -> CGImage {
        let size = displaySize(of: page)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw ActionError.failed("쪽을 그릴 수 없습니다") }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        page.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { throw ActionError.failed("쪽을 그릴 수 없습니다") }
        return image
    }

    /// 이미지 파일로 쓴다. 파일에 적는 해상도 정보는 `dpi`.
    static func writeImage(_ image: CGImage, to url: URL, type: UTType, quality: Double, dpi: Int) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ActionError.failed("이미지를 쓸 수 없습니다")
        }
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        if ImageEngine.isLossy(type) { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ActionError.failed("이미지를 쓸 수 없습니다") }
    }

    /// 이 쪽을 `dpi` 로 그릴 해상도와 픽셀 크기. 쪽이 상한(`limits`)을 넘으면 그 쪽만 해상도를 낮춘다 (PageRasterPlan).
    static func rasterPlan(for page: PDFPage, dpi: Int, limits: PageRasterLimits) throws -> PageRasterPlan {
        let size = displaySize(of: page)
        guard let plan = PageRasterPlan(pageWidth: Double(size.width), pageHeight: Double(size.height), requestedDPI: dpi, limits: limits) else {
            throw ActionError.failed("쪽이 너무 커서 그릴 수 없습니다")
        }
        return plan
    }

    /// 쪽 하나를 계획한 크기로 그려 이미지 파일로 쓴다. 파일의 해상도 정보는 실제로 쓴 DPI. 해상도를 낮췄으면 그 쪽을 돌려준다.
    private static func rasterize(
        _ page: PDFPage, pageNumber: Int, to url: URL, type: UTType, quality: Double, dpi: Int, limits: PageRasterLimits
    ) throws -> ReducedRasterPage? {
        let plan = try rasterPlan(for: page, dpi: dpi, limits: limits)
        let image = try render(page, pixelWidth: plan.pixelWidth, pixelHeight: plan.pixelHeight)
        try writeImage(image, to: url, type: type, quality: quality, dpi: plan.dpi)
        return plan.isReduced ? ReducedRasterPage(pageNumber: pageNumber, dpi: plan.dpi) : nil
    }

    /// 첫 쪽을 `dpi` 해상도의 이미지 파일 하나로. 상한 때문에 해상도를 낮췄으면 그 쪽을 돌려준다 (부르는 쪽이 `PageRasterNote` 로 알린다).
    static func rasterizeFirstPage(
        _ input: URL, to output: URL, type: UTType, quality: Double, dpi: Int, limits: PageRasterLimits = .standard
    ) throws -> [ReducedRasterPage] {
        let document = try open(input)
        guard let page = document.page(at: 0) else { throw ActionError.failed("빈 PDF 입니다") }
        try Task.checkCancellation()
        let reduced = try rasterize(page, pageNumber: 1, to: output, type: type, quality: quality, dpi: dpi, limits: limits)
        return reduced.map { [$0] } ?? []
    }

    /// 모든 쪽을 `dpi` 해상도로 폴더 안의 "이름 1.png", "이름 2.png" … 로 (쪽마다 autoreleasepool: 한 쪽 분량만 잡는다).
    /// 상한을 넘는 쪽은 그 쪽만 해상도를 낮추고, 낮춘 쪽들을 돌려준다.
    /// 쪽마다 취소를 확인한다: `runDetachedCancellable` 안에서 부르면 HUD 의 취소가 다음 쪽 앞에서 멈추게 한다 (그린 쪽은 부르는 쪽이 치운다).
    static func rasterizePages(
        _ input: URL, into folder: URL, baseName: String, fileExtension: String,
        type: UTType, quality: Double, dpi: Int, limits: PageRasterLimits = .standard, onProgress: @Sendable (Double) -> Void
    ) throws -> [ReducedRasterPage] {
        let document = try open(input)
        let count = document.pageCount
        return try (0..<count).compactMap { index in
            try Task.checkCancellation()
            let reduced = try autoreleasepool { () throws -> ReducedRasterPage? in
                guard let page = document.page(at: index) else { return nil }
                let url = folder.appending(path: "\(baseName) \(index + 1).\(fileExtension)")
                return try rasterize(page, pageNumber: index + 1, to: url, type: type, quality: quality, dpi: dpi, limits: limits)
            }
            onProgress(Double(index + 1) / Double(count))
            return reduced
        }
    }

    /// 여러 PDF 를 입력 순서대로 하나로. 하나라도 못 열면 실패 (빠진 문서가 있는 합본은 만들지 않는다).
    static func merge(_ inputs: [URL], to output: URL, onFile: @Sendable (Int) -> Void) throws {
        let merged = PDFDocument()
        for (index, input) in inputs.enumerated() {
            let document = try open(input)
            for pageIndex in 0..<document.pageCount {
                guard let page = document.page(at: pageIndex)?.copy() as? PDFPage else { continue }
                merged.insert(page, at: merged.pageCount)
            }
            onFile(index + 1)
        }
        guard merged.pageCount > 0, merged.write(to: output) else {
            throw ActionError.failed("합친 PDF 를 쓰지 못했습니다")
        }
    }

    /// 쪽마다 따로: 폴더 안의 "이름 1.pdf", "이름 2.pdf" …
    static func split(_ input: URL, into folder: URL, baseName: String, onProgress: @Sendable (Double) -> Void) throws {
        let document = try open(input)
        let count = document.pageCount
        guard count >= 2 else { throw ActionError.failed("쪽이 하나뿐인 PDF 입니다") }
        for index in 0..<count {
            guard let page = document.page(at: index)?.copy() as? PDFPage else { continue }
            let single = PDFDocument()
            single.insert(page, at: 0)
            let url = folder.appending(path: "\(baseName) \(index + 1).pdf")
            guard single.write(to: url) else { throw ActionError.failed("\(index + 1)쪽을 쓰지 못했습니다") }
            onProgress(Double(index + 1) / Double(count))
        }
    }

    /// 시스템의 "파일 크기 줄이기" Quartz 필터 (미리보기의 내보내기와 같은 것)
    static let reduceFileSizeFilter = URL(fileURLWithPath: "/System/Library/Filters/Reduce File Size.qfilter")

    /// PDF 압축: Quartz 필터를 건 PDF 컨텍스트에 쪽을 다시 그린다 (글자는 그대로, 이미지가 재압축된다).
    /// 필터 파일이 없으면 쪽마다 144dpi JPEG 로 다시 그린다 — 크기는 확실히 줄지만 글자 선택·검색이 사라진다.
    static func compress(
        _ input: URL, to output: URL, filterURL: URL?, quality: Double, onProgress: @Sendable (Double) -> Void
    ) throws {
        let document = try open(input)
        if let filterURL, FileManager.default.fileExists(atPath: filterURL.path), let filter = QuartzFilter(url: filterURL) {
            try redraw(document, to: output, title: input.deletingPathExtension().lastPathComponent, onProgress: onProgress) { context in
                _ = filter.apply(to: context)
            } draw: { page, _, context in
                page.draw(with: .cropBox, to: context)
            }
        } else {
            try redraw(document, to: output, title: input.deletingPathExtension().lastPathComponent, onProgress: onProgress) { _ in
            } draw: { page, box, context in
                let image = try jpegImage(try render(page), quality: quality)
                context.interpolationQuality = .high
                context.draw(image, in: box)
            }
        }
    }

    /// 새 PDF 컨텍스트에 쪽마다 같은 크기의 쪽을 만들고 `draw` 로 채운다
    private static func redraw(
        _ document: PDFDocument,
        to output: URL,
        title: String,
        onProgress: @Sendable (Double) -> Void,
        setUp: (CGContext) -> Void,
        draw: (PDFPage, CGRect, CGContext) throws -> Void
    ) throws {
        var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let info: [CFString: Any] = [kCGPDFContextCreator: "톡톡", kCGPDFContextTitle: title]
        guard let context = CGContext(output as CFURL, mediaBox: &defaultBox, info as CFDictionary) else {
            throw ActionError.failed("PDF 를 만들 수 없습니다")
        }
        setUp(context)
        let count = document.pageCount
        var failure: Error?
        for index in 0..<count {
            guard let page = document.page(at: index) else { continue }
            do {
                try autoreleasepool {
                    var box = CGRect(origin: .zero, size: displaySize(of: page))
                    let boxData = withUnsafeBytes(of: &box) { Data($0) }
                    context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
                    defer { context.endPDFPage() }
                    try draw(page, box, context)
                }
            } catch {
                failure = error
                break
            }
            onProgress(Double(index + 1) / Double(count))
        }
        context.closePDF()
        if let failure { throw failure }
    }

    /// 비트맵을 JPEG 로 압축한 뒤 다시 읽은 이미지 (PDF 에 JPEG 데이터 그대로 실린다)
    private static func jpegImage(_ image: CGImage, quality: Double) throws -> CGImage {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ActionError.failed("JPEG 로 압축하지 못했습니다")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let source = CGImageSourceCreateWithData(data, nil),
              let jpeg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ActionError.failed("JPEG 로 압축하지 못했습니다")
        }
        return jpeg
    }
}
