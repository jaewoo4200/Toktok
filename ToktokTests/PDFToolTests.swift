import AppKit
import CoreText
import Foundation
import PDFKit
import Testing
import ToktokCore
@testable import Toktok

/// PDF 도구 (SPEC F-32): 합치기·나누기·압축·쪽 추출·쪽 지우기·회전.
/// 시트는 ToolInputSheet.scriptedAnswers 로 답한다 (넣자마자 실행해 바로 소비된다. 스위트는 차례로 돈다).
@Suite("PDF 도구", .serialized, .isolatedToolSheets)
@MainActor
struct PDFToolTests {
    // MARK: - 도우미

    /// 테스트 전용 UserDefaults 도메인의 설정. cleanup 은 값과 plist 파일을 함께 지운다 (TestSupport.makeDefaults).
    private func makeSettings() -> (settings: DragWheelSettings, cleanup: () -> Void) {
        let suite = TestSupport.makeDefaults("pdftools")
        return (DragWheelSettings(defaults: suite.defaults), suite.cleanup)
    }

    private func names(in directory: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    private func expectNoLeftovers(in directory: URL, sourceLocation: SourceLocation = #_sourceLocation) {
        let leftovers = names(in: directory).filter { $0.contains("toktok-tmp") }
        #expect(leftovers.isEmpty, "임시 파일이 남음: \(leftovers)", sourceLocation: sourceLocation)
    }

    private func signature(_ url: URL) throws -> [String] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return ["\(attributes[.size] ?? "")", "\(attributes[.modificationDate] ?? "")"]
    }

    /// 쪽마다 적힌 "Page N" 의 N (표본 PDF 의 쪽 번호). 글자가 없는 쪽은 0.
    private func pageNumbers(_ url: URL) -> [Int] {
        guard let document = PDFDocument(url: url) else { return [] }
        return (0..<document.pageCount).map { index in
            let text = document.page(at: index)?.string ?? ""
            guard let range = text.range(of: #"Page (\d+)"#, options: .regularExpression) else { return 0 }
            return Int(text[range].dropFirst(5)) ?? 0
        }
    }

    private func pageSizes(_ url: URL) -> [CGSize] {
        guard let document = PDFDocument(url: url) else { return [] }
        return (0..<document.pageCount).compactMap { document.page(at: $0)?.bounds(for: .mediaBox).size }
    }

    private func rotations(_ url: URL) -> [Int] {
        guard let document = PDFDocument(url: url) else { return [] }
        return (0..<document.pageCount).compactMap { document.page(at: $0)?.rotation }
    }

    private func perform(_ action: ConversionAction, _ urls: [URL]) async throws -> [URL] {
        try await action.perform(urls, progress: ConversionProgress())
    }

    private func failure(_ action: ConversionAction, _ urls: [URL], sourceLocation: SourceLocation = #_sourceLocation) async -> String? {
        do {
            _ = try await perform(action, urls)
            Issue.record("실패해야 한다", sourceLocation: sourceLocation)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - 표본

    /// 사용자 암호가 걸린 한 쪽 PDF (열 수 없다)
    private func makeLockedPDF(in directory: URL) throws -> URL {
        let url = directory.appending(path: "locked.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let info: [CFString: Any] = [kCGPDFContextUserPassword: "toktok-test", kCGPDFContextOwnerPassword: "toktok-owner"]
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, info as CFDictionary))
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 72, y: 72, width: 100, height: 100))
        context.endPDFPage()
        context.closePDF()
        #expect(PDFDocument(url: url)?.isLocked == true)
        return url
    }

    /// 모든 쪽이 이미 90° 돌아간 PDF
    private func makeRotatedPDF(in directory: URL) throws -> URL {
        let url = try SampleFiles.makePDF(in: directory, name: "turned.pdf", pages: 2)
        let document = try #require(PDFDocument(url: url))
        for index in 0..<document.pageCount { document.page(at: index)?.rotation = 90 }
        #expect(document.write(to: url))
        return url
    }

