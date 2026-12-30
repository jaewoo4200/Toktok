import Foundation
import ImageIO
import ToktokCore
import UniformTypeIdentifiers

/// rhwp 백엔드 (github.com/edwardkim/rhwp, MIT): 한글 문서(HWP·HWPX) → PDF·HTML 과 서로 변환.
/// PDF 는 rhwp 가 쪽 모양대로 그린다. HTML 은 제목·문단·표·그림의 짜임만 담고, DOCX·Markdown 같은 다른 형식은 그 HTML 을 거친다.
/// 문서의 글꼴이 이 Mac 에 없으면 rhwp 는 인터넷에서 받아 오려 한다. 그러지 말라고 이르고 샌드박스로도 막아 이 Mac 의 글꼴로 대신한다.
@MainActor
final class RhwpBackend: ConverterBackend {
    let kind = ConverterKind.rhwp
    private let settings: DragWheelSettings
    nonisolated private static let timeout: Duration = .seconds(300)
    /// 쪽마다 0.5초쯤 걸려 수백 쪽이면 몇 분이다. 도중에 취소할 수 있다.
    private static let drawingTimeout: Duration = .seconds(1800)
    /// `--verify`: 결과를 다시 읽어 보니 원본과 다른 데가 있다 (결과는 만들었다)
    private static let differenceStatus: Int32 = 3

    init(settings: DragWheelSettings) {
        self.settings = settings
    }

    var executable: URL? {
        ToolLocator.executable(named: ["rhwp"], override: settings.toolPath(for: kind))
    }

