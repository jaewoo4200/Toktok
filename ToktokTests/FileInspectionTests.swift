import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 휠을 띄울 때 파일 판정(FileDescriptor 계산·존재 검사)을 파일마다 한 번만 한다 (PERF-1).
/// 계수기는 메인 액터의 전역 값이지만, 재는 구간은 await 없는 동기 구간이라 다른 테스트가 끼어들지 않는다.
@Suite("파일 판정 메모")
@MainActor
struct FileInspectionTests {
    private static let fileCount = 200

    private func makeImages(count: Int = fileCount) throws -> (directory: URL, urls: [URL]) {
        let directory = try TestSupport.makeTemporaryDirectory()
        let urls = try (0..<count).map { index -> URL in
            let url = directory.appending(path: "image \(index).png")
            try Data().write(to: url)
            return url
        }
        return (directory, urls)
    }

    /// 휠 한 번 띄우기와 같은 일: 분류의 액션 목록 + 칸 항목
    private func wheelItems(_ registry: ActionRegistry, _ urls: [URL], _ category: ActionCategory) -> [WheelItem] {
        registry.fileActions(for: urls, category: category).map { WheelItem(action: $0, files: urls) }
    }

    private func summary(_ items: [WheelItem]) -> [String] {
        items.map { "\($0.id)|\($0.unavailableReason ?? "")" }
    }

    #if DEBUG
    @Test(arguments: [ActionCategory.tool, .convert, .action])
    func wheelInspectsEachFileOnce(category: ActionCategory) throws {
        let (directory, urls) = try makeImages()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = ActionRegistry.makeDefault()
        FileInspection.descriptorComputations = 0
        FileInspection.existenceChecks = 0
        let items = FileInspection.scoped(urls) { wheelItems(registry, urls, category) }
        #expect(!items.isEmpty)
        #expect(FileInspection.descriptorComputations <= Self.fileCount)
        #expect(FileInspection.existenceChecks <= Self.fileCount)
        if category != .action {
            // 변환·도구 분류는 형식 판정이 반드시 한 번 돈다
            #expect(FileInspection.descriptorComputations == Self.fileCount)
            #expect(FileInspection.existenceChecks == Self.fileCount)
        }
    }

    @Test func enteringAGroupInspectsEachFileOnce() throws {
        let (directory, urls) = try makeImages()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = ActionRegistry.makeDefault()
        let items = FileInspection.scoped(urls) { wheelItems(registry, urls, .tool) }
        let firstGroup = items.first { $0.isGroup }
        let group = try #require(firstGroup)
        let model = WheelModel()
        model.configure(category: .tool, modifierSymbol: "⌘", files: urls, items: items)
        FileInspection.descriptorComputations = 0
        FileInspection.existenceChecks = 0
        model.enterGroup(group)
        #expect(model.isInGroup)
        #expect(FileInspection.descriptorComputations == Self.fileCount)
        #expect(FileInspection.existenceChecks <= Self.fileCount)
    }

    @Test func withoutScopeEveryCallRecomputes() throws {
        let (directory, urls) = try makeImages(count: 3)
        defer { try? FileManager.default.removeItem(at: directory) }
        FileInspection.descriptorComputations = 0
        _ = FileDescriptor.descriptors(for: urls)
        _ = FileDescriptor.descriptors(for: urls)
        #expect(FileInspection.descriptorComputations == 6)
        FileInspection.descriptorComputations = 0
        FileInspection.scoped(urls) {
            _ = FileDescriptor.descriptors(for: urls)
            _ = FileDescriptor.descriptors(for: Array(urls))   // 같은 내용의 다른 배열도 메모를 쓴다
            _ = FileDescriptor.descriptors(for: [urls[0]])     // 다른 입력은 바로 계산
        }
        #expect(FileInspection.descriptorComputations == 4)
    }
    #endif

    @Test(arguments: [ActionCategory.tool, .convert, .action])
    func memoDoesNotChangeTheWheel(category: ActionCategory) throws {
        let (directory, urls) = try makeImages(count: 5)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = ActionRegistry.makeDefault()
        let plain = summary(wheelItems(registry, urls, category))
        let memoized = summary(FileInspection.scoped(urls) { wheelItems(registry, urls, category) })
        #expect(!plain.isEmpty)
        #expect(plain == memoized)
    }

    @Test func memoEndsWithTheScope() throws {
        let (directory, urls) = try makeImages(count: 2)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(FileInspection.scoped(urls) { FileInspection.allExist(urls) })
        try FileManager.default.removeItem(at: urls[1])
        // 범위가 끝났으므로 지운 파일이 바로 반영된다
        #expect(!FileInspection.allExist(urls))
        // 겹친 범위는 끝나면 바깥 범위로 돌아간다
        let other = [urls[0]]
        let result = FileInspection.scoped(urls) { () -> (Bool, Bool, Bool) in
            let outer = FileInspection.allExist(urls)
            let inner = FileInspection.scoped(other) { FileInspection.allExist(other) }
            return (outer, inner, FileInspection.allExist(urls))
        }
        #expect(result == (false, true, false))
        #expect(FileInspection.allExist([]))
        #expect(!FileInspection.allExist([URL(string: "https://example.com/a.png")!]))
    }
}
