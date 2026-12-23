import AppKit
import ToktokCore

/// 파일 결과의 추가 액션 (alfred-4, features-11): 다음으로 열기 ›, 파일 복사, 정보 가져오기, 메일로 보내기.
/// 모두 `FileAction` 이라 → 액션 목록·파일 버퍼(⌥→)·드래그 휠(⌃)이 같은 구현을 쓴다. 단축키(트리거)는 없다.
@MainActor
enum FileExtraActions {
    /// 등록 순서: 다음으로 열기, 파일 복사, 정보 가져오기, 메일로 보내기. 테스트는 설정(nil 이면 `.shared`)과 앱 조회를 바꿔 끼운다.
    static func register(
        in registry: ActionRegistry,
        integrations: IntegrationSettings? = nil,
        applications: ApplicationLookup = .workspace
    ) {
        registry.register(OpenWithMenuAction(lookup: applications))
        registry.register(CopyFileAction())
        registry.register(GetInfoAction())
        registry.register(EmailFileAction(settings: integrations))
    }
}

// MARK: - 다음으로 열기 ›

/// "다음으로 열기" 가 LaunchServices 에 묻는 두 가지와, 같은 답을 받을 파일끼리 묶는 형식 열쇠. 테스트는 가짜를 넘긴다.
struct ApplicationLookup {
    /// 이 파일을 열 수 있는 앱들 (LaunchServices 순서)
    let applications: @MainActor (URL) -> [URL]
    /// 이 파일의 기본 앱
    let defaultApplication: @MainActor (URL) -> URL?
    /// 형식 열쇠: 열쇠가 같은 파일은 앞의 두 조회를 첫 파일로 한 번만 한다
    let typeKey: @MainActor (URL) -> String

    init(
        applications: @escaping @MainActor (URL) -> [URL],
        defaultApplication: @escaping @MainActor (URL) -> URL?,
        typeKey: @escaping @MainActor (URL) -> String = ApplicationLookup.contentTypeKey(of:)
    ) {
        self.applications = applications
        self.defaultApplication = defaultApplication
        self.typeKey = typeKey
    }

    static var workspace: ApplicationLookup {
        ApplicationLookup(
            applications: { NSWorkspace.shared.urlsForApplications(toOpen: $0) },
            defaultApplication: { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        )
    }

    /// UTType 식별자, 없으면 확장자 (소문자)
    static func contentTypeKey(of url: URL) -> String {
        FileKind.contentType(of: url)?.identifier ?? "ext:" + url.pathExtension.lowercased()
    }
}

/// 파일들을 고른 앱으로 연다 (`urls`, `application`). 테스트는 기록만 하는 가짜를 넘긴다.
typealias ApplicationOpener = @MainActor (_ urls: [URL], _ application: URL) async throws -> Void

/// 다음으로 열기 ›: 주어진 파일을 모두 열 수 있는 앱 목록. 첫 파일의 기본 앱이 맨 앞, 그다음 첫 파일의 LaunchServices 순서.
/// 앱·환경설정 패널(실행하는 번들)과 앱이 하나도 없는 입력은 처리하지 않는다. LaunchServices 는 파일이 아니라 형식마다 한 번만 묻는다
/// (Finder 에서 같은 형식 파일을 수백 개 골라도 조회는 두 번).
@MainActor
final class OpenWithMenuAction: FileActionMenu, ItemActionMenu, ItemAction {
    static let actionID = "action.openWith"
    /// 하위 목록에 보일 앱 수의 상한
    nonisolated static let maximumApplications = 20

    let id = OpenWithMenuAction.actionID
    let title = "다음으로 열기"
    let symbol = "arrow.up.right.square"
    let category: ActionCategory = .action
    let shortcutHint: String? = "›"
    private let lookup: ApplicationLookup
    private let opener: ApplicationOpener