    func status() -> ConverterStatus {
        ToolLocator.status(for: executable, override: settings.toolPath(for: kind))
    }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        guard let rhwp = executable else { throw ActionError.failed(ConverterRegistry.missingMessage([kind])) }
        let work = try BackendSupport.makeWorkDirectory("rhwp")
        defer { BackendSupport.removeWorkDirectory(work) }
        let job = Job(rhwp: rhwp, request: request, work: work)
        let result = work.appending(path: "result.\(request.target.preferredExtension)")
        let input = request.input.path
        switch request.target {
        case .pdf:
            noteLoss(try await run(job, ["export-pdf", input, "-o", result.path], timeout: Self.drawingTimeout), in: request)
        case .hwpx:
            noteLoss(try await run(job, ["export-hwpx", input, result.path, "--verify"]), in: request)
        case .hwp:
            noteLoss(try await run(job, ["convert", input, result.path, "--verify"]), in: request)
        case .html:
            try await writePage(job, to: result)
        default:
            throw ActionError.failed("rhwp 로 \(request.inputFormat.displayName) → \(request.target.displayName) 변환을 할 수 없습니다")
        }
        try FileManager.default.moveItem(at: try BackendSupport.requireOutput(result, tool: "rhwp")[0], to: request.output)
        request.progress(1)
        return [request.output]
    }

    // MARK: - 실행

    private struct Job {
        let rhwp: URL
        let request: ConversionRequest
        let work: URL
    }

    /// rhwp 의 표준 오류를 돌려준다. 문서를 다 읽지 못했으면 성공했다고 해도 오류다.
    private func run(
        _ job: Job, _ arguments: [String], timeout: Duration = timeout, stdoutFile: URL? = nil, onStdoutLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let sandbox = try DocumentSandbox.arguments(running: job.rhwp, input: job.request.input, workDirectory: job.work, writesOnlyWork: true)
        let result = try await Shell.run(
            DocumentSandbox.launcher, sandbox + arguments, currentDirectory: job.work,
            environment: ["TMPDIR": job.work.path + "/", "RHWP_WEBFONT_OFFLINE": "1"], stdoutFile: stdoutFile, timeout: timeout, tool: "rhwp", onStdoutLine: onStdoutLine
        )
        if result.stderr.split(whereSeparator: \.isNewline).contains(where: Self.isUnreadSection) {
            throw ActionError.failed("한글 문서의 일부를 읽지 못했습니다. 한글에서 다시 저장한 뒤 바꿔 보세요")
        }
        if result.status == Self.differenceStatus, arguments.contains("--verify") {
            ConversionNotes.add("\(job.request.baseName): 옮긴 문서가 원본과 조금 다릅니다. 한글에서 확인하세요")
            return result.stderr
        }
        if result.status != 0, ["암호 문서", "encrypted HWP", "암호화 방식"].contains(where: result.stderr.contains) {
            throw ActionError.failed("비밀번호가 걸린 한글 문서입니다. 한글에서 비밀번호를 풀고 저장한 뒤 다시 바꾸세요")
        }
        if result.status != 0, result.stderr.contains("배포용") {
            throw ActionError.failed("배포용으로 저장한 한글 문서라 바꿀 수 없습니다")
        }
        try Shell.check(result, tool: "rhwp")
        return result.stderr
    }

    /// rhwp 는 읽지 못한 구역을 빼고 나머지로 끝까지 가며, `--verify` 도 이를 잡지 못한다
    private static func isUnreadSection(_ line: Substring) -> Bool {
        line.hasPrefix("경고:") && !line.contains("masterPage") && line.contains(/[Ss]ection\d+/) && line.contains(/(파싱|읽기) 실패/)
    }

    /// 담지 못한 것이 있어도 rhwp 는 경고만 적고 성공으로 끝난다
    private func noteLoss(_ messages: String, in request: ConversionRequest) {
        let isLoss = { (line: Substring) in
            line.contains(/^(\[[^\]]*\] )?경고:/) && (["빈 개체로 남깁니다", "빈 내용으로 저장", "컨트롤을 산출물에 담지 못했습니다", "드롭됩니다", "SVG 그림을 파싱하지 못해"].contains(where: line.contains)
                || (line.contains("BinData") && line.contains("로드 실패")))
        }
        guard messages.split(whereSeparator: \.isNewline).contains(where: isLoss) else { return }
        ConversionNotes.add("\(request.baseName): 차트나 그림 같은 개체 일부를 옮기지 못했습니다")
    }

    // MARK: - HTML

    /// 글의 짜임(DocLang)에는 자동 번호와 그림 설명이 없다. 쪽에 그린 글을 함께 받아 번호를 되살리고 빠진 것을 알린다.
    /// 그림을 따로 받는 까닭: XML 안에 그림을 통째로 적으면 읽는 데 몇 분이 걸린다.
    private func writePage(_ job: Job, to output: URL) async throws {
        let request = job.request, input = request.input.path
        let xml = job.work.appending(path: "document.xml"), text = job.work.appending(path: "text.json")
        let pictures = job.work.appending(path: "pictures", directoryHint: .isDirectory)
        _ = try await run(job, ["export-doclang", input, "-o", xml.path, "--assets-dir", pictures.path])
        request.progress(0.4)
        let isDrawn = try await isDone { _ = try await run(job, ["export-text", input, "--json"], stdoutFile: text) }
        let reader = RhwpDumpReader()
        _ = try await isDone { _ = try await run(job, ["dump", input], onStdoutLine: reader.read) }
        request.progress(0.6)
        let title = request.baseName, keepsPictures = request.keepsPictures, dump = reader.dump
        let page = try await runDetachedCancellable {
            let document = try DocLangDocument(try RhwpPage.read(xml))
            let files = RhwpPage.pictureFiles(for: document.pictureAddresses, in: pictures, matchingByOrder: dump.hasCellsInOrder)
            var budget = RhwpPage.PictureBudget()
            let page = document.page(title: title, rendered: isDrawn ? RhwpPage.renderedText(text) : nil) { address in
                keepsPictures && !Task.isCancelled ? files[address].flatMap { budget.dataURI(of: $0) } : nil
            }
            try Task.checkCancellation()
            try BackendSupport.writeText(page.html, to: output)
            // 문서 밖을 가리키는 그림은 DocLang 에 아예 없다
            return (counts: page, missingPictures: page.missingPictures + max(0, dump.pictures - document.bodyPictureCount))
        }
        for note in Self.notes(page.counts, dump, missingPictures: page.missingPictures, keepsPictures: keepsPictures) { ConversionNotes.add("\(title): \(note)") }
    }

    /// 없어도 되는 정보를 얻는 실행. 실패해도 변환은 이어 간다.
    private func isDone(_ work: () async throws -> Void) async throws -> Bool {
        do {
            try await work()
            return true
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            DebugLog.log("rhwp extra step failed: \(error.localizedDescription)")
            return false
        }
    }

    private static func notes(_ page: DocLangDocument.Page, _ dump: RhwpDump, missingPictures: Int, keepsPictures: Bool) -> [String] {
        var notes: [String] = []
        if keepsPictures {
            if missingPictures > 0 { notes.append("그림 \(missingPictures)개를 넣지 못했습니다") }
            if dump.lostObjects > 0 { notes.append("차트나 묶은 그림 같은 개체 \(dump.lostObjects)개를 넣지 못했습니다") }
        } else if missingPictures + dump.lostObjects > 0 {
            notes.append(TextutilBackend.textOnlyNote(missingPictures + dump.lostObjects))
        }
        if page.missingNumbers > 0 { notes.append("자동 번호 \(page.missingNumbers)개를 옮기지 못했습니다") }
        if page.missingLines > 0 { notes.append("그림 설명 같은 글 \(page.missingLines)줄을 옮기지 못했습니다") }
        if page.hiddenParagraphs > 0 || dump.hasHiddenText { notes.append("한글에서 보이지 않는 글(숨은 설명 등)이 본문에 들어갔을 수 있습니다. 보내기 전에 확인하세요") }
        return notes
    }
}

