import Foundation
import ToktokCore

/// Spotlight 결과 한 줄에서 꺼낸 값. 항목 변환은 이 값만 보고 한다 (어느 스레드에서든).
struct MetadataResultValues: Sendable {
    var path: String
    var displayName: String?
    var fileName: String?
    var contentType: String?
    /// kMDItemLastUsedDate (연 적이 없으면 nil)
    var lastUsedDate: Date? = nil
    /// kMDItemContentModificationDate
    var contentModificationDate: Date? = nil
    /// kMDItemUserTags (태그 검색에서만 꺼낸다, `MetadataSearch.readsUserTags`)
    var userTags: [String]? = nil
}

/// 질의 한 번이 각 단계에서 몇 개를 어떤 이유로 걸렀는지. 로그와 진단(probe --diag)에 쓴다.
struct MetadataSearchReport: Sendable {
    var predicate = ""
    /// Spotlight 가 돌려준 전체 결과 수 (시간 초과면 그때까지 모은 수)
    var resultCount = 0
    var gatherMilliseconds = 0
    var convertMilliseconds = 0
    var timedOut = false
    var cancelled = false
    var startFailed = false
    /// 첫 수집이 끝나기 전에 중간 결과(GatheringProgress)를 내보낸 횟수와 첫 중간 결과까지 걸린 시간
    var partialPublishes = 0
    var firstPartialMilliseconds: Int?
    /// 변환을 메인 스레드에서 했는지 (항상 false 여야 한다: 전용 큐에서 한다)
    var convertedOnMainThread = false
    /// 훑은 결과 수 (kept 가 한도에 차면 멈춘다)
    var scanned = 0
    /// 한도에 차서 훑지 않은 결과 수 (최근 사용순으로 뒤쪽)
    var notScanned: Int { max(0, resultCount - scanned) }
    var kept = 0
    /// 거른 이유별 개수와 예시 경로 몇 개
    var rejected: [ResultPathFilter.Rejection: Int] = [:]
    var rejectedSamples: [ResultPathFilter.Rejection: [String]] = [:]
    /// 진단: 추적할 경로가 정렬된 결과의 몇 번째인지 (없으면 nil)와 그 항목의 처리 결과
    var traceIndex: Int?
    var traceFate: String?

    mutating func reject(_ path: String, _ reason: ResultPathFilter.Rejection) {
        rejected[reason, default: 0] += 1
        if rejectedSamples[reason, default: []].count < 3 { rejectedSamples[reason, default: []].append(path) }
    }

    var summary: String {
        let drops = rejected.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\($0.value)" }.joined(separator: " ")
        let partial = partialPublishes > 0 ? " partials=\(partialPublishes)(first \(firstPartialMilliseconds ?? 0)ms)" : ""
        return "results=\(resultCount) scanned=\(scanned) kept=\(kept) notScanned=\(notScanned) dropped[\(drops)] gather=\(gatherMilliseconds)ms convert=\(convertMilliseconds)ms\(convertedOnMainThread ? "(main)" : "")\(partial) timedOut=\(timedOut) cancelled=\(cancelled)"
    }
}

/// 결과 경로를 검색 범위 규칙으로 거른다: ~/Library 는 설정에 명시된 하위 경로(iCloud, CloudStorage 등)만, 홈을 끄면 추가 경로만,
/// 빌드 산출물·패키지 캐시 폴더 안은 제외.
struct ResultPathFilter: Sendable {
    enum Rejection: String, Sendable, CaseIterable {
        /// ~/Library 아래인데 허용 하위 경로가 아니다
        case library = "library"
        /// 홈 폴더 검색을 껐는데 추가 경로 밖이다
        case outsideScopes = "outsideScopes"
        /// node_modules, .build 같은 폴더 안이다
        case noisyFolder = "noisyFolder"
        /// 한글 음절 상위 집합으로 넓게 가져왔지만 이름에 토큰이 들어 있지 않다 (NameContainsFilter)
        case nameMismatch = "nameMismatch"
    }

    var libraryPrefix: String
    var allowedLibraryPrefixes: [String]
    var includeHome: Bool
    var extraScopes: [String]
    var excludesNoisyFolders = true

    /// 아무것도 거르지 않는다 (진단에서 이름 비교만 볼 때)
    static let acceptAll = ResultPathFilter(libraryPrefix: "", allowedLibraryPrefixes: [], includeHome: true, extraScopes: [], excludesNoisyFolders: false)

