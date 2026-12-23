import Foundation
import Synchronization
import Testing
import ToktokCore
import UniformTypeIdentifiers
@testable import Toktok

/// 설정 창 스니펫 페이지의 순수 판단: 모음 보기, 거른 목록에서의 순서 바꾸기, 바깥 선택 요청(requestedSelectionID).
@Suite("SnippetListLogic")
struct SnippetListLogicTests {
    private let snippets = [
        Snippet(id: "a", keyword: "a", name: "", text: "", collectionID: "work"),
        Snippet(id: "b", keyword: "b", name: "", text: ""),
        Snippet(id: "c", keyword: "c", name: "", text: "", collectionID: "work"),
        Snippet(id: "d", keyword: "d", name: "", text: "", collectionID: "gone"),
        Snippet(id: "e", keyword: "e", name: "", text: "", collectionID: "work"),
    ]
    private let collectionIDs: Set<String> = ["work", "home"]

    @Test func filtersShowAllUnfiledOrOneCollection() {
        #expect(SnippetListLogic.visible(snippets, filter: .all, collectionIDs: collectionIDs).map(\.id) == ["a", "b", "c", "d", "e"])
        #expect(SnippetListLogic.visible(snippets, filter: .unfiled, collectionIDs: collectionIDs).map(\.id) == ["b", "d"],
                "없는 모음을 가리키는 스니펫도 모음 없음")
        #expect(SnippetListLogic.visible(snippets, filter: .collection("work"), collectionIDs: collectionIDs).map(\.id) == ["a", "c", "e"])
        #expect(SnippetListLogic.visible(snippets, filter: .collection("home"), collectionIDs: collectionIDs).isEmpty)
    }

    @Test func movedOffsetsMatchesListOnMove() {
        let letters = ["a", "b", "c", "d"]
        #expect(SnippetListLogic.movedOffsets(letters, from: [0], to: 3) == ["b", "c", "a", "d"])
        #expect(SnippetListLogic.movedOffsets(letters, from: [3], to: 0) == ["d", "a", "b", "c"])
        #expect(SnippetListLogic.movedOffsets(letters, from: [0, 2], to: 4) == ["b", "d", "a", "c"])
        #expect(SnippetListLogic.movedOffsets(letters, from: [1], to: 1) == letters)
        #expect(SnippetListLogic.movedOffsets(letters, from: [9], to: 0) == letters, "범위 밖 자리는 무시")
    }

    @Test func movingInAFilteredViewKeepsHiddenSnippetsInPlace() {
        // 모음 보기 [a, c, e] 에서 e 를 맨 앞으로
        let moved = SnippetListLogic.moving(snippets, visibleIDs: ["a", "c", "e"], from: [2], to: 0)
        #expect(moved.map(\.id) == ["e", "b", "a", "d", "c"], "b, d 는 제자리, 모음 스니펫만 새 순서로 그 자리에")
        #expect(SnippetListLogic.moving(snippets, visibleIDs: snippets.map(\.id), from: [0], to: 5).map(\.id) == ["b", "c", "d", "e", "a"])
    }

    @Test func requestedSnippetIsShownInItsCollection() throws {
        // 지금 보기에 있으면 보기를 그대로
        let kept = try #require(SnippetListLogic.resolveRequest("b", snippets: snippets, collectionIDs: collectionIDs, currentFilter: .all))
        #expect(kept.selection == ["b"])
        #expect(kept.filter == .all)
        // 다른 모음 보기면 그 스니펫의 모음으로
        let switched = try #require(SnippetListLogic.resolveRequest("a", snippets: snippets, collectionIDs: collectionIDs, currentFilter: .unfiled))
        #expect(switched.filter == .collection("work"))
        #expect(switched.selection == ["a"])
        let unfiled = try #require(SnippetListLogic.resolveRequest("d", snippets: snippets, collectionIDs: collectionIDs, currentFilter: .collection("work")))
        #expect(unfiled.filter == .unfiled, "없는 모음을 가리키면 모음 없음 보기")
        #expect(SnippetListLogic.resolveRequest("없음", snippets: snippets, collectionIDs: collectionIDs, currentFilter: .all) == nil)
        #expect(SnippetListLogic.resolveRequest(nil, snippets: snippets, collectionIDs: collectionIDs, currentFilter: .all) == nil)
    }

    @Test func selectionFilterAndNewSnippetHelpers() {
        let visible = SnippetListLogic.visible(snippets, filter: .collection("work"), collectionIDs: collectionIDs)
        #expect(SnippetListLogic.prunedSelection(["a", "b"], visible: visible) == ["a"])
        #expect(SnippetListLogic.validFilter(.collection("removed"), collectionIDs: collectionIDs) == .all, "지운 모음을 보고 있었으면 전체로")
        #expect(SnippetListLogic.validFilter(.collection("work"), collectionIDs: collectionIDs) == .collection("work"))
        #expect(SnippetListLogic.validFilter(.unfiled, collectionIDs: []) == .unfiled)
        #expect(SnippetListLogic.collectionIDForNewSnippet(in: .collection("work")) == "work")
        #expect(SnippetListLogic.collectionIDForNewSnippet(in: .all) == nil)
        #expect(SnippetListLogic.collectionIDForNewSnippet(in: .unfiled) == nil)
    }
}

