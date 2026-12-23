import Foundation
import Testing
@testable import Toktok

/// 오래된 임시 항목 정리의 비용과 실행 위치 (A-backends-1).
/// 이름 판정·정리 규칙 자체는 ConversionRunnerTests.swift 의 StagingCleanupTests 가 본다.
@Suite("임시 항목 정리: 비용·메인 밖")
@MainActor
struct StagingCleanupCostTests {
    private func makeStale(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appending(path: name)
        try Data(name.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-30 * 3600)], ofItemAtPath: url.path)
        return url
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    /// 항목 1만 개 폴더의 이름을 모두 판정해도 50ms 안 (전에는 이름마다 정규식을 새로 만들어 약 1초)
    @Test func stagingNameCheckOverTenThousandEntriesIsFast() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for index in 0..<9_999 {
            FileManager.default.createFile(atPath: directory.appending(path: String(format: "IMG_%05ld.HEIC", index)).path, contents: nil)
        }
        _ = try makeStale(".IMG_5 결과-abc123.toktok-tmp.jpg", in: directory)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.count == 10_000)
        var found: [String] = []
        let elapsed = ContinuousClock().measure {
            found = names.filter(StagingCleanup.isStagingName)
        }
        #expect(found == [".IMG_5 결과-abc123.toktok-tmp.jpg"])
        #expect(milliseconds(elapsed) < 50, "이름 1만 개 판정 \(milliseconds(elapsed))ms")
        // 정리도 그 하나만 지운다
        #expect(StagingCleanup.sweep(directory: directory).map(\.lastPathComponent) == [".IMG_5 결과-abc123.toktok-tmp.jpg"])
    }

    /// 앞 거르기를 통과하는 이름(정규식까지 가는 이름)도 정규식을 다시 만들지 않는다: 1천 개에 50ms 안
    /// (Debug 빌드 실측: 한 번 만든 정규식 약 6ms, 부를 때마다 만들면 약 90ms)
    @Test func stagingPatternIsCompiledOnce() {
        let names = (0..<500).map { String(format: ".photo %ld-%06lx.toktok-tmp.png", $0, $0) }
            + (0..<500).map { ".notes \($0).toktok-tmp-old" }
        var matched = 0
        let elapsed = ContinuousClock().measure {
            matched = names.filter(StagingCleanup.isStagingName).count
        }
        #expect(matched == 500)
        #expect(milliseconds(elapsed) < 50, "정규식까지 가는 이름 1천 개 판정 \(milliseconds(elapsed))ms")
    }

    /// 변환 시작의 정리는 메인 액터 밖에서 돈다: 메인 스레드를 붙잡고 있어도 오래된 임시 항목이 지워진다
    @Test func outputFolderSweepRunsOffTheMainActor() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let leftover = try makeStale(".memo-abcdef.toktok-tmp.txt", in: directory)
        let source = directory.appending(path: "memo.txt")
        try Data("memo".utf8).write(to: source)
        let task = try #require(StagingCleanup.sweepOutputDirectories(for: [source]))
        // 여기서 메인 스레드를 내주지 않는다. 정리가 메인 액터에서 돈다면 이 동안 끝날 수 없다
        let deadline = Date().addingTimeInterval(5)
        while FileManager.default.fileExists(atPath: leftover.path), Date() < deadline {
            usleep(1_000)
        }
        #expect(!FileManager.default.fileExists(atPath: leftover.path), "메인 스레드가 바쁜 동안 정리가 끝나지 않음")
        #expect(await task.value.map(\.lastPathComponent) == [".memo-abcdef.toktok-tmp.txt"])
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    /// 변환 시작은 정리를 잠깐(startGrace) 기다린다: 작은 폴더면 돌아올 때 이미 치워져 있고, 기다림에는 상한이 있다
    @Test func startWaitsBrieflyForSmallFolders() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let leftover = try makeStale(".memo-fedcba.toktok-tmp.txt", in: directory)
        let source = directory.appending(path: "memo.txt")
        try Data("memo".utf8).write(to: source)
        #expect(StagingCleanup.startGrace <= 0.1)
        let started = ContinuousClock.now
        let task = try #require(StagingCleanup.sweepOutputDirectories(for: [source], waitingUpTo: 2))
        #expect(!FileManager.default.fileExists(atPath: leftover.path), "기다린 뒤에도 남음")
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(await task.value.map(\.lastPathComponent) == [".memo-fedcba.toktok-tmp.txt"])
    }

    /// 같은 폴더는 resweepInterval 안에 다시 보지 않는다. 파일 URL 이 아닌 입력은 정리를 띄우지 않는다
    @Test func outputFolderSweepIsThrottledPerFolder() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "a.txt")
        try Data("a".utf8).write(to: source)
        let start = Date()
        let first = try makeStale(".a-000001.toktok-tmp", in: directory)
        let firstRemoved = await StagingCleanup.sweepOutputDirectories(for: [source, directory.appending(path: "b.txt")], now: start)?.value
        #expect(firstRemoved?.map(\.lastPathComponent) == [first.lastPathComponent])
        let second = try makeStale(".a-000002.toktok-tmp", in: directory)
        #expect(await StagingCleanup.sweepOutputDirectories(for: [source], now: start.addingTimeInterval(60))?.value.isEmpty == true)
        #expect(FileManager.default.fileExists(atPath: second.path))
        let later = start.addingTimeInterval(StagingCleanup.resweepInterval + 1)
        let laterRemoved = await StagingCleanup.sweepOutputDirectories(for: [source], now: later)?.value
        #expect(laterRemoved?.map(\.lastPathComponent) == [second.lastPathComponent])
        #expect(StagingCleanup.sweepOutputDirectories(for: [URL(string: "https://example.com/a.txt")!]) == nil)
    }
}
