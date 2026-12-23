import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 임시 폴더: a.txt, b.md, c.log(열 앱 없음), Folder/, Doc.rtfd/(패키지), Tool.app/, Pane.prefPane/,
/// 가짜 앱 자리 Apps/Alpha·Beta·Gamma(보통 폴더라 LaunchServices 에 앱으로 올라가지 않는다), Apps/AlphaLink → Alpha
private struct ExtraFiles {
    let root: URL

    init() throws {
        root = try TestSupport.makeTemporaryDirectory()
        let fm = FileManager.default
        for folder in ["Folder", "Doc.rtfd", "Tool.app/Contents", "Pane.prefPane/Contents", "Apps/Alpha", "Apps/Beta", "Apps/Gamma"] {
            try fm.createDirectory(at: url(folder), withIntermediateDirectories: true)
        }
        for name in ["a.txt", "b.md", "c.log"] {
            try Data(name.utf8).write(to: url(name))
        }
        try fm.createSymbolicLink(at: url("Apps/AlphaLink"), withDestinationURL: url("Apps/Alpha"))
    }

    func url(_ relative: String) -> URL { root.appending(path: relative) }

    var a: URL { url("a.txt") }
    var b: URL { url("b.md") }
    var c: URL { url("c.log") }
    var folder: URL { url("Folder") }
    var alpha: URL { url("Apps/Alpha") }
    var beta: URL { url("Apps/Beta") }
    var gamma: URL { url("Apps/Gamma") }
    var alphaLink: URL { url("Apps/AlphaLink") }
    var missing: URL { url("없는 파일.txt") }

    func item(_ url: URL, kind: ItemKind = .file) -> SearchItem {
        SearchItem(id: "file:" + url.path, title: url.lastPathComponent, kind: kind, path: url.path)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

/// 가짜 LaunchServices: 파일 경로별 앱 목록과 기본 앱. 물은 경로를 기록한다 (형식 열쇠는 실제 것).
@MainActor
private final class FakeApplications {
    var applicationsByPath: [String: [URL]] = [:]
    var defaultByPath: [String: URL] = [:]
    private(set) var applicationQueries: [String] = []
    private(set) var defaultQueries: [String] = []

    var lookup: ApplicationLookup {
        ApplicationLookup(
            applications: { url in
                self.applicationQueries.append(url.path)
                return self.applicationsByPath[url.path] ?? []
            },
            defaultApplication: { url in
                self.defaultQueries.append(url.path)
                return self.defaultByPath[url.path]
            }
        )
    }

    func forgetQueries() {
        applicationQueries = []
        defaultQueries = []
    }

    /// a.txt: Alpha·Beta·Gamma (기본 Gamma), b.md: Gamma·Alpha (기본 Alpha), Folder: Beta, c.log: 없음
    static func standard(_ files: ExtraFiles) -> FakeApplications {
        let fake = FakeApplications()
        fake.applicationsByPath = [
            files.a.path: [files.alpha, files.beta, files.gamma],
            files.b.path: [files.gamma, files.alpha],
            files.folder.path: [files.beta],
            files.url("Tool.app").path: [files.alpha],
            files.url("Pane.prefPane").path: [files.alpha],
        ]
        fake.defaultByPath = [files.a.path: files.gamma, files.b.path: files.alpha]
        return fake
    }
}

/// 열기 요청을 기록하는 가짜 (앱을 실제로 열지 않는다)
@MainActor
private final class OpenRecorder {
    private(set) var calls: [(urls: [URL], application: URL)] = []
    var failure: Error?

    var opener: ApplicationOpener {
        { urls, application in
            if let failure = self.failure { throw failure }
            self.calls.append((urls, application))
        }
    }
}

/// 실행이 던진 오류의 문구 (던지지 않으면 nil)
@MainActor
private func failureMessage(_ body: () async throws -> Void) async -> String? {
    do {
        try await body()
        return nil
    } catch {
        return error.localizedDescription
    }
}

// MARK: - 다음으로 열기

@Suite("다음으로 열기")
@MainActor
struct OpenWithMenuActionTests {
    @Test func listsAppsThatOpenEveryFileWithDefaultFirst() throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let menu = OpenWithMenuAction(lookup: FakeApplications.standard(files).lookup, opener: OpenRecorder().opener)

        // 파일 하나: 기본 앱(Gamma)이 맨 앞, 나머지는 LaunchServices 순서, 기본 앱은 한 번만
        #expect(menu.children(for: [files.a]).map(\.title) == ["Gamma", "Alpha", "Beta"])
        // 여러 개: 모두 열 수 있는 앱만 (Beta 는 b.md 를 못 연다), 순서는 첫 파일 기준
        #expect(menu.children(for: [files.a, files.b]).map(\.title) == ["Gamma", "Alpha"])
        #expect(menu.children(for: [files.b, files.a]).map(\.title) == ["Alpha", "Gamma"])
        #expect(menu.children(for: [files.a, files.folder]).map(\.title) == ["Beta"])
        #expect(menu.children(for: [files.a]).map(\.symbol) == ["app", "app", "app"])

        // 검색창 액션 목록의 하위 목록도 같다
        #expect(menu.canHandle(files.item(files.a)))
        #expect(menu.childActions(for: files.item(files.a)).map(\.title) == ["Gamma", "Alpha", "Beta"])
        #expect(menu.title == "다음으로 열기", "하위 목록 묶음은 말줄임표 없이 '›' 만")
        #expect(menu.shortcutHint == "›")
    }

    @Test func deduplicatesByResolvedPathAndCapsTheList() throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let fake = FakeApplications()
        // AlphaLink 는 Alpha 를 가리키는 심볼릭 링크
        fake.applicationsByPath = [files.a.path: [files.alpha, files.alphaLink, files.beta, files.alpha]]
        let many = (1...30).map { URL(fileURLWithPath: "/Applications/Toktok Test \($0).app") }
        fake.applicationsByPath[files.b.path] = many

        #expect(OpenWithMenuAction.commonApplications(for: [files.a], lookup: fake.lookup) == [files.alpha, files.beta])
        let capped = OpenWithMenuAction.commonApplications(for: [files.b], lookup: fake.lookup)
        #expect(capped == Array(many.prefix(OpenWithMenuAction.maximumApplications)))
        #expect(OpenWithMenuAction.maximumApplications == 20)
    }