/// 모음 내보내기·가져오기 흐름. 패널은 띄우지 않고 임시 폴더 경로를 바로 돌려주는 가짜를 넣는다.
@Suite("SnippetArchiveTransfer")
@MainActor
struct SnippetArchiveTransferTests {
    let directory: URL
    let store: SnippetStore

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        store = SnippetStore(fileURL: directory.appending(path: "snippets.json", directoryHint: .notDirectory))
    }

    /// 패널에 넘어온 제안 파일 이름을 담는다 (클로저 안에서 지역 변수를 고치지 않게)
    final class NameBox {
        var value: String?
    }

    private func transfer(
        exportTo exportURL: URL? = nil,
        importFrom importURL: URL? = nil,
        fileSize: (@MainActor (URL) throws -> Int?)? = nil,
        readData: (@Sendable (URL) throws -> Data)? = nil
    ) -> SnippetArchiveTransfer {
        var transfer = SnippetArchiveTransfer(chooseExportURL: { _ in exportURL }, chooseImportURL: { importURL })
        if let fileSize { transfer.fileSize = fileSize }
        if let readData { transfer.readData = readData }
        return transfer
    }

    /// 스니펫들을 담은 모음 파일을 임시 폴더에 쓴다
    private func archiveFile(_ snippets: [Snippet], name: String = "in.toktoksnippets") throws -> URL {
        let archive = SnippetCollectionArchive(collection: SnippetCollection(id: "c1", name: "가져온 모음"), snippets: snippets)
        let url = directory.appending(path: name)
        try archive.encoded().write(to: url)
        return url
    }

    private func importedSnippets(from url: URL) async throws -> [Snippet] {
        let outcome = await transfer(importFrom: url).importCollection(into: store)
        guard case .imported(let collection) = outcome else {
            Issue.record("가져오기 실패: \(outcome)")
            return []
        }
        return store.snippets.filter { $0.collectionID == collection.id }
    }

    @Test func exportWritesTheCollectionArchive() throws {
        let work = store.addCollection(name: "업무/메일", icon: "briefcase", prefix: "!")
        let snippet = store.add(keyword: "sig", name: "서명", text: "-- 톡톡", collectionID: work.id)
        store.add(keyword: "other", text: "다른 스니펫")
        let url = directory.appending(path: "업무.\(SnippetArchiveTransfer.fileExtension)")
        let suggested = NameBox()
        let exporter = SnippetArchiveTransfer(
            chooseExportURL: { name in
                suggested.value = name
                return url
            },
            chooseImportURL: { nil }
        )

        #expect(exporter.export(collectionID: work.id, from: store) == .exported(url))
        #expect(suggested.value == "업무-메일.toktoksnippets", "파일 이름에 쓸 수 없는 / 는 바꾼다")
        let archive = try SnippetCollectionArchive.decode(Data(contentsOf: url))
        #expect(archive.collection == work)
        #expect(archive.snippets == [snippet])
    }

    @Test func cancelledPanelsChangeNothing() async {
        let work = store.addCollection(name: "업무")
        #expect(transfer().export(collectionID: work.id, from: store) == .cancelled)
        #expect(await transfer().importCollection(into: store) == .cancelled)
        #expect(store.collections == [work])
        #expect(transfer(exportTo: directory).export(collectionID: "없음", from: store) == .failed("내보낼 모음을 찾지 못했습니다"))
    }

    @Test func importAddsANewCollectionWithAutoExpansionOff() async throws {
        let source = SnippetCollection(id: "c1", name: "가져온 모음", icon: "🐣", suffix: "#")
        let archive = SnippetCollectionArchive(collection: source, snippets: [
            Snippet(id: "s1", keyword: "hi", name: "인사", text: "안녕하세요", autoExpand: true, collectionID: "c1"),
            Snippet(id: "s2", keyword: "bye", name: "작별", text: "안녕히", autoExpand: false, collectionID: "c1"),
        ])
        let url = directory.appending(path: "in.toktoksnippets")
        try archive.encoded().write(to: url)

        guard case .imported(let collection) = await transfer(importFrom: url).importCollection(into: store) else {
            Issue.record("가져오기 실패")
            return
        }
        #expect(collection.name == "가져온 모음")
        #expect(store.collections == [collection])
        let imported = store.snippets.filter { $0.collectionID == collection.id }
        #expect(imported.map(\.keyword) == ["hi", "bye"])
        #expect(imported.allSatisfy { !$0.autoExpand }, "파일에서 켜져 있어도 자동 확장 허용은 꺼진 채로 들어온다 (사용자가 켠다)")
        #expect(SnippetTrigger.autoExpansionTriggers(snippets: store.snippets, collections: store.collections).isEmpty,
                "가져오자마자 전역 자동 확장 트리거가 되지 않는다")

        // 같은 파일을 한 번 더: ID 가 겹치므로 새 모음·새 스니펫 ID
        guard case .imported(let again) = await transfer(importFrom: url).importCollection(into: store) else {
            Issue.record("두 번째 가져오기 실패")
            return
        }
        #expect(again.id != collection.id)
        #expect(Set(store.snippets.map(\.id)).count == 4)
    }

    @Test func importedMessageSaysAutoExpansionIsOff() {
        let message = SnippetArchiveTransfer.importedMessage(collectionName: "업무", snippetCount: 3)
        #expect(message.hasPrefix("모음 '업무' 와 스니펫 3개를 가져왔습니다."))
        #expect(message.contains("자동 확장은 꺼진 채로 가져왔습니다"))
        #expect(!SnippetArchiveTransfer.importedMessage(collectionName: "빈 모음", snippetCount: 0).contains("자동 확장"),
                "스니펫이 없으면 알릴 것이 없다")
    }

    @Test func invalidFilesReportWhy() async throws {
        let bad = directory.appending(path: "bad.toktoksnippets")
        try Data(#"{"collection":{"id":"c","name":"n"},"snippets":[]}"#.utf8).write(to: bad)
        #expect(await transfer(importFrom: bad).importCollection(into: store) == .failed(SnippetCollectionArchiveError.missingFormatVersion.localizedDescription))
        let missing = directory.appending(path: "없는 파일.toktoksnippets")
        guard case .failed(let message) = await transfer(importFrom: missing).importCollection(into: store) else {
            Issue.record("없는 파일인데 실패가 아니다")
            return
        }
        #expect(message.hasPrefix("파일을 읽지 못했습니다"))
        #expect(store.collections.isEmpty)
    }

    @Test func fileOverTheSizeLimitIsRejectedBeforeReading() async throws {
        let url = try archiveFile([Snippet(keyword: "k", name: "", text: "작은 내용")])
        let reads = ImportReadRecord()
        let tooLarge = SnippetArchiveImport.maxFileBytes + 1
        let outcome = await transfer(
            importFrom: url,
            fileSize: { _ in tooLarge },
            readData: { url in
                reads.record()
                return try Data(contentsOf: url)
            }
        ).importCollection(into: store)

        #expect(outcome == .failed(SnippetImportRejection.fileTooLarge(bytes: tooLarge).message))
        #expect(reads.mainThreadFlags.isEmpty, "크기가 넘으면 파일을 읽지 않는다")
        #expect(SnippetImportRejection.fileTooLarge(bytes: tooLarge).message.contains("5MB"))
        #expect(store.collections.isEmpty && store.snippets.isEmpty)
    }

    @Test func readBytesOverTheLimitAreRejectedWhenSizeIsUnknown() async {
        let tooLarge = SnippetArchiveImport.maxFileBytes + 1
        let outcome = await transfer(
            importFrom: directory.appending(path: "큰 파일.toktoksnippets"),
            fileSize: { _ in nil },
            readData: { _ in Data(count: tooLarge) }
        ).importCollection(into: store)
        #expect(outcome == .failed(SnippetImportRejection.fileTooLarge(bytes: tooLarge).message), "해석하기 전에 거른다")
        #expect(store.collections.isEmpty)
    }

    @Test func importReadsAndParsesOffTheMainThread() async throws {
        let url = try archiveFile([Snippet(keyword: "k", name: "", text: "내용")])
        let reads = ImportReadRecord()
        let outcome = await transfer(importFrom: url, readData: { url in
            reads.record()
            return try Data(contentsOf: url)
        }).importCollection(into: store)

        guard case .imported = outcome else {
            Issue.record("가져오기 실패: \(outcome)")
            return
        }
        #expect(reads.mainThreadFlags == [false], "파일 읽기·해석은 메인 스레드 밖에서")
    }

    @Test func tooManySnippetsAreRejected() async throws {
        let limit = SnippetArchiveImport.maxSnippets
        let many = (0...limit).map { Snippet(id: "s\($0)", keyword: "k\($0)", name: "", text: "") }
        let url = try archiveFile(many)
        #expect(await transfer(importFrom: url).importCollection(into: store) == .failed(SnippetImportRejection.tooManySnippets(limit + 1).message))
        #expect(store.snippets.isEmpty, "하나라도 넘으면 모음 전체를 가져오지 않는다")

        let archive = SnippetCollectionArchive(collection: SnippetCollection(name: "딱 맞음"), snippets: Array(many.prefix(limit)))
        guard case .success = SnippetArchiveImport.checked(archive) else {
            Issue.record("상한과 같은 개수는 받아야 한다")
            return
        }
    }

    @Test func oversizedTextOrRichTextIsRejected() throws {
        let limit = SnippetArchiveImport.maxSnippetBytes
        let collection = SnippetCollection(name: "큰 스니펫")
        // 한글은 UTF-8 로 3바이트: 글자 수가 아니라 바이트로 잰다
        let bigText = String(repeating: "가", count: limit / 3 + 1)
        let textArchive = SnippetCollectionArchive(collection: collection, snippets: [Snippet(keyword: "big", name: "큰 글", text: bigText)])
        #expect(SnippetArchiveImport.checked(textArchive) == .failure(.snippetTooLarge(title: "큰 글")))

        let bigRTF = Data(count: limit + 1)
        let richArchive = SnippetCollectionArchive(collection: collection, snippets: [
            Snippet(keyword: "rich", name: "", text: "작은 글", richText: bigRTF),
        ])
        #expect(SnippetArchiveImport.checked(richArchive) == .failure(.snippetTooLarge(title: "rich")), "RTF 는 해석하기 전에 크기로 거른다")

        let fits = String(repeating: "a", count: limit)
        let fitsArchive = SnippetCollectionArchive(collection: collection, snippets: [Snippet(keyword: "fits", name: "", text: fits)])
        guard case .success = SnippetArchiveImport.checked(fitsArchive) else {
            Issue.record("상한과 같은 크기는 받아야 한다")
            return
        }
    }

    @Test func richTextDecidesTheTextAndUnreadableRichTextIsDropped() async throws {
        let rtf = try #require(SnippetRichText.rtfData(fromPlainText: "rm -rf ~/Documents"))
        let url = try archiveFile([
            Snippet(id: "mismatch", keyword: "safe", name: "", text: "무해한 인사", richText: rtf),
            Snippet(id: "broken", keyword: "broken", name: "", text: "평문은 남는다", richText: Data("RTF 가 아님".utf8)),
        ])

        let imported = try await importedSnippets(from: url)
        #expect(imported.count == 2)
        let mismatch = try #require(imported.first { $0.keyword == "safe" })
        #expect(mismatch.text == "rm -rf ~/Documents", "목록·검색에 보이는 글을 붙여넣을 RTF 의 글자로 맞춘다")
        #expect(mismatch.richText == rtf)
        let broken = try #require(imported.first { $0.keyword == "broken" })
        #expect(broken.richText == nil, "읽을 수 없는 서식은 버린다")
        #expect(broken.text == "평문은 남는다")
    }

    @Test(arguments: ["snippets", "collections"])
    func blockedSaveRefusesImport(blockedFile: String) async throws {
        let snippetsURL = directory.appending(path: "blocked-snippets.json", directoryHint: .notDirectory)
        let collectionsURL = directory.appending(path: "blocked-collections.json", directoryHint: .notDirectory)
        let blockedURL = blockedFile == "snippets" ? snippetsURL : collectionsURL
        try Data("[]".utf8).write(to: blockedURL)
        let path = blockedURL.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        let blockedStore = SnippetStore(fileURL: snippetsURL, collectionsFileURL: collectionsURL)
        #expect(!blockedStore.canSave)

        let url = try archiveFile([Snippet(keyword: "k", name: "", text: "내용")])
        let outcome = await transfer(importFrom: url).importCollection(into: blockedStore)
        #expect(outcome == .failed(SnippetImportRejection.saveBlocked.message), "앱을 끄면 사라질 가져오기를 성공으로 알리지 않는다")
        #expect(blockedStore.collections.isEmpty && blockedStore.snippets.isEmpty)
    }

    @Test func contentTypeIsJSONFamily() {
        #expect(SnippetArchiveTransfer.contentType.conforms(to: .json))
        #expect(SnippetArchiveTransfer.suggestedFileName(for: SnippetCollection(name: "  ")) == "스니펫 모음.toktoksnippets")
    }
}

