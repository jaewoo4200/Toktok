import Foundation
import ToktokCore

/// PDF 도구 (SPEC F-32): PDF로 합치기, 나누기(쪽마다·범위로), PDF 압축, 쪽 추출, 쪽 지우기, 회전.
///
/// 공통 규칙:
/// - 합치기 말고는 모든 입력이 PDF 일 때 보이고, 여러 개면 파일마다 따로 처리한다 (실패한 파일만 빠진다).
/// - 결과는 원본 옆에 새 이름으로 ("이름 회전.pdf", 겹치면 "이름 회전 2.pdf"). 원본은 건드리지 않는다 (F-31).
/// - 암호가 걸린 PDF 는 "암호가 걸린 PDF 입니다" 로 그 파일만 실패한다.
/// - 쪽 범위는 실행 전에 시트로 한 번 묻고 모든 파일에 같이 쓴다. 파일이 여럿이면 시트에서는 가장 긴 파일 기준으로 확인하고,
///   실행 때 파일마다 그 파일의 쪽 수로 다시 확인해 맞지 않는 파일만 실패한다. 시트를 취소하면 아무것도 만들지 않는다.
@MainActor
enum PDFTools {
    /// 휠·액션 목록에 올릴 PDF 도구 (표시 순서)
    static func makeAll(settings: DragWheelSettings? = nil) -> [ItemAction] {
        [
            PDFCombineTool(settings: settings),
            FileActionGroup(
                id: "tool.pdf.split", title: "나누기", symbol: "square.split.2x1", category: .tool,
                members: [PDFSplitPagesTool(settings: settings), PDFSplitRangesTool(settings: settings)]
            ),
            PDFCompressAction(settings: settings),
            PDFExtractPagesTool(settings: settings),
            PDFDeletePagesTool(settings: settings),
            FileActionGroup(
                id: "tool.pdf.rotate", title: "회전", symbol: "rotate.right", category: .tool,
                members: PDFRotateTool.Turn.allCases.map { PDFRotateTool(turn: $0, settings: settings) }
            ),
            PDFStripMetadataTool(settings: settings),
        ]
    }

    /// 쪽 수 (열 수 없으면 0). 휠을 띄울 때마다 파일을 다시 열지 않게 경로·수정 시각으로 기억한다.
    static func pageCount(of url: URL) -> Int {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let modified = try? fresh.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let cached = pageCountCache[url.path], cached.modified == modified { return cached.count }
        let count = PDFEngine.pageCount(of: url)
        if pageCountCache.count > 64 { pageCountCache.removeAll() }
        pageCountCache[url.path] = (modified, count)
        return count
    }

    private static var pageCountCache: [String: (modified: Date?, count: Int)] = [:]
}

// MARK: - 합치기

/// PDF로 합치기 (일괄): 둘 이상의 PDF·이미지(섞여도 된다)를 입력 순서대로 "첫이름 합침.pdf" 하나로.
/// 이미지는 한 장이 한 쪽 (72dpi, 긴 변 1200pt 상한, 방향 반영 — PDF로 변환과 같다). 하나라도 열 수 없으면 만들지 않는다.
@MainActor
final class PDFCombineTool: ConversionAction {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.pdf.combine", title: "PDF로 합치기", symbol: "doc.on.doc.fill", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        descriptors.count >= 2 && descriptors.allSatisfy { $0.family == .pdf || $0.family == .image }
    }

    override func perform(_ urls: [URL], progress: ConversionProgress) async throws -> [URL] {
        let descriptors = try begin(urls)
        progress.begin(total: urls.count)
        progress.start(file: urls[0].lastPathComponent)
        let names = urls.map(\.lastPathComponent)
        let onFile: @Sendable (Int) -> Void = { done in
            Task { @MainActor in
                progress.completed = max(progress.completed, done)
                if done < names.count { progress.currentName = names[done] }
            }
        }
        let parts = zip(urls, descriptors).map { url, descriptor in
            PDFToolEngine.Part(url: url, kind: descriptor.family == .pdf ? .pdf : (descriptor.format == .svg ? .svg : .image))
        }
        let title = descriptors[0].baseName
        let name = FileNaming.outputName(from: descriptors[0].name, suffix: " 합침", extension: "pdf")
        let output = try await writeOutput(nextTo: urls[0], name: name) { output in
            try await runDetached { try PDFToolEngine.combine(parts, to: output, title: title, onFile: onFile) }
        }
        progress.completed = urls.count
        return try finish(produced: [output], failures: [], total: urls.count)
    }
}