    @Test func looksUpApplicationsOncePerContentType() throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        // 같은 형식(일반 텍스트) 파일 여섯 개 + 마크다운 하나
        let texts = try (1...5).map { index -> URL in
            let url = files.url("t\(index).txt")
            try Data("t".utf8).write(to: url)
            return url
        }
        let fake = FakeApplications.standard(files)
        let menu = OpenWithMenuAction(lookup: fake.lookup, opener: OpenRecorder().opener)
        #expect(ApplicationLookup.contentTypeKey(of: files.a) == ApplicationLookup.contentTypeKey(of: texts[0]))
        #expect(ApplicationLookup.contentTypeKey(of: files.a) != ApplicationLookup.contentTypeKey(of: files.b))

        // 형식마다 첫 파일로 한 번씩만 묻는다 (첫 파일 a.txt 의 답이 텍스트 파일 모두의 답)
        #expect(menu.children(for: [files.a] + texts + [files.b]).map(\.title) == ["Gamma", "Alpha"])
        #expect(fake.applicationQueries == [files.a.path, files.b.path])
        #expect(fake.defaultQueries == [files.a.path, files.b.path])

        // canHandle 은 가볍게: 형식이 하나면 기본 앱만 묻는다
        fake.forgetQueries()
        #expect(menu.canHandle([files.a] + texts))
        #expect(fake.defaultQueries == [files.a.path])
        #expect(fake.applicationQueries.isEmpty, "기본 앱이 있으면 앱 목록은 묻지 않는다")
        // 형식이 여럿이면 함께 열 앱이 있는지 (형식마다 한 번, 첫 대표는 입력의 첫 파일)
        fake.applicationsByPath[texts[0].path] = fake.applicationsByPath[files.a.path]
        fake.defaultByPath[texts[0].path] = files.gamma
        fake.forgetQueries()
        #expect(menu.canHandle(texts + [files.b]))
        #expect(fake.applicationQueries == [texts[0].path, files.b.path])
    }

    @Test func applicationNameDropsAppExtension() {
        // 없는 경로는 표시 이름 대신 파일 이름에서 ".app" 을 뺀다
        #expect(OpenWithMenuAction.applicationName(URL(fileURLWithPath: "/Applications/Toktok Test Editor.app")) == "Toktok Test Editor")
        #expect(OpenWithMenuAction.applicationName(URL(fileURLWithPath: "/Applications/Toktok Test Tool.APP")) == "Toktok Test Tool")
    }

    @Test func childOpensAllFilesWithChosenApp() async throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let recorder = OpenRecorder()
        let menu = OpenWithMenuAction(lookup: FakeApplications.standard(files).lookup, opener: recorder.opener)

        let alpha = try #require(menu.children(for: [files.a, files.b]).last)
        #expect(alpha.canHandle([files.a, files.b]))
        _ = try await alpha.perform([files.a, files.b])
        #expect(recorder.calls.map { $0.urls } == [[files.a, files.b]])
        #expect(recorder.calls.map { $0.application } == [files.alpha])

        // 검색창 하위 목록에서 고르면 그 항목의 파일 하나
        let gamma = try #require(menu.childActions(for: files.item(files.a)).first)
        try await gamma.perform(files.item(files.a))
        #expect(recorder.calls.last?.urls == [files.a])
        #expect(recorder.calls.last?.application == files.gamma)

        // 열기에 실패하면 앱 이름을 붙여 알린다
        recorder.failure = CocoaError(.fileReadNoPermission)
        let message = await failureMessage { try await gamma.perform(files.item(files.a)) }
        #expect(message?.hasPrefix("Gamma(으)로 열지 못했습니다") == true)
    }

    @Test func skipsLaunchablesMissingFilesAndFilesWithoutApps() throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let menu = OpenWithMenuAction(lookup: FakeApplications.standard(files).lookup, opener: OpenRecorder().opener)

        #expect(!menu.canHandle([]))
        #expect(!menu.canHandle([files.url("Tool.app")]), "앱은 '열기'로 실행한다")
        #expect(!menu.canHandle([files.url("Pane.prefPane")]))
        #expect(!menu.canHandle([files.a, files.url("Tool.app")]))
        #expect(menu.children(for: [files.url("Tool.app")]).isEmpty)
        #expect(!menu.canHandle([files.missing]))
        #expect(!menu.canHandle([files.a, files.missing]))
        // 열 앱이 없다 (c.log), 함께 열 앱이 없다 (b.md + Folder)
        #expect(!menu.canHandle([files.c]))
        #expect(menu.childActions(for: files.item(files.c)).isEmpty)
        #expect(!menu.canHandle([files.b, files.folder]))
        // 경로 없는 항목
        #expect(!menu.canHandle(SearchItem(id: "calc:1", title: "2", kind: .calculation)))
        #expect(menu.childActions(for: SearchItem(id: "calc:1", title: "2", kind: .calculation)).isEmpty)
    }
}

