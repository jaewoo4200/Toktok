import Foundation
import Testing
@testable import ToktokCore

/// SPEC F-15 Music: 라이브러리 JSON 읽기, 검색, 재생 제어 키워드, AppleScript 본문
@Suite("Music 라이브러리·명령")
struct MusicLibraryTests {
    private let json = """
    {"tracks":{"ids":["A1","A2","A3","B1"],"names":["Hype Boy","Attention","Cookie","Dynamite"],
     "artists":["NewJeans","NewJeans","NewJeans","BTS"],"albums":["New Jeans","New Jeans","New Jeans","BE"],
     "albumArtists":["NewJeans","","NewJeans",""]},
     "playlists":{"ids":["P1","P2","P3"],"names":["드라이브","폴더","톡톡 재생 대기열"],"special":["none","folder","none"]}}
    """

    private func library() throws -> MusicLibrarySnapshot {
        try #require(MusicLibrarySnapshot.parse(Data(json.utf8)))
    }

    @Test func parsesTracksAlbumsArtistsPlaylists() throws {
        let library = try library()
        #expect(library.tracks.count == 4)
        #expect(library.tracks[1].albumArtist == "")
        #expect(library.albums == [
            .init(name: "New Jeans", artist: "NewJeans", trackCount: 3),
            .init(name: "BE", artist: "BTS", trackCount: 1),
        ])
        #expect(library.artists.map(\.name) == ["NewJeans", "BTS"])
        #expect(library.artists[0].trackCount == 3)
        // 폴더와 톡톡 대기열 재생목록은 뺀다
        #expect(library.playlists == [.init(persistentID: "P1", name: "드라이브")])
    }

    @Test func emptyAndBrokenJSON() {
        let empty = MusicLibrarySnapshot.parse(Data(#"{"tracks":{"ids":[],"names":[]},"playlists":{"ids":[],"names":[]}}"#.utf8))
        #expect(empty?.isEmpty == true)
        #expect(MusicLibrarySnapshot.parse(Data("not json".utf8)) == nil)
        // 배열 길이가 다르면 짧은 쪽에 맞춘다
        let ragged = MusicLibrarySnapshot.parse(Data(#"{"tracks":{"ids":["1","2"],"names":["a"]}}"#.utf8))
        #expect(ragged?.tracks.count == 1)
    }

    @Test func searchFindsEachKindAndOrders() throws {
        let library = try library()
        let new = MusicSearch.matches("new", in: library, limit: 10)
        // 아티스트·앨범 이름이 "New" 로 시작 → 아티스트 먼저(같은 점수면 큰 단위)
        #expect(new.first?.kind == .artist)
        #expect(new.contains { $0.kind == .album && $0.title == "New Jeans" })
        let hype = MusicSearch.matches("hype", in: library, limit: 10)
        #expect(hype.map(\.id) == ["track:A1"])
        #expect(hype[0].subtitle == "곡 · NewJeans · New Jeans")
        #expect(hype[0].command == .playTrack(persistentID: "A1"))
        #expect(MusicSearch.matches("드라", in: library, limit: 10).map(\.command) == [.playPlaylist(persistentID: "P1")])
        #expect(MusicSearch.matches("", in: library, limit: 10).isEmpty)
        #expect(MusicSearch.matches("new", in: library, limit: 1).count == 1)
    }

    @Test func randomAlbumUsesPicker() throws {
        let library = try library()
        #expect(MusicSearch.randomAlbum(in: library, pick: { _ in 1 })?.name == "BE")
        #expect(MusicSearch.randomAlbum(in: MusicLibrarySnapshot(), pick: { _ in 0 }) == nil)
    }

    @Test func controlKeywords() {
        #expect(MusicControlKeywords.plainCommands(matching: "back") == [.previous])
        #expect(MusicControlKeywords.plainCommands(matching: "Random") == [.randomAlbum])
        // 접두(두 글자부터), 같은 명령은 한 번, 여러 낱말·한 글자는 없음
        #expect(MusicControlKeywords.plainCommands(matching: "pa") == [.pause])
        #expect(MusicControlKeywords.plainCommands(matching: "vol") == [.volumeMax, .volumeMid])
        #expect(MusicControlKeywords.plainCommands(matching: "pr") == [.previous])
        #expect(MusicControlKeywords.plainCommands(matching: "p").isEmpty)
        #expect(MusicControlKeywords.plainCommands(matching: "next js").isEmpty)
        #expect(MusicControlKeywords.plainCommands(matching: "nextjs").isEmpty)
        #expect(MusicControlKeywords.plainWords(for: .previous) == ["back", "previous"])
        #expect(MusicControlKeywords.commands(matching: "") == MusicControlKeywords.playerOrder)
        #expect(MusicControlKeywords.commands(matching: "ne") == [.next])
        #expect(MusicControlKeywords.commands(matching: "다음") == [.next])
        #expect(MusicControlKeywords.commands(matching: "vol") == [.volumeMax, .volumeMid])
        #expect(MusicControlKeywords.commands(matching: "zzz").isEmpty)
    }

    @Test(arguments: [
        MusicCommand.playPause, .play, .pause, .next, .previous, .randomAlbum, .volumeMax, .volumeMid,
        .playTrack(persistentID: "ABC"), .playPlaylist(persistentID: "P"), .playAlbum("New Jeans"), .playArtist("A:B"),
    ])
    func payloadRoundTrips(command: MusicCommand) {
        #expect(MusicCommand(payload: command.payload) == command)
    }

    @Test func badPayloadsAreNil() {
        #expect(MusicCommand(payload: "") == nil)
        #expect(MusicCommand(payload: "track:") == nil)
        #expect(MusicCommand(payload: "song:1") == nil)
    }

    @Test func scriptSources() {
        #expect(MusicScript.source(for: .playPause) == "tell application \"Music\" to playpause")
        #expect(MusicScript.source(for: .next) == "tell application \"Music\" to next track")
        #expect(MusicScript.source(for: .playTrack(persistentID: "A\"1")) ==
            "tell application \"Music\" to play (first track of library playlist 1 whose persistent ID is \"A\\\"1\")")
        let album = MusicScript.source(for: .playAlbum("Best \\ Of")) ?? ""
        #expect(album.contains("whose album is \"Best \\\\ Of\""))
        #expect(album.contains("user playlist \"톡톡 재생 대기열\""))
        // 곡마다 Apple Event 를 보내지 않고 한 번에 복사한다
        #expect(album.contains("duplicate picked to queueList"))
        #expect(!album.contains("repeat"))
        #expect(MusicScript.source(for: .volumeMax) == nil)
        #expect(MusicScript.source(for: .randomAlbum) == nil)
        #expect(!MusicCommand.volumeMid.needsMusicApp)
        #expect(MusicCommand.next.needsMusicApp)
    }

    @Test func nowPlayingParse() {
        let playing = MusicNowPlaying.parse("playing\tHype Boy\tNewJeans\tNew Jeans\n")
        #expect(playing == MusicNowPlaying(isPlaying: true, name: "Hype Boy", artist: "NewJeans", album: "New Jeans"))
        #expect(playing?.summary == "Hype Boy — NewJeans")
        #expect(MusicNowPlaying.parse("paused\tSong\t\t")?.isPlaying == false)
        #expect(MusicNowPlaying.parse("paused\tSong\t\t")?.summary == "Song")
        #expect(MusicNowPlaying.parse("") == nil)
    }

    @Test func appleScriptLiteral() {
        #expect(AppleScriptText.literal("a\"b\\c") == "\"a\\\"b\\\\c\"")
    }
}
