import Foundation

/// Music 앱 재생 제어 명령 (SPEC F-15, Alfred Music 대응). 앱이 `MusicScript.source(for:)` 의 AppleScript 로 실행한다.
public enum MusicCommand: Sendable, Hashable {
    case playPause
    case play
    case pause
    case next
    case previous
    /// 라이브러리에서 앨범 하나를 무작위로 골라 재생 (앱이 앨범을 고른 뒤 `.playAlbum` 으로 바꾼다)
    case randomAlbum
    /// 시스템 출력 볼륨 최대·중간 (Music 이 아니라 기본 출력 장치)
    case volumeMax
    case volumeMid
    case playTrack(persistentID: String)
    case playPlaylist(persistentID: String)
    case playAlbum(String)
    case playArtist(String)

    /// 줄 제목
    public var title: String {
        switch self {
        case .playPause: return "재생 / 일시정지"
        case .play: return "재생"
        case .pause: return "일시정지"
        case .next: return "다음 곡"
        case .previous: return "이전 곡"
        case .randomAlbum: return "무작위 앨범 재생"
        case .volumeMax: return "볼륨 최대"
        case .volumeMid: return "볼륨 중간"
        case .playTrack: return "곡 재생"
        case .playPlaylist: return "재생목록 재생"
        case .playAlbum(let album): return "앨범 재생: \(album)"
        case .playArtist(let artist): return "아티스트 재생: \(artist)"
        }
    }

    /// SF Symbol 이름
    public var symbol: String {
        switch self {
        case .playPause: return "playpause.fill"
        case .play: return "play.fill"
        case .pause: return "pause.fill"
        case .next: return "forward.fill"
        case .previous: return "backward.fill"
        case .randomAlbum: return "shuffle"
        case .volumeMax: return "speaker.wave.3.fill"
        case .volumeMid: return "speaker.wave.1.fill"
        case .playTrack: return "music.note"
        case .playPlaylist: return "music.note.list"
        case .playAlbum: return "square.stack"
        case .playArtist: return "music.mic"
        }
    }

    /// Music 앱 자동화가 필요한지 (볼륨은 시스템 출력이라 필요 없다)
    public var needsMusicApp: Bool {
        switch self {
        case .volumeMax, .volumeMid: return false
        default: return true
        }
    }

    /// 결과 payload 에 싣는 문자열 ("next", "track:<id>", "album:<이름>" …). `init(payload:)` 와 짝.
    public var payload: String {
        switch self {
        case .playPause: return "playpause"
        case .play: return "play"
        case .pause: return "pause"
        case .next: return "next"
        case .previous: return "previous"
        case .randomAlbum: return "random"
        case .volumeMax: return "volmax"
        case .volumeMid: return "volmid"
        case .playTrack(let id): return "track:" + id
        case .playPlaylist(let id): return "playlist:" + id
        case .playAlbum(let album): return "album:" + album
        case .playArtist(let artist): return "artist:" + artist
        }
    }

    public init?(payload: String) {
        let simple: [String: MusicCommand] = [
            "playpause": .playPause, "play": .play, "pause": .pause, "next": .next, "previous": .previous,
            "random": .randomAlbum, "volmax": .volumeMax, "volmid": .volumeMid,
        ]
        if let command = simple[payload] {
            self = command
            return
        }
        guard let colon = payload.firstIndex(of: ":") else { return nil }
        let value = String(payload[payload.index(after: colon)...])
        guard !value.isEmpty else { return nil }
        switch payload[..<colon] {
        case "track": self = .playTrack(persistentID: value)
        case "playlist": self = .playPlaylist(persistentID: value)
        case "album": self = .playAlbum(value)
        case "artist": self = .playArtist(value)
        default: return nil
        }
    }
}

/// 재생 제어 낱말 (Alfred Music 의 키워드 대응: play, pause, next, back, random, volmax, volmid).
/// 키워드로 등록하지 않는다: 키워드 모드는 `next js`·`random forest` 같은 여러 낱말 보통 검색을 통째로 삼킨다.
/// 대신 보통 검색에서 질의가 그 낱말과 맞을 때(정확·접두) 명령 줄로 나온다 (`plainCommands`, 시스템 명령과 같은 방식).
/// `music` 키워드 안에서는 한국어 낱말(재생, 다음 …)로도 찾는다 (`commands(matching:)`).
public enum MusicControlKeywords {
    /// 보통 검색에서 명령 줄을 부르는 낱말 → 명령 (순서는 `plainCommands` 의 결과 순서)
    public static let plainWords: [(word: String, command: MusicCommand)] = [
        ("play", .play), ("pause", .pause), ("next", .next), ("back", .previous), ("previous", .previous),
        ("random", .randomAlbum), ("volmax", .volumeMax), ("volmid", .volumeMid),
    ]