// MARK: - 파일 복사

@Suite("파일 복사")
@MainActor
struct CopyFileActionTests {
    @Test func writesFileURLsToPasteboard() async throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let board = NSPasteboard(name: NSPasteboard.Name("toktok-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("이전 내용", forType: .string)
        let action = CopyFileAction(pasteboard: board)

        #expect(action.canHandle([files.a, files.folder]), "폴더도 복사한다")
        _ = try await action.perform([files.a, files.folder])

        let read = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(read?.map(\.path) == [files.a.path, files.folder.path])
        #expect(board.pasteboardItems?.count == 2)
        #expect(board.string(forType: .string) != "이전 내용")
    }

    @Test func handlesOnlyExistingFiles() throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let board = NSPasteboard(name: NSPasteboard.Name("toktok-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let action = CopyFileAction(pasteboard: board)

        #expect(!action.canHandle([]))
        #expect(!action.canHandle([files.missing]))
        #expect(!action.canHandle([files.a, files.missing]))
        #expect(action.canHandle(files.item(files.a)))
        #expect(action.canHandle([files.url("Tool.app")]))
        #expect(action.title == "파일 복사")
    }

    /// 같은 핫키 눌림의 선택 글자 ⌘C 가 늦은 복원 감시를 남겨도, 파일 복사가 넣은 파일을 원래 클립보드로 되돌리지 않는다
    @Test func copyStopsALateClipboardRestore() async throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let board = NSPasteboard(name: NSPasteboard.Name("toktok-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("ORIGINAL", forType: .string)

        // 선택이 없어 ⌘C 가 보드를 바꾸지 않는다 → 시간 초과 뒤 늦은 복원 감시가 켜진다
        let text = await SelectedTextCapture.copySelection(
            pasteboard: board, sendCopy: { true }, timeout: .milliseconds(100), lateRestoreWindow: .milliseconds(500), noteSelfWrite: {}
        )
        #expect(text == nil)
        _ = try await CopyFileAction(pasteboard: board).perform([files.a])

        // 다음 캡처는 앞 캡처의 늦은 복원 감시가 끝난 뒤에야 돈다: 이것이 돌아오면 감시 창은 지났다 (⌘C 를 보내지 않아 보드는 그대로)
        _ = await SelectedTextCapture.copySelection(
            pasteboard: board, sendCopy: { false }, timeout: .milliseconds(100), lateRestoreWindow: .milliseconds(100), noteSelfWrite: {}
        )
        let read = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(read?.map(\.path) == [files.a.path], "감시 창이 지나도 파일이 남는다")
        #expect(board.string(forType: .string) != "ORIGINAL")
    }
}

// MARK: - 정보 가져오기

@Suite("정보 가져오기")
@MainActor
struct GetInfoActionTests {
    @Test func runsFinderScriptForFilesAndMapsErrors() async throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let fake = FakeFinderRunner(.success("\n"))
        let action = GetInfoAction(runScript: fake.runner)

        #expect(action.canHandle([files.a, files.folder]))
        #expect(!action.canHandle([]))
        #expect(!action.canHandle([files.missing]))
        #expect(action.unavailableReason(for: [files.a, files.folder]) == nil)

        _ = try await action.perform([files.a, files.folder])
        #expect(await fake.sources == [FinderAutomation.informationScript(for: [files.a, files.folder])])
        #expect(await fake.timeouts == [FinderAutomation.informationTimeout])

        // 자동화 권한 없음 (-1743·-1744) → 선택 읽기와 같은 설정 안내
        for number in [-1743, -1744] {
            await fake.setReply(.failure("1:2: execution error: Not authorized to send Apple events to Finder. (\(number))"))
            let denied = await failureMessage { _ = try await action.perform([files.a]) }
            #expect(denied == FinderAutomation.permissionMessage)
        }

        // 제때 답하지 않음 → 다시 누르라는 안내
        await fake.setReply(.killedByTimeout)
        let late = await failureMessage { _ = try await action.perform([files.a]) }
        #expect(late == FinderAutomation.timeoutMessage)

        // 그 밖의 오류 → AppleScript 메시지와 번호
        await fake.setReply(.failure("1:2: execution error: boom (-10000)"))
        let other = await failureMessage { _ = try await action.perform([files.a]) }
        #expect(other == "Finder 정보 창을 열지 못했습니다: boom (-10000)")
    }

    @Test func moreThanTenFilesAreDimmedAndNotSentToFinder() async throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let many = try (1...(GetInfoAction.maximumFileCount + 1)).map { index -> URL in
            let url = files.url("info\(index).txt")
            try Data("i".utf8).write(to: url)
            return url
        }
        let fake = FakeFinderRunner(.success("\n"))
        let action = GetInfoAction(runScript: fake.runner)

        #expect(GetInfoAction.maximumFileCount == 10)
        #expect(action.canHandle(many), "보이되 흐리게")
        #expect(action.unavailableReason(for: many) == "정보 가져오기는 한 번에 10개까지입니다.")
        #expect(action.unavailableReason(for: Array(many.prefix(GetInfoAction.maximumFileCount))) == nil)
        let message = await failureMessage { _ = try await action.perform(many) }
        #expect(message == GetInfoAction.tooManyFilesReason)
        #expect(await fake.sources.isEmpty, "Finder 에 보내지 않는다")
    }
}

// MARK: - 메일로 보내기

/// 새 메일 요청을 기록하는 가짜 (메일 앱을 열지 않는다)
@MainActor
private final class ComposeRecorder {
    private(set) var calls: [(urls: [URL], subject: String)] = []
    var succeeds = true

