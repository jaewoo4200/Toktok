import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// AppIndexProvider 의 스캔부. 임시 폴더에 가짜 .app / .prefPane 번들을 만들어 확인한다.
@Suite("AppIndexProvider 스캐너")
struct AppScannerTests {
    // MARK: - 가짜 번들

    /// `Contents/Info.plist` 를 가진 번들 폴더를 만든다. `info` 가 nil 이면 빈 폴더만.
    @discardableResult
    private func makeBundle(_ url: URL, info: [String: Any]? = nil) throws -> URL {
        let contents = url.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        if let info {
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appending(path: "Info.plist"))
        }
        return url
    }

    private func resourcesFolder(of bundle: URL) throws -> URL {
        let resources = bundle.appending(path: "Contents/Resources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        return resources
    }

    /// `<언어>.lproj/InfoPlist.strings` (UTF-8 .strings 문법)
    private func writeStrings(_ entries: [String: String], language: String, in bundle: URL) throws {
        let lproj = try resourcesFolder(of: bundle).appending(path: "\(language).lproj", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        let text = entries.map { "\"\($0.key)\" = \"\($0.value)\";" }.joined(separator: "\n")
        try Data(text.utf8).write(to: lproj.appending(path: "InfoPlist.strings"))
    }

    /// macOS 14+ 시스템 앱 형식: InfoPlist.loctable (언어 → 사전)
    private func writeLoctable(_ table: [String: [String: String]], in bundle: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: table, format: .binary, options: 0)
            .write(to: try resourcesFolder(of: bundle).appending(path: "InfoPlist.loctable"))
    }

    /// 스캐너와 같은 규칙으로 뽑은 선호 언어 코드 (예: ["en", "ko"])
    private var preferredLanguageCodes: [String] {
        var codes: [String] = []
        for identifier in Locale.preferredLanguages.prefix(3) {
            let code = String(identifier.prefix { $0 != "-" && $0 != "_" })
            if !code.isEmpty, !codes.contains(code) { codes.append(code) }
        }
        return codes
    }

    private func path(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private func item(at url: URL, in items: [SearchItem]) -> SearchItem? {
        items.first { $0.id == "app:" + path(url) }
    }

    // MARK: - 수집 규칙

    @Test func collectsAppsAndPrefPanesWithKindAndPriority() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeBundle(root.appending(path: "Alpha.app"))
        let pane = try makeBundle(root.appending(path: "Beta.prefPane"))
        let upper = try makeBundle(root.appending(path: "Gamma.APP"))

        let items = AppScanner.scan(scopes: [path(root)])
        #expect(items.count == 3)

        let alpha = try #require(item(at: app, in: items))
        #expect(alpha.kind == .application)
        #expect(alpha.kindPriority == 100)
        #expect(alpha.path == path(app))
        #expect(alpha.title == "Alpha")
        #expect(alpha.icon == .fileAtPath(path(app)))
        // /Applications 바로 아래가 아니면 경로를 부제로 보여준다 (홈 아래면 ~ 로 줄인다)
        #expect(alpha.subtitle == (path(app) as NSString).abbreviatingWithTildeInPath)

        let beta = try #require(item(at: pane, in: items))
        #expect(beta.kind == .preferencePane)
        #expect(beta.kindPriority == 90)

        // 확장자는 대소문자를 가리지 않는다
        #expect(item(at: upper, in: items)?.kind == .application)
    }

    @Test func skipsNonFoldersDotEntriesAndBundleInteriors() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appending(path: "Plain.app"))
        try makeBundle(root.appending(path: ".Hidden.app"))
        try makeBundle(root.appending(path: ".dotfolder/Inside.app"))
        let outer = try makeBundle(root.appending(path: "Outer.app"))
        try makeBundle(outer.appending(path: "Contents/Helpers/Inner.app"))
        // 패키지(.bundle)는 폴더지만 안으로 내려가지 않는다
        try makeBundle(root.appending(path: "Plugin.bundle/Nested.app"))

        let items = AppScanner.scan(scopes: [path(root)])
        #expect(items.map(\.title) == ["Outer"])
    }

    @Test func hiddenFlagSkipsFoldersButNotBundles() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var hidden = URLResourceValues()
        hidden.isHidden = true

        // /Applications/Safari.app 처럼 hidden 플래그가 붙은 앱도 찾아야 한다
        var flaggedApp = try makeBundle(root.appending(path: "Flagged.app"))
        try flaggedApp.setResourceValues(hidden)
        var flaggedFolder = root.appending(path: "Secret", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: flaggedFolder, withIntermediateDirectories: true)
        try makeBundle(flaggedFolder.appending(path: "InSecret.app"))
        try flaggedFolder.setResourceValues(hidden)

        let items = AppScanner.scan(scopes: [path(root)])
        #expect(items.map(\.title) == ["Flagged"])
    }

    @Test func descendsThreeLevelsOrFourInsideCellar() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let plain = root.appending(path: "Scope", directoryHint: .isDirectory)
        try makeBundle(plain.appending(path: "Top.app"))
        try makeBundle(plain.appending(path: "a/b/Deep.app"))
        try makeBundle(plain.appending(path: "a/b/c/TooDeep.app"))
        let cellar = root.appending(path: "Cellar", directoryHint: .isDirectory)
        try makeBundle(cellar.appending(path: "formula/1.0/libexec/Brew.app"))
        try makeBundle(cellar.appending(path: "formula/1.0/libexec/x/BrewTooDeep.app"))

        let plainTitles = Set(AppScanner.scan(scopes: [path(plain)]).map(\.title))
        #expect(plainTitles == ["Top", "Deep"])

        let cellarTitles = Set(AppScanner.scan(scopes: [path(cellar)]).map(\.title))
        #expect(cellarTitles == ["Brew"])
    }

    @Test func overlappingScopesDoNotDuplicate() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sub = root.appending(path: "Utilities", directoryHint: .isDirectory)
        try makeBundle(sub.appending(path: "Terminal Clone.app"))

        let items = AppScanner.scan(scopes: [path(root), path(sub), path(root)])
        #expect(items.count == 1)
    }

    @Test func missingScopeIsIgnored() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try makeBundle(root.appending(path: "Alpha.app"))

        let items = AppScanner.scan(scopes: [path(root) + "/없는 폴더", path(root)])
        #expect(items.map(\.title) == ["Alpha"])
    }

    // MARK: - 이름과 matchKeys

    @Test func matchKeysUseInfoPlistNamesWithoutDuplicatesOrBuildVariables() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeBundle(root.appending(path: "Fake Thing.app"), info: [
            "CFBundleDisplayName": "Fake Display",
            "CFBundleName": "FAKE THING",
        ])
        let unresolved = try makeBundle(root.appending(path: "Template.app"), info: [
            "CFBundleName": "$(PRODUCT_NAME)",
        ])

        let items = AppScanner.scan(scopes: [path(root)])
        let fake = try #require(item(at: app, in: items))
        #expect(fake.title == "Fake Thing")
        // 제목과 파일 이름이 같고, CFBundleName 은 대소문자만 달라 한 번만 남는다
        #expect(fake.matchKeys == ["Fake Thing", "Fake Display"])

        let template = try #require(item(at: unresolved, in: items))
        #expect(template.matchKeys == ["Template"])
    }

    @Test func localizedNamesFromLprojAddHangulKeys() throws {
        let language = try #require(preferredLanguageCodes.first)
        let root = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeBundle(root.appending(path: "Calc.app"), info: ["CFBundleName": "Calc"])
        try writeStrings(["CFBundleDisplayName": "계산기"], language: language, in: app)
        try writeStrings(["CFBundleDisplayName": "선호 언어 아님"], language: "zz", in: app)

        let calc = try #require(item(at: app, in: AppScanner.scan(scopes: [path(root)])))
        #expect(calc.title == "Calc")
        #expect(calc.matchKeys == ["Calc", "계산기", "ㄱㅅㄱ", Hangul.decompose("계산기")])
    }

    @Test func loctableWinsOverLproj() throws {
        let language = try #require(preferredLanguageCodes.first)
        let root = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeBundle(root.appending(path: "Preview.app"))
        try writeLoctable([language: ["CFBundleDisplayName": "미리보기"], "zz": ["CFBundleName": "다른 언어"]], in: app)
        try writeStrings(["CFBundleDisplayName": "무시됨"], language: language, in: app)

        let preview = try #require(item(at: app, in: AppScanner.scan(scopes: [path(root)])))
        #expect(preview.matchKeys.contains("미리보기"))
        #expect(preview.matchKeys.contains("ㅁㄹㅂㄱ"))
        #expect(!preview.matchKeys.contains("무시됨"))
        #expect(!preview.matchKeys.contains("다른 언어"))
    }

    @Test func decomposedFileNameBecomesComposedTitle() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let nfdName = "메모".decomposedStringWithCanonicalMapping
        try makeBundle(root.appending(path: nfdName + ".app"))

        let items = AppScanner.scan(scopes: [path(root)])
        let memo = try #require(items.first)
        #expect(memo.title == "메모")
        #expect(memo.title.unicodeScalars.count == 2)
        #expect(memo.matchKeys.contains("ㅁㅁ"))
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/Safari.app")))
    func findsSafariInApplicationsWithoutSubtitle() throws {
        let items = AppScanner.scan(scopes: ["/Applications"])
        let safari = try #require(items.first { $0.id == "app:/Applications/Safari.app" })
        #expect(safari.kind == .application)
        #expect(safari.subtitle == nil)
    }
}