    /// 보통 검색 질의 → 재생 제어 명령. 질의가 한 낱말이고 두 글자 이상이며 어떤 낱말과 같거나 그 앞부분이면 (대소문자 무시).
    /// 같은 명령은 한 번만 (`back`·`previous`). 낱말이 여럿이거나 한 글자면 빈 배열.
    public static func plainCommands(matching text: String) -> [MusicCommand] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.count >= 2, !needle.contains(where: \.isWhitespace) else { return [] }
        var result: [MusicCommand] = []
        for entry in plainWords where entry.word.hasPrefix(needle) && !result.contains(entry.command) {
            result.append(entry.command)
        }
        return result
    }

    /// 명령 줄의 매칭 키 (보통 검색 랭킹용): 그 명령을 부르는 영문 낱말들
    public static func plainWords(for command: MusicCommand) -> [String] {
        plainWords.filter { $0.command == command }.map(\.word)
    }

    /// 미니 플레이어 목록 순서 (`music` 만 쳤을 때)
    public static let playerOrder: [MusicCommand] = [.playPause, .next, .previous, .randomAlbum, .volumeMax, .volumeMid]

    /// `music` 안에서 명령을 찾는 말 (영문 키워드 + 한국어)
    static let searchWords: [MusicCommand: [String]] = [
        .playPause: ["play", "pause", "playpause", "재생", "일시정지", "정지"],
        .next: ["next", "skip", "다음", "다음 곡"],
        .previous: ["back", "previous", "prev", "이전", "이전 곡"],
        .randomAlbum: ["random", "shuffle", "무작위", "랜덤"],
        .volumeMax: ["volmax", "volume max", "볼륨 최대"],
        .volumeMid: ["volmid", "volume mid", "볼륨 중간"],
    ]

    /// `music <글자>` 에 맞는 재생 제어 명령 (목록 순서). 빈 글자는 모두.
    public static func commands(matching text: String) -> [MusicCommand] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return playerOrder }
        return playerOrder.filter { command in
            (searchWords[command] ?? []).contains { $0.hasPrefix(needle) }
        }
    }
}

/// Music 앱에 보낼 AppleScript 본문. 순수 함수 — 문자열은 `AppleScriptText.literal` 로 감싼다.
public enum MusicScript {
    /// 앨범·아티스트 재생에 쓰는 톡톡 전용 재생목록 이름 (재생할 때마다 비우고 다시 채운다. 사용자 재생목록은 건드리지 않는다)
    public static let queuePlaylistName = "톡톡 재생 대기열"

    public static func source(for command: MusicCommand) -> String? {
        switch command {
        case .playPause: return tell("playpause")
        case .play: return tell("play")
        case .pause: return tell("pause")
        case .next: return tell("next track")
        case .previous: return tell("previous track")
        case .playTrack(let id):
            return tell("play (first track of library playlist 1 whose persistent ID is \(AppleScriptText.literal(id)))")
        case .playPlaylist(let id):
            return tell("play (first playlist whose persistent ID is \(AppleScriptText.literal(id)))")
        case .playAlbum(let album):
            return queue(filter: "album is \(AppleScriptText.literal(album))")
        case .playArtist(let artist):
            return queue(filter: "artist is \(AppleScriptText.literal(artist))")
        case .randomAlbum, .volumeMax, .volumeMid:
            return nil
        }
    }

    /// 지금 재생 중인 곡: "상태\t곡\t아티스트\t앨범", 멈춰 있으면 빈 줄 (`MusicNowPlaying.parse`)
    public static let nowPlaying = """
    tell application "Music"
        if player state is stopped then return ""
        set t to current track
        return (player state as text) & tab & (name of t) & tab & (artist of t) & tab & (album of t)
    end tell
    """

    /// 라이브러리 전체를 JSON 한 줄로 (JavaScript for Automation, `osascript -l JavaScript`). 속성을 한 번에 읽어 Apple Event 를 몇 번만 보낸다.
    public static let libraryJSON = """
    const m = Application('Music');
    const t = m.libraryPlaylists[0].tracks;
    const p = m.userPlaylists;
    JSON.stringify({
      tracks: { ids: t.persistentID(), names: t.name(), artists: t.artist(), albums: t.album(), albumArtists: t.albumArtist() },
      playlists: { ids: p.persistentID(), names: p.name(), special: p.specialKind() }
    });
    """

