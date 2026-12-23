import Foundation
import Testing
@testable import ToktokCore

@Suite("URLDetector")
struct URLDetectorTests {
    @Test(arguments: [
        ("google.co.uk", "https://google.co.uk"),
        ("naver.com", "https://naver.com"),
        ("naver.com/abc", "https://naver.com/abc"),
        ("Naver.COM", "https://Naver.COM"),
        ("www.apple.com", "https://www.apple.com"),
        ("github.io", "https://github.io"),
        ("example.com:8080/path?q=1#top", "https://example.com:8080/path?q=1#top"),
        ("https://www.alfredapp.com/help/", "https://www.alfredapp.com/help/"),
        ("http://localhost:3000", "http://localhost:3000"),
        ("ftp://files.example.org", "ftp://files.example.org"),
        ("localhost:3000", "http://localhost:3000"),
        ("localhost/admin", "http://localhost/admin"),
        ("192.168.0.1:8080", "http://192.168.0.1:8080"),
        ("10.0.0.1/admin", "http://10.0.0.1/admin"),
        ("claude.ai/new", "https://claude.ai/new"),
        ("www.example.md", "https://www.example.md"),
        ("google.co.in", "https://google.co.in"),
        ("sub-domain.example.kr", "https://sub-domain.example.kr"),
    ])
    func detectsURLs(text: String, expected: String) {
        #expect(URLDetector.url(from: text)?.absoluteString == expected)
    }

    @Test func encodesNonASCIIPaths() {
        let url = URLDetector.url(from: "namu.wiki/w/사과")
        #expect(url?.host == "namu.wiki")
        #expect(url?.absoluteString == "https://namu.wiki/w/%EC%82%AC%EA%B3%BC")
    }

    @Test(arguments: [
        // 파일 이름 (확장자가 TLD 가 아니거나, 확장자와 겹치는 TLD 인데 경로가 없음)
        "report.pdf", "node.js", "Info.plist", "index.html", "photo.jpg", "README.md", "main.py", "Safari.app", "archive.zip",
        "setup.sh", "logo.ai", "claude.ai", "video.mov", "config.h.in",
        // 숫자·버전·약어
        "1.2.3", "v1.2", "3.14", "1+2", "e.g.", "U.S.", "a.b",
        // 공백, 이메일, 이상한 모양
        "naver com", "go to naver.com", "user@example.com", "naver.com.", ".com", "-a.com", "a-.com", "a..com",
        "localhost", "192.168.0.1", "999.1.1.1:80",
        "javascript://alert(1)", "file:///etc/hosts", "https://", "naver.com:port",
        "", "   ", "사과.com", "Mr.Kim",
    ])
    func rejectsNonURLs(text: String) {
        #expect(URLDetector.url(from: text) == nil, "\(text)")
    }

    @Test func trimsSurroundingWhitespace() {
        #expect(URLDetector.url(from: "  naver.com  ")?.absoluteString == "https://naver.com")
    }

    @Test func rejectsVeryLongText() {
        let long = "a" + String(repeating: "b", count: URLDetector.maxLength) + ".com"
        #expect(URLDetector.url(from: long) == nil)
    }

    @Test func moreFileExtensionsAndPathSchemes() {
        for text in ["main.tf", "book.mobi", "project.pro", "kernel.cu", "notes.info", "messages.mo", "song.au", "notebook.one"] {
            #expect(URLDetector.url(from: text) == nil, "\(text)")
        }
        #expect(URLDetector.url(from: "example.info/about")?.absoluteString == "https://example.info/about")
        #expect(URLDetector.url(from: "google.com.au")?.absoluteString == "https://google.com.au")
        // 경로 안의 :// 는 scheme 이 아니다
        #expect(URLDetector.url(from: "web.archive.org/web/2020/https://example.com")?.host == "web.archive.org")
    }

}

@Suite("URLHistory")
struct URLHistoryTests {
    private let day: TimeInterval = 24 * 60 * 60
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func recordsMostRecentFirstAndCountsRepeats() {
        var history = URLHistory()
        history.record("https://naver.com", at: start)
        history.record("https://apple.com", at: start.addingTimeInterval(10))
        history.record("https://naver.com", at: start.addingTimeInterval(20))
        #expect(history.entries.map(\.url) == ["https://naver.com", "https://apple.com"])
        #expect(history.entries.first?.count == 2)
        #expect(history.entries.first?.lastOpened == start.addingTimeInterval(20))
    }

    @Test func matchesByPrefixWithoutSchemeOrWWW() {
        var history = URLHistory()
        history.record("https://www.naver.com/abc", at: start)
        history.record("https://news.naver.com", at: start.addingTimeInterval(1))
        history.record("http://localhost:3000", at: start.addingTimeInterval(2))
        #expect(history.matches("nav").map(\.url) == ["https://www.naver.com/abc"])
        #expect(history.matches("NAVER.com/a").map(\.url) == ["https://www.naver.com/abc"])
        #expect(history.matches("https://www.nav").map(\.url) == ["https://www.naver.com/abc"])
        #expect(history.matches("news").map(\.url) == ["https://news.naver.com"])
        #expect(history.matches("local").map(\.url) == ["http://localhost:3000"])
        #expect(history.matches("abc").isEmpty)
        #expect(history.matches("").isEmpty)
        #expect(history.entries.first?.display == "localhost:3000")
    }

    @Test func pruneRemoveAndClear() {
        var history = URLHistory()
        history.record("https://old.example.com", at: start)
        history.record("https://new.example.com", at: start.addingTimeInterval(40 * day))
        let prunedOld = history.prune(olderThan: start.addingTimeInterval(40 * day - URLHistoryRetention.month.interval))
        #expect(prunedOld == ["https://old.example.com"])
        #expect(history.entries.map(\.url) == ["https://new.example.com"])
        let prunedAgain = history.prune(olderThan: start)
        #expect(prunedAgain.isEmpty)
        let removed = history.remove("https://new.example.com")
        let removedAgain = history.remove("https://new.example.com")
        #expect(removed)
        #expect(!removedAgain)
        history.record("https://a.example.com", at: start)
        history.removeAll()
        #expect(history.entries.isEmpty)
    }

    @Test func keepsAtMostMaxEntries() {
        var history = URLHistory()
        for index in 0..<(URLHistory.maxEntries + 5) {
            history.record("https://site\(index).example.com", at: start.addingTimeInterval(Double(index)))
        }
        #expect(history.entries.count == URLHistory.maxEntries)
        #expect(history.entries.first?.url == "https://site\(URLHistory.maxEntries + 4).example.com")
    }

    @Test func retentionIntervalsGrow() {
        let intervals = URLHistoryRetention.allCases.map(\.interval)
        #expect(intervals == intervals.sorted())
        #expect(URLHistoryRetention.week.interval == 7 * day)
    }

    @Test func roundTripsThroughJSON() throws {
        var history = URLHistory()
        history.record("https://naver.com", at: start)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(URLHistory.self, from: encoder.encode(history))
        #expect(decoded == history)
    }

    @Test func userInfoIsNeverRecorded() {
        #expect(URLHistory.withoutUserInfo("smb://user:secret@nas.local/share") == "smb://nas.local/share")
        #expect(URLHistory.withoutUserInfo("https://token@example.com/a?b=1") == "https://example.com/a?b=1")
        #expect(URLHistory.withoutUserInfo("https://example.com/a") == "https://example.com/a")
        var history = URLHistory()
        history.record("https://user:pw@example.com/private", at: start)
        #expect(history.entries.map(\.url) == ["https://example.com/private"])
        #expect(history.matches("user").isEmpty)
    }

}