    private func makeSVG(in directory: URL) throws -> URL {
        let url = directory.appending(path: "icon.svg")
        try """
        <svg xmlns="http://www.w3.org/2000/svg" width="100" height="50" viewBox="0 0 100 50">
          <rect x="0" y="0" width="50" height="50" fill="#e02020"/>
        </svg>
        """.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - 목록·적용 규칙

    @Test func makeAllListsToolsInOrder() throws {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let actions = PDFTools.makeAll(settings: settings)
        #expect(actions.map(\.id) == [
            "tool.pdf.combine", "tool.pdf.split", "tool.pdf.compress", "tool.pdf.extract", "tool.pdf.delete", "tool.pdf.rotate",
            "tool.pdf.stripMetadata",
        ])
        #expect(actions.map(\.title) == ["PDF로 합치기", "나누기", "PDF 압축", "쪽 추출…", "쪽 지우기…", "회전", "메타데이터 지우기"])
        #expect(actions.allSatisfy { $0.category == .tool })
        #expect(actions[2] is PDFCompressAction, "PDF 압축은 기존 액션을 그대로 쓴다")
        let split = try #require(actions[1] as? FileActionGroup)
        #expect(split.members.map(\.id) == ["tool.pdf.split.pages", "tool.pdf.split.ranges"])
        #expect(split.members.map(\.title) == ["쪽마다", "범위로…"])
        let rotate = try #require(actions[5] as? FileActionGroup)
        #expect(rotate.members.map(\.id) == ["tool.pdf.rotate.right", "tool.pdf.rotate.left", "tool.pdf.rotate.180"])
        #expect(rotate.members.map(\.title) == ["오른쪽 90°", "왼쪽 90°", "180°"])

