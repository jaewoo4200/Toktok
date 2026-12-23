import Foundation
import Testing
@testable import ToktokCore

@Suite("BookmarkParser")
struct BookmarkTests {
    private func leaf(_ title: String?, _ url: String) -> [String: Any] {
        var node: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": url]
        if let title { node["URIDictionary"] = ["title": title] }
        return node
    }

    private func list(_ title: String, _ children: [[String: Any]]) -> [String: Any] {
        ["WebBookmarkType": "WebBookmarkTypeList", "Title": title, "Children": children]
    }

    private func safariData(_ children: [[String: Any]], format: PropertyListSerialization.PropertyListFormat = .binary) throws -> Data {
        let root: [String: Any] = ["WebBookmarkFileVersion": 1, "Children": children]
        return try PropertyListSerialization.data(fromPropertyList: root, format: format, options: 0)
    }

    @Test func safariFoldersAndLeaves() throws {
        let data = try safariData([
            ["WebBookmarkType": "WebBookmarkTypeProxy", "Title": "History"],
            list("BookmarksBar", [
                leaf("GitHub", "https://github.com/"),
                list("개발", [leaf("Swift", "https://swift.org/documentation/")]),
            ]),
            list("BookmarksMenu", [leaf("Apple", "https://www.apple.com/kr/")]),
            list("com.apple.ReadingList", [leaf("나중에 읽기", "https://example.com/post")]),
        ])
        let bookmarks = try BookmarkParser.parseSafari(data)
        #expect(bookmarks.map(\.title) == ["GitHub", "Swift", "Apple", "나중에 읽기"])
        #expect(bookmarks[0].folders == ["즐겨찾기"])
        #expect(bookmarks[1].folders == ["즐겨찾기", "개발"])
        #expect(bookmarks[2].folders == ["북마크 메뉴"])
        #expect(bookmarks[3].folders == ["읽기 목록"])
        #expect(bookmarks.allSatisfy { $0.source == .safari && $0.profile == nil })
    }

    @Test func safariXMLPlistAlsoWorks() throws {
        let data = try safariData([list("BookmarksBar", [leaf("A", "https://a.test/")])], format: .xml)
        #expect(try BookmarkParser.parseSafari(data).map(\.url) == ["https://a.test/"])
    }

    @Test func safariSkipsBookmarkletsAndUsesHostForMissingTitle() throws {
        let data = try safariData([
            list("BookmarksBar", [
                leaf("북마클릿", "javascript:alert(1)"),
                leaf(nil, "https://www.naver.com/"),
                leaf("  ", "http://example.org/x"),
            ]),
        ])
        let bookmarks = try BookmarkParser.parseSafari(data)
        #expect(bookmarks.map(\.title) == ["naver.com", "example.org"])
    }

    @Test func invalidDataThrows() {
        #expect(throws: BookmarkParseError.invalidFormat) { try BookmarkParser.parseSafari(Data("nope".utf8)) }
        #expect(throws: BookmarkParseError.invalidFormat) { try BookmarkParser.parseChrome(Data("{}".utf8)) }
        #expect(throws: BookmarkParseError.invalidFormat) { try BookmarkParser.parseChrome(Data("[1,2]".utf8)) }
    }

    private let chromeJSON = """
    {
      "checksum": "x",
      "roots": {
        "bookmark_bar": {"name": "Bookmarks bar", "type": "folder", "children": [
          {"type": "url", "name": "NAVER", "url": "http://www.naver.com/"},
          {"type": "folder", "name": "업무", "children": [
            {"type": "url", "name": "Jira", "url": "https://jira.example.com/board"},
            {"type": "folder", "name": "", "children": [{"type": "url", "name": "빈 폴더 안", "url": "https://deep.test/"}]}
          ]}
        ]},
        "other": {"name": "Other bookmarks", "type": "folder", "children": [
          {"type": "url", "name": "", "url": "https://www.youtube.com/watch?v=1"},
          {"type": "url", "name": "bad", "url": "chrome://settings"}
        ]},
        "synced": {"name": "Mobile bookmarks", "type": "folder", "children": []}
      },
      "version": 1
    }
    """

    @Test func chromeFoldersAndProfile() throws {
        let bookmarks = try BookmarkParser.parseChrome(Data(chromeJSON.utf8), profile: "Profile 1")
        #expect(bookmarks.map(\.title) == ["NAVER", "Jira", "빈 폴더 안", "youtube.com"])
        #expect(bookmarks[0].folders == ["북마크바"])
        #expect(bookmarks[1].folders == ["북마크바", "업무"])
        #expect(bookmarks[2].folders == ["북마크바", "업무"])
        #expect(bookmarks[3].folders == ["기타 북마크"])
        #expect(bookmarks.allSatisfy { $0.source == .chrome && $0.profile == "Profile 1" })
    }

    @Test func hostDropsWWW() {
        #expect(Bookmark(title: "", url: "https://www.github.com/x", source: .chrome).host == "github.com")
        #expect(Bookmark(title: "", url: "https://docs.swift.org", source: .chrome).host == "docs.swift.org")
        #expect(Bookmark(title: "", url: "not a url", source: .chrome).host == nil)
    }

    @Test func deduplicatesPerSourceAndURL() {
        let a = Bookmark(title: "A", url: "https://a.test/", folders: ["x"], source: .chrome)
        let a2 = Bookmark(title: "A 다른 폴더", url: "https://a.test/", folders: ["y"], source: .chrome)
        let safariA = Bookmark(title: "A", url: "https://a.test/", source: .safari)
        let result = BookmarkParser.deduplicated([a, a2, safariA])
        #expect(result == [a, safariA])
    }
}