// MARK: - 나누기

/// 나누기의 공통 조건: PDF 하나, 쪽이 둘 이상
@MainActor
private func isSplittable(_ urls: [URL], _ descriptors: [FileDescriptor]) -> Bool {
    guard descriptors.count == 1, descriptors[0].family == .pdf, let url = urls.first else { return false }
    return PDFTools.pageCount(of: url) >= 2
}

/// 쪽마다 나누기: "이름 나눔" 폴더 안에 "이름 1.pdf", "이름 2.pdf" …
@MainActor
final class PDFSplitPagesTool: ConversionAction {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.pdf.split.pages", title: "쪽마다", symbol: "doc.on.doc", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        isSplittable(urls, descriptors)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let base = descriptor.baseName
        let report = fractionReporter(progress)
        return [try await writeOutput(nextTo: url, name: "\(base) 나눔") { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try await runDetached { try PDFEngine.split(url, into: folder, baseName: base, onProgress: report) }
        }]
    }
}

/// 쪽 범위를 시트로 받는 PDF 도구의 바탕 (범위로 나누기·쪽 추출·쪽 지우기)
@MainActor
class PDFPageRangeTool: ConversionAction {
    /// 시트 문구
    struct Sheet {
        let title: String
        /// 설명 끝에 붙이는 문장 (이 도구가 하는 일)
        let action: String
        let placeholder: String
        let help: String
        let confirmTitle: String
    }

    let sheet: Sheet

    init(id: String, title: String, symbol: String, sheet: Sheet, settings: DragWheelSettings?) {
        self.sheet = sheet
        super.init(id: id, title: title, symbol: symbol, category: .tool, settings: settings)
    }

    /// 지난번에 입력한 글 (도구마다, 앱이 떠 있는 동안)
    var lastText: String {
        get { Self.lastTexts[id] ?? "" }
        set { Self.lastTexts[id] = newValue }
    }

    private static var lastTexts: [String: String] = [:]

    /// 범위 글을 쪽 수 `pageCount` 로 확인한다. 잘못이면 문구. 하위 클래스가 더 엄격하게 재정의한다.
    /// `isWholeFile`: `pageCount` 가 실제 그 파일의 쪽 수다 (여러 파일의 시트에서는 가장 긴 파일 기준이라 거짓).
    func problem(with text: String, pageCount: Int, isWholeFile: Bool) -> String? {
        if case .failure(let error) = PageRanges.parse(text, pageCount: pageCount) {
            return PDFToolEngine.message(for: error, pageCount: pageCount)
        }
        return nil
    }

    /// 범위 글을 묻고, 그 글을 붙잡은 처리 함수를 돌려준다 (글은 인스턴스에 두지 않는다: 겹친 실행이 서로 덮지 않게)
    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let counts = urls.map { PDFTools.pageCount(of: $0) }
        let longest = counts.max() ?? 0
        let message = urls.count == 1
            ? "\(urls[0].lastPathComponent): 전체 \(longest)쪽. \(sheet.action)"
            : "PDF \(urls.count)개 (가장 긴 것 \(longest)쪽). \(sheet.action) 쪽 수가 모자란 파일은 건너뜁니다."
        let isWholeFile = urls.count == 1
        let values = try await ToolInputSheet.present(
            title: sheet.title,
            message: message,
            fields: [ToolField(id: "pages", label: "쪽 범위", kind: .text(placeholder: sheet.placeholder), value: lastText, help: sheet.help)],
            confirmTitle: sheet.confirmTitle,
            validate: { [weak self] values in
                self?.problem(with: values["pages"] ?? "", pageCount: longest, isWholeFile: isWholeFile)
            }
        )
        let text = (values["pages"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        lastText = text
        return { [self] url, descriptor, progress in try await convert(url, descriptor: descriptor, progress: progress, pages: text) }
    }

    /// 파일 하나를 범위 글 `pages` 로 처리한다. 하위 클래스가 재정의한다.
    func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress, pages: String) async throws -> [URL] {
        throw ActionError.failed("\(title): 구현되지 않았습니다")
    }

