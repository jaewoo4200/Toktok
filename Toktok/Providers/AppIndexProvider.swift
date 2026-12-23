import AppKit
import CoreServices
import Observation
import ToktokCore

/// F-03 앱 검색. `settings.resolvedAppScopes` 아래의 .app / .prefPane 을 메모리에 색인하고 FuzzyMatcher 로 후보를 고른다.
///
/// 계약:
/// - `.default` 모드와 `.files` 모드 모두 응답한다 (앱은 파일 검색에서도 나와야 자연스럽다). `.keyword` 모드와 `in ` 내용 검색은 빈 배열.
/// - SearchItem.id = "app:" + 번들 경로. kind = .application / .preferencePane. kindPriority 100 / 90.
/// - matchKeys: 표시 이름(현지화 포함), 파일 이름(확장자 제외), 번들 영문 이름, 각각의 Hangul.chosungString (한글 포함 시).
/// - 색인은 백그라운드에서 만들고, 변경 감시(DispatchSource 또는 FSEvents)로 앱 설치/삭제 시 재색인한다. 재색인은 합쳐서(coalesce) 1초에 한 번 이하.
/// - 응답 시간 목표: 메모리 색인 기준 50ms 이내 (N-01).
@MainActor
final class AppIndexProvider: SearchProvider {
    let id = "apps"
    private let settings: SettingsStore

    /// 현재 발행된 색인. 메인 액터에서만 바뀐다.
    private var items: [SearchItem] = []
    /// 가장 최근에 시작한 색인 작업. 더 새 작업이 시작되면 이전 작업은 취소되고 결과를 버린다.
    private var buildTask: Task<Void, Never>?
    private var buildGeneration = 0
    /// 파일 시스템 이벤트로 예약된 재색인 (1초 합치기)
    private var scheduledReindex: Task<Void, Never>?
    private var watchers: [DirectoryWatcher] = []

    init(settings: SettingsStore) {
        self.settings = settings
        observeScopeChanges()
    }

    func warmUp() async {
        if buildTask == nil { startBuild() }
        await waitForLatestBuild()
    }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        if buildTask == nil { startBuild() }
        if case .keyword = query.mode { return [] }
        // `in ` 내용 검색은 파일 내용만, `tags ` 는 Finder 태그만 본다 (앱 이름이 맞아도 내놓지 않는다. 태그 붙은 앱은 Spotlight 가 찾는다)
        if query.fileMatch == .contents || query.fileMatch == .tags { return [] }
        guard !query.isEmpty, limit > 0, !items.isEmpty else { return [] }

        // 와일드카드 `*`("saf*", "vis*code"): `*` 를 뺀 글자로 퍼지 매칭하고, 조각이 순서대로 든 이름만 남긴다. 계산기 수식("2*3")은 그대로.
        let patterns = Self.wildcardPatterns(in: query)
        let variants = QueryVariants.expand(patterns.isEmpty ? query.text : WildcardPattern.strippingWildcards(query.text)).all
        var hits: [(item: SearchItem, score: Double)] = []
        for (index, item) in items.enumerated() {
            if index & 255 == 0, Task.isCancelled { return [] }
            var best: Double?
            for variant in variants {
                if let match = FuzzyMatcher.bestMatch(variant, keys: item.matchKeys),
                   match.score > (best ?? -1) {
                    best = match.score
                }
            }
            guard let best else { continue }
            if patterns.allSatisfy({ pattern in item.matchKeys.contains { pattern.matches($0, anchored: false) } }) {
                hits.append((item, best))
            }
        }

