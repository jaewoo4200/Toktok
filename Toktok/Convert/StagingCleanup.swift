import Foundation

/// 변환 도중 앱이 끝나거나 죽어 결과 폴더에 남은 숨김 임시 항목을 치운다.
/// 임시 항목은 StagedOutput 의 이름 ".이름-xxxxxx.toktok-tmp" 또는 ".이름-xxxxxx.toktok-tmp.ext" (파일이거나 폴더).
///
/// 규칙:
/// - 이름이 그 형식(점으로 시작, 끝에 16진수 6자리 토큰, ".toktok-tmp" 와 선택적 확장자)에 정확히 맞는 항목만 본다.
/// - 그중 수정 시각이 `maximumAge`(24시간)를 넘긴 것만 지운다. 지금 다른 변환이 쓰고 있는 임시 항목은 새것이라 남는다.
/// - 폴더 바로 아래만 본다 (하위 폴더로 내려가지 않는다). 심볼릭 링크는 링크만 지운다.
/// - 목록 읽기·lstat·삭제는 메인 액터 밖에서 한다. 변환 시작은 `startGrace` 까지만 기다린다 (사진 수만 장 폴더, NAS 에서도 휠·검색창이 멈추지 않게).
enum StagingCleanup {
    static let maximumAge: TimeInterval = 24 * 60 * 60
    /// 같은 폴더를 다시 쓸어 내기까지의 간격 (변환마다 폴더 목록을 다시 읽지 않게)
    static let resweepInterval: TimeInterval = 10 * 60

    /// 임시 이름의 표지. 이 글자가 없는 이름은 정규식까지 가지 않는다.
    static let marker = ".toktok-tmp"

    /// 임시 이름의 꼴. 한 번만 만든다: 함수 안의 정규식 리터럴은 부를 때마다 새로 컴파일돼 이름 하나에 약 0.1ms, 1만 개 폴더에서 1초 가까이 걸렸다.
    nonisolated(unsafe) private static let stagingPattern = #/\..+-[0-9a-f]{6}\.toktok-tmp(\..+)?/#

    /// StagedOutput 이 만드는 임시 이름인지
    static func isStagingName(_ name: String) -> Bool {
        guard name.hasPrefix("."), name.contains(marker) else { return false }
        return name.wholeMatch(of: stagingPattern) != nil
    }

    /// `directory` 바로 아래의 오래된 임시 항목을 지우고, 지운 항목을 돌려준다.
    @discardableResult
    static func sweep(directory: URL, now: Date = Date(), maximumAge: TimeInterval = maximumAge) -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var removed: [URL] = []
        for name in names where isStagingName(name) {
            let url = directory.appending(path: name, directoryHint: .notDirectory)
            var info = stat()
            // 링크를 따라가지 않고 항목 자신의 수정 시각
            guard lstat(url.path, &info) == 0 else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
            guard now.timeIntervalSince(modified) > maximumAge else { continue }
            do {
                try FileManager.default.removeItem(at: url)
                removed.append(url)
            } catch {
                DebugLog.log("staging sweep: \(name) 를 지우지 못함: \(error.localizedDescription)")
            }
        }
        if !removed.isEmpty {
            DebugLog.log("staging sweep \(directory.path): \(removed.map(\.lastPathComponent))")
        }
        return removed
    }

    /// 폴더 경로별 마지막으로 쓸어 낸 시각. 여러 변환의 쓸어 내기가 동시에 돌 수 있어 잠금으로 지킨다.
    private final class Ledger: @unchecked Sendable {
        private let lock = NSLock()
        private var lastSweep: [String: Date] = [:]

        /// `key` 폴더를 지금 쓸어 내도 되면(처음이거나 `interval` 이 지났으면) 시각을 남기고 true
        func claim(_ key: String, now: Date, interval: TimeInterval) -> Bool {
            lock.withLock {
                if let last = lastSweep[key], now.timeIntervalSince(last) < interval { return false }
                lastSweep[key] = now
                return true
            }
        }
    }

    private static let ledger = Ledger()

    /// 변환 시작(동기 `ConversionAction.begin`)이 정리가 끝나기를 기다려 주는 최대 시간 (초).
    /// 보통 폴더(항목 수천~1만 개)의 정리는 이 안에 끝나 예전처럼 "결과를 쓰기 전에 치운" 순서가 되고,
    /// 큰 폴더·NAS 에서는 이만큼만 기다린 뒤 정리는 메인 밖에서 이어진다. 메인 스레드가 멈추는 시간은 이 값을 넘지 않는다.
    static let startGrace: TimeInterval = 0.1

    /// 변환을 시작할 때: 입력들의 결과 폴더(OutputLocation.directory(for:))마다 한 번 쓸어 낸다. 같은 폴더는 `resweepInterval` 안에 다시 보지 않는다.
    /// 일은 메인 액터 밖의 작업(Task.detached)에서 한다. 부르는 쪽은 `grace` 초까지만 끝나기를 기다린다 (0 이면 기다리지 않는다).
    /// 지우는 것은 `maximumAge` 를 넘긴 임시 항목뿐이라, 곧이어 시작하는 이번 변환의 임시 항목과 겹치지 않는다.
    /// 돌려주는 작업은 테스트가 끝을 기다릴 때만 쓴다 (값은 지운 항목들).
    @discardableResult
    static func sweepOutputDirectories(for sources: [URL], now: Date = Date(), waitingUpTo grace: TimeInterval = 0) -> Task<[URL], Never>? {
        let sources = sources.filter(\.isFileURL)
        guard !sources.isEmpty else { return nil }
        let finished = DispatchSemaphore(value: 0)
        let task = Task.detached(priority: .userInitiated) { () -> [URL] in
            defer { finished.signal() }
            var parents = Set<String>()
            var swept = Set<String>()
            var removed: [URL] = []
            for source in sources {
                // 결과 폴더는 원본의 상위 폴더로 정해진다: 같은 상위 폴더의 입력은 한 번만 본다
                guard parents.insert(source.deletingLastPathComponent().standardizedFileURL.path).inserted else { continue }
                // 쓰기 가능 여부 확인(access)도 NAS 에서는 느릴 수 있어 여기(메인 밖)에서 한다
                let directory = OutputLocation.directory(for: source)
                let key = directory.standardizedFileURL.path
                guard swept.insert(key).inserted, ledger.claim(key, now: now, interval: resweepInterval) else { continue }
                removed += sweep(directory: directory, now: now)
            }
            return removed
        }
        // 정리 작업은 메인 액터를 쓰지 않으므로 여기서 잠깐 기다려도 서로 막히지 않는다
        if grace > 0 { _ = finished.wait(timeout: .now() + grace) }
        return task
    }
}