    private static func tell(_ body: String) -> String {
        "tell application \"Music\" to \(body)"
    }

    private static func queue(filter: String) -> String {
        let name = AppleScriptText.literal(queuePlaylistName)
        return """
        tell application "Music"
            set picked to (every track of library playlist 1 whose \(filter))
            if picked is {} then error "재생할 곡이 없습니다"
            if not (exists user playlist \(name)) then make new user playlist with properties {name:\(name)}
            set queueList to user playlist \(name)
            delete every track of queueList
            duplicate picked to queueList
            play queueList
        end tell
        """
    }
}

/// AppleScript 문자열 리터럴 (큰따옴표로 감싸고 \ 와 " 를 이스케이프)
public enum AppleScriptText {
    public static func literal(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// 지금 재생 중인 곡 (`MusicScript.nowPlaying` 의 출력)
public struct MusicNowPlaying: Sendable, Equatable {
    public var isPlaying: Bool
    public var name: String
    public var artist: String
    public var album: String

    public static func parse(_ output: String) -> MusicNowPlaying? {
        let line = output.trimmingCharacters(in: .newlines)
        let parts = line.components(separatedBy: "\t")
        guard parts.count >= 4, !parts[1].isEmpty else { return nil }
        return MusicNowPlaying(isPlaying: parts[0] == "playing", name: parts[1], artist: parts[2], album: parts[3])
    }

    /// "곡 — 아티스트" (아티스트가 없으면 곡만)
    public var summary: String {
        artist.isEmpty ? name : "\(name) — \(artist)"
    }
}

/// 라이브러리 읽은 결과 (`MusicScript.libraryJSON`). 앨범·아티스트는 곡에서 모은다.
public struct MusicLibrarySnapshot: Sendable, Equatable {
    public struct Track: Sendable, Equatable, Hashable {
        public var persistentID: String
        public var name: String
        public var artist: String
        public var album: String
        public var albumArtist: String
    }

    public struct Album: Sendable, Equatable, Hashable {
        public var name: String
        /// 앨범 아티스트 (없으면 첫 곡의 아티스트)
        public var artist: String
        public var trackCount: Int
    }

    public struct Artist: Sendable, Equatable, Hashable {
        public var name: String
        public var trackCount: Int
    }

    public struct Playlist: Sendable, Equatable, Hashable {
        public var persistentID: String
        public var name: String
    }

    public var tracks: [Track]
    public var albums: [Album]
    public var artists: [Artist]
    public var playlists: [Playlist]

    public init(tracks: [Track] = [], playlists: [Playlist] = []) {
        self.tracks = tracks
        self.playlists = playlists
        var albumOrder: [String] = []
        var albumInfo: [String: Album] = [:]
        var artistOrder: [String] = []
        var artistCounts: [String: Int] = [:]
        for track in tracks {
            if !track.album.isEmpty {
                if albumInfo[track.album] == nil {
                    albumOrder.append(track.album)
                    albumInfo[track.album] = Album(name: track.album, artist: track.albumArtist.isEmpty ? track.artist : track.albumArtist, trackCount: 0)
                }
                albumInfo[track.album]?.trackCount += 1
            }
            if !track.artist.isEmpty {
                if artistCounts[track.artist] == nil { artistOrder.append(track.artist) }
                artistCounts[track.artist, default: 0] += 1
            }
        }
        self.albums = albumOrder.compactMap { albumInfo[$0] }
        self.artists = artistOrder.map { Artist(name: $0, trackCount: artistCounts[$0] ?? 0) }
    }

    public var isEmpty: Bool { tracks.isEmpty && playlists.isEmpty }

    /// JSON → 라이브러리. 배열 길이가 서로 다르면 짧은 쪽에 맞춘다. 폴더 재생목록과 톡톡 대기열 재생목록은 뺀다. 깨진 JSON 은 nil.
    public static func parse(_ data: Data) -> MusicLibrarySnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let tracks = root["tracks"] as? [String: Any] ?? [:]
        let ids = strings(tracks["ids"])
        let names = strings(tracks["names"])
        let artists = strings(tracks["artists"])
        let albums = strings(tracks["albums"])
        let albumArtists = strings(tracks["albumArtists"])
        let count = min(ids.count, names.count)
        let parsedTracks = (0..<count).compactMap { index -> Track? in
            guard !ids[index].isEmpty, !names[index].isEmpty else { return nil }
            return Track(
                persistentID: ids[index],
                name: names[index],
                artist: artists.indices.contains(index) ? artists[index] : "",
                album: albums.indices.contains(index) ? albums[index] : "",
                albumArtist: albumArtists.indices.contains(index) ? albumArtists[index] : ""
            )
        }
        let playlists = root["playlists"] as? [String: Any] ?? [:]
        let playlistIDs = strings(playlists["ids"])
        let playlistNames = strings(playlists["names"])
        let special = strings(playlists["special"])
        let parsedPlaylists = (0..<min(playlistIDs.count, playlistNames.count)).compactMap { index -> Playlist? in
            let kind = special.indices.contains(index) ? special[index] : "none"
            let name = playlistNames[index]
            guard !name.isEmpty, kind != "folder", name != MusicScript.queuePlaylistName else { return nil }
            return Playlist(persistentID: playlistIDs[index], name: name)
        }
        return MusicLibrarySnapshot(tracks: parsedTracks, playlists: parsedPlaylists)
    }

    private static func strings(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).map { ($0 as? String) ?? "" }
    }
}

