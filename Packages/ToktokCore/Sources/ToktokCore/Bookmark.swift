import Foundation

/// 북마크를 읽어 온 브라우저
public enum BookmarkSource: String, Codable, Sendable, CaseIterable, Hashable {
    case safari
    case chrome

    public var displayName: String {
        switch self {
        case .safari: return "Safari"
        case .chrome: return "Chrome"
        }
    }
}

/// 브라우저 북마크 하나 (Alfred Web Bookmarks 대응)
public struct Bookmark: Codable, Sendable, Hashable {
    public var title: String
    public var url: String
    /// 바깥 폴더부터 차례로 (예: ["즐겨찾기", "개발"])
    public var folders: [String]
    public var source: BookmarkSource
    /// Chrome 프로필 폴더 이름 ("Default", "Profile 1"). Safari 는 nil.
    public var profile: String?

    public init(title: String, url: String, folders: [String] = [], source: BookmarkSource, profile: String? = nil) {
        self.title = title
        self.url = url
        self.folders = folders
        self.source = source
        self.profile = profile
    }

    /// 앞의 "www." 를 뗀 호스트 (예: "github.com"). URL 이 아니면 nil.
    public var host: String? {
        guard let host = URL(string: url)?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

public enum BookmarkParseError: Error, Equatable {
    /// 파일 형식이 예상과 다르다 (plist/JSON 이 아니거나 최상위 구조가 없음)
    case invalidFormat
}

/// 브라우저 북마크 파일 해석. 순수 함수 (파일 읽기는 호출자가 한다).
///
/// - Safari: `~/Library/Safari/Bookmarks.plist` (이진 plist). `WebBookmarkTypeList` 는 폴더, `WebBookmarkTypeLeaf` 는 북마크
///   (`URLString`, `URIDictionary.title`). 방문 기록 프록시(`WebBookmarkTypeProxy`)는 건너뛴다.
///   최상위 폴더 이름은 사람이 읽는 이름으로 바꾼다: BookmarksBar → 즐겨찾기, BookmarksMenu → 북마크 메뉴, com.apple.ReadingList → 읽기 목록.
/// - Chrome: `~/Library/Application Support/Google/Chrome/<프로필>/Bookmarks` (JSON). `roots` 아래 `bookmark_bar`, `other`, `synced` 를
///   차례로 읽는다 (`type` "folder" / "url").
/// - 공통: http/https/file 이 아닌 주소(`javascript:` 북마클릿 등)는 뺀다. 제목이 비어 있으면 호스트(없으면 URL)를 제목으로 쓴다.
public enum BookmarkParser {
    public static func parseSafari(_ data: Data) throws -> [Bookmark] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw BookmarkParseError.invalidFormat
        }
        var result: [Bookmark] = []
        collectSafari(root, folders: [], depth: 0, into: &result)
        return result
    }

    public static func parseChrome(_ data: Data, profile: String? = nil) throws -> [Bookmark] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any] else {
            throw BookmarkParseError.invalidFormat
        }
        var result: [Bookmark] = []
        for key in ["bookmark_bar", "other", "synced"] {
            guard let node = roots[key] as? [String: Any] else { continue }
            let name = chromeRootNames[key] ?? (node["name"] as? String ?? key)
            for child in node["children"] as? [[String: Any]] ?? [] {
                collectChrome(child, folders: [name], profile: profile, depth: 1, into: &result)
            }
        }
        return result
    }

    /// 같은 브라우저·같은 주소는 처음 것만 남긴다 (Chrome 의 여러 폴더에 같은 북마크가 흔하다)
    public static func deduplicated(_ bookmarks: [Bookmark]) -> [Bookmark] {
        var seen = Set<String>()
        return bookmarks.filter { seen.insert("\($0.source.rawValue)|\($0.profile ?? "")|\($0.url)").inserted }
    }

    // MARK: - 내부

    /// 폴더가 비정상적으로 깊을 때(순환 참조 등) 멈추는 깊이
    private static let maxDepth = 64

    private static let safariRootNames: [String: String] = [
        "BookmarksBar": "즐겨찾기",
        "BookmarksMenu": "북마크 메뉴",
        "com.apple.ReadingList": "읽기 목록",
    ]

    private static let chromeRootNames: [String: String] = [
        "bookmark_bar": "북마크바",
        "other": "기타 북마크",
        "synced": "모바일 북마크",
    ]

    private static let allowedSchemes: Set<String> = ["http", "https", "file"]

    private static func collectSafari(_ node: [String: Any], folders: [String], depth: Int, into result: inout [Bookmark]) {
        guard depth <= maxDepth else { return }
        switch node["WebBookmarkType"] as? String {
        case "WebBookmarkTypeLeaf":
            guard let url = node["URLString"] as? String else { return }
            let title = (node["URIDictionary"] as? [String: Any])?["title"] as? String ?? node["Title"] as? String ?? ""
            if let bookmark = makeBookmark(title: title, url: url, folders: folders, source: .safari, profile: nil) {
                result.append(bookmark)
            }
        case "WebBookmarkTypeProxy":
            return
        default:
            // 최상위(타입 없음)와 폴더(WebBookmarkTypeList)
            var path = folders
            if depth > 0, let title = node["Title"] as? String, !title.isEmpty {
                path.append(depth == 1 ? (safariRootNames[title] ?? title) : title)
            }
            for child in node["Children"] as? [[String: Any]] ?? [] {
                collectSafari(child, folders: path, depth: depth + 1, into: &result)
            }
        }
    }

    private static func collectChrome(_ node: [String: Any], folders: [String], profile: String?, depth: Int, into result: inout [Bookmark]) {
        guard depth <= maxDepth else { return }
        switch node["type"] as? String {
        case "url":
            guard let url = node["url"] as? String else { return }
            if let bookmark = makeBookmark(title: node["name"] as? String ?? "", url: url, folders: folders, source: .chrome, profile: profile) {
                result.append(bookmark)
            }
        case "folder":
            let name = node["name"] as? String ?? ""
            let path = name.isEmpty ? folders : folders + [name]
            for child in node["children"] as? [[String: Any]] ?? [] {
                collectChrome(child, folders: path, profile: profile, depth: depth + 1, into: &result)
            }
        default:
            return
        }
    }

    private static func makeBookmark(title: String, url: String, folders: [String], source: BookmarkSource, profile: String?) -> Bookmark? {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = URL(string: trimmedURL)?.scheme?.lowercased(), allowedSchemes.contains(scheme) else { return nil }
        var bookmark = Bookmark(title: title.trimmingCharacters(in: .whitespacesAndNewlines), url: trimmedURL, folders: folders, source: source, profile: profile)
        if bookmark.title.isEmpty { bookmark.title = bookmark.host ?? trimmedURL }
        return bookmark
    }
}
