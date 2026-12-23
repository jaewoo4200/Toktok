import Foundation
import ToktokCore

/// PDF 압축 (F-32): 시스템 "파일 크기 줄이기" Quartz 필터로 다시 그린다. 결과가 원본보다 크더라도 그대로 돌려준다.
@MainActor
final class PDFCompressAction: ConversionAction {
    /// 쓸 Quartz 필터 (테스트에서 없는 경로를 주면 비트맵 재인코딩 경로를 탄다)
    private let filterURL: URL?

    init(settings: DragWheelSettings? = nil, filterURL: URL? = PDFEngine.reduceFileSizeFilter) {
        self.filterURL = filterURL
        super.init(id: "tool.pdf.compress", title: "PDF 압축", symbol: "arrow.down.doc", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        ConversionRules.canCompressPDF(descriptors)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let quality = settings.jpegQuality
        let filterURL = filterURL
        let report = fractionReporter(progress)
        let name = FileNaming.outputName(from: url.lastPathComponent, suffix: " 압축", extension: "pdf")
        return [try await writeOutput(nextTo: url, name: name) { output in
            try await runDetached {
                try PDFEngine.compress(url, to: output, filterURL: filterURL, quality: quality, onProgress: report)
            }
        }]
    }
}