    /// 실행 중 파일 하나의 범위 확인: 이 파일의 쪽 수로 다시 보고, 틀리면 (여럿일 때는 파일 이름을 붙여) 던진다.
    func checkedText(_ text: String, for url: URL, pageCount: Int, isOnlyFile: Bool) throws -> String {
        if let problem = problem(with: text, pageCount: pageCount, isWholeFile: true) {
            throw ActionError.failed(isOnlyFile ? problem : "\(url.lastPathComponent): \(problem)")
        }
        return text
    }

    /// 열어서 쪽 수를 잰다 (암호 PDF 는 여기서 실패)
    func openPageCount(_ url: URL) async throws -> Int {
        try await runDetached { try PDFEngine.open(url).pageCount }
    }
}

/// 범위로 나누기: "1-3, 4-6, 7-" 처럼 쉼표로 나눈 조각마다 PDF 하나. 조각이 여럿이면 "이름 나눔" 폴더 안에 "이름 1-3쪽.pdf" …,
/// 하나면 원본 옆에 "이름 1-3쪽.pdf" 하나. 쪽이 둘 이상인 PDF 하나에만 보인다.
@MainActor
final class PDFSplitRangesTool: PDFPageRangeTool {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.pdf.split.ranges", title: "범위로…", symbol: "list.number", sheet: Sheet(
            title: "범위로 나누기", action: "쉼표로 나눈 범위마다 PDF 를 하나씩 만듭니다.",
            placeholder: "1-3, 4-6, 7-", help: "7- 는 7쪽부터 끝까지", confirmTitle: "나누기"
        ), settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        isSplittable(urls, descriptors)
    }

    override func problem(with text: String, pageCount: Int, isWholeFile: Bool) -> String? {
        if case .failure(let error) = PDFToolEngine.rangeGroups(text, pageCount: pageCount) {
            return PDFToolEngine.message(for: error, pageCount: pageCount)
        }
        return nil
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress, pages: String) async throws -> [URL] {
        let count = try await openPageCount(url)
        let text = try checkedText(pages, for: url, pageCount: count, isOnlyFile: true)
        guard case .success(let groups) = PDFToolEngine.rangeGroups(text, pageCount: count) else { throw ActionError.failed("쪽 범위를 읽지 못했습니다") }
        let base = descriptor.baseName
        if groups.count == 1 {
            let pages = groups[0]
            return [try await writeOutput(nextTo: url, name: "\(base) \(PDFToolEngine.pageLabel(pages)).pdf") { output in
                try await runDetached { try PDFToolEngine.extract(url, pages: pages, to: output) }
            }]
        }
        let report = fractionReporter(progress)
        return [try await writeOutput(nextTo: url, name: "\(base) 나눔") { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try await runDetached { try PDFToolEngine.split(url, groups: groups, into: folder, baseName: base, onProgress: report) }
        }]
    }
}

// MARK: - 쪽 추출·지우기

/// 쪽 추출…: 범위의 쪽을 쓴 순서대로 담은 "이름 3-5쪽.pdf" (이름의 쪽 표시는 정렬해 줄인 것, 길면 "12개 쪽").
@MainActor
final class PDFExtractPagesTool: PDFPageRangeTool {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.pdf.extract", title: "쪽 추출…", symbol: "arrow.up.doc", sheet: Sheet(
            title: "쪽 추출", action: "고른 쪽을 쓴 순서대로 새 PDF 에 담습니다.",
            placeholder: "3-5, 8, 10-", help: "1-3, 5, 7- (7쪽부터 끝까지), 끝", confirmTitle: "추출"
        ), settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        ConversionRules.allPDF(descriptors)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress, pages: String) async throws -> [URL] {
        let count = try await openPageCount(url)
        let text = try checkedText(pages, for: url, pageCount: count, isOnlyFile: progress.total <= 1)
        guard case .success(let pages) = PageRanges.parse(text, pageCount: count) else { throw ActionError.failed("쪽 범위를 읽지 못했습니다") }
        let name = FileNaming.outputName(from: url.lastPathComponent, suffix: " \(PDFToolEngine.pageLabel(pages))", extension: "pdf")
        return [try await writeOutput(nextTo: url, name: name) { output in
            try await runDetached { try PDFToolEngine.extract(url, pages: pages, to: output) }
        }]
    }
}