/// `rhwp dump` 로 알아낸 것. 글상자·머리말·각주 안의 것은 적히지 않는다.
private struct RhwpDump: Sendable {
    /// 본문과 표 칸에 놓인 그림의 수
    var pictures = 0
    /// DocLang 으로 옮기지 못하는 개체의 수: 차트, 다른 프로그램의 개체, 묶은 도형
    var lostObjects = 0
    var hasHiddenText = false
    /// 표의 칸이 모두 왼쪽 위부터 차례로 적혀 있는지
    var hasCellsInOrder = true
}

private final class RhwpDumpReader: @unchecked Sendable {
    private let lock = NSLock()
    private var result = RhwpDump()
    /// 들여 쓴 만큼(표가 겹친 깊이) → 그 표에서 마지막으로 본 칸
    private var cells: [Int: (row: Int, column: Int)] = [:]

    var dump: RhwpDump { lock.withLock { result } }

    @Sendable func read(_ line: String) {
        // 정규식만 쓰면 rhwp 가 적는 것보다 읽는 것이 오래 걸린다
        guard ["셀[", "그림", "OLE", "차트", "묶음", "숨은설명"].contains(where: line.contains) else { return }
        lock.withLock {
            if let cell = line.firstMatch(of: /^\[\d+\](\s+)셀\[(\d+)\] r=(\d+),c=(\d+)\s/)?.output, let index = Int(cell.2), let row = Int(cell.3), let column = Int(cell.4) {
                if index > 0, let last = cells[cell.1.count], last >= (row, column) { result.hasCellsInOrder = false }
                cells[cell.1.count] = (row, column)
            } else if line.contains(/^\[\d+\]\s+(ctrl\[\d+\] )?그림:/) {
                result.pictures += 1
            } else if line.contains(/^child\[\d+\]\s+\[(그림|OLE|차트)\]|^\[\d+\]\s+(\[(OLE|차트)\]|ctrl\[\d+\] (OLE|차트|묶음):)/) {
                result.lostObjects += 1
            } else if line.contains(/^\[\d+\]\s+숨은설명/) {
                result.hasHiddenText = true
            }
        }
    }
}