    init(lookup: ApplicationLookup = .workspace, opener: @escaping ApplicationOpener = OpenWithMenuAction.openWithWorkspace) {
        self.lookup = lookup
        self.opener = opener
    }

    /// 가볍게: 형식이 하나면 그 형식을 여는 앱이 있는지만 (대개 기본 앱 조회 한 번), 여럿이면 함께 열 앱이 있는지 (형식마다 한 번)
    func canHandle(_ urls: [URL]) -> Bool {
        guard Self.isEligible(urls) else { return false }
        let representatives = Self.typeRepresentatives(of: urls, lookup: lookup)
        if representatives.count == 1 {
            return lookup.defaultApplication(representatives[0]) != nil || !lookup.applications(representatives[0]).isEmpty
        }
        return !Self.commonApplications(amongRepresentatives: representatives, lookup: lookup, limit: Self.maximumApplications).isEmpty
    }

    func children(for urls: [URL]) -> [any FileAction] {
        applicationActions(for: urls)
    }

    func childActions(for item: SearchItem) -> [any ItemAction] {
        guard let url = item.url else { return [] }
        return applicationActions(for: [url])
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        throw ActionError.failed("\(title): 열 앱을 고르세요")
    }

    private func applicationActions(for urls: [URL]) -> [OpenWithApplicationAction] {
        guard Self.isEligible(urls) else { return [] }
        return Self.commonApplications(for: urls, lookup: lookup).map { OpenWithApplicationAction(application: $0, opener: opener) }
    }

    /// 비어 있지 않고, 모두 디스크에 있는 파일 URL 이며, 실행하는 번들(.app·.prefPane)이 없다
    static func isEligible(_ urls: [URL]) -> Bool {
        !urls.isEmpty && FileInspection.allExist(urls) && !urls.contains(where: FileKind.isLaunchable)
    }

    /// 모든 파일을 열 수 있는 앱들 (실제 경로로 중복 제거, 최대 `limit` 개).
    /// 순서: 첫 파일의 기본 앱 → 첫 파일의 앱 목록 순. 나머지 형식마다 그 형식의 앱 목록(과 기본 앱)에 있는 것만 남긴다.
    static func commonApplications(for urls: [URL], lookup: ApplicationLookup, limit: Int = maximumApplications) -> [URL] {
        commonApplications(amongRepresentatives: typeRepresentatives(of: urls, lookup: lookup), lookup: lookup, limit: limit)
    }

    /// 형식마다 첫 파일 하나 (입력 순서). 첫 파일은 늘 첫 대표다 (그 파일의 기본 앱이 목록 맨 앞).
    static func typeRepresentatives(of urls: [URL], lookup: ApplicationLookup) -> [URL] {
        var seen: Set<String> = []
        return urls.filter { seen.insert(lookup.typeKey($0)).inserted }
    }

    private static func commonApplications(amongRepresentatives representatives: [URL], lookup: ApplicationLookup, limit: Int) -> [URL] {
        guard let first = representatives.first else { return [] }
        var remaining = uniqueByResolvedPath(openers(of: first, lookup: lookup))
        for url in representatives.dropFirst() {
            guard !remaining.isEmpty else { break }
            let paths = Set(openers(of: url, lookup: lookup).map(resolvedPath))
            remaining = remaining.filter { paths.contains(resolvedPath($0)) }
        }
        return Array(remaining.prefix(limit))
    }

    /// 파일 하나를 열 수 있는 앱들: 기본 앱 먼저, 그다음 LaunchServices 순서 (중복 포함)
    private static func openers(of url: URL, lookup: ApplicationLookup) -> [URL] {
        [lookup.defaultApplication(url)].compactMap { $0 } + lookup.applications(url)
    }

    private static func uniqueByResolvedPath(_ applications: [URL]) -> [URL] {
        var seen: Set<String> = []
        return applications.filter { seen.insert(resolvedPath($0)).inserted }
    }