        // 이미지 도구와 합쳐도 ID 가 겹치지 않는다 (하위 항목 포함)
        let all: [any FileAction] = (actions + ImageTools.makeAll(settings: settings)).flatMap { action -> [any FileAction] in
            guard let file = action as? FileAction else { return [] }
            return [file] + ((action as? FileActionGroup)?.members ?? [])
        }
        let ids = all.map(\.id)
        #expect(Set(ids).count == ids.count, "ID 가 겹친다")
        for action in all {
            #expect(action.category == .tool, "\(action.id)")
            #expect(action.title.count <= 10, "\(action.title) 이 길다")
            #expect(NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) != nil, "\(action.symbol) 없음")
        }
    }

    @Test func applicabilityRules() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let three = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 3)
        let one = try SampleFiles.makePDF(in: directory, name: "single.pdf", pages: 1)
        let png = try SampleFiles.makePNG(in: directory)
        let jpg = try SampleFiles.makeJPEG(in: directory)
        let text = try SampleFiles.makeText(in: directory)
        let actions = PDFTools.makeAll(settings: settings)
        func applicable(_ urls: [URL]) -> [String] {
            actions.compactMap { $0 as? FileAction }.filter { $0.canHandle(urls) }.map(\.id)
        }

        #expect(applicable([three]) == [
            "tool.pdf.split", "tool.pdf.compress", "tool.pdf.extract", "tool.pdf.delete", "tool.pdf.rotate", "tool.pdf.stripMetadata",
        ])
        #expect(applicable([one]) == [
            "tool.pdf.compress", "tool.pdf.extract", "tool.pdf.rotate", "tool.pdf.stripMetadata",
        ], "한 쪽짜리는 나누기·지우기 없음")
        #expect(applicable([three, one]) == [
            "tool.pdf.combine", "tool.pdf.compress", "tool.pdf.extract", "tool.pdf.delete", "tool.pdf.rotate", "tool.pdf.stripMetadata",
        ])
        #expect(applicable([png, three]) == ["tool.pdf.combine"], "이미지와 PDF 를 섞으면 합치기만")
        #expect(applicable([png, jpg]) == ["tool.pdf.combine"])
        #expect(applicable([png]).isEmpty)
        #expect(applicable([three, text]).isEmpty)
        #expect(applicable([]).isEmpty)

        let split = try #require(actions[1] as? FileActionGroup)
        #expect(split.children(for: [three]).count == 2)
        #expect(split.expanded(for: [three]).map(\.id) == ["tool.pdf.split"])
        #expect(split.children(for: [one]).isEmpty)
        let rotate = try #require(actions[5] as? FileActionGroup)
        #expect(rotate.expanded(for: [three, one]).map(\.id) == ["tool.pdf.rotate"])
        let item = SearchItem(id: "file:\(three.path)", title: "doc.pdf", kind: .file, path: three.path)
        #expect(rotate.childActions(for: item).map(\.id) == ["tool.pdf.rotate.right", "tool.pdf.rotate.left", "tool.pdf.rotate.180"])
        #expect(ActionRegistry.expand(actions, for: [three]).map(\.id) == actions.map(\.id))
    }

    // MARK: - 합치기

    @Test func combineMixesImagesAndPDFsInInputOrder() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let png = try SampleFiles.makePNG(in: directory)
        let three = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 3)
        let tall = try SampleFiles.makeTallJPEG(in: directory)
        let svg = try makeSVG(in: directory)
        let before = try signature(three)
        let combine = PDFCombineTool(settings: settings)

        let progress = ConversionProgress()
        let outputs = try await combine.perform([png, three, tall, svg], progress: progress)
        #expect(outputs.map(\.lastPathComponent) == ["photo 합침.pdf"])
        #expect(pageSizes(outputs[0]) == [
            CGSize(width: 640, height: 480),
            CGSize(width: 612, height: 792), CGSize(width: 612, height: 792), CGSize(width: 612, height: 792),
            CGSize(width: 480, height: 640),
            CGSize(width: 100, height: 50),
        ], "이미지는 1px = 1pt, 세로 사진은 세로 쪽, SVG 는 원래 크기")
        #expect(pageNumbers(outputs[0]) == [0, 1, 2, 3, 0, 0], "PDF 쪽은 내용 그대로")
        #expect(progress.completed == 4)
        #expect(try signature(three) == before)

        // 두 PDF, 이름이 겹치면 "합침 2"
        let one = try SampleFiles.makePDF(in: directory, name: "photo.pdf", pages: 1)
        let again = try await perform(combine, [one, three])
        #expect(again.map(\.lastPathComponent) == ["photo 합침 2.pdf"])
        #expect(pageNumbers(again[0]) == [1, 1, 2, 3])
        expectNoLeftovers(in: directory)
    }

    @Test func combineRefusesLockedPDF() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let three = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 3)
        let locked = try makeLockedPDF(in: directory)
        let before = names(in: directory)
        let message = await failure(PDFCombineTool(settings: settings), [three, locked])
        #expect(message == "암호가 걸린 PDF 입니다: locked.pdf")
        #expect(names(in: directory) == before, "빠진 것이 있는 합본은 만들지 않는다")
        // 다른 도구도 그 파일만 실패한다
        #expect(await failure(PDFRotateTool(turn: .right, settings: settings), [locked]) == "암호가 걸린 PDF 입니다: locked.pdf")
        expectNoLeftovers(in: directory)
    }

    // MARK: - 나누기

    @Test func splitEveryPage() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let three = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 3)
        let split = PDFSplitPagesTool(settings: settings)
        let folders = try await perform(split, [three])
        #expect(folders.map(\.lastPathComponent) == ["doc 나눔"])
        #expect(names(in: folders[0]) == ["doc 1.pdf", "doc 2.pdf", "doc 3.pdf"])
        #expect(pageNumbers(folders[0].appending(path: "doc 3.pdf")) == [3])
        let again = try await perform(split, [three])
        #expect(again.map(\.lastPathComponent) == ["doc 나눔 2"])
        expectNoLeftovers(in: directory)
    }

    @Test func splitByRangesFromSheet() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        defer { ToolInputSheet.scriptedAnswers = [] }
        let five = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 5)
        let before = try signature(five)
        let ranges = PDFSplitRangesTool(settings: settings)

        ToolInputSheet.scriptedAnswers = [["pages": "1-2, 5, 3-"]]
        let folders = try await perform(ranges, [five])
        #expect(folders.map(\.lastPathComponent) == ["doc 나눔"])
        #expect(names(in: folders[0]) == ["doc 1-2쪽.pdf", "doc 5쪽.pdf", "doc 3-5쪽.pdf"])
        #expect(pageNumbers(folders[0].appending(path: "doc 1-2쪽.pdf")) == [1, 2])
        #expect(pageNumbers(folders[0].appending(path: "doc 3-5쪽.pdf")) == [3, 4, 5])

        // 조각 하나면 폴더 없이 원본 옆에
        ToolInputSheet.scriptedAnswers = [["pages": "2-"]]
        let single = try await perform(ranges, [five])
        #expect(single.map(\.lastPathComponent) == ["doc 2-5쪽.pdf"])
        #expect(pageNumbers(single[0]) == [2, 3, 4, 5])

        // 같은 조각이 두 번이면 폴더 안에서 "2" 를 붙인다
        ToolInputSheet.scriptedAnswers = [["pages": "1, 1"]]
        let twice = try await perform(ranges, [five])
        #expect(twice.map(\.lastPathComponent) == ["doc 나눔 2"])
        #expect(names(in: twice[0]) == ["doc 1쪽.pdf", "doc 1쪽 2.pdf"])

        let snapshot = names(in: directory)
        ToolInputSheet.scriptedAnswers = [["pages": "1-3, 9"]]
        #expect(await failure(ranges, [five]) == "9쪽은 없습니다 (전체 5쪽)")
        ToolInputSheet.scriptedAnswers = [["pages": " "]]
        #expect(await failure(ranges, [five]) == "쪽 범위를 입력하세요")
        ToolInputSheet.scriptedAnswers = [nil]
        await #expect(throws: CancellationError.self) { _ = try await perform(ranges, [five]) }
        #expect(names(in: directory) == snapshot, "취소·잘못된 범위면 아무것도 만들지 않는다")
        #expect(try signature(five) == before)
        expectNoLeftovers(in: directory)
    }

    // MARK: - 쪽 추출·지우기

    @Test func extractKeepsWrittenOrder() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        defer { ToolInputSheet.scriptedAnswers = [] }
        let five = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 5)
        let extract = PDFExtractPagesTool(settings: settings)

        ToolInputSheet.scriptedAnswers = [["pages": "4, 1-2"]]
        let outputs = try await perform(extract, [five])
        #expect(outputs.map(\.lastPathComponent) == ["doc 1-2,4쪽.pdf"])
        #expect(pageNumbers(outputs[0]) == [4, 1, 2], "쓴 순서대로")

        ToolInputSheet.scriptedAnswers = [["pages": "끝"]]
        #expect(try await perform(extract, [five]).map(\.lastPathComponent) == ["doc 5쪽.pdf"])

        let snapshot = names(in: directory)
        for (text, message) in [
            ("0", "쪽 번호는 1부터 셉니다"),
            ("4-2", "읽을 수 없는 범위입니다: 4-2"),
            ("6", "6쪽은 없습니다 (전체 5쪽)"),
            ("", "쪽 범위를 입력하세요"),
        ] {
            ToolInputSheet.scriptedAnswers = [["pages": text]]
            #expect(await failure(extract, [five]) == message, "\(text)")
        }
        ToolInputSheet.scriptedAnswers = [nil]
        await #expect(throws: CancellationError.self) { _ = try await perform(extract, [five]) }
        #expect(names(in: directory) == snapshot)
        expectNoLeftovers(in: directory)
    }

    @Test func extractFromSeveralPDFsFailsOnlyTheShortOne() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        defer { ToolInputSheet.scriptedAnswers = [] }
        let five = try SampleFiles.makePDF(in: directory, name: "long.pdf", pages: 5)
        let two = try SampleFiles.makePDF(in: directory, name: "short.pdf", pages: 2)
        let extract = PDFExtractPagesTool(settings: settings)

        // 시트는 가장 긴 파일 기준으로 받는다
        ToolInputSheet.scriptedAnswers = [["pages": "3-4"]]
        do {
            _ = try await perform(extract, [five, two])
            Issue.record("짧은 파일은 실패해야 한다")
        } catch let error as ConversionError {
            #expect(error.produced.map(\.lastPathComponent) == ["long 3-4쪽.pdf"])
            #expect(error.failures.map(\.url) == [two])
            #expect(error.localizedDescription == "2개 중 1개 실패: short.pdf: 3쪽은 없습니다 (전체 2쪽)")
        }
        #expect(pageNumbers(directory.appending(path: "long 3-4쪽.pdf")) == [3, 4])

        ToolInputSheet.scriptedAnswers = [["pages": "7"]]
        #expect(await failure(extract, [five, two]) == "7쪽은 없습니다 (전체 5쪽)", "어느 파일에도 없으면 시트에서 막는다")
    }

    @Test func deleteKeepsTheRest() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        defer { ToolInputSheet.scriptedAnswers = [] }
        let five = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 5)
        let two = try SampleFiles.makePDF(in: directory, name: "short.pdf", pages: 2)
        let before = try signature(five)
        let delete = PDFDeletePagesTool(settings: settings)

        ToolInputSheet.scriptedAnswers = [["pages": "2, 4"]]
        let outputs = try await perform(delete, [five])
        #expect(outputs.map(\.lastPathComponent) == ["doc 편집.pdf"])
        #expect(pageNumbers(outputs[0]) == [1, 3, 5])
        #expect(try signature(five) == before)

        ToolInputSheet.scriptedAnswers = [["pages": "1-"]]
        #expect(await failure(delete, [five]) == "모든 쪽을 지울 수는 없습니다")

        // 여러 개: 모든 쪽이 지워지는 파일만 실패
        ToolInputSheet.scriptedAnswers = [["pages": "1-2"]]
        do {
            _ = try await perform(delete, [five, two])
            Issue.record("두 쪽짜리는 실패해야 한다")
        } catch let error as ConversionError {
            #expect(error.produced.map(\.lastPathComponent) == ["doc 편집 2.pdf"])
            #expect(error.localizedDescription == "2개 중 1개 실패: short.pdf: 모든 쪽을 지울 수는 없습니다")
        }
        #expect(pageNumbers(directory.appending(path: "doc 편집 2.pdf")) == [3, 4, 5])
        expectNoLeftovers(in: directory)
    }

    // MARK: - 회전

    @Test func rotateAllPages() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let three = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 3)
        let turned = try makeRotatedPDF(in: directory)
        let before = try signature(three)

        let right = try await perform(PDFRotateTool(turn: .right, settings: settings), [three, turned])
        #expect(right.map(\.lastPathComponent) == ["doc 회전.pdf", "turned 회전.pdf"])
        #expect(rotations(right[0]) == [90, 90, 90])
        #expect(rotations(right[1]) == [180, 180], "이미 돌아간 쪽은 그 위에 더한다")
        #expect(pageNumbers(right[0]) == [1, 2, 3])

        let left = try await perform(PDFRotateTool(turn: .left, settings: settings), [three, turned])
        #expect(left.map(\.lastPathComponent) == ["doc 회전 2.pdf", "turned 회전 2.pdf"])
        #expect(rotations(left[0]) == [270, 270, 270])
        #expect(rotations(left[1]) == [0, 0])

        let half = try await perform(PDFRotateTool(turn: .half, settings: settings), [three])
        #expect(rotations(half[0]) == [180, 180, 180])
        #expect(rotations(three) == [0, 0, 0], "원본은 그대로")
        #expect(try signature(three) == before)
        expectNoLeftovers(in: directory)
    }

    // MARK: - 범위 글

    @Test func rangeTextHelpers() {
        func groups(_ text: String, _ count: Int) -> [[Int]]? {
            if case .success(let groups) = PDFToolEngine.rangeGroups(text, pageCount: count) { return groups }
            return nil
        }
        #expect(groups("1-3, 4-6, 7-", 8) == [[0, 1, 2], [3, 4, 5], [6, 7]])
        #expect(groups("1 3; 5", 5) == [[0, 2], [4]], "조각 안의 공백은 한 파일")
        #expect(groups("2,,4,", 5) == [[1], [3]], "빈 조각은 건너뛴다")
        #expect(groups(" , ", 5) == nil)
        #expect(PDFToolEngine.rangeGroups("1-3, 9", pageCount: 5) == .failure(.outOfRange(9)))

        #expect(PDFToolEngine.pageLabel([2, 3, 4]) == "3-5쪽")
        #expect(PDFToolEngine.pageLabel([4, 0, 1]) == "1-2,5쪽")
        #expect(PDFToolEngine.pageLabel(Array(stride(from: 0, to: 60, by: 2))) == "30개 쪽", "너무 길면 개수")

        #expect(PDFToolEngine.message(for: .empty, pageCount: 3) == "쪽 범위를 입력하세요")
        #expect(PDFToolEngine.message(for: .invalid("a-b"), pageCount: 3) == "읽을 수 없는 범위입니다: a-b")
        #expect(PDFToolEngine.message(for: .outOfRange(4), pageCount: 3) == "4쪽은 없습니다 (전체 3쪽)")
        #expect(PDFToolEngine.message(for: .outOfRange(0), pageCount: 3) == "쪽 번호는 1부터 셉니다")
    }
}
