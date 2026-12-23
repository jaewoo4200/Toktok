import Foundation
import ToktokCore

/// Music 항목의 payload 키
enum MusicPayload {
    /// `MusicCommand.payload` (재생 제어·곡·앨범·아티스트·재생목록)
    static let command = "music"
    /// 보조 줄: `refresh`(라이브러리 다시 읽기), `openApp`(Music 열기), `openAutomation`(자동화 권한 설정)
    static let utility = "musicUtility"
    static let refresh = "refresh"
    static let openApp = "openApp"
    static let openAutomation = "openAutomation"
}

/// SPEC F-15 Music 미니 플레이어 (`music`) 와 재생 제어 낱말 (`play`, `pause`, `next`, `back`, `previous`, `random`, `volmax`, `volmid`).
///
/// 계약:
/// - 키워드는 `music` 계열만 등록한다. 재생 제어 낱말은 키워드가 아니다 (키워드 모드는 `next js` 같은 보통 검색을 통째로 삼킨다).
/// - `music` 만 치면(뒤 공백 없음) 키워드 줄을 내지 않고 보통 검색 쪽에 안내 줄 하나 (무효 항목, ↩·Tab 으로 `music ` 채우기, kindPriority 60).
///   그래서 Music.app 이 맨 위에 남는다. 전체 미니 플레이어는 `music ` 부터.
/// - `music ` (공백까지): [지금 재생 중], 재생/일시정지, 다음, 이전, 무작위 앨범, 볼륨 최대·중간, 라이브러리 다시 읽기.
/// - `music <글자>`: 맞는 재생 제어 → 라이브러리(재생목록·아티스트·앨범·곡, `MusicSearch`, 메인 스레드 밖에서). Music 이 꺼져 있고 캐시가 없으면
///   "Music 열기" 안내 줄. 라이브러리를 처음 읽는 중이면 `libraryWait` 만큼 기다리고, 그래도 없으면 "읽는 중" 안내 줄.
/// - 보통 검색에서 질의가 재생 제어 낱말과 맞으면(정확·두 글자 이상 접두, `MusicControlKeywords.plainCommands`) 명령 줄 (kindPriority 80, 설정
///   `musicControlKeywordsEnabled`). Music 이 없거나 자동화 권한이 거부됐으면 볼륨 줄만.
/// - Music 앱이 없으면 `music ` 에 안내 줄 하나, 자동화 권한이 거부됐으면 안내 줄 + 볼륨 줄만 (N-05).
/// - SearchItem.id = "music:<명령 payload>" / "music:now" / "music:hint" / "music:utility:<종류>". kind .command.
@MainActor
final class MusicProvider: SearchProvider, KeywordSearchProvider {
    let id = "music"
    /// 보통 검색 명령 줄의 우선순위 (앱 100 보다 아래)
    static let controlKindPriority = 80
    /// `music` 만 쳤을 때의 안내 줄 우선순위 (워크플로 안내 줄과 같은 자리)
    static let hintKindPriority = 60
    private let settings: IntegrationSettings
    private let controller: MusicController
    private let libraryWait: Duration

    init(settings: IntegrationSettings = .shared, controller: MusicController = .shared, libraryWait: Duration = .seconds(3)) {
        self.settings = settings
        self.controller = controller
        self.libraryWait = libraryWait
    }