        hits.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.item.kindPriority != rhs.item.kindPriority { return lhs.item.kindPriority > rhs.item.kindPriority }
            return lhs.item.title.utf16.count < rhs.item.title.utf16.count
        }
        return hits.prefix(limit).map(\.item)
    }

    /// 검색어의 와일드카드 토큰들 (없거나 계산기 수식이면 빈 배열)
    nonisolated static func wildcardPatterns(in query: ParsedQuery) -> [WildcardPattern] {
        guard WildcardPattern.containsWildcard(query.text), !Calculator.isLikelyExpression(query.text) else { return [] }
        return query.text.split(whereSeparator: \.isWhitespace).compactMap { WildcardPattern(String($0)) }.filter { !$0.pieces.isEmpty }
    }

    /// 강제 재색인 (설정 변경, 메뉴에서 호출)
    func reindex() async {
        scheduledReindex?.cancel()
        scheduledReindex = nil
        startBuild()
        await waitForLatestBuild()
    }

    // MARK: - 색인 작업

    /// 새 색인 작업을 시작한다. 스캔은 메인 스레드 밖에서, 발행은 메인 액터에서 한다.
    private func startBuild() {
        buildTask?.cancel()
        buildGeneration &+= 1
        let generation = buildGeneration
        let scopes = settings.resolvedAppScopes

        buildTask = Task { [weak self] in
            let scan = Task.detached(priority: .utility) { AppScanner.scan(scopes: scopes) }
            let scanned = await withTaskCancellationHandler {
                await scan.value
            } onCancel: {
                scan.cancel()
            }
            guard let self, generation == self.buildGeneration else { return }
            self.items = scanned
            self.watchScopes(scopes)
        }
    }

    /// 진행 중인 마지막 색인 작업이 끝날 때까지 기다린다. 기다리는 사이 새 작업이 시작되면 그것도 기다린다.
    private func waitForLatestBuild() async {
        while let task = buildTask {
            await task.value
            if task == buildTask { return }
        }
    }

    /// 파일 시스템 이벤트를 1초 단위로 합쳐 재색인한다.
    private func scheduleReindex() {
        guard scheduledReindex == nil else { return }
        scheduledReindex = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.scheduledReindex = nil
            self.startBuild()
        }
    }

    /// 색인한 범위 폴더마다 감시자를 새로 건다. 폴더가 지워졌다 다시 생긴 경우도 새 파일 디스크립터로 따라간다.
    private func watchScopes(_ scopes: [String]) {
        watchers = scopes.compactMap { path in
            DirectoryWatcher(path: path) { [weak self] in self?.scheduleReindex() }
        }
    }

    /// `settings.appScopes` 가 바뀌면 재색인한다. onChange 는 한 번만 불리므로 매번 다시 등록한다.
    private func observeScopeChanges() {
        withObservationTracking {
            _ = settings.appScopes
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeScopeChanges()
                self.scheduleReindex()
            }
        }
    }
}

// MARK: - 폴더 감시

/// 폴더 하나의 항목 변경(.write) 감시. 해제되면 DispatchSource 를 취소하고 파일 디스크립터를 닫는다.
private final class DirectoryWatcher {
    private let source: DispatchSourceFileSystemObject

    init?(path: String, onChange: @escaping @MainActor @Sendable () -> Void) {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename],
            queue: .main
        )
        source.setEventHandler {
            MainActor.assumeIsolated { onChange() }
        }
        source.setCancelHandler {
            close(descriptor)
        }
        source.resume()
    }

    deinit {
        source.cancel()
    }
}

// MARK: - 스캔 (메인 스레드 밖에서 실행되는 순수 함수들)

struct AppScanner {
    private static let resourceKeys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
    private static let nameKeys = ["CFBundleDisplayName", "CFBundleName"]

    /// 현지화 이름을 더 읽을 언어 코드 (사용자 선호 언어 앞쪽 3개, 예: ["en", "ko"]).
    /// 영어 UI 에서도 "계산기", "ㄱㅅㄱ" 으로 찾을 수 있게 한다.
    private let languages: [String]
    private var seen = Set<String>()
    private var items: [SearchItem] = []

    /// 범위 폴더들을 훑어 .app / .prefPane 항목을 만든다. 번들 안으로는 내려가지 않고 숨김 폴더는 건너뛴다.
    /// 일반 폴더는 깊이 3, Homebrew `Cellar` 는 깊이 4 까지 본다. 취소되면 그때까지 모은 것을 돌려준다.
    /// `.skipsHiddenFiles` 는 쓰지 않는다: /Applications/Safari.app 은 hidden 플래그가 붙은 심볼릭 링크라 함께 빠지기 때문이다.
    /// 그래서 `.` 으로 시작하는 이름은 직접 거르고, hidden 플래그는 폴더로 내려갈 때만 따진다.
    static func scan(scopes: [String]) -> [SearchItem] {
        var languages: [String] = []
        for identifier in Locale.preferredLanguages.prefix(3) {
            let code = String(identifier.prefix { $0 != "-" && $0 != "_" })
            if !code.isEmpty, !languages.contains(code) { languages.append(code) }
        }

        var scanner = AppScanner(languages: languages)
        for scope in scopes {
            if Task.isCancelled { break }
            let maxDepth = (scope as NSString).lastPathComponent == "Cellar" ? 4 : 3
            scanner.walk(URL(fileURLWithPath: scope, isDirectory: true), depth: 1, maxDepth: maxDepth)
        }
        return scanner.items
    }

    private init(languages: [String]) {
        self.languages = languages
    }

    private mutating func walk(_ directory: URL, depth: Int, maxDepth: Int) {
        guard !Task.isCancelled,
              let children = try? FileManager.default.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: Self.resourceKeys,
                  options: []
              )
        else { return }