    var composer: EmailFileAction.Composer {
        { urls, subject in
            self.calls.append((urls, subject))
            return self.succeeds
        }
    }
}

@Suite("메일로 보내기")
@MainActor
struct EmailFileActionTests {
    @Test func subjectNamesOneFileOrCountsMany() {
        let a = URL(fileURLWithPath: "/tmp/보고서.pdf")
        let b = URL(fileURLWithPath: "/tmp/b.txt")
        #expect(EmailFileAction.subject(for: [a]) == "보고서.pdf")
        #expect(EmailFileAction.subject(for: [a, b]) == "파일 2개")
    }

    @Test func handlesOnlyExistingRegularFiles() throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let settings = makeIntegrationSettings()
        let action = EmailFileAction(settings: settings, compose: ComposeRecorder().composer)

        #expect(action.canHandle([files.a, files.b]))
        #expect(action.canHandle(files.item(files.a)))
        #expect(!action.canHandle([]))
        #expect(!action.canHandle([files.folder]), "폴더는 첨부하지 않는다")
        #expect(!action.canHandle([files.url("Doc.rtfd")]), "패키지도")
        #expect(!action.canHandle([files.a, files.folder]))
        #expect(!action.canHandle([files.missing]))
        #expect(action.unavailableReason(for: [files.a]) == nil)