/// 라이브러리 검색 결과 하나
public struct MusicMatch: Sendable, Equatable, Hashable {
    public enum Kind: Int, Sendable, Hashable, Comparable {
        // 점수가 같으면 큰 단위(재생목록 → 아티스트 → 앨범 → 곡) 먼저
        case playlist = 0
        case artist = 1
        case album = 2
        case track = 3

        public static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public var kind: Kind
    public var id: String
    public var title: String
    public var subtitle: String
    public var command: MusicCommand
    public var score: Double
}

/// `music <글자>` 의 라이브러리 검색. 이름의 낱말 시작 이상만 받는다 (퍼지 소음 방지, 연락처와 같은 규칙).
public enum MusicSearch {
    public static func matches(_ text: String, in library: MusicLibrarySnapshot, limit: Int) -> [MusicMatch] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, limit > 0 else { return [] }
        var results: [MusicMatch] = []
        var visited = 0
        var cancelled = false
        func consider(_ keys: [String], make: (Double) -> MusicMatch) {
            // 수만 곡 라이브러리에서 이미 취소된 입력의 검색을 끝까지 돌지 않게
            visited += 1
            if visited & 511 == 0, Task.isCancelled { cancelled = true }
            guard !cancelled, let match = FuzzyMatcher.bestMatch(needle, keys: keys), match.kind >= .wordStart else { return }
            results.append(make(match.score))
        }
        for playlist in library.playlists {
            consider([playlist.name]) { score in
                MusicMatch(kind: .playlist, id: "playlist:" + playlist.persistentID, title: playlist.name, subtitle: "재생목록",
                           command: .playPlaylist(persistentID: playlist.persistentID), score: score)
            }
        }
        for artist in library.artists {
            consider([artist.name]) { score in
                MusicMatch(kind: .artist, id: "artist:" + artist.name, title: artist.name, subtitle: "아티스트 · \(artist.trackCount)곡",
                           command: .playArtist(artist.name), score: score)
            }
        }
        for album in library.albums {
            consider([album.name]) { score in
                let by = album.artist.isEmpty ? "" : "\(album.artist) · "
                return MusicMatch(kind: .album, id: "album:" + album.name, title: album.name, subtitle: "앨범 · \(by)\(album.trackCount)곡",
                                  command: .playAlbum(album.name), score: score)
            }
        }
        for track in library.tracks {
            consider([track.name]) { score in
                let detail = [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · ")
                return MusicMatch(kind: .track, id: "track:" + track.persistentID, title: track.name,
                                  subtitle: detail.isEmpty ? "곡" : "곡 · \(detail)", command: .playTrack(persistentID: track.persistentID), score: score)
            }
        }
        if cancelled { return [] }
        results.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.kind != b.kind { return a.kind < b.kind }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        return Array(results.prefix(limit))
    }

    /// 무작위 앨범 하나 (`random`). 앨범이 없으면 nil. `pick` 은 0..<count 에서 하나를 고른다 (테스트는 고정값).
    public static func randomAlbum(in library: MusicLibrarySnapshot, pick: (Int) -> Int = { Int.random(in: 0..<$0) }) -> MusicLibrarySnapshot.Album? {
        guard !library.albums.isEmpty else { return nil }
        let index = pick(library.albums.count)
        return library.albums[min(max(index, 0), library.albums.count - 1)]
    }
}