/// 쪽 지우기…: 범위의 쪽을 뺀 나머지 "이름 편집.pdf". 모든 쪽을 지우는 범위는 받지 않는다.
/// 한 개만 고르면 쪽이 둘 이상일 때만 보인다 (한 쪽짜리는 지울 수 있는 쪽이 없다).
@MainActor
final class PDFDeletePagesTool: PDFPageRangeTool {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.pdf.delete", title: "쪽 지우기…", symbol: "minus.square", sheet: Sheet(
            title: "쪽 지우기", action: "고른 쪽을 뺀 나머지로 새 PDF 를 만듭니다.",
            placeholder: "2, 5-7", help: "1-3, 5, 7- (7쪽부터 끝까지), 끝", confirmTitle: "지우기"
        ), settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        guard ConversionRules.allPDF(descriptors) else { return false }
        return urls.count > 1 || PDFTools.pageCount(of: urls[0]) >= 2
    }

    /// 범위 오류에 더해, 한 파일이면 모든 쪽을 고른 경우도 막는다 (여럿이면 실행 때 파일마다 확인)
    override func problem(with text: String, pageCount: Int, isWholeFile: Bool) -> String? {
        switch PageRanges.parse(text, pageCount: pageCount) {
        case .failure(let error):
            return PDFToolEngine.message(for: error, pageCount: pageCount)
        case .success(let pages):
            return isWholeFile && Set(pages).count >= pageCount ? PDFToolEngine.deleteAllMessage : nil
        }
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress, pages: String) async throws -> [URL] {
        let count = try await openPageCount(url)
        let text = try checkedText(pages, for: url, pageCount: count, isOnlyFile: progress.total <= 1)
        guard case .success(let pages) = PageRanges.parse(text, pageCount: count) else { throw ActionError.failed("쪽 범위를 읽지 못했습니다") }
        let name = FileNaming.outputName(from: url.lastPathComponent, suffix: " 편집", extension: "pdf")
        return [try await writeOutput(nextTo: url, name: name) { output in
            try await runDetached { try PDFToolEngine.delete(url, pages: pages, to: output) }
        }]
    }
}

// MARK: - 회전

/// 모든 쪽 회전 (오른쪽 90°, 왼쪽 90°, 180°). 쪽의 회전 값에 더하므로 이미 돌아간 쪽도 보이는 그대로 돈다. "이름 회전.pdf".
@MainActor
final class PDFRotateTool: ConversionAction {
    enum Turn: String, CaseIterable {
        case right, left
        case half = "180"

        /// 시계 방향 각도
        var degrees: Int {
            switch self {
            case .right: return 90
            case .left: return 270
            case .half: return 180
            }
        }

        var title: String {
            switch self {
            case .right: return "오른쪽 90°"
            case .left: return "왼쪽 90°"
            case .half: return "180°"
            }
        }

        var symbol: String {
            switch self {
            case .right: return "rotate.right"
            case .left: return "rotate.left"
            case .half: return "arrow.trianglehead.2.clockwise.rotate.90"
            }
        }
    }

    let turn: Turn

    init(turn: Turn, settings: DragWheelSettings? = nil) {
        self.turn = turn
        super.init(id: "tool.pdf.rotate.\(turn.rawValue)", title: turn.title, symbol: turn.symbol, category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        ConversionRules.allPDF(descriptors)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let degrees = turn.degrees
        let name = FileNaming.outputName(from: url.lastPathComponent, suffix: " 회전", extension: "pdf")
        return [try await writeOutput(nextTo: url, name: name) { output in
            try await runDetached { try PDFToolEngine.rotate(url, degrees: degrees, to: output) }
        }]
    }
}