/// rhwp 가 작업 폴더에 남긴 것들 읽기. 메인 스레드 밖에서 부른다.
enum RhwpPage {
    /// 몇 KB 짜리 문서도 빈 칸이 백만 개인 표를 수백 개 담을 수 있다. 그림은 따로 있어 글만으로는 여기에 한참 못 미친다.
    private static let largestText = 50_000_000

    static func read(_ file: URL) throws -> Data {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= largestText else { throw ActionError.failed("한글 문서의 내용이 너무 커서 바꿀 수 없습니다") }
        return try Data(contentsOf: file)
    }

    static func renderedText(_ file: URL) -> RenderedDocumentText? {
        struct Output: Decodable {
            struct Page: Decodable { let text: String }
            let pages: [Page]
        }
        guard let data = try? read(file), let output = try? JSONDecoder().decode(Output.self, from: data) else { return nil }
        return RenderedDocumentText(pages: output.pages.map(\.text))
    }

    /// 그림 주소 → 파일. rhwp 0.9.3 은 표 칸 안의 그림을 XML 과 파일에 다른 이름으로 적는다 (cell-0-1 과 cell-1).
    /// 이름이 다르면 차례로 짝짓는다(`matchingByOrder`): 표의 칸이 차례로 적혀 있으면 파일 이름 속 숫자의 순서가 문서의 순서다.
    static func pictureFiles(for addresses: [String], in folder: URL, matchingByOrder: Bool = true) -> [String: URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let numbers = { (name: String) in name.matches(of: /\d+/).map { Int($0.output) ?? .max } }
        let ordered = names.map { (name: $0, numbers: numbers($0)) }.sorted { $0.numbers.lexicographicallyPrecedes($1.numbers) }.map(\.name)
        let known = Set(names)
        let pairs = addresses.enumerated().compactMap { index, address -> (String, URL)? in
            let name = (address as NSString).lastPathComponent
            if known.contains(name) { return (address, folder.appending(path: name)) }
            return matchingByOrder && ordered.count == addresses.count ? (address, folder.appending(path: ordered[index])) : nil
        }
        return Dictionary(pairs) { first, _ in first }
    }

    /// 그림을 HTML 안에 적을 글로 바꾼다. 같은 그림을 수없이 되풀이한 문서가 메모리를 다 쓰지 못하게 합을 제한한다.
    struct PictureBudget {
        private static let largestPixelCount = 100_000_000
        private var bytesLeft = 200_000_000

        /// 다음 변환기들이 모두 아는 PNG·JPEG·GIF 는 그대로, 다른 형식은 PNG 로. macOS 가 읽지 못하는 그림(WMF, EMF …)이면 nil.
        mutating func dataURI(of file: URL) -> String? {
            let encoded = autoreleasepool { () -> (type: UTType, data: Data)? in
                guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= bytesLeft, let data = try? Data(contentsOf: file),
                      let source = CGImageSourceCreateWithData(data as CFData, nil), let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }) else { return nil }
                if [.png, .jpeg, .gif].contains(type) { return (type, data) }
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                guard let width = properties?[kCGImagePropertyPixelWidth] as? Int, let height = properties?[kCGImagePropertyPixelHeight] as? Int,
                      width <= Self.largestPixelCount / max(height, 1) else { return nil }
                return CGImageSourceCreateImageAtIndex(source, 0, nil).flatMap(ClipboardImage.encodePNG).map { (.png, $0) }
            }
            guard let encoded, encoded.data.count <= bytesLeft, let name = encoded.type.preferredMIMEType else { return nil }
            bytesLeft -= encoded.data.count
            return "data:\(name);base64,\(encoded.data.base64EncodedString())"
        }
    }
}
