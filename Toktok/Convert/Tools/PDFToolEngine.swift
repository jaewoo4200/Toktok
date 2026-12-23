import AppKit
import CoreGraphics
import Foundation
import PDFKit
import ToktokCore

/// PDF 도구(PDFTools.swift)의 처리 (SPEC F-32). 모두 동기 함수라 메인 액터 밖(runDetached)에서 부른다.
/// 쪽 번호는 코드에서는 0부터, 사람에게 보이는 글(이름·오류)에서는 1부터 센다.
enum PDFToolEngine {
    /// 합칠 입력 하나
    struct Part: Sendable {
        enum Kind: Sendable {
            case pdf
            case image
            /// NSImage 로 벡터 그대로 그린다
            case svg
        }

        let url: URL
        let kind: Kind
    }

    /// 이미지 한 장을 쪽 하나로 만들 때 긴 변의 상한 (포인트, 1px = 1pt). ImageEngine.makePDF 와 같다.
    static let imagePageMaxLongEdge: CGFloat = 1200

    // MARK: - 합치기

    /// PDF 와 이미지를 입력 순서대로 PDF 하나로. 하나라도 못 열면(암호 등) 실패한다 (빠진 것이 있는 합본은 만들지 않는다).
    static func combine(_ parts: [Part], to output: URL, title: String, onFile: @Sendable (Int) -> Void) throws {
        let combined = PDFDocument()
        // 옮긴 쪽이 원래 문서를 가리키므로 쓰기가 끝날 때까지 문서를 살려 둔다
        var sources: [PDFDocument] = []
        for (offset, part) in parts.enumerated() {
            let document = part.kind == .pdf ? try PDFEngine.open(part.url) : try imagePageDocument(part.url, vector: part.kind == .svg)
            sources.append(document)
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index)?.copy() as? PDFPage else { continue }
                combined.insert(page, at: combined.pageCount)
            }
            onFile(offset + 1)
        }
        combined.documentAttributes = [PDFDocumentAttribute.creatorAttribute: "톡톡", PDFDocumentAttribute.titleAttribute: title]
        guard combined.pageCount > 0, combined.write(to: output) else {
            throw ActionError.failed("합친 PDF 를 쓰지 못했습니다")
        }
        withExtendedLifetime(sources) {}
    }

    /// 이미지 한 장 → 한 쪽짜리 PDF (메모리). 방향을 반영하고, 긴 변이 1200pt 를 넘으면 줄인다. SVG 는 벡터로 그린다.
    static func imagePageDocument(_ url: URL, vector: Bool) throws -> PDFDocument {
        let data = NSMutableData()
        var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else {
            throw ActionError.failed("PDF 를 만들 수 없습니다")
        }
        if vector {
            guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else {
                throw ActionError.failed("SVG 를 읽을 수 없습니다: \(url.lastPathComponent)")
            }
            let box = beginPage(context, size: image.size)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: box)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            let image = try ImageEngine.displayImage(try ImageEngine.open(url))
            let box = beginPage(context, size: CGSize(width: image.width, height: image.height))
            context.interpolationQuality = .high
            context.draw(image, in: box)
        }
        context.endPDFPage()
        context.closePDF()
        guard let document = PDFDocument(data: data as Data), document.pageCount == 1 else {
            throw ActionError.failed("이미지를 PDF 쪽으로 만들지 못했습니다: \(url.lastPathComponent)")
        }
        return document
    }

    /// 크기에 맞춘 쪽을 시작하고 그 사각형을 돌려준다
    private static func beginPage(_ context: CGContext, size: CGSize) -> CGRect {
        var fitted = size
        let long = max(size.width, size.height)
        if long > imagePageMaxLongEdge {
            let scale = imagePageMaxLongEdge / long
            fitted = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        }
        var box = CGRect(origin: .zero, size: fitted)
        let boxData = withUnsafeBytes(of: &box) { Data($0) }
        context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
        return box
    }

    // MARK: - 쪽 고르기

    /// `pages`(0부터) 를 그 순서로 담은 새 PDF. 문서 정보(제목 등)는 옮긴다.
    static func writePages(_ pages: [Int], of document: PDFDocument, to output: URL) throws {
        let result = PDFDocument()
        for index in pages {
            guard let page = document.page(at: index)?.copy() as? PDFPage else {
                throw ActionError.failed("\(index + 1)쪽을 읽지 못했습니다")
            }
            result.insert(page, at: result.pageCount)
        }
        result.documentAttributes = document.documentAttributes
        guard result.pageCount > 0, result.write(to: output) else {
            throw ActionError.failed("PDF 를 쓰지 못했습니다")
        }
    }

    /// 쪽 추출: `pages` 를 쓴 순서대로
    static func extract(_ input: URL, pages: [Int], to output: URL) throws {
        try writePages(pages, of: try PDFEngine.open(input), to: output)
    }

    /// 범위로 나누기: 묶음마다 폴더 안에 "이름 1-3쪽.pdf" … (같은 이름이 또 나오면 "이름 1-3쪽 2.pdf")
    static func split(_ input: URL, groups: [[Int]], into folder: URL, baseName: String, onProgress: @Sendable (Double) -> Void) throws {
        let document = try PDFEngine.open(input)
        for (offset, pages) in groups.enumerated() {
            try autoreleasepool {
                let url = OutputLocation.uniqueURL(in: folder, preferred: "\(baseName) \(pageLabel(pages)).pdf")
                try writePages(pages, of: document, to: url)
            }
            onProgress(Double(offset + 1) / Double(groups.count))
        }
    }

    /// 쪽 지우기: `pages` 를 뺀 나머지. 모든 쪽을 지우려 하면 실패한다.
    static func delete(_ input: URL, pages: [Int], to output: URL) throws {
        let document = try PDFEngine.open(input)
        let removed = Set(pages.filter { (0..<document.pageCount).contains($0) })
        guard removed.count < document.pageCount else { throw ActionError.failed(deleteAllMessage) }
        for index in removed.sorted(by: >) {
            document.removePage(at: index)
        }
        guard document.write(to: output) else { throw ActionError.failed("PDF 를 쓰지 못했습니다") }
    }

    /// 모든 쪽을 `degrees`(90 의 배수, 시계 방향) 만큼 돌린다. 이미 돌아가 있는 쪽은 그 위에 더한다.
    static func rotate(_ input: URL, degrees: Int, to output: URL) throws {
        let document = try PDFEngine.open(input)
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            page.rotation = ((page.rotation + degrees) % 360 + 360) % 360
        }
        guard document.write(to: output) else { throw ActionError.failed("PDF 를 쓰지 못했습니다") }
    }

    // MARK: - 범위 글

    static let deleteAllMessage = "모든 쪽을 지울 수는 없습니다"

    /// "1-3, 4-6, 7-" → 쉼표(또는 ";")로 나눈 조각마다 쪽 번호 (0부터, 쓴 순서). 빈 조각은 건너뛰고, 조각이 없으면 `.empty`.
    /// 조각 안의 공백은 PageRanges 처럼 범위를 나눈다 ("1 3" 은 1쪽과 3쪽을 담은 파일 하나).
    static func rangeGroups(_ text: String, pageCount: Int) -> Result<[[Int]], PageRangeError> {
        let parts = text
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return .failure(.empty) }
        var groups: [[Int]] = []
        for part in parts {
            switch PageRanges.parse(part, pageCount: pageCount) {
            case .success(let pages): groups.append(pages)
            case .failure(let error): return .failure(error)
            }
        }
        return .success(groups)
    }

    /// 범위 오류 → 사람이 읽는 문구
    static func message(for error: PageRangeError, pageCount: Int) -> String {
        switch error {
        case .empty: return "쪽 범위를 입력하세요"
        case .invalid(let part): return "읽을 수 없는 범위입니다: \(part)"
        case .outOfRange(let page):
            return page < 1 ? "쪽 번호는 1부터 셉니다" : "\(page)쪽은 없습니다 (전체 \(pageCount)쪽)"
        }
    }

    /// 이름에 붙일 쪽 표시: [2,3,4] → "3-5쪽", [4,0,1] → "1-2,5쪽". 너무 길면 "12개 쪽".
    static func pageLabel(_ pages: [Int]) -> String {
        let text = PageRanges.describe(pages).replacingOccurrences(of: ", ", with: ",")
        return text.count <= 40 ? "\(text)쪽" : "\(Set(pages).count)개 쪽"
    }
}
