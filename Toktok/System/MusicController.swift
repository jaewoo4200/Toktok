import AppKit
import CoreServices
import ToktokCore

/// Music 연동 오류 (사용자에게 그대로 보인다)
enum MusicError: LocalizedError, Equatable {
    case notInstalled
    case automationDenied
    case emptyLibrary
    /// 라이브러리 읽기가 실패했다 (빈 라이브러리와 구별)
    case libraryUnreadable
    case scriptFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled: return "Music 앱이 없습니다"
        case .automationDenied:
            return "자동화 권한이 필요합니다: 시스템 설정 › 개인정보 보호 및 보안 › 자동화 에서 톡톡이 음악(Music)을 제어하도록 허용하세요"
        case .emptyLibrary: return "Music 라이브러리에 앨범이 없습니다"
        case .libraryUnreadable: return "Music 라이브러리를 읽지 못했습니다"
        case .scriptFailed(let message): return message.isEmpty ? "Music 명령을 실행하지 못했습니다" : "Music 명령 실패: \(message)"
        }
    }
}

/// osascript 실행 (테스트는 가짜). 자동화 권한 거부(-1743)는 `MusicError.automationDenied` 로 던진다.
protocol MusicScriptRunning: Sendable {
    func run(_ source: String, javaScript: Bool, timeout: TimeInterval) async throws -> String
}

/// `/usr/bin/osascript` 를 워크플로 스크립트와 같은 실행기(`WorkflowScriptRunner.launch`: 제한 시간, 후손 정리)로 돌린다.
/// 처음 Apple Event 를 보낼 때 macOS 가 "톡톡이 음악을 제어하려고 합니다" 를 묻는다 (톡톡이 책임 프로세스).
struct OsascriptMusicRunner: MusicScriptRunning {
    func run(_ source: String, javaScript: Bool, timeout: TimeInterval) async throws -> String {
        let arguments = (javaScript ? ["-l", "JavaScript"] : []) + ["-e", source]
        let result = try await WorkflowScriptRunner.launch(
            executable: "/usr/bin/osascript",
            arguments: arguments,
            currentDirectory: FileManager.default.homeDirectoryForCurrentUser,
            environment: [:],
            timeout: timeout
        )
        if result.succeeded { return result.stdout }
        if result.stderr.contains("-1743") || result.stderr.contains("-1744") { throw MusicError.automationDenied }
        if result.timedOut { throw MusicError.scriptFailed("응답이 없습니다 (\(Int(timeout))초)") }
        throw MusicError.scriptFailed(result.firstErrorLine)
    }
}

/// 자동화 권한 상태 (Music 이 떠 있을 때만 알 수 있다)
enum MusicAutomationStatus: Equatable {
    case granted
    case denied
    case undetermined
    case unknown
}

/// Music 앱과 시스템 쪽 (테스트는 가짜)
@MainActor
protocol MusicAppEnvironment: AnyObject {
    var isInstalled: Bool { get }
    var isRunning: Bool { get }
    /// 묻지 않고 권한 상태만 본다 (`AEDeterminePermissionToAutomateTarget`, askUserIfNeeded = false)
    func automationStatus() -> MusicAutomationStatus
    func setSystemVolume(_ value: Float) throws
    func openMusicApp()
    func openAutomationSettings()
}

@MainActor
final class SystemMusicEnvironment: MusicAppEnvironment {
    static let bundleID = "com.apple.Music"
    static let automationSettingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"

    var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) != nil }
    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty }

    func automationStatus() -> MusicAutomationStatus {
        guard isRunning else { return .unknown }
        let target = NSAppleEventDescriptor(bundleIdentifier: Self.bundleID)
        guard let desc = target.aeDesc else { return .unknown }
        let status = AEDeterminePermissionToAutomateTarget(desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
        switch Int(status) {
        case Int(noErr): return .granted
        case Int(errAEEventNotPermitted): return .denied
        case Int(errAEEventWouldRequireUserConsent): return .undetermined
        default: return .unknown
        }
    }

    func setSystemVolume(_ value: Float) throws {
        try AudioOutput.setVolume(value)
    }

    func openMusicApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func openAutomationSettings() {
        if let url = URL(string: Self.automationSettingsURL) { NSWorkspace.shared.open(url) }
    }
}