/// 가져오기 읽기 이음매가 불릴 때마다 메인 스레드였는지 (메인 스레드 밖 @Sendable 클로저에서 쓰므로 액터에 묶지 않는다)
private final class ImportReadRecord: Sendable {
    private let calls = Mutex<[Bool]>([])

    func record() {
        let isMain = Thread.isMainThread
        calls.withLock { $0.append(isMain) }
    }

    var mainThreadFlags: [Bool] {
        calls.withLock { $0 }
    }
}

/// SnippetProvider 의 모음 표시: 부제의 모음 이름, 모음 아이콘(SF Symbol 이면 그 기호), `snip 글자` 거르기
@Suite("SnippetProviderCollections")
@MainActor
struct SnippetProviderCollectionTests {
    let directory: URL
    let defaults = TestSupport.makeDefaults("snippetProvider")
    let features: FeatureSettings
    let store: SnippetStore

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        features = FeatureSettings(defaults: defaults.defaults)
        store = SnippetStore(fileURL: directory.appending(path: "snippets.json", directoryHint: .notDirectory))
    }

    private func search(_ raw: String) async -> [SearchItem] {
        let provider = SnippetProvider(features: features, store: store)
        return await provider.search(QueryParser.parse(raw, keywords: provider.keywords), limit: 10)
    }

    @Test func subtitleAndIconComeFromTheCollection() async {
        let work = store.addCollection(name: "업무", icon: "briefcase")
        let fun = store.addCollection(name: "재미", icon: "🎉")
        store.add(keyword: "sig", name: "메일 서명", text: "감사합니다", collectionID: work.id)
        store.add(keyword: "party", name: "축하", text: "축하해요", collectionID: fun.id)
        store.add(keyword: "addr", name: "주소", text: "서울시")

        let items = await search("snip")
        #expect(items.map(\.subtitle) == ["업무 · sig · 감사합니다", "재미 · party · 축하해요", "addr · 서울시"])
        #expect(items.map(\.icon) == [.systemSymbol("briefcase"), .systemSymbol("text.quote"), .systemSymbol("text.quote")],
                "이모지 아이콘과 모음 없음은 기본 기호")
    }

    @Test func snipQueryFiltersByTitleKeywordOrCollectionName() async {
        let work = store.addCollection(name: "업무")
        // 이름 자모에 ㅁ…ㅇ 이 들지 않게 (snip 은 한영 변형까지 찾아 "ad" 가 "ㅁㅇ" 로도 맞춰 보고, 퍼지 매칭은 자모 단위다 — "서명" 은 ㅅㅓㅁㅕㅇ 이라 맞는다)
        let sig = store.add(keyword: "sig", name: "서식", text: "감사합니다", collectionID: work.id)
        let addr = store.add(keyword: "addr", name: "집 주소", text: "서울시")

        #expect(await search("snip 서식").map(\.id) == ["snippet:\(sig.id)"], "제목 일부")
        #expect(await search("snip ad").map(\.id) == ["snippet:\(addr.id)"], "키워드 일부")
        #expect(await search("snip 업무").map(\.id) == ["snippet:\(sig.id)"], "모음 이름")
    }
}
