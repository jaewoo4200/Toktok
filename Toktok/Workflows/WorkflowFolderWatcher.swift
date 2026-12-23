import CoreServices
import Foundation

/// 워크플로 폴더들(Alfred 워크플로 폴더, 톡톡 설치 폴더)을 FSEvents 로 지켜본다 (leftovers-10).
///
/// - 뿌리 폴더 바로 아래에 폴더가 생기거나 없어질 때, 그리고 어느 워크플로의 `info.plist` 가 바뀔 때만 알린다.
///   스크립트가 워크플로 폴더 안에 쓰는 파일(캐시, `__pycache__` 등)은 무시한다.
/// - 변화가 잦아든 뒤 `debounce` 만큼 기다렸다 한 번만 알린다 (Alfred 가 여러 파일을 연달아 쓴다).
/// - 알림은 메인 액터에서. `stop()` 뒤에는 오지 않는다.
@MainActor
final class WorkflowFolderWatcher {
    let roots: [URL]
    /// 실제로 스트림에 건 경로 (있는 뿌리, 없는 뿌리는 있는 부모). 뿌리가 생기거나 경로가 바뀌면 저장소가 다시 건다.
    private(set) var watchedPaths: [String] = []
    private let debounce: Duration
    private let onChange: @MainActor () -> Void
    private var stream: FSEventStreamRef?
    private var pending: Task<Void, Never>?
    /// 콜백이 들고 있는 상자 (스트림이 self 를 직접 잡지 않게)
    private var box: Box?

    final class Box: @unchecked Sendable {
        weak var watcher: WorkflowFolderWatcher?
        let rootPaths: [String]

        init(rootPaths: [String]) {
            self.rootPaths = rootPaths
        }
    }

    init(roots: [URL], debounce: Duration, onChange: @escaping @MainActor () -> Void) {
        self.roots = roots
        self.debounce = debounce
        self.onChange = onChange
    }

    /// 경로가 우리가 다시 읽어야 할 변화인지 (뿌리 바로 아래 폴더, 또는 워크플로 폴더의 info.plist)
    nonisolated static func isRelevant(_ path: String, rootPaths: [String]) -> Bool {
        let standardized = normalized(path)
        for root in rootPaths {
            let rootPath = normalized(root)
            guard standardized.hasPrefix(rootPath + "/") || standardized == rootPath else { continue }
            if standardized == rootPath { return true }
            let relative = standardized.dropFirst(rootPath.count + 1).split(separator: "/")
            if relative.count == 1 { return true }
            if relative.count == 2, relative[1] == "info.plist" { return true }
        }
        return false
    }

    private static let eventQueue = DispatchQueue(label: "com.jaewoolee.toktok.workflow-folders", qos: .utility)

    /// 스트림에 걸 경로: 있는 뿌리는 그대로, 없는 뿌리는 있는 가장 가까운 부모 (뿌리가 생기는 것을 보려고)
    nonisolated static func watchablePaths(for roots: [URL], home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        var result: [String] = []
        for root in roots {
            guard let path = watchablePath(for: root, home: home), !result.contains(path) else { continue }
            result.append(path)
        }
        return result
    }

    /// 없는 뿌리에서 위로 올라가는 최대 단계 (그 위는 넓은 폴더를 파일 단위로 보게 된다)
    nonisolated static let maxParentClimb = 2

    /// 뿌리 하나의 감시 경로: 있으면 그대로, 없으면 `maxParentClimb` 단계 안의 있는 부모. 홈 폴더와 그 위, /Volumes, / 는 감시하지 않는다
    /// (못 걸면 nil — 다음 reload 때 다시 본다).
    nonisolated static func watchablePath(for root: URL, home: URL) -> String? {
        var candidate = root.standardizedFileURL
        var climbs = 0
        while !FileManager.default.fileExists(atPath: candidate.path) {
            guard climbs < maxParentClimb, candidate.pathComponents.count > 1 else { return nil }
            candidate.deleteLastPathComponent()
            climbs += 1
        }
        let path = candidate.path
        let homePath = home.standardizedFileURL.path
        if path == "/" || path == "/Volumes" || path == homePath || homePath.hasPrefix(path.hasSuffix("/") ? path : path + "/") { return nil }
        return path
    }

    /// FSEvents 는 `/var/…`·`/tmp/…` 를 `/private/…` 로 알린다. 비교 전에 맞춘다.
    nonisolated static func normalized(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        return standardized.hasPrefix("/private/") ? String(standardized.dropFirst("/private".count)) : standardized
    }

    func start() {
        guard stream == nil else { return }
        let paths = Self.watchablePaths(for: roots)
        watchedPaths = paths
        guard !paths.isEmpty else {
            DebugLog.log("workflows: no folder to watch")
            return
        }
        // FSEvents 는 심볼릭 링크를 푼 경로로 알린다: 뿌리도 푼 경로를 함께 둔다 (Dropbox 등 링크 너머의 Alfred 설정 폴더)
        let rootList = roots.map(\.path)
        let rootPaths = Array(Set(rootList + rootList.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }))
        let box = Box(rootPaths: rootPaths)
        box.watcher = self
        self.box = box
        // 상자는 스트림이 쥐고(풀 때 release) 있어, 감시기가 stop 없이 사라져도 콜백이 해제된 메모리를 보지 않는다
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(box).toOpaque(),
            retain: nil, release: { info in
                if let info { Unmanaged<Box>.fromOpaque(info).release() }
            }, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            guard paths.prefix(count).contains(where: { WorkflowFolderWatcher.isRelevant($0, rootPaths: box.rootPaths) }) else { return }
            Task { @MainActor in box.watcher?.scheduleChange() }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags) else {
            Unmanaged.passUnretained(box).release() // 스트림이 받지 않았으니 위에서 쥔 것을 푼다
            DebugLog.log("workflows: cannot watch \(paths)")
            return
        }
        // 거르기는 메인 밖에서 (스크립트가 워크플로 폴더에 쓰는 파일마다 메인을 깨우지 않게), 관련 있을 때만 메인으로
        FSEventStreamSetDispatchQueue(stream, Self.eventQueue)
        FSEventStreamStart(stream)
        self.stream = stream
        DebugLog.log("workflows: watching \(paths.count) folder(s)")
    }

    func stop() {
        pending?.cancel()
        pending = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        box?.watcher = nil
        box = nil
    }

    private func scheduleChange() {
        guard stream != nil else { return }
        pending?.cancel()
        let debounce = self.debounce
        pending = Task { [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled, let self, self.stream != nil else { return }
            self.pending = nil
            self.onChange()
        }
    }
}