    func rejection(for path: String) -> Rejection? {
        if !libraryPrefix.isEmpty, path.hasPrefix(libraryPrefix), !allowedLibraryPrefixes.contains(where: { path.hasPrefix($0) }) {
            return .library
        }
        if !includeHome, !extraScopes.contains(where: { path.hasPrefix($0 + "/") }) {
            return .outsideScopes
        }
        if excludesNoisyFolders, SpotlightProvider.isInsideNoisyFolder(path) { return .noisyFolder }
        return nil
    }
}

/// 이름(표시 이름 또는 파일 이름)에 토큰이 모두 들어 있는지 앱에서 확인한다.
/// Spotlight 의 한글 이름 비교는 형태소 토큰 단위라 "머신러닝노트" 를 "머신" 으로 못 찾는다. 그래서 음절마다 CONTAINS 를 AND 한
/// 넓은 집합을 가져오고(SpotlightProvider.supersetPredicate) 여기서 실제 부분 문자열로 좁힌다. 대소문자·발음 기호·전각 구분 없이, NFC 로 비교한다.
/// `*` 가 든 토큰은 와일드카드: 조각들이 순서대로 들어 있으면 맞는다 (`WildcardPattern`).
struct NameContainsFilter: Sendable, Equatable {
    /// NFC, 입력기 조합 중인 낱자(ㄱ, ㅏ)는 뺀 토큰
    var tokens: [String]
    /// 이름에 없어도 Finder 태그·Spotlight 주석에 있으면 받는다 (단어 접두 질의는 태그·주석으로도 찾는다, `SpotlightProvider.annotationTerms`)
    var acceptsAnnotations = false

    init?(tokens: [String], acceptsAnnotations: Bool = false) {
        let cleaned = tokens.map(SpotlightProvider.removingCompatibilityJamo).filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        self.tokens = cleaned
        self.acceptsAnnotations = acceptsAnnotations
    }

    func accepts(displayName: String?, fileName: String?) -> Bool {
        accepts(names: [displayName, fileName].compactMap { $0 })
    }

    /// 결과 한 줄의 판정: 이름에 토큰이 있으면 받고, 아니면 `acceptsAnnotations` 일 때만 태그·주석 값(`annotations`, 그때만 읽는다)까지 본다
    func accepts(displayName: String?, fileName: String?, annotations: () -> [String]) -> Bool {
        if accepts(displayName: displayName, fileName: fileName) { return true }
        guard acceptsAnnotations else { return false }
        return accepts(names: [displayName, fileName].compactMap { $0 } + annotations())
    }

    /// 토큰마다 이름들 중 하나에 들어 있는지 (태그·주석 값을 이름처럼 넘겨 함께 본다)
    func accepts(names: [String]) -> Bool {
        let normalized = names.map(\.precomposedStringWithCanonicalMapping)
        return tokens.allSatisfy { token in
            let pattern = WildcardPattern(token)
            return normalized.contains { name in
                if let pattern { return pattern.matches(name, anchored: false) }
                return name.range(of: token, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
            }
        }
    }
}

/// 검색 한 번에 쓰는 NSMetadataQuery 래퍼. 최종 결과는 정확히 한 번 돌려준다.
/// 끝나는 경우: 첫 가져오기 완료(결과 변환), 마감 시각 도달(그때까지 모은 결과), 취소(빈 배열).
///
/// `progress` 를 주면 첫 가져오기가 끝나기 전에도 GatheringProgress 알림마다(`progressInterval` 간격으로) 그때까지 모인 결과를
/// 변환해 넘긴다 (전체 스냅샷). 첫 파일 결과가 수집 완료(0.4~2초)를 기다리지 않고 보이게 하기 위한 것. 끝난 뒤에는 부르지 않는다.
///
/// 알림 수신과 결과 변환은 전용 직렬 큐(`operationQueue`)에서 한다. 결과가 수천 개면 변환에 수십 ms 가 걸려
/// 메인 스레드에서 하면 입력이 끊긴다. 상태(continuation, 관찰자)는 이 큐에서만 만진다.
final class MetadataSearch: @unchecked Sendable {
    struct Outcome: Sendable {
        var items: [SearchItem]
        var report: MetadataSearchReport
    }

    /// 결과와 함께 미리 받아 두는 속성 (`value(ofAttribute:forResultAt:)` 로 읽는다). 경로(kMDItemPath)는 값 목록으로 나오지 않아
    /// 결과 항목(NSMetadataItem)에서 읽는다. 두 날짜는 학습 기록 없는 파일의 순서(`SearchItem.recency`)에 쓴다.
    private static let valueListAttributes = [
        NSMetadataItemDisplayNameKey, NSMetadataItemFSNameKey, NSMetadataItemContentTypeKey,
        NSMetadataItemLastUsedDateKey, NSMetadataItemContentModificationDateKey,
    ]