    var keywords: Set<String> { settings.musicKeywords }
    /// 보통 검색에서도 부른다 (재생 제어 낱말 줄, `music` 만 쳤을 때의 안내 줄)
    var respondsOutsideKeywordMode: Bool { true }
    var searchesBareKeywordAsPlainQuery: Bool { true }
    /// `music video.mp4` 같은 이름 검색을 삼키지 않게 원문 전체로 보통 검색도 함께 돌린다
    func sharesQueryWithPlainSearch(keyword: String) -> Bool { true }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { mode == .default ? 2 : 0 }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        switch query.mode {
        case .files: return []
        case .default: return plainItems(query)
        case .keyword(let keyword):
            guard settings.musicKeywords.contains(keyword) else { return [] }
            // `music` 만 친 질의는 보통 검색 쪽 안내 줄이 맡는다 (Music.app 을 밀어내지 않게)
            if query.text.isEmpty, query.raw.last?.isWhitespace != true { return [] }
            return await playerItems(query, limit: limit)
        }
    }

    // MARK: - 보통 검색

    private func plainItems(_ query: ParsedQuery) -> [SearchItem] {
        guard settings.musicEnabled else { return [] }
        let text = query.text.lowercased()
        if settings.musicKeywords.contains(text), query.raw.last?.isWhitespace != true {
            return [bareKeywordHint(text)]
        }
        guard settings.musicControlKeywordsEnabled else { return [] }
        let commands = MusicControlKeywords.plainCommands(matching: text)
        guard !commands.isEmpty else { return [] }
        controller.refreshAutomationState()
        let usable = controller.environment.isInstalled && !controller.automationDenied
        return commands.filter { usable || !$0.needsMusicApp }.map { command in
            var row = item(for: command)
            row.kindPriority = Self.controlKindPriority
            row.matchKeys = MusicControlKeywords.plainWords(for: command) + [command.title]
            return row
        }
    }

    private func bareKeywordHint(_ keyword: String) -> SearchItem {
        SearchItem(
            id: "music:hint",
            title: "Music 미니 플레이어",
            subtitle: "‘\(keyword) ’ 을 이어 치면 재생 제어와 곡·앨범 검색 · ↩ 채우기",
            kind: .command,
            matchKeys: [keyword],
            icon: .systemSymbol("music.note.list"),
            payload: [LauncherViewModel.invalidPayloadKey: "1", LauncherViewModel.autocompletePayloadKey: keyword + " "],
            kindPriority: Self.hintKindPriority
        )
    }

    // MARK: - 미니 플레이어 (`music `, `music 글자`)

    private func playerItems(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        controller.refreshAutomationState()
        if !controller.environment.isInstalled { return [notInstalledItem] }
        if controller.automationDenied {
            // Music 이 꺼져 있으면 권한 상태를 알 수 없다: 허용으로 바꿨다면 Music 을 열면 다음 검색에서 풀린다
            let openApp = controller.environment.isRunning ? [] : [utilityItem(MusicPayload.openApp, title: "Music 열기", subtitle: "권한을 허용했다면 Music 을 연 뒤 다시 입력하세요", symbol: "music.note.house")]
            return [automationItem] + openApp + [MusicCommand.volumeMax, .volumeMid].map(item(for:))
        }
        if query.text.isEmpty {
            var items: [SearchItem] = []
            if let now = await controller.nowPlaying() { items.append(nowPlayingItem(now)) }
            items += MusicControlKeywords.playerOrder.map(item(for:))
            items.append(utilityItem(MusicPayload.refresh, title: "라이브러리 다시 읽기", subtitle: libraryStatusText, symbol: "arrow.clockwise"))
            return items
        }
        let controls = MusicControlKeywords.commands(matching: query.text).map(item(for:))
        return controls + (await libraryItems(query.text, limit: limit))
    }

    // MARK: - 라이브러리

    private func libraryItems(_ text: String, limit: Int) async -> [SearchItem] {
        var library = controller.library
        if library == nil {
            library = await loadWithinWait() ?? library
        } else if controller.isLibraryStale {
            // 30분이 지난 캐시: 지금 결과는 캐시로 보이고 뒤에서 다시 읽는다 (다음 입력부터 새 목록)
            let controller = controller
            Task { await controller.loadLibrary() }
        }
        if Task.isCancelled { return [] }
        guard let library else {
            if controller.isLoadingLibrary {
                return [hintItem("music:utility:loading", title: "Music 라이브러리를 읽는 중입니다", subtitle: "잠시 뒤 다시 입력하면 곡이 나옵니다")]
            }
            if !controller.environment.isRunning {
                return [utilityItem(MusicPayload.openApp, title: "Music 열기", subtitle: "Music 이 꺼져 있어 라이브러리를 읽지 않았습니다 · 열어 둔 뒤 다시 찾으세요", symbol: "music.note.house")]
            }
            return []
        }
        // 수만 곡도 키 입력마다 메인 스레드를 막지 않게 밖에서 찾고, 다음 입력으로 취소되면 그쪽도 멈춘다
        let search = Task.detached(priority: .userInitiated) { MusicSearch.matches(text, in: library, limit: limit) }
        let matches = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        if Task.isCancelled { return [] }
        return matches.map { match in
            SearchItem(
                id: "music:" + match.command.payload,
                title: match.title,
                subtitle: match.subtitle,
                kind: .command,
                icon: .systemSymbol(match.command.symbol),
                payload: payload(for: match.command),
                kindPriority: 100
            )
        }
    }

    /// 라이브러리를 읽기 시작하고 `libraryWait` 까지만 기다린다 (첫 읽기에 권한 대화상자가 뜨면 오래 걸릴 수 있다)
    private func loadWithinWait() async -> MusicLibrarySnapshot? {
        final class Outcome { var finished = false; var library: MusicLibrarySnapshot? }
        let outcome = Outcome()
        let controller = controller
        // 검색이 취소돼도 읽기는 끝까지 한다 (다음 입력이 캐시를 쓴다)
        Task {
            outcome.library = await controller.loadLibrary()
            outcome.finished = true
        }
        let deadline = ContinuousClock.now.advanced(by: libraryWait)
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if outcome.finished { return outcome.library }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return controller.library
    }

    private var libraryStatusText: String {
        guard let library = controller.library else { return "곡·앨범·아티스트·재생목록 검색에 쓰는 목록을 Music 에서 다시 읽습니다" }
        return "지금 \(library.tracks.count)곡 · \(library.albums.count)개 앨범 · \(library.playlists.count)개 재생목록"
    }

    // MARK: - 줄 만들기

    private func item(for command: MusicCommand) -> SearchItem {
        SearchItem(
            id: "music:" + command.payload,
            title: command.title,
            subtitle: subtitle(for: command),
            kind: .command,
            icon: .systemSymbol(command.symbol),
            payload: payload(for: command),
            kindPriority: 100
        )
    }

    private func subtitle(for command: MusicCommand) -> String {
        switch command {
        case .volumeMax: return "시스템 출력 볼륨 100%"
        case .volumeMid: return "시스템 출력 볼륨 50%"
        case .randomAlbum: return "라이브러리에서 앨범 하나를 골라 처음부터 재생"
        default: return "Music"
        }
    }

    private func payload(for command: MusicCommand) -> [String: String] {
        [MusicPayload.command: command.payload, ActionRegistry.defaultActionPayloadKey: MusicCommandAction.actionID]
    }

    private func nowPlayingItem(_ now: MusicNowPlaying) -> SearchItem {
        SearchItem(
            id: "music:now",
            title: now.summary,
            subtitle: (now.isPlaying ? "재생 중" : "일시정지됨") + (now.album.isEmpty ? "" : " · \(now.album)") + " · ↩ 재생/일시정지",
            kind: .command,
            icon: .systemSymbol(now.isPlaying ? "waveform" : "pause.circle"),
            payload: payload(for: .playPause).merging([LargeTypePayload.text: now.summary]) { $1 },
            kindPriority: 100
        )
    }

    private var notInstalledItem: SearchItem {
        hintItem("music:utility:missing", title: "Music 앱이 없습니다", subtitle: "/System/Applications/Music.app 을 찾지 못해 재생 제어를 끕니다")
    }

    private var automationItem: SearchItem {
        utilityItem(
            MusicPayload.openAutomation,
            title: "Music 자동화 권한이 필요합니다",
            subtitle: "시스템 설정 › 개인정보 보호 및 보안 › 자동화 에서 톡톡 → 음악 허용 · ↩ 열기",
            symbol: "lock.shield"
        )
    }

    private func utilityItem(_ kind: String, title: String, subtitle: String, symbol: String) -> SearchItem {
        SearchItem(
            id: "music:utility:" + kind,
            title: title,
            subtitle: subtitle,
            kind: .command,
            icon: .systemSymbol(symbol),
            payload: [MusicPayload.utility: kind, ActionRegistry.defaultActionPayloadKey: MusicUtilityAction.actionID],
            kindPriority: 100
        )
    }

    private func hintItem(_ id: String, title: String, subtitle: String) -> SearchItem {
        SearchItem(id: id, title: title, subtitle: subtitle, kind: .command, icon: .systemSymbol("info.circle"),
                   payload: HintPayload.payload(subtitle), kindPriority: 100)
    }
}
