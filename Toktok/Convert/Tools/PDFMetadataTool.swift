import CoreGraphics
import Foundation
import PDFKit
import ToktokCore

/// PDF 메타데이터 지우기 → "이름 메타데이터 없음.pdf". 모든 입력이 PDF 일 때 보이고, 파일마다 따로 처리한다.
/// 암호가 걸린 PDF 는 "암호가 걸린 PDF 입니다" 로 그 파일만 실패한다. 원본은 건드리지 않는다 (F-31).
@MainActor
final class PDFStripMetadataTool: ConversionAction {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.pdf.stripMetadata", title: "메타데이터 지우기", symbol: "eye.slash", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        ConversionRules.allPDF(descriptors)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let name = FileNaming.outputName(from: url.lastPathComponent, suffix: " 메타데이터 없음", extension: "pdf")
        return [try await writeOutput(nextTo: url, name: name) { output in
            try await runDetached { try PDFMetadataStripper.strip(url, to: output) }
        }]
    }
}

/// PDF 메타데이터 지우기의 처리. 동기 함수라 메인 액터 밖(runDetached)에서 부른다.
///
/// PDFKit 은 문서 정보(documentAttributes)를 비워 써도 카탈로그의 XMP 메타데이터(/Metadata)를 그대로 옮긴다.
/// 그래서 빈 새 문서에 쪽을 복사해 담고, 책갈피(outline)와 쪽 안의 문서 내 링크는 새 문서의 쪽으로 다시 잇는다.
/// - 지우는 것: 문서 정보(제목·작성자·주제·키워드·만든 앱·PDF 생성기·만든/고친 날짜), XMP 메타데이터, 문서 단위 부속
///   (쪽 번호 이름, 첨부 파일, 열 때 동작·스크립트).
/// - 새로 생기는 것: macOS 가 쓸 때 늘 넣는 PDF 생성기("macOS 버전 … Quartz PDFContext")와 만든/고친 날짜(지금). 바꿀 수 없다.
/// - 남는 것: 쪽 내용(글자·그림, 그림 안의 EXIF 포함), 주석과 그 작성자 이름, 양식 칸, 쪽 회전·크기, 책갈피, 링크.
enum PDFMetadataStripper {
    /// 문서 내 링크의 대상 (원본 쪽 번호, 0부터)
    private struct LinkTarget {
        let pageIndex: Int
        let point: CGPoint
        let zoom: CGFloat
        /// 원래 /Dest 로 걸려 있었는지, GoTo 동작으로 걸려 있었는지 (둘 다일 수 있다)
        let usesDestination: Bool
        let usesAction: Bool
    }

    static func strip(_ input: URL, to output: URL) throws {
        let source = try PDFEngine.open(input)
        let result = PDFDocument()
        // 링크 대상은 쪽을 새 문서에 넣기 전에 읽어 둔다 (넣고 나면 원본 쪽을 가리키던 대상이 풀린다)
        var pages: [(page: PDFPage, links: [LinkTarget?])] = []
        for index in 0..<source.pageCount {
            guard let page = source.page(at: index)?.copy() as? PDFPage else {
                throw ActionError.failed("\(index + 1)쪽을 읽지 못했습니다")
            }
            pages.append((page, page.annotations.map { linkTarget($0, in: source) }))
        }
        for entry in pages {
            result.insert(entry.page, at: result.pageCount)
        }
        for entry in pages {
            for (annotation, link) in zip(entry.page.annotations, entry.links) {
                guard let link, let destination = destination(for: link, in: result) else { continue }
                if link.usesDestination { annotation.destination = destination }
                if link.usesAction { annotation.action = PDFActionGoTo(destination: destination) }
            }
        }
        if let outline = source.outlineRoot {
            result.outlineRoot = copyOutline(outline, from: source, to: result)
        }
        guard result.pageCount > 0, result.write(to: output) else { throw ActionError.failed("PDF 를 쓰지 못했습니다") }
        // 복사한 쪽이 원본 문서를 가리키므로 쓰기가 끝날 때까지 원본을 살려 둔다
        withExtendedLifetime(source) {}
    }

    /// 주석이 같은 문서의 쪽으로 가는 링크면 그 대상 (외부 URL·다른 파일 링크는 nil: 그대로 둔다)
    private static func linkTarget(_ annotation: PDFAnnotation, in source: PDFDocument) -> LinkTarget? {
        let goTo = annotation.action as? PDFActionGoTo
        guard let destination = annotation.destination ?? goTo?.destination,
              let index = pageIndex(of: destination, in: source) else { return nil }
        return LinkTarget(
            pageIndex: index, point: destination.point, zoom: destination.zoom,
            usesDestination: annotation.destination != nil, usesAction: goTo != nil
        )
    }

    /// 대상 쪽의 원본 쪽 번호 (0부터). 원본 문서의 쪽이 아니면 PDF 안의 쪽 번호로 찾는다.
    private static func pageIndex(of destination: PDFDestination, in source: PDFDocument) -> Int? {
        guard let page = destination.page else { return nil }
        var index = source.index(for: page)
        if index == NSNotFound || index < 0, let number = page.pageRef?.pageNumber { index = number - 1 }
        return (0..<source.pageCount).contains(index) ? index : nil
    }

    private static func destination(for link: LinkTarget, in result: PDFDocument) -> PDFDestination? {
        guard let page = result.page(at: link.pageIndex) else { return nil }
        let destination = PDFDestination(page: page, at: link.point)
        destination.zoom = link.zoom
        return destination
    }

    /// 원본 대상 → 새 문서의 같은 쪽 대상
    private static func moved(_ destination: PDFDestination, from source: PDFDocument, to result: PDFDocument) -> PDFDestination? {
        guard let index = pageIndex(of: destination, in: source), let page = result.page(at: index) else { return nil }
        let copy = PDFDestination(page: page, at: destination.point)
        copy.zoom = destination.zoom
        return copy
    }

    /// 책갈피를 새 문서의 쪽을 가리키게 복사한다 (하위 항목까지)
    private static func copyOutline(_ item: PDFOutline, from source: PDFDocument, to result: PDFDocument) -> PDFOutline {
        let copy = PDFOutline()
        copy.label = item.label
        if let goTo = item.action as? PDFActionGoTo {
            if let destination = moved(goTo.destination, from: source, to: result) { copy.action = PDFActionGoTo(destination: destination) }
        } else {
            if let destination = item.destination.flatMap({ moved($0, from: source, to: result) }) { copy.destination = destination }
            if let action = item.action { copy.action = action }
        }
        for index in 0..<item.numberOfChildren {
            guard let child = item.child(at: index) else { continue }
            copy.insertChild(copyOutline(child, from: source, to: result), at: copy.numberOfChildren)
        }
        copy.isOpen = item.isOpen
        return copy
    }
}