/// Music 재생 제어와 라이브러리 캐시 (SPEC F-15).
///
/// 계약:
/// - 재생 제어는 AppleScript 한 줄 (`MusicScript.source`). 볼륨 최대·중간은 시스템 출력 볼륨이라 Music 권한이 없어도 된다.
/// - 무작위 앨범은 라이브러리(필요하면 읽어서)에서 앨범 하나를 골라 앨범 재생으로 바꾼다. 라이브러리가 비면 `emptyLibrary`.
/// - 라이브러리는 JXA 한 번으로 읽고 `libraryTTL` 동안 메모리에 둔다. Music 이 꺼져 있으면(`allowLaunch` 가 아니면) 읽지 않는다
///   (검색 때문에 Music 이 뜨지 않게). 같은 때 두 번 부르면 한 번만 읽는다.
/// - 자동화 권한이 거부되면 `automationDenied` 를 켜 둔다 (런처가 안내 줄을 보인다). Music 이 떠 있으면 검색할 때마다 묻지 않고 다시 본다.
@MainActor
final class MusicController {
    static let shared = MusicController()

    static let commandTimeout: TimeInterval = 30
    static let libraryTimeout: TimeInterval = 120
    static let nowPlayingTimeout: TimeInterval = 2
    static let libraryTTL: TimeInterval = 30 * 60
    /// 읽기가 실패한 뒤 다시 시도하지 않는 시간 (키 입력마다 JXA 를 띄우지 않게)
    static let failureBackoff: TimeInterval = 30

    private(set) var library: MusicLibrarySnapshot?
    private(set) var libraryLoadedAt: Date?
    private(set) var automationDenied = false
    /// 마지막 읽기가 실패했는지 (새로 고침 액션이 성공처럼 보이지 않게)
    private(set) var lastLoadFailed = false
    private var lastFailureAt: Date?
    /// 라이브러리를 읽은 횟수 (테스트·진단용)
    private(set) var libraryLoadCount = 0
    private var loadTask: Task<MusicLibrarySnapshot?, Never>?

    let environment: MusicAppEnvironment
    private let runner: MusicScriptRunning
    private let now: () -> Date

    init(runner: MusicScriptRunning = OsascriptMusicRunner(), environment: MusicAppEnvironment? = nil, now: @escaping () -> Date = Date.init) {
        self.runner = runner
        self.environment = environment ?? SystemMusicEnvironment()
        self.now = now
    }

    /// 라이브러리를 읽는 중인지
    var isLoadingLibrary: Bool { loadTask != nil }

    /// 캐시가 있지만 `libraryTTL` 이 지났는지 (검색은 캐시를 먼저 보이고 뒤에서 다시 읽는다)
    var isLibraryStale: Bool {
        guard library != nil else { return false }
        guard let loadedAt = libraryLoadedAt else { return true }
        return now().timeIntervalSince(loadedAt) >= Self.libraryTTL
    }

    /// Music 이 떠 있으면 권한 상태를 묻지 않고 다시 본다 (시스템 설정에서 허용으로 바꾼 것을 알아챈다)
    func refreshAutomationState() {
        switch environment.automationStatus() {
        case .denied: automationDenied = true
        case .granted: automationDenied = false
        case .undetermined, .unknown: break
        }
    }