    private let query = NSMetadataQuery()
    private let queue: OperationQueue
    private let limit: Int
    private let filter: ResultPathFilter
    private let nameFilter: NameContainsFilter?
    private let deadline: ContinuousClock.Instant
    private let transform: @Sendable (MetadataResultValues) -> SearchItem
    private let readsUserTags: Bool
    /// 중간 결과 수신자 (nil 이면 최종 결과만)
    private let progress: (@Sendable ([SearchItem]) -> Void)?
    private let startedAt = ContinuousClock.now
    /// 진단용: 이 경로가 결과의 어디에 있고 어떻게 처리됐는지 기록한다
    var tracePath: String?

    /// 중간 결과를 내보내는 최소 간격 (GatheringProgress 는 수십 ms 마다 올 수 있다)
    static let progressInterval: Duration = .milliseconds(120)

    // 아래는 queue 에서만 읽고 쓴다
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var observer: NSObjectProtocol?
    private var progressObserver: NSObjectProtocol?
    private var lastProgressAt: ContinuousClock.Instant?
    private var report = MetadataSearchReport()
    private var timeoutTask: Task<Void, Never>?
    /// 시작 전에 취소됐으면 시작하지 않는다 (취소 처리기가 begin 보다 먼저 큐에 들어갈 수 있다)
    private var isCancelled = false

    init(
        predicate: NSPredicate,
        scopes: [Any],
        limit: Int,
        filter: ResultPathFilter,
        nameFilter: NameContainsFilter?,
        deadline: ContinuousClock.Instant,
        transform: @escaping @Sendable (MetadataResultValues) -> SearchItem,
        readsUserTags: Bool = false,
        progress: (@Sendable ([SearchItem]) -> Void)? = nil
    ) {
        self.readsUserTags = readsUserTags
        self.limit = limit
        self.filter = filter
        self.nameFilter = nameFilter
        self.deadline = deadline
        self.transform = transform
        self.progress = progress
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        queue.name = "com.jaewoolee.toktok.spotlight"
        query.predicate = predicate
        query.searchScopes = scopes
        query.operationQueue = queue
        query.valueListAttributes = Self.valueListAttributes
        // 최근에 연 항목이 앞에 오도록 정렬 (사용 기록이 없는 항목은 뒤로 간다). 연 적 없는 항목끼리는 최근에 고친 것부터:
        // 결과가 훑기 한도(scanLimit)를 넘는 넓은 질의에서 잘리는 쪽이 오래된 것이 되게 한다 (`SearchItem.recency` 의 두 번째 재료).
        query.sortDescriptors = [
            NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false),
            NSSortDescriptor(key: NSMetadataItemContentModificationDateKey, ascending: false),
        ]
        report.predicate = predicate.predicateFormat
    }