        // `email` 키워드 연동 스위치와는 묶지 않는다 (메일 작성 창 설정만 본다)
        settings.emailEnabled = false
        #expect(action.canHandle([files.a]))
        #expect(action.unavailableReason(for: [files.a]) == nil)
    }

    @Test func gmailComposerIsUnavailableAndDoesNotCompose() async throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let settings = makeIntegrationSettings()
        settings.emailComposer = .gmail
        let recorder = ComposeRecorder()
        let action = EmailFileAction(settings: settings, compose: recorder.composer)

        #expect(action.canHandle([files.a]), "보이되 흐리게")
        #expect(action.unavailableReason(for: [files.a]) == EmailFileAction.gmailReason)
        let message = await failureMessage { _ = try await action.perform([files.a]) }
        #expect(message == EmailFileAction.gmailReason)
        #expect(recorder.calls.isEmpty)
    }

    @Test func composesWithFilesAndSubject() async throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let recorder = ComposeRecorder()
        let action = EmailFileAction(settings: makeIntegrationSettings(), compose: recorder.composer)

        _ = try await action.perform([files.a])
        try await action.perform(files.item(files.b))
        _ = try await action.perform([files.a, files.b])
        #expect(recorder.calls.map { $0.urls } == [[files.a], [files.b], [files.a, files.b]])
        #expect(recorder.calls.map { $0.subject } == ["a.txt", "b.md", "파일 2개"])

        // 쓸 메일 앱이 없다
        recorder.succeeds = false
        let message = await failureMessage { _ = try await action.perform([files.a]) }
        #expect(message == EmailFileAction.noMailAppMessage)
    }
}

// MARK: - 레지스트리·파일 버퍼

@Suite("파일 추가 액션 등록")
@MainActor
struct FileExtraActionsRegistryTests {
    private let extraIDs = [OpenWithMenuAction.actionID, CopyFileAction.actionID, GetInfoAction.actionID, EmailFileAction.actionID]

    @Test func registryListsExtraActionsForFiles() throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let registry = ActionRegistry()
        FileExtraActions.register(in: registry, integrations: makeIntegrationSettings(), applications: FakeApplications.standard(files).lookup)

        #expect(registry.actions.map(\.id) == extraIDs)
        #expect(registry.triggerMap.isEmpty, "단축키 없이 액션 목록·휠에서만")
        #expect(registry.actions(for: files.item(files.a)).map(\.id) == extraIDs)
        // 폴더: 메일 첨부만 빠진다
        #expect(registry.actions(for: files.item(files.folder, kind: .folder)).map(\.id) == Array(extraIDs.dropLast()))
        // 없는 파일·경로 없는 항목에는 없다
        #expect(registry.actions(for: files.item(files.missing)).isEmpty)
        #expect(registry.actions(for: SearchItem(id: "calc:1", title: "2", kind: .calculation)).isEmpty)
        // 드래그 휠·파일 버퍼 (여러 파일)
        #expect(registry.fileActions(for: [files.a, files.b]).map(\.id) == extraIDs)
        #expect(registry.fileActions(for: [files.b, files.folder]).map(\.id) == [CopyFileAction.actionID, GetInfoAction.actionID])
    }

    @Test func bufferOpenWithOpensEveryBufferedFile() async throws {
        let files = try ExtraFiles()
        defer { files.remove() }
        let recorder = OpenRecorder()
        let registry = ActionRegistry()
        registry.register(OpenWithMenuAction(lookup: FakeApplications.standard(files).lookup, opener: recorder.opener))
        let buffer = FileBuffer(entries: [
            FileBuffer.Entry(path: files.a.path, title: "a.txt"),
            FileBuffer.Entry(path: files.b.path, title: "b.md"),
        ])

        let menu = try #require(registry.bufferActions(for: buffer.urls).first as? any ItemActionMenu)
        #expect(menu.canHandle(buffer.item))
        let children = menu.childActions(for: buffer.item)
        #expect(children.map(\.title) == ["Gamma", "Alpha"])
        try await children[1].perform(buffer.item)
        #expect(recorder.calls.map { $0.urls } == [[files.a, files.b]])
        #expect(recorder.calls.map { $0.application } == [files.alpha])
    }
}