        for child in children where !child.lastPathComponent.hasPrefix(".") {
            let path = Self.filePath(of: child)
            if let kind = Self.bundleKind(forExtension: child.pathExtension) {
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                   isDirectory.boolValue,
                   seen.insert(path).inserted {
                    items.append(makeItem(path: path, kind: kind))
                }
                continue
            }
            guard depth < maxDepth,
                  let values = try? child.resourceValues(forKeys: Set(Self.resourceKeys)),
                  values.isDirectory == true,
                  values.isPackage != true,
                  values.isHidden != true
            else { continue }
            walk(child, depth: depth + 1, maxDepth: maxDepth)
        }
    }

    private static func bundleKind(forExtension ext: String) -> ItemKind? {
        switch ext.lowercased() {
        case "app": .application
        case "prefpane": .preferencePane
        default: nil
        }
    }

    /// 디렉터리 URL 의 끝 `/` 를 뗀 파일 시스템 경로
    private static func filePath(of url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private func makeItem(path: String, kind: ItemKind) -> SearchItem {
        let fileName = (path as NSString).lastPathComponent
        let ext = (fileName as NSString).pathExtension
        let baseName = (fileName as NSString).deletingPathExtension

        var title = FileManager.default.displayName(atPath: path)
        if !ext.isEmpty, title.lowercased().hasSuffix("." + ext.lowercased()) {
            title = String(title.dropLast(ext.count + 1))
        }
        if title.isEmpty { title = baseName }
        title = title.precomposedStringWithCanonicalMapping

        let parent = (path as NSString).deletingLastPathComponent
        let subtitle = parent == "/Applications" ? nil : (path as NSString).abbreviatingWithTildeInPath

        return SearchItem(
            id: "app:" + path,
            title: title,
            subtitle: subtitle,
            kind: kind,
            path: path,
            matchKeys: Self.matchKeys(for: [title, baseName] + Self.infoPlistNames(at: path) + localizedNames(at: path) + Self.alternateNames(at: path)),
            icon: .fileAtPath(path),
            kindPriority: kind == .application ? 100 : 90
        )
    }

    /// Info.plist 의 CFBundleDisplayName, CFBundleName. Bundle() 대신 plist 만 직접 읽어 빠르게 처리한다.
    private static func infoPlistNames(at bundlePath: String) -> [String] {
        for relative in ["Contents/Info.plist", "Info.plist"] {
            let plistPath = (bundlePath as NSString).appendingPathComponent(relative)
            guard let data = FileManager.default.contents(atPath: plistPath) else { continue }
            return names(in: dictionary(from: data))
        }
        return []
    }

    /// Spotlight 의 대체 이름(kMDItemAlternateNames). 예: System Settings → "Preferences", "Settings", "System Preferences".
    /// Alfred 가 "pref" 로 시스템 설정을 찾는 것과 같은 경험을 위해 색인에 넣는다. 메타데이터가 없으면 빈 배열.
    private static func alternateNames(at bundlePath: String) -> [String] {
        guard let item = MDItemCreate(kCFAllocatorDefault, bundlePath as CFString),
              let names = MDItemCopyAttribute(item, "kMDItemAlternateNames" as CFString) as? [String] else { return [] }
        return names.map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
    }

    /// 선호 언어별 현지화 이름. macOS 14+ 시스템 앱은 InfoPlist.loctable(언어 → 사전) 하나에,
    /// 그 밖의 앱은 `<언어>.lproj/InfoPlist.strings` 에 들어 있다.
    private func localizedNames(at bundlePath: String) -> [String] {
        let resources = (bundlePath as NSString).appendingPathComponent("Contents/Resources")
        if let data = FileManager.default.contents(atPath: (resources as NSString).appendingPathComponent("InfoPlist.loctable")) {
            let table = Self.dictionary(from: data)
            return languages.flatMap { Self.names(in: table?[$0] as? [String: Any]) }
        }
        return languages.flatMap { language in
            let stringsPath = (resources as NSString).appendingPathComponent("\(language).lproj/InfoPlist.strings")
            return FileManager.default.contents(atPath: stringsPath).map { Self.names(in: Self.dictionary(from: $0)) } ?? []
        }
    }

    /// plist(XML/바이너리) 또는 .strings(UTF-8/UTF-16) 데이터를 사전으로 읽는다.
    private static func dictionary(from data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private static func names(in dictionary: [String: Any]?) -> [String] {
        guard let dictionary else { return [] }
        return nameKeys.compactMap { key in
            guard let name = dictionary[key] as? String, !name.contains("$(") else { return nil }
            return name
        }
    }

    /// 이름들을 NFC 로 맞추고 대소문자 무시로 중복 제거한 뒤, 한글 음절이 든 이름의 초성 문자열을 덧붙인다.
    private static func matchKeys(for names: [String]) -> [String] {
        var seen = Set<String>()
        var keys: [String] = []
        for name in names {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            guard !key.isEmpty, seen.insert(key.lowercased()).inserted else { continue }
            keys.append(key)
        }
        // 한글 키에는 초성 문자열과 자모 분해형을 덧붙인다 (초성 검색, 입력기 조합 중간 상태 매칭)
        let auxiliary = keys.flatMap(QueryVariants.hangulAuxiliaryKeys(for:)).filter { seen.insert($0.lowercased()).inserted }
        return keys + auxiliary
    }
}
