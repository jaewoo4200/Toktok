import Foundation
import Testing
import ToktokCore
import UniformTypeIdentifiers
@testable import Toktok

/// 앱 결과의 '최근 문서' (results-nav-17): Info.plist 의 문서 종류, 적용 조건, 하위 목록과 열기.
/// 실제 Spotlight 와 앱은 쓰지 않는다: 찾기·열기는 가짜, 앱 번들은 임시 폴더의 `X.app/Contents/Info.plist`.
@Suite("RecentDocumentsAction")
@MainActor
struct RecentDocumentsActionTests {
    // MARK: - documentTypes(infoPlist:)

    @Test func readsContentTypesAndExtensions() {
        let plist: [String: Any] = ["CFBundleDocumentTypes": [
            ["LSItemContentTypes": ["public.plain-text", "net.daringfireball.markdown"], "CFBundleTypeRole": "Editor"],
            // rtfd 는 패키지라 public.data 기준으로는 동적 종류가 된다: 선언된 com.apple.rtfd 를 골라야 한다
            ["CFBundleTypeExtensions": ["rtf", "rtfd"], "CFBundleTypeRole": "Viewer"],
        ]]
        #expect(RecentDocumentsAction.documentTypes(infoPlist: plist) == [
            "public.plain-text", "net.daringfireball.markdown", UTType.rtf.identifier, UTType.rtfd.identifier,
        ])
    }

    /// 아무 앱도 선언하지 않은 확장자는 Spotlight 가 그 파일에 붙이는 동적 종류로 찾는다
    @Test func unknownExtensionBecomesDynamicType() throws {
        let plist: [String: Any] = ["CFBundleDocumentTypes": [["CFBundleTypeExtensions": ["zzqqtoktok"]]]]
        let types = RecentDocumentsAction.documentTypes(infoPlist: plist)
        let expected = try #require(UTType(filenameExtension: "zzqqtoktok")).identifier
        #expect(types == [expected])
        #expect(expected.hasPrefix("dyn."))
    }

    @Test func genericOnlyTypesGiveNoTypes() {
        let genericOnly: [String: Any] = ["CFBundleDocumentTypes": [
            ["LSItemContentTypes": ["public.item", "public.data", "public.content"]],
            ["LSItemContentTypes": ["public.folder", "public.directory", "com.apple.package"]],
            ["CFBundleTypeExtensions": ["*"]],
        ]]
        #expect(RecentDocumentsAction.documentTypes(infoPlist: genericOnly).isEmpty)

        let mixed: [String: Any] = ["CFBundleDocumentTypes": [["LSItemContentTypes": ["public.data", "public.png", "Public.Item"]]]]
        #expect(RecentDocumentsAction.documentTypes(infoPlist: mixed) == ["public.png"])
    }

    @Test func deduplicatesInFirstSeenOrderIgnoringCase() {
        let plist: [String: Any] = ["CFBundleDocumentTypes": [
            ["LSItemContentTypes": ["public.plain-text", "public.rtf"]],
            ["LSItemContentTypes": ["public.RTF"], "CFBundleTypeExtensions": ["txt", "rtf"]],
        ]]
        #expect(RecentDocumentsAction.documentTypes(infoPlist: plist) == ["public.plain-text", "public.rtf"])
    }

    /// 역할이 None(아이콘만 밝힘)·QLGenerator 인 선언은 그 앱이 열지 못하는 종류다
    @Test func skipsDeclarationsTheAppCannotOpen() {
        let plist: [String: Any] = ["CFBundleDocumentTypes": [
            ["LSItemContentTypes": ["public.png"], "CFBundleTypeRole": "None"],
            ["LSItemContentTypes": ["public.tiff"], "CFBundleTypeRole": "QLGenerator"],
            ["LSItemContentTypes": ["public.jpeg"], "CFBundleTypeRole": "Viewer"],
        ]]
        #expect(RecentDocumentsAction.documentTypes(infoPlist: plist) == ["public.jpeg"])
    }

    @Test func missingOrMalformedDocumentTypesGiveNoTypes() {
        #expect(RecentDocumentsAction.documentTypes(infoPlist: [:]).isEmpty)
        #expect(RecentDocumentsAction.documentTypes(infoPlist: ["CFBundleDocumentTypes": "public.plain-text"]).isEmpty)
        #expect(RecentDocumentsAction.documentTypes(infoPlist: ["CFBundleDocumentTypes": [["LSItemContentTypes": "public.plain-text"]]]).isEmpty)
    }

    // MARK: - canHandle

    @Test func handlesAppsThatDeclareDocumentTypes() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try Self.makeApp(named: "Editor", in: directory, infoPlist: Self.editorPlist)
        #expect(Self.makeAction().canHandle(Self.appItem(app)))
    }

    @Test func ignoresAppsWithoutUsableTypesAndNonApps() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = try Self.makeApp(named: "Plain", in: directory, infoPlist: ["CFBundleIdentifier": "com.example.plain"])
        let generic = try Self.makeApp(named: "Generic", in: directory, infoPlist: [
            "CFBundleDocumentTypes": [["LSItemContentTypes": ["public.item"]]],
        ])
        let editor = try Self.makeApp(named: "Editor", in: directory, infoPlist: Self.editorPlist)
        let action = Self.makeAction()

        #expect(!action.canHandle(Self.appItem(plain)))
        #expect(!action.canHandle(Self.appItem(generic)))
        // 번들이 없는 경로
        #expect(!action.canHandle(Self.appItem(directory.appending(path: "Missing.app", directoryHint: .isDirectory))))
        // 앱이 아닌 항목: 같은 번들이어도 종류가 앱이 아니면, 앱 종류여도 .app 이 아니면, 경로가 없으면
        #expect(!action.canHandle(TestSupport.fileItem("보고서.txt")))
        var folder = Self.appItem(editor)
        folder.kind = .folder
        #expect(!action.canHandle(folder))
        let preferencePane = SearchItem(id: "app:/x/Some.prefPane", title: "Some", kind: .application, path: directory.path + "/Some.prefPane")
        #expect(!action.canHandle(preferencePane))
        #expect(!action.canHandle(SearchItem(id: "app:none", title: "None", kind: .application)))
    }

    /// 종류는 앱 경로마다 한 번만 읽는다 (Info.plist 를 지워도 같은 인스턴스는 기억한 값을 쓴다)
    @Test func cachesTypesPerAppPath() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try Self.makeApp(named: "Editor", in: directory, infoPlist: Self.editorPlist)
        let action = Self.makeAction()
        #expect(action.canHandle(Self.appItem(app)))
        try FileManager.default.removeItem(at: app.appending(path: "Contents/Info.plist", directoryHint: .notDirectory))
        #expect(action.canHandle(Self.appItem(app)))
        #expect(!Self.makeAction().canHandle(Self.appItem(app)))
    }

    // MARK: - loadChildActions

    @Test func childrenAreExistingDocumentsInFinderOrder() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try Self.makeApp(named: "Editor", in: directory, infoPlist: Self.editorPlist)
        let first = try Self.makeFile("메모.txt", in: directory)
        let missing = directory.appending(path: "지워진.txt", directoryHint: .notDirectory)
        let second = try Self.makeFile("README.md", in: directory)
        let calls = RecentDocumentFinderCalls()
        let action = RecentDocumentsAction(recentDocuments: { types, limit in
            await calls.record(types: types, limit: limit)
            return [first, missing, second]
        }, open: { _, _ in })

        let children = await action.loadChildActions(for: Self.appItem(app))

        #expect(children.map(\.title) == [
            FileManager.default.displayName(atPath: first.path), FileManager.default.displayName(atPath: second.path),
        ])
        #expect(children.allSatisfy { $0.symbol == "doc" })
        #expect(children.compactMap { ($0 as? OpenRecentDocumentAction)?.document.path } == [first.path, second.path])
        #expect(Set(children.map(\.id)).count == 2)
        let recorded = await calls.calls
        #expect(recorded.count == 1)
        #expect(recorded.first?.types == ["public.plain-text", "net.daringfireball.markdown"])
        #expect(recorded.first?.limit == RecentDocumentsAction.documentLimit)
    }

    /// 앱이 아니거나 종류가 없는 앱이면 찾기를 부르지 않고 빈 목록 (검색창은 '최근에 연 문서가 없습니다' 를 보인다)
    @Test func noFinderCallWithoutDocumentTypes() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = try Self.makeApp(named: "Plain", in: directory, infoPlist: ["CFBundleIdentifier": "com.example.plain"])
        let calls = RecentDocumentFinderCalls()
        let action = RecentDocumentsAction(recentDocuments: { types, limit in
            await calls.record(types: types, limit: limit)
            return []
        }, open: { _, _ in })

        let forFile = await action.loadChildActions(for: TestSupport.fileItem("보고서.txt"))
        let forPlainApp = await action.loadChildActions(for: Self.appItem(plain))
        let recorded = await calls.calls

        #expect(forFile.isEmpty)
        #expect(forPlainApp.isEmpty)
        #expect(recorded.isEmpty)
    }

    @Test func childOpensDocumentWithThisApp() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try Self.makeApp(named: "Editor", in: directory, infoPlist: Self.editorPlist)
        let document = try Self.makeFile("메모.txt", in: directory)
        let opener = RecentDocumentOpenRecorder()
        let action = RecentDocumentsAction(recentDocuments: { _, _ in [document] }, open: { opened, application in
            opener.record(opened, application)
        })
        let item = Self.appItem(app)

        let children = await action.loadChildActions(for: item)
        let child = try #require(children.first)
        #expect(child.canHandle(item))
        try await child.perform(item)

        #expect(opener.opened.map { $0.document.path } == [document.path])
        #expect(opener.opened.map { $0.application.path } == [app.path])
    }

    /// 목록을 띄운 뒤 지워진 문서는 열지 않고 오류로 알린다
    @Test func childRefusesDocumentDeletedAfterListing() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try Self.makeApp(named: "Editor", in: directory, infoPlist: Self.editorPlist)
        let document = try Self.makeFile("메모.txt", in: directory)
        let opener = RecentDocumentOpenRecorder()
        let action = RecentDocumentsAction(recentDocuments: { _, _ in [document] }, open: { opened, application in
            opener.record(opened, application)
        })
        let item = Self.appItem(app)
        let children = await action.loadChildActions(for: item)
        let child = try #require(children.first)

        try FileManager.default.removeItem(at: document)

        await #expect(throws: ActionError.self) { try await child.perform(item) }
        #expect(opener.opened.isEmpty)
    }

    // MARK: - 기본 찾기의 술어, 등록

    @Test func predicateCombinesLastUsedCutoffWithTypeAlternatives() throws {
        let cutoff = Date(timeIntervalSinceReferenceDate: 800_000_000)
        #expect(RecentDocumentsAction.recentDocumentsPredicate(types: [], usedSince: cutoff) == nil)

        // 종류가 하나면 OR 로 감싸지 않는다 (하위 술어 하나짜리 복합 술어는 NSMetadataQuery 를 끝낸다)
        let single = try #require(RecentDocumentsAction.recentDocumentsPredicate(types: ["public.plain-text"], usedSince: cutoff) as? NSCompoundPredicate)
        #expect(single.compoundPredicateType == .and)
        #expect(single.subpredicates.count == 2)
        #expect((single.subpredicates.last as? NSComparisonPredicate) != nil)
        #expect(single.predicateFormat.contains("kMDItemLastUsedDate >="))
        #expect(single.predicateFormat.contains("kMDItemContentTypeTree == \"public.plain-text\""))

        let multiple = try #require(RecentDocumentsAction.recentDocumentsPredicate(types: ["public.plain-text", "public.rtf"], usedSince: cutoff) as? NSCompoundPredicate)
        let alternatives = try #require(multiple.subpredicates.last as? NSCompoundPredicate)
        #expect(alternatives.compoundPredicateType == .or)
        #expect(alternatives.subpredicates.count == 2)
    }

    @Test func registersOneActionWithoutTrigger() throws {
        let registry = ActionRegistry()
        RecentDocumentsActions.register(in: registry)

        #expect(registry.actions.count == 1)
        #expect(registry.triggerMap.isEmpty)
        let action = try #require(registry.actions.first as? RecentDocumentsAction)
        #expect(action.id == RecentDocumentsAction.actionID)
        #expect(action.title == "최근 문서")
        #expect(action.symbol == "clock.arrow.circlepath")
        #expect(action.shortcutHint == "›")
        #expect(action.emptyChildrenMessage == "최근에 연 문서가 없습니다")
    }

    // MARK: - 도우미

    /// 텍스트 편집기처럼 일반 텍스트와 마크다운을 여는 앱
    private static var editorPlist: [String: Any] {
        [
            "CFBundleIdentifier": "com.example.editor",
            "CFBundleDocumentTypes": [
                ["LSItemContentTypes": ["public.plain-text", "net.daringfireball.markdown"], "CFBundleTypeRole": "Editor"],
                ["LSItemContentTypes": ["public.data"], "CFBundleTypeRole": "Viewer"],
            ],
        ]
    }

    /// Spotlight·앱을 쓰지 않는 액션 (찾기는 빈 목록, 열기는 아무것도 하지 않는다)
    private static func makeAction() -> RecentDocumentsAction {
        RecentDocumentsAction(recentDocuments: { _, _ in [] }, open: { _, _ in })
    }

    /// `directory/name.app/Contents/Info.plist` 만 있는 가짜 앱 번들
    private static func makeApp(named name: String, in directory: URL, infoPlist: [String: Any]) throws -> URL {
        let app = directory.appending(path: name + ".app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist", directoryHint: .notDirectory))
        return app
    }

    private static func makeFile(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appending(path: name, directoryHint: .notDirectory)
        try Data("내용".utf8).write(to: url)
        return url
    }

    /// AppIndexProvider 가 만드는 모양의 앱 결과
    private static func appItem(_ app: URL) -> SearchItem {
        SearchItem(
            id: "app:" + app.path,
            title: app.deletingPathExtension().lastPathComponent,
            kind: .application,
            path: app.path,
            icon: .fileAtPath(app.path),
            kindPriority: 100
        )
    }
}

/// 가짜 찾기에 넘어온 인자 (찾기는 @Sendable 이라 액터에 모은다)
private actor RecentDocumentFinderCalls {
    struct Call: Sendable {
        let types: [String]
        let limit: Int
    }

    private(set) var calls: [Call] = []

    func record(types: [String], limit: Int) {
        calls.append(Call(types: types, limit: limit))
    }
}

/// 가짜 열기에 넘어온 (문서, 앱)
@MainActor
private final class RecentDocumentOpenRecorder {
    struct Opened {
        let document: URL
        let application: URL
    }

    private(set) var opened: [Opened] = []

    func record(_ document: URL, _ application: URL) {
        opened.append(Opened(document: document, application: application))
    }
}