    /// 중복 비교용 경로 (심볼릭 링크를 풀고 정리한 것)
    static func resolvedPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// 앱 표시 이름에서 ".app" 을 뺀 것 (displayName 은 "TextEdit.app" 처럼 확장자를 붙여 줄 때가 있다). 표시 이름이 비었거나 경로 꼴이면 파일 이름.
    static func applicationName(_ application: URL) -> String {
        let display = FileManager.default.displayName(atPath: application.path)
        let name = display.isEmpty || display.hasPrefix("/") ? application.lastPathComponent : display
        return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// 기본 열기: NSWorkspace 로 고른 앱에 파일들을 넘기고 그 앱을 앞으로 가져온다
    static func openWithWorkspace(_ urls: [URL], application: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: configuration)
    }
}

/// 다음으로 열기 › 의 하위 항목 하나: 파일들을 이 앱으로 연다
@MainActor
final class OpenWithApplicationAction: FileAction, ItemAction {
    let id: String
    let title: String
    let symbol = "app"
    let category: ActionCategory = .action
    let shortcutHint: String? = nil
    let application: URL
    private let opener: ApplicationOpener

    init(application: URL, opener: @escaping ApplicationOpener) {
        self.application = application
        self.opener = opener
        id = OpenWithMenuAction.actionID + ".app:" + application.path
        title = OpenWithMenuAction.applicationName(application)
    }

    func canHandle(_ urls: [URL]) -> Bool {
        !urls.isEmpty && FileInspection.allExist(urls)
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        do {
            try await opener(urls, application)
        } catch {
            throw ActionError.failed("\(title)(으)로 열지 못했습니다: \(error.localizedDescription)")
        }
        return []
    }
}

// MARK: - 파일 복사

/// 파일 복사: 경로 문자열이 아니라 파일 자체를 클립보드에 넣는다 (Finder 에 붙여 넣으면 사본, 메일에 붙여 넣으면 첨부). 폴더도 된다.
@MainActor
final class CopyFileAction: FileAction, ItemAction {
    static let actionID = "action.copyFile"
    let id = CopyFileAction.actionID
    let title = "파일 복사"
    let symbol = "doc.on.clipboard"
    let category: ActionCategory = .action
    let shortcutHint: String? = nil
    private let pasteboard: NSPasteboard

    /// 테스트는 이름 붙은 보드를 넘긴다
    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func canHandle(_ urls: [URL]) -> Bool {
        !urls.isEmpty && FileInspection.allExist(urls)
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        // 같은 핫키 눌림의 선택 텍스트 ⌘C 늦은 복원 감시가 이 결과를 되돌리지 않게 (Pasteboard.copy 와 같다)
        SelectedTextCapture.cancelLateRestore(on: pasteboard)
        pasteboard.clearContents()
        guard pasteboard.writeObjects(urls.map { $0 as NSURL }) else {
            throw ActionError.failed("클립보드에 파일을 넣지 못했습니다.")
        }
        return []
    }
}

// MARK: - 정보 가져오기

/// 정보 가져오기: Finder 의 정보 창을 파일마다 연다 (`FinderAutomation`: osascript, 메인 스레드 밖, 10초 제한, 자동화 권한 필요).
/// 한 번에 `maximumFileCount` 개까지: 넘으면 흐리게(이유와 함께) 보이고 실행하지 않는다.
@MainActor
final class GetInfoAction: FileAction, ItemAction {
    static let actionID = "action.getInfo"
    /// 한 번에 여는 정보 창의 상한 (Finder 에서 수백 개를 골라도 창이 그만큼 열리지 않게)
    nonisolated static let maximumFileCount = 10
    static let tooManyFilesReason = "정보 가져오기는 한 번에 \(maximumFileCount)개까지입니다."

    let id = GetInfoAction.actionID
    let title = "정보 가져오기"
    let symbol = "info.circle"
    let category: ActionCategory = .action
    let shortcutHint: String? = nil
    private let runScript: FinderAutomation.Runner

