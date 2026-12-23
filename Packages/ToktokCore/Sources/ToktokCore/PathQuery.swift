import Foundation

/// 파일 시스템 탐색 질의 (SPEC F-04 탐색, Alfred 관례): 입력이 `/`(루트)나 `~`(홈)로 시작하면 그 폴더의 내용을 목록으로 보인다.
/// 마지막 `/` 까지가 폴더, 그 뒤가 이름 접두 거르기 조각이다. 순수 값 계산이라 홈 경로는 부르는 쪽이 넘긴다.
///
/// 예: "~/Doc" → 폴더 "~/", 조각 "Doc" / "/Users/" → 폴더 "/Users/", 조각 "" / "~" → 폴더 "~/" (홈 내용).
/// `~` 뒤에는 `/` 가 와야 한다 ("~me" 는 탐색이 아니다). 조각이 `.` 으로 시작하면 숨김 파일도 보인다.
public struct PathQuery: Sendable, Equatable {
    /// 마지막 `/` 까지의 폴더 부분, 입력 표기 그대로 ("~/", "~/Documents/", "/", "/Users/"). `~` 만 쳤으면 "~/".
    public let folderInput: String
    /// 마지막 `/` 뒤의 조각 (이름 접두로 거른다)
    public let fragment: String

    public static func parse(_ raw: String) -> PathQuery? {
        guard let first = raw.first else { return nil }
        if first == "~" {
            if raw == "~" { return PathQuery(folderInput: "~/", fragment: "") }
            guard raw.dropFirst().first == "/" else { return nil }
        } else if first != "/" {
            return nil
        }
        guard let lastSlash = raw.lastIndex(of: "/") else { return nil }
        let afterSlash = raw.index(after: lastSlash)
        return PathQuery(folderInput: String(raw[..<afterSlash]), fragment: String(raw[afterSlash...]))
    }

    /// 폴더를 `~` 로 적었는지 (자동완성·상위 폴더도 같은 표기로 채운다)
    public var usesHomeShorthand: Bool { folderInput.hasPrefix("~") }

    /// 조각이 `.` 으로 시작하면 숨김 파일(이름이 `.` 으로 시작)도 보인다
    public var includesHidden: Bool { fragment.hasPrefix(".") }

    /// 폴더의 절대 경로 (`~` 확장, `.`·`..`·겹친 `/` 정리, 끝의 `/` 없음. 루트는 "/")
    public func folderPath(home: String) -> String {
        let expanded = usesHomeShorthand ? home + "/" + folderInput.dropFirst() : folderInput
        return Self.normalize(expanded)
    }

    /// 이름이 조각과 맞는지: 접두 (대소문자·발음 기호·전각 무시, NFC/NFD 무관). 한글은 자모로 풀어서도 비교해 조합 중인 글자("회ㅇ")도 맞는다.
    /// 조각에 `*` 가 있으면 와일드카드 (첫 조각은 이름 맨 앞). 빈 조각은 모두 맞는다.
    public func matches(_ name: String) -> Bool {
        guard !fragment.isEmpty else { return true }
        if let pattern = WildcardPattern(fragment) { return pattern.matches(name, anchored: true) }
        let target = name.precomposedStringWithCanonicalMapping
        let prefix = fragment.precomposedStringWithCanonicalMapping
        if Self.hasPrefix(target, prefix) { return true }
        guard prefix.contains(where: Self.isHangul) else { return false }
        return Self.hasPrefix(Hangul.decompose(target), Hangul.decompose(prefix))
    }

    /// 상위 폴더의 입력 (같은 표기, 조각은 버린다). 루트면 nil. 홈의 상위처럼 홈 밖으로 나가면 절대 경로로 적는다.
    public func parentInput(home: String) -> String? {
        let folder = folderPath(home: home)
        guard folder != "/" else { return nil }
        let parent = Self.normalize(folder + "/..")
        return Self.input(forFolder: parent, home: home, useHomeShorthand: usesHomeShorthand)
    }

    /// 폴더를 탐색 입력으로 적는다 (끝에 `/`). `useHomeShorthand` 면 홈 안의 경로를 `~` 로 줄인다.
    public static func input(forFolder path: String, home: String, useHomeShorthand: Bool) -> String {
        let written = display(path, home: home, useHomeShorthand: useHomeShorthand)
        return written.hasSuffix("/") ? written : written + "/"
    }

    /// 파일을 탐색 입력으로 적는다 (끝에 `/` 없음)
    public static func input(forFile path: String, home: String, useHomeShorthand: Bool) -> String {
        display(path, home: home, useHomeShorthand: useHomeShorthand)
    }