    func perform(_ command: MusicCommand) async throws {
        switch command {
        case .volumeMax:
            try environment.setSystemVolume(1)
        case .volumeMid:
            try environment.setSystemVolume(0.5)
        case .randomAlbum:
            guard environment.isInstalled else { throw MusicError.notInstalled }
            let library = await loadLibrary(allowLaunch: true)
            if automationDenied { throw MusicError.automationDenied }
            if lastLoadFailed, library?.albums.isEmpty ?? true { throw MusicError.libraryUnreadable }
            guard let album = MusicSearch.randomAlbum(in: library ?? MusicLibrarySnapshot()) else { throw MusicError.emptyLibrary }
            DebugLog.log("music: random album (\(library?.albums.count ?? 0) albums)")
            try await perform(.playAlbum(album.name))
        default:
            guard environment.isInstalled else { throw MusicError.notInstalled }
            guard let source = MusicScript.source(for: command) else { return }
            // 앨범·아티스트 재생은 대기열 재생목록을 다시 채우므로 곡이 많으면 오래 걸린다
            let fillsQueue: Bool
            switch command {
            case .playAlbum, .playArtist: fillsQueue = true
            default: fillsQueue = false
            }
            do {
                _ = try await runScript(source, javaScript: false, timeout: fillsQueue ? Self.libraryTimeout : Self.commandTimeout)
            } catch MusicError.scriptFailed(let message) where fillsQueue {
                throw MusicError.scriptFailed("\(message) · “\(MusicScript.queuePlaylistName)” 이 일부만 채워졌을 수 있습니다")
            }
            DebugLog.log("music: \(Self.logName(command))")
        }
    }

    /// 지금 재생 중인 곡. Music 이 꺼져 있거나 권한이 없으면 nil (Music 을 띄우지 않는다).
    func nowPlaying() async -> MusicNowPlaying? {
        guard environment.isRunning, !automationDenied else { return nil }
        guard let output = try? await runScript(MusicScript.nowPlaying, javaScript: false, timeout: Self.nowPlayingTimeout) else { return nil }
        return MusicNowPlaying.parse(output)
    }

    /// 라이브러리 (캐시). `allowLaunch` 가 false 면 Music 이 꺼져 있을 때 읽지 않고 캐시를 돌려준다. `force` 는 캐시를 무시한다.
    @discardableResult
    func loadLibrary(allowLaunch: Bool = false, force: Bool = false) async -> MusicLibrarySnapshot? {
        if !force, let library, let loadedAt = libraryLoadedAt, now().timeIntervalSince(loadedAt) < Self.libraryTTL { return library }
        guard environment.isInstalled, allowLaunch || environment.isRunning else { return library }
        if !force, let lastFailureAt, now().timeIntervalSince(lastFailureAt) < Self.failureBackoff { return library }
        if let loadTask { return await loadTask.value }
        let task = Task<MusicLibrarySnapshot?, Never> { [weak self] in
            guard let self else { return nil }
            do {
                let output = try await self.runScript(MusicScript.libraryJSON, javaScript: true, timeout: Self.libraryTimeout)
                // 수만 곡 JSON 의 해석·앨범 집계는 메인 스레드 밖에서
                let parsed = await Task.detached(priority: .utility) { MusicLibrarySnapshot.parse(Data(output.utf8)) }.value
                guard let snapshot = parsed else {
                    DebugLog.log("music library: unreadable output (\(output.utf8.count) bytes)")
                    self.markLoadFailed()
                    return self.library
                }
                self.library = snapshot
                self.libraryLoadedAt = self.now()
                self.libraryLoadCount += 1
                self.lastLoadFailed = false
                self.lastFailureAt = nil
                DebugLog.log("music library: \(snapshot.tracks.count) tracks, \(snapshot.albums.count) albums, \(snapshot.playlists.count) playlists")
                return snapshot
            } catch {
                DebugLog.log("music library failed: \(error.localizedDescription)")
                self.markLoadFailed()
                return self.library
            }
        }
        loadTask = task
        let result = await task.value
        loadTask = nil
        return result
    }

    /// 라이브러리 캐시를 버린다 (`music` 의 "다시 읽기" 줄)
    func invalidateLibrary() {
        libraryLoadedAt = nil
    }

    private func markLoadFailed() {
        lastLoadFailed = true
        lastFailureAt = now()
    }

    private func runScript(_ source: String, javaScript: Bool, timeout: TimeInterval) async throws -> String {
        do {
            let output = try await runner.run(source, javaScript: javaScript, timeout: timeout)
            automationDenied = false
            return output
        } catch MusicError.automationDenied {
            automationDenied = true
            DebugLog.log("music: automation denied")
            throw MusicError.automationDenied
        }
    }

    /// 로그에는 명령 종류만 (곡·재생목록 이름은 남기지 않는다)
    private static func logName(_ command: MusicCommand) -> String {
        command.payload.split(separator: ":").first.map(String.init) ?? "?"
    }
}