    /// 테스트는 osascript 대신 가짜 실행을 넘긴다
    init(runScript: @escaping FinderAutomation.Runner = FinderAutomation.live) {
        self.runScript = runScript
    }

    func canHandle(_ urls: [URL]) -> Bool {
        !urls.isEmpty && FileInspection.allExist(urls)
    }

    func unavailableReason(for urls: [URL]) -> String? {
        urls.count > Self.maximumFileCount ? Self.tooManyFilesReason : nil
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        if let reason = unavailableReason(for: urls) { throw ActionError.failed(reason) }
        switch await FinderAutomation.openInformationWindows(for: urls, run: runScript) {
        case .output:
            return []
        case .notAuthorized:
            throw ActionError.failed(FinderAutomation.permissionMessage)
        case .timedOut:
            throw ActionError.failed(FinderAutomation.timeoutMessage)
        case .failed(let message):
            throw ActionError.failed("Finder 정보 창을 열지 못했습니다: \(message)")
        }
    }
}

// MARK: - 메일로 보내기

/// 메일로 보내기: 파일들을 첨부한 새 메일 (시스템 공유 서비스의 이메일 작성). 폴더·패키지는 첨부하지 않는다.
/// 연동 설정의 메일 작성 창(emailComposer)만 본다 (이메일 켜기 스위치는 `email` 키워드용이라 묶지 않는다). Gmail 웹이면 첨부할 수 없으므로
/// 흐리게(이유와 함께) 보인다.
@MainActor
final class EmailFileAction: FileAction, ItemAction {
    /// 파일들과 제목으로 새 메일을 연다. 쓸 수 있는 메일 앱이 없으면 false. 테스트는 가짜를 넘긴다.
    typealias Composer = @MainActor (_ urls: [URL], _ subject: String) -> Bool

    static let actionID = "action.emailFile"
    static let gmailReason = "Gmail 웹 작성 창은 파일을 첨부할 수 없습니다. 설정 > 연동에서 기본 메일 앱을 고르세요."
    static let noMailAppMessage = "메일을 쓸 앱이 없습니다."

    let id = EmailFileAction.actionID
    let title = "메일로 보내기"
    let symbol = "envelope"
    let category: ActionCategory = .action
    let shortcutHint: String? = nil
    private let settings: IntegrationSettings
    private let compose: Composer

    /// `settings` 가 nil 이면 `.shared`
    init(settings: IntegrationSettings? = nil, compose: @escaping Composer = EmailFileAction.composeWithSharingService) {
        self.settings = settings ?? .shared
        self.compose = compose
    }

    func canHandle(_ urls: [URL]) -> Bool {
        Self.areRegularFiles(urls)
    }

    func unavailableReason(for urls: [URL]) -> String? {
        settings.emailComposer == .gmail ? Self.gmailReason : nil
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        if let reason = unavailableReason(for: urls) { throw ActionError.failed(reason) }
        guard compose(urls, Self.subject(for: urls)) else { throw ActionError.failed(Self.noMailAppMessage) }
        return []
    }

    /// 파일 하나면 그 이름, 여러 개면 "파일 N개"
    static func subject(for urls: [URL]) -> String {
        urls.count == 1 ? urls[0].lastPathComponent : "파일 \(urls.count)개"
    }

    /// 비어 있지 않고, 모두 디스크에 있는 보통 파일 (폴더·패키지 아님)
    static func areRegularFiles(_ urls: [URL]) -> Bool {
        !urls.isEmpty && urls.allSatisfy { url in
            var isDirectory: ObjCBool = false
            return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }
    }

    /// 기본 작성: NSSharingService 의 이메일 작성 (기본 메일 앱에 첨부와 제목을 넘긴다)
    static func composeWithSharingService(_ urls: [URL], subject: String) -> Bool {
        guard let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: urls) else { return false }
        service.subject = subject
        service.perform(withItems: urls)
        return true
    }
}