    /// 절대 경로로 정리한다: 겹친 `/`·`.` 제거, `..` 는 한 단계 위로(루트 위로는 가지 않는다), 끝의 `/` 없음. 루트는 "/".
    public static func normalize(_ path: String) -> String {
        var components: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": _ = components.popLast()
            default: components.append(component)
            }
        }
        return "/" + components.joined(separator: "/")
    }

    private static func display(_ path: String, home: String, useHomeShorthand: Bool) -> String {
        let normalized = normalize(path)
        guard useHomeShorthand else { return normalized }
        let homePath = normalize(home)
        if normalized == homePath { return "~/" }
        guard homePath != "/", normalized.hasPrefix(homePath + "/") else { return normalized }
        return "~" + normalized.dropFirst(homePath.count)
    }

    private static func hasPrefix(_ text: String, _ prefix: String) -> Bool {
        text.range(of: prefix, options: WildcardPattern.compareOptions.union(.anchored)) != nil
    }

    private static func isHangul(_ character: Character) -> Bool {
        Hangul.isSyllable(character) || Hangul.isConsonantJamo(character)
            || character.unicodeScalars.allSatisfy { (0x3131...0x318E).contains($0.value) }
    }
}

/// 폴더 안의 항목 하나 (탐색 목록의 거르기·정렬 입력)
public struct DirectoryEntry: Sendable, Equatable {
    public var name: String
    /// 패키지가 아닌 보통 폴더 (↩ 로 들어간다)
    public var isFolder: Bool
    public var created: Date?
    public var modified: Date?
    /// macOS 숨김 플래그(UF_HIDDEN, Finder 가 감추는 `/usr`·`~/Library` 등). 이름이 `.` 으로 시작하는 것과 따로 본다.
    public var isHidden: Bool

    public init(name: String, isFolder: Bool, created: Date? = nil, modified: Date? = nil, isHidden: Bool = false) {
        self.name = name
        self.isFolder = isFolder
        self.created = created
        self.modified = modified
        self.isHidden = isHidden
    }
}

/// 탐색 목록 정렬 기준 (설정)
public enum DirectorySortOrder: String, CaseIterable, Sendable {
    /// 이름 (Finder 처럼 숫자를 값으로: file2 < file10)
    case name
    /// 만든 날짜 (최근 것부터)
    case created
    /// 고친 날짜 (최근 것부터)
    case modified
}

/// 폴더 내용 → 보일 항목: 숨김 거르기, 조각 거르기, 정렬. 순수 함수.
public enum DirectoryListing {
    /// - 숨김 파일(이름이 `.` 으로 시작)은 `showsHidden`(설정)이거나 조각이 `.` 으로 시작할 때만.
    /// - 숨김 플래그 항목(`isHidden`: `/usr`, `~/Library`)도 같지만, 조각을 쳐서 이름이 맞으면 보인다 ("/us" → usr).
    ///   이름이 `.` 으로 시작하지 않아 `.` 조각으로는 닿을 수 없기 때문이다.
    /// - 조각 접두(`PathQuery.matches`)로 거른 뒤 `sorted` 로 정렬한다.
    public static func entries(
        _ all: [DirectoryEntry],
        matching query: PathQuery,
        showsHidden: Bool,
        order: DirectorySortOrder,
        foldersFirst: Bool
    ) -> [DirectoryEntry] {
        let includesHidden = showsHidden || query.includesHidden
        let visible = all.filter { entry in
            guard query.matches(entry.name) else { return false }
            if includesHidden { return true }
            if entry.name.hasPrefix(".") { return false }
            return !entry.isHidden || !query.fragment.isEmpty
        }
        return sorted(visible, order: order, foldersFirst: foldersFirst)
    }

    /// 이름순은 오름차순, 날짜순은 최근 것부터 (날짜 없는 항목은 뒤, 같으면 이름순). `foldersFirst` 면 폴더 묶음이 먼저.
    public static func sorted(_ entries: [DirectoryEntry], order: DirectorySortOrder, foldersFirst: Bool) -> [DirectoryEntry] {
        entries.sorted { lhs, rhs in
            if foldersFirst, lhs.isFolder != rhs.isFolder { return lhs.isFolder }
            switch order {
            case .name:
                break
            case .created, .modified:
                let left = order == .created ? lhs.created : lhs.modified
                let right = order == .created ? rhs.created : rhs.modified
                if left != right {
                    guard let left else { return false }
                    guard let right else { return true }
                    return left > right
                }
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
