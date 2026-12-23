import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 파일로 다루는 워크플로 결과 (workflows-6 연락처 File Filter, workflows-7 type:file 항목·File Filter 경로, workflows-10 mods 아이콘 payload).
/// 연락처는 가짜 검색(실제 연락처·권한 대화상자에 닿지 않는다), 스크립트는 가짜 실행기로 돌린다.
@Suite("Workflow file items")
@MainActor
final class WorkflowFileItemsTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let world = FakeProviderWorld()
    private let provider: WorkflowProvider
    private let workflow: InstalledWorkflow

    /// 사용자의 'Call or SMS contact' 와 같은 모양의 연락처 File Filter
    private static let contactFields: [[String: Any]] = [
        ["field": "kMDItemDisplayName", "value": "{query}", "split": true, "words": true, "not": false],
        ["field": "kMDItemFinderComment", "value": "{query}", "split": true, "words": true, "not": false],
        ["field": "kMDItemPhoneNumbers", "value": "*", "split": false, "words": false, "not": false],
    ]

    init() throws {
        let env = try WorkflowTestEnvironment()
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("files"),
            name: "Files Test",
            objects: [
                WorkflowPlist.object("contact", "alfred.workflow.input.filefilter", [
                    "keyword": "ring",
                    "withspace": true,
                    "title": "Call...",
                    "subtext": "Call contact",
                    "fields": Self.contactFields,
                    "scopes": ["~/Library/Application Support/AddressBook"],
                    "types": ["com.apple.addressbook.person"],
                    "anchorfields": true,
                    "daterange": 0,
                ]),
                WorkflowPlist.object("sf", "alfred.workflow.input.scriptfilter", [
                    "keyword": "fl",
                    "withspace": true,
                    "argumenttype": 1,
                    "script": "echo unused",
                    "scriptargtype": 1,
                    "type": 0,
                    "queuemode": 1,
                    "queuedelaymode": 0,
                ]),
            ]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.FILES", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.FILES"))
        store.setEnabled(true, for: workflow)
        self.env = env
        self.store = store
        self.workflow = workflow
        provider = WorkflowProvider(store: store, usageCount: { _ in 0 }, dependencies: world.dependencies)
    }

    deinit {
        env.cleanup()
    }

    private func search(_ keyword: String, _ text: String) async -> [SearchItem] {
        await provider.search(ParsedQuery(raw: "\(keyword) \(text)", mode: .keyword(keyword), text: text), limit: 20)
    }

    // MARK: - 연락처 File Filter (workflows-6)

    @Test func contactFileFilterSearchesContactsAndPassesMetadataPath() async throws {
        world.contactResult = .records([
            WorkflowContactRecord(identifier: "AAAA-1111:ABPerson", name: "김민수", organization: ""),
            WorkflowContactRecord(identifier: "BBBB-2222:ABPerson", name: "Minsu Kim", organization: "Acme"),
        ])
        let items = await search("ring", "minsu")
        #expect(items.map(\.title) == ["김민수", "Minsu Kim"])
        let query = try #require(world.contactQueries.last)
        #expect(query.words == ["minsu"])
        #expect(query.requiredFields == ["kMDItemPhoneNumbers"], "고정값 필드는 조건이다")
        #expect(query.excludedFields.isEmpty)

        let first = try #require(items.first)
        let path = try #require(first.payload[WorkflowPayload.arg])
        #expect(path.hasSuffix("/Library/Application Support/AddressBook/Metadata/AAAA-1111:ABPerson.abcdp"))
        // 사용자 AppleScript 처럼 'Metadata/' 와 첫 '.' 사이를 잘라 person id 를 얻을 수 있어야 한다
        let afterMetadata = try #require(path.range(of: "Metadata/")).upperBound
        let firstDot = try #require(path.firstIndex(of: "."))
        #expect(firstDot > afterMetadata, "경로의 첫 '.' 은 확장자여야 한다")
        #expect(String(path[afterMetadata..<firstDot]) == "AAAA-1111:ABPerson")
        #expect(first.subtitle == "Call contact", "소속이 없으면 객체 부제")
        #expect(items[1].subtitle == "Acme")
        #expect(first.path == nil, "메타데이터 파일은 실제 파일이 아닐 수 있어 파일 항목으로 다루지 않는다")
    }

    @Test func contactFileFilterWithoutPermissionShowsGuide() async {
        world.contactResult = .accessDenied
        let items = await search("ring", "kim")
        #expect(items.count == 1)
        #expect(items.first?.payload[WorkflowPayload.valid] == "0")
        #expect(items.first?.title.contains("권한") == true)
    }

    @Test func contactQueryKeepsWholeTextWhenSplitIsOff() {
        let input = AlfredFileFilterInput(keyword: "c", fields: [
            AlfredFileFilterField(field: "kMDItemDisplayName", value: "{query}", splitsWords: false),
            AlfredFileFilterField(field: "kMDItemEmailAddresses", value: "*", isNegated: true),
        ], types: ["com.apple.addressbook.person"])
        let query = WorkflowContactQuery.make(input: input, text: " Hong Gil ", limit: 40)
        #expect(query.words == ["Hong Gil"])
        #expect(query.excludedFields == ["kMDItemEmailAddresses"])
        #expect(query.requiredFields.isEmpty)
    }

    @Test(arguments: [
        (["kim"], "Minsu Kim", true),
        (["min", "ki"], "Minsu Kim", true),
        (["insu"], "Minsu Kim", false),
        (["길동"], "홍길동", true),
        (["홍", "동"], "홍길동", true),
        (["ACME"], "Minsu Kim", false),
        (["jose"], "José Park", true),
    ])
    func contactNameMatching(words: [String], name: String, expected: Bool) {
        #expect(WorkflowContactsSearch.matches(words: words, name: name) == expected)
    }

    @Test func contactNameMatchingLooksAtNicknameAndOrganization() {
        #expect(WorkflowContactsSearch.matches(words: ["acme"], name: "Minsu Kim", organization: "Acme Corp"))
        #expect(WorkflowContactsSearch.matches(words: ["mini"], name: "Minsu Kim", nickname: "Mini"))
    }

    @Test func contactConstraints() {
        let needsPhone = WorkflowContactQuery(words: [], requiredFields: ["kMDItemPhoneNumbers", "kMDItemFinderComment"], excludedFields: [], limit: 10)
        #expect(WorkflowContactsSearch.satisfies(needsPhone, hasPhone: true, hasEmail: false))
        #expect(!WorkflowContactsSearch.satisfies(needsPhone, hasPhone: false, hasEmail: true))
        let noEmail = WorkflowContactQuery(words: [], requiredFields: [], excludedFields: ["kMDItemEmailAddresses"], limit: 10)
        #expect(WorkflowContactsSearch.satisfies(noEmail, hasPhone: false, hasEmail: false))
        #expect(!WorkflowContactsSearch.satisfies(noEmail, hasPhone: false, hasEmail: true))
    }

    @Test func spotlightPredicateTreatsFixedFieldsAsConstraints() {
        let input = AlfredFileFilterInput(keyword: "call", fields: [
            AlfredFileFilterField(field: "kMDItemDisplayName"),
            AlfredFileFilterField(field: "kMDItemFinderComment"),
            AlfredFileFilterField(field: "kMDItemPhoneNumbers", value: "*", splitsWords: false, matchesWords: false),
        ], types: ["com.apple.addressbook.person"])
        let predicate = WorkflowFileSearch.predicate(for: input, query: "kim")
        #expect(predicate == #"((kMDItemDisplayName == "kim*"cdw) || (kMDItemFinderComment == "kim*"cdw)) && kMDItemPhoneNumbers == "*"cd && (kMDItemContentType == "com.apple.addressbook.person")"#)
    }

    // MARK: - type:file 스크립트 필터 항목 (workflows-7)

    @Test func fileTypeItemsCarryPathAndMissingFilesAreDropped() async throws {
        let existing = env.scratch.appendingPathComponent("report.txt")
        try "x".write(to: existing, atomically: true, encoding: .utf8)
        let missing = env.scratch.appendingPathComponent("missing.txt").path
        let json = #"""
        {"items": [
          {"title": "있음", "type": "file", "arg": "\#(existing.path)"},
          {"title": "없음", "type": "file", "arg": "\#(missing)"},
          {"title": "확인 안 함", "type": "file:skipcheck", "arg": "\#(missing)"},
          {"title": "보통", "arg": "\#(existing.path)"}
        ]}
        """#
        let task = Task { await search("fl", "r") }
        await TestSupport.waitUntil("실행") { world.runner.started == ["r"] }
        world.runner.finish("r", stdout: json)
        let items = await task.value
        #expect(items.map(\.title) == ["있음", "확인 안 함", "보통"])
        #expect(items[0].path == existing.path)
        #expect(items[1].path == missing, "skipcheck 는 없어도 경로를 둔다")
        #expect(items[2].path == nil, "보통 항목은 파일로 다루지 않는다")
        #expect(items[0].payload[WorkflowPayload.workflowID] != nil, "워크플로 payload 는 그대로")
    }

    @Test func modsIconIsResolvedIntoModsPayload() async throws {
        let json = #"""
        {"items": [{"title": "A", "arg": "a", "mods": {
          "cmd": {"subtitle": "⌘", "icon": {"path": "cmd.png"}},
          "alt": {"icon": {"type": "filetype", "path": "public.jpeg"}}
        }}]}
        """#
        let task = Task { await search("fl", "m") }
        await TestSupport.waitUntil("실행") { world.runner.started == ["m"] }
        world.runner.finish("m", stdout: json)
        let item = try #require(await task.value.first)
        let raw = try #require(item.payload[WorkflowPayload.mods])
        let mods = try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: [String: Any]])
        let cmdIcon = try #require(mods["cmd"]?["icon"] as? [String: String])
        #expect(cmdIcon["type"] == "image")
        #expect(cmdIcon["path"] == workflow.folder.appendingPathComponent("cmd.png").path)
        #expect((mods["alt"]?["icon"] as? [String: String]) == ["type": "filetype", "path": "public.jpeg"])
    }
}

/// File Filter Limit and Sort (workflows-24) 와 withspace=false 에 붙여 쓴 인자 (leftovers-10)
@Suite("Workflow file filter sort and glued keywords")
@MainActor
final class WorkflowFileFilterSortTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let world = FakeProviderWorld()
    private let provider: WorkflowProvider

    init() throws {
        let env = try WorkflowTestEnvironment()
        var glued = WorkflowPlist.keyword("glue", keyword: "gq", argument: 1, text: "Glued {query}", subtext: "")
        var config = glued["config"] as? [String: Any] ?? [:]
        config["withspace"] = false
        glued["config"] = config
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("glue"),
            name: "Glue Test",
            objects: [glued, WorkflowPlist.keyword("spaced", keyword: "sq", argument: 1, text: "Spaced {query}", subtext: "")]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.GLUE", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.GLUE"))
        store.setEnabled(true, for: workflow)
        self.env = env
        self.store = store
        provider = WorkflowProvider(store: store, usageCount: { _ in 0 }, dependencies: world.dependencies)
    }

    deinit {
        env.cleanup()
    }

    @Test func dateRangeBecomesSpotlightClause() {
        let input = AlfredFileFilterInput(keyword: "f", fields: [AlfredFileFilterField(field: "kMDItemFSName")], dateRange: 3)
        let predicate = WorkflowFileSearch.predicate(for: input, query: "rep")
        #expect(predicate == #"((kMDItemFSName == "rep*"cdw)) && kMDItemContentModificationDate >= $time.today(-7)"#)
    }

    @Test func fileDatesComeFromResourceValues() throws {
        let file = env.scratch.appendingPathComponent("dated.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        #expect(WorkflowFileSearch.date(of: file.path, field: .modified) == old)
        #expect(WorkflowFileSearch.date(of: file.path, field: .created) != nil)
        #expect(WorkflowFileSearch.date(of: env.scratch.appendingPathComponent("없음").path, field: .modified) == nil)
    }

    @Test func fileFilterSortsByModifiedDateAndLimits() async throws {
        let info = WorkflowPlist.workflow(bundleID: env.bundleID("sorted"), name: "Sorted", objects: [
            WorkflowPlist.object("ff", "alfred.workflow.input.filefilter", ["keyword": "srt", "withspace": true, "sortmode": 2, "limit": 10]),
        ])
        try env.write(WorkflowFixture(dirName: "user.workflow.SORTED", info: info))
        store.reload()
        store.setEnabled(true, for: try #require(store.workflow(id: "alfred:user.workflow.SORTED")))
        var paths: [String] = []
        for index in 0..<12 {
            let file = env.scratch.appendingPathComponent("f\(index).txt")
            try "x".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 60)], ofItemAtPath: file.path)
            paths.append(file.path)
        }
        world.filePaths = paths
        let items = await provider.search(ParsedQuery(raw: "srt f", mode: .keyword("srt"), text: "f"), limit: 40)
        #expect(items.count == 10, "limit 10")
        #expect(items.first?.title.hasPrefix("f11") == true, "수정일 새것부터")
        #expect(items.last?.title.hasPrefix("f2") == true)
    }

    @Test func fileFilterAlfredKnowledgeSortsByUsageCountStably() async throws {
        let info = WorkflowPlist.workflow(bundleID: env.bundleID("known"), name: "Known", objects: [
            WorkflowPlist.object("ff", "alfred.workflow.input.filefilter", ["keyword": "knw", "withspace": true, "sortmode": 0, "limit": 10]),
        ])
        try env.write(WorkflowFixture(dirName: "user.workflow.KNOWN", info: info))
        store.reload()
        store.setEnabled(true, for: try #require(store.workflow(id: "alfred:user.workflow.KNOWN")))
        let paths = (0..<4).map { env.scratch.appendingPathComponent("k\($0).txt").path }
        for path in paths { try "x".write(toFile: path, atomically: true, encoding: .utf8) }
        world.filePaths = paths
        // 학습 선택 횟수: k2 가 가장 많고 k3 다음, k0·k1 은 0 (둘은 원래 순서를 지킨다)
        let counts = ["/k2.txt": 5, "/k3.txt": 2]
        let ranked = WorkflowProvider(store: store, usageCount: { id in counts.first { id.hasSuffix($0.key) }?.value ?? 0 }, dependencies: world.dependencies)
        let items = await ranked.search(ParsedQuery(raw: "knw k", mode: .keyword("knw"), text: "k"), limit: 40)
        #expect(items.map { String($0.title.prefix(2)) } == ["k2", "k3", "k0", "k1"], "확장자 표시 설정과 상관없이 이름 앞부분으로 본다")
        // 기록이 없으면 검색 순서 그대로
        let plain = await provider.search(ParsedQuery(raw: "knw k", mode: .keyword("knw"), text: "k"), limit: 40)
        #expect(plain.map { String($0.title.prefix(2)) } == ["k0", "k1", "k2", "k3"])
    }

    @Test func gluedArgumentRunsKeywordWithoutSpace() async throws {
        let items = await provider.search(ParsedQuery(raw: "gqhello", mode: .default, text: "gqhello"), limit: 10)
        let item = try #require(items.first { $0.payload[WorkflowPayload.objectUID] == "glue" })
        #expect(item.title == "Glued hello")
        #expect(item.payload[WorkflowPayload.arg] == "hello")
        #expect(item.matchKeys == ["gqhello Glue Test"], "질의가 접두로 맞는 키 (앱 이름과 정확 일치로 1위를 다투지 않게)")
        #expect(item.kindPriority == WorkflowProvider.hintKindPriority)
        // 공백을 요구하는 키워드는 붙여 쓰면 잡지 않는다
        let spaced = await provider.search(ParsedQuery(raw: "sqhello", mode: .default, text: "sqhello"), limit: 10)
        #expect(!spaced.contains { $0.payload[WorkflowPayload.objectUID] == "spaced" })
    }
}