    func run() async -> Outcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.addOperation { self.begin(continuation) }
            }
        } onCancel: {
            self.cancel()
        }
    }

    /// 결과 없이 즉시 끝낸다. 이미 끝났으면 아무 일도 하지 않는다. 어느 스레드에서든 부를 수 있다.
    func cancel() {
        queue.addOperation {
            self.isCancelled = true
            self.finish(collectResults: false)
        }
    }

    private func begin(_ continuation: CheckedContinuation<Outcome, Never>) {
        guard !isCancelled else {
            report.cancelled = true
            continuation.resume(returning: Outcome(items: [], report: report))
            return
        }
        self.continuation = continuation
        observer = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: query,
            queue: queue
        ) { [weak self] _ in
            self?.finish(collectResults: true)
        }
        if progress != nil {
            progressObserver = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryGatheringProgress,
                object: query,
                queue: queue
            ) { [weak self] _ in
                self?.reportProgress()
            }
        }
        let deadline = self.deadline
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.queue.addOperation {
                self.report.timedOut = self.continuation != nil
                self.finish(collectResults: true)
            }
        }
        if !query.start() {
            report.startFailed = true
            finish(collectResults: false)
        }
    }

    private func finish(collectResults: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        query.disableUpdates()
        report.gatherMilliseconds = Self.milliseconds(since: startedAt)
        report.cancelled = !collectResults && !report.startFailed
        let items = collectResults ? convertResults() : []
        query.stop()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        if let progressObserver {
            NotificationCenter.default.removeObserver(progressObserver)
            self.progressObserver = nil
        }
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation.resume(returning: Outcome(items: items, report: report))
    }

    /// 수집 중 중간 결과. 아직 끝나지 않았고 직전 보고에서 `progressInterval` 이 지났을 때만, 그때까지의 결과를 변환해 넘긴다.
    private func reportProgress() {
        guard continuation != nil, let progress else { return }
        let now = ContinuousClock.now
        if let lastProgressAt, now - lastProgressAt < Self.progressInterval { return }
        guard query.resultCount > 0 else { return }
        lastProgressAt = now
        query.disableUpdates()
        var scratch = MetadataSearchReport()
        let items = convert(into: &scratch)
        query.enableUpdates()
        guard !items.isEmpty else { return }
        report.partialPublishes += 1
        if report.firstPartialMilliseconds == nil { report.firstPartialMilliseconds = Self.milliseconds(since: startedAt) }
        progress(items)
    }

    private func convertResults() -> [SearchItem] {
        convert(into: &report)
    }

    private func convert(into report: inout MetadataSearchReport) -> [SearchItem] {
        let convertStart = ContinuousClock.now
        report.convertedOnMainThread = Thread.isMainThread
        report.resultCount = query.resultCount
        // 걸러지는 항목(~/Library, 빌드 폴더)이 있으므로 limit 의 몇 배까지 훑되, limit 개가 차면 멈춘다.
        let scanCount = min(query.resultCount, limit * 4)
        var items: [SearchItem] = []
        items.reserveCapacity(min(limit, scanCount))
        var index = 0
        while index < scanCount, items.count < limit {
            defer { index += 1 }
            guard let path = path(at: index) else { continue }
            if let reason = filter.rejection(for: path) {
                report.reject(path, reason)
                continue
            }
            let values = MetadataResultValues(
                path: path,
                displayName: query.value(ofAttribute: NSMetadataItemDisplayNameKey, forResultAt: index) as? String,
                fileName: query.value(ofAttribute: NSMetadataItemFSNameKey, forResultAt: index) as? String,
                contentType: query.value(ofAttribute: NSMetadataItemContentTypeKey, forResultAt: index) as? String,
                lastUsedDate: query.value(ofAttribute: NSMetadataItemLastUsedDateKey, forResultAt: index) as? Date,
                contentModificationDate: query.value(ofAttribute: NSMetadataItemContentModificationDateKey, forResultAt: index) as? Date,
                userTags: readsUserTags ? userTags(at: index) : nil
            )
            if let nameFilter,
               !nameFilter.accepts(displayName: values.displayName, fileName: values.fileName, annotations: { self.annotations(at: index) }) {
                report.reject(path, .nameMismatch)
                continue
            }
            items.append(transform(values))
        }
        report.scanned = index
        report.kept = items.count
        if let tracePath { trace(tracePath, scanned: index, keptIDs: Set(items.map(\.id))) }
        report.convertMilliseconds = Self.milliseconds(since: convertStart)
        return items
    }

    private func path(at index: Int) -> String? {
        (query.result(at: index) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String
    }

    /// 결과의 Finder 태그와 Spotlight 주석 (이름 거르기에 걸린 항목만 읽는다: 값 목록 속성이 아니라 항목에서 하나씩 읽는다)
    private func annotations(at index: Int) -> [String] {
        guard let item = query.result(at: index) as? NSMetadataItem else { return [] }
        let comment = item.value(forAttribute: SpotlightProvider.finderCommentKey) as? String
        return (userTags(at: index) ?? []) + (comment.map { [$0] } ?? [])
    }

    private func userTags(at index: Int) -> [String]? {
        (query.result(at: index) as? NSMetadataItem)?.value(forAttribute: SpotlightProvider.userTagsKey) as? [String]
    }

    private func trace(_ path: String, scanned: Int, keptIDs: Set<String>) {
        for index in 0..<query.resultCount {
            guard self.path(at: index) == path else { continue }
            report.traceIndex = index
            if let reason = filter.rejection(for: path) {
                report.traceFate = "걸러짐(\(reason.rawValue))"
            } else if let nameFilter, !nameFilter.accepts(
                displayName: query.value(ofAttribute: NSMetadataItemDisplayNameKey, forResultAt: index) as? String,
                fileName: query.value(ofAttribute: NSMetadataItemFSNameKey, forResultAt: index) as? String
            ) {
                report.traceFate = "걸러짐(\(ResultPathFilter.Rejection.nameMismatch.rawValue))"
            } else if index >= scanned {
                report.traceFate = "훑기 한도 밖(\(scanned)개까지 훑음)"
            } else {
                report.traceFate = keptIDs.contains("file:" + path) ? "변환됨" : "변환 안 됨"
            }
            return
        }
        report.traceFate = "Spotlight 결과에 없음"
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = ContinuousClock.now - start
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}
