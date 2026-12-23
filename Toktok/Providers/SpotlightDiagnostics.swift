import Foundation
import ToktokCore
import UniformTypeIdentifiers

// 개발용 (Debug 빌드만). Release 설치본에는 들어가지 않는다.
#if DEBUG
/// 파일 검색 진단 (개발용). `swift tools/toktokctl.swift probe --diag "<질의>" /abs/report.txt [--why /abs/파일]`
///
/// SpotlightProvider.search 와 같은 계획으로 질의를 돌리면서 각 단계(Spotlight 결과 → 경로 규칙 → 훑기 한도 → 보강 → 사전 순위)에서
/// 몇 개가 어떤 이유로 빠졌는지 적고, 조건을 하나씩 바꾼 질의(종류 제한 없음, 부분 일치, 파일 이름, 내용)로 무엇이 더 나오는지 비교한다.
/// `--why` 를 주면 그 파일이 어느 단계에서 빠지는지 따라간다. 최종 순위(앱·연락처와 섞은 결과)는 일반 probe 로 본다.
@MainActor
enum SpotlightDiagnostics {
    /// 훅 명령 이름 (알림 이름은 `com.jaewoolee.toktok.diagnose` 와 `com.jaewoolee.toktok.<pid>.diagnose`)
    static let command = "diagnose"
    private static var isInstalled = false

    /// 분산 알림 수신을 한 번만 등록한다 (Debug 빌드만, `DeveloperHooks`).
    /// object = JSON {"query": 원문, "report": 보고서 경로(임시 폴더 안만), "why": 추적할 절대 경로(선택)}
    static func install(provider: SpotlightProvider) {
        guard !isInstalled else { return }
        isInstalled = true
        DeveloperHooks.observe(command) { [weak provider] note in
            guard let provider,
                  let json = (note.object as? String)?.data(using: .utf8),
                  let request = try? JSONDecoder().decode(Request.self, from: json)
            else { return }
            // 진단을 돌리기 전에 보고서 경로부터 거른다 (writeReport 가 쓰기 직전에 한 번 더 본다)
            guard DeveloperHooks.checkedOutputURL(request.report, hook: command) != nil else { return }
            Task { @MainActor in
                let report = await diagnose(request.query, why: request.why, provider: provider)
                DeveloperHooks.writeReport(report, to: request.report, hook: command)
            }
        }
    }

    struct Request: Decodable {
        var query: String
        var report: String
        var why: String?
    }

    static func diagnose(_ raw: String, why: String?, provider: SpotlightProvider) async -> String {
        var out: [String] = ["# 파일 검색 진단", "query=\(raw)"]
        let parsed = QueryParser.parse(raw)
        let started = ContinuousClock.now
        out.append("mode=\(parsed.mode) fileMatch=\(parsed.fileMatch) text=\(parsed.text)")
        guard let plan = provider.makePlan(for: parsed) else {
            out.append("계획 없음: 키워드 모드이거나 검색어가 비었거나, 기본 종류가 비었거나, 검색 범위가 없다.")
            return out.joined(separator: "\n") + "\n"
        }
        out.append("tokens=\(plan.tokens) label=\(plan.label)")
        out.append("kinds=\(plan.contentTypeTrees.map { $0.joined(separator: ",") } ?? "모든 종류")")
        out.append("scopes=\(plan.scopes.map { "\($0)" })")
        out.append("predicate=\(plan.primary.predicate.predicateFormat)")
        out.append("nameFilter=\(plan.primary.nameFilter.map { "\($0.tokens)" } ?? "없음")")

        // 1. 본 질의 (실제 검색과 같은 2초 마감)
        let deadline = ContinuousClock.now + SpotlightProvider.searchTimeout
        let primary = await provider.run(plan.primary, plan: plan, deadline: deadline, tracePath: why)
        out.append("")
        out.append("## 1. 본 질의")
        out += describe(primary.report)
        if primary.report.timedOut {
            let patient = await provider.run(plan.primary, plan: plan, deadline: .now + .seconds(15))
            out.append("시간 초과 없이 기다리면: results=\(patient.report.resultCount) gather=\(patient.report.gatherMilliseconds)ms")
        }

        // 2. 보강
        var items = primary.items
        out.append("")
        out.append("## 2. 보강 (부분 일치, 본 질의 결과 \(SpotlightProvider.augmentThreshold)개 미만일 때)")
        var augmentOutcome: MetadataSearch.Outcome?
        if let augment = plan.augment {
            if items.count < SpotlightProvider.augmentThreshold {
                let extra = await provider.run(augment, plan: plan, deadline: deadline, tracePath: why)
                augmentOutcome = extra
                var seen = Set(items.map(\.id))
                let added = extra.items.filter { seen.insert($0.id).inserted }
                items += added
                out.append("실행함: added=\(added.count)")
                out += describe(extra.report)
            } else {
                out.append("하지 않음 (본 질의 kept=\(primary.report.kept))")
            }
        } else {
            out.append("해당 없음 (이 모드는 보강하지 않는다)")
        }

        // 3. 사전 순위
        let limit = 40
        let ranked = SpotlightProvider.preRank(items, queryText: parsed.text, limit: limit)
        out.append("")
        out.append("## 3. 사전 순위 (이름 점수를 파일 날짜로 띠 안에서 다시 매겨 상위 \(limit)개, 코디네이터에 넘기는 후보)")
        out.append("candidates=\(items.count) kept=\(ranked.count) cut=\(max(0, items.count - ranked.count))")
        for item in ranked.prefix(12) { out.append("  ✓ \(item.kind.rawValue)\t\(item.title)\t\(item.subtitle ?? "")") }
        let keptIDs = Set(ranked.map(\.id))
        let cut = items.filter { !keptIDs.contains($0.id) }
        for item in cut.prefix(5) { out.append("  ✗ \(item.kind.rawValue)\t\(item.title)\t\(item.subtitle ?? "")") }

        // 4. 조건을 하나씩 바꾼 질의
        out.append("")
        out.append("## 4. 조건을 바꾸면 (각각 별도 질의, 경로 규칙은 그대로)")
        let primaryIDs = Set(items.map(\.id))
        var typed = plan
        typed.transform = { values in
            var item = SpotlightProvider.makeItem(values, matchedInContents: false)
            item.payload["contentType"] = values.contentType ?? "?"
            return item
        }
        let match: FileMatch = parsed.mode == .default ? .wordPrefix : parsed.fileMatch
        let fields = SpotlightProvider.nameFields(for: parsed)
        func query(_ match: FileMatch, fields: [String], trees: [String]?) -> SpotlightProvider.SearchPlan.Query {
            SpotlightProvider.SearchPlan.Query(
                predicate: SpotlightProvider.predicate(tokens: plan.tokens, match: match, fields: fields, contentTypeTrees: trees),
                nameFilter: SpotlightProvider.nameFilter(tokens: plan.tokens, match: match)
            )
        }
        if plan.contentTypeTrees != nil {
            let unrestricted = query(match, fields: fields, trees: nil)
            let outcome = await provider.run(unrestricted, plan: typed, deadline: .now + .seconds(5))
            let extra = outcome.items.filter { !primaryIDs.contains($0.id) }
            var byType: [String: Int] = [:]
            for item in extra { byType[item.payload["contentType"] ?? "?", default: 0] += 1 }
            out.append("- 종류 제한 없이: results=\(outcome.report.resultCount) kept=\(outcome.report.kept) 종류 제한에 걸린 것=\(extra.count)")
            for (type, count) in byType.sorted(by: { $0.value > $1.value }).prefix(8) {
                out.append("    \(count)\t\(type)\t→ \(SpotlightProvider.kind(contentType: type, fileName: "").rawValue)")
            }
        }
        var variants: [(String, SpotlightProvider.SearchPlan.Query)] = []
        if match != .substring, match != .contents {
            variants.append(("부분 일치로", query(.substring, fields: fields, trees: plan.contentTypeTrees)))
        }
        if match == .wordPrefix, !fields.contains(NSMetadataItemDisplayNameKey) {
            variants.append(("표시 이름(DisplayName)도 보면", query(match, fields: fields + [NSMetadataItemDisplayNameKey], trees: plan.contentTypeTrees)))
        }
        if match != .contents {
            variants.append(("내용으로", query(.contents, fields: [], trees: plan.contentTypeTrees)))
        }
        for (label, variant) in variants {
            let outcome = await provider.run(variant, plan: plan, deadline: .now + .seconds(5))
            let extra = outcome.items.filter { !primaryIDs.contains($0.id) }
            out.append("- \(label): results=\(outcome.report.resultCount) kept=\(outcome.report.kept) 새로 나오는 것=\(extra.count) gather=\(outcome.report.gatherMilliseconds)ms")
            for item in extra.prefix(3) { out.append("    + \(item.title)\t\(item.subtitle ?? "")") }
        }

        // 5. 특정 파일 추적
        if let why {
            out.append("")
            out.append("## 5. why \(why)")
            out += await explain(path: why, parsed: parsed, plan: plan, primary: primary, augment: augmentOutcome, ranked: ranked, provider: provider)
        }

        out.append("")
        out.append("elapsed_ms=\(milliseconds(since: started))")
        return out.joined(separator: "\n") + "\n"
    }

    private static func describe(_ report: MetadataSearchReport) -> [String] {
        var lines = [
            "results=\(report.resultCount) gather=\(report.gatherMilliseconds)ms convert=\(report.convertMilliseconds)ms(\(report.convertedOnMainThread ? "메인 스레드" : "전용 큐")) timedOut=\(report.timedOut) cancelled=\(report.cancelled)",
            "scanned=\(report.scanned) kept=\(report.kept) 훑기 한도 밖=\(report.notScanned)",
        ]
        for reason in ResultPathFilter.Rejection.allCases {
            let count = report.rejected[reason] ?? 0
            guard count > 0 else { continue }
            lines.append("걸러짐 \(reason.rawValue)=\(count)  예: \(report.rejectedSamples[reason]?.joined(separator: " | ") ?? "")")
        }
        if let fate = report.traceFate {
            lines.append("추적 파일: \(fate)\(report.traceIndex.map { " (정렬된 결과의 \($0)번째)" } ?? "")")
        }
        return lines
    }

    /// 파일 하나가 어느 단계에서 빠지는지
    private static func explain(
        path: String,
        parsed: ParsedQuery,
        plan: SpotlightProvider.SearchPlan,
        primary: MetadataSearch.Outcome,
        augment: MetadataSearch.Outcome?,
        ranked: [SearchItem],
        provider: SpotlightProvider
    ) async -> [String] {
        var lines: [String] = []
        guard FileManager.default.fileExists(atPath: path) else {
            return ["결론: 파일이 없다"]
        }
        guard let item = NSMetadataItem(url: URL(fileURLWithPath: path)) else {
            return ["결론: Spotlight 가 이 파일을 모른다 (색인 제외 위치, 색인 전, 또는 이 앱의 폴더 권한 밖)"]
        }
        let tree = item.value(forAttribute: NSMetadataItemContentTypeTreeKey) as? [String] ?? []
        lines.append("displayName=\(item.value(forAttribute: NSMetadataItemDisplayNameKey) as? String ?? "nil") fsName=\(item.value(forAttribute: NSMetadataItemFSNameKey) as? String ?? "nil")")
        lines.append("contentType=\(item.value(forAttribute: NSMetadataItemContentTypeKey) as? String ?? "nil") tree=\(tree)")
        var verdict: String?

        let kindOK = plan.contentTypeTrees.map { !Set($0).isDisjoint(with: tree) } ?? true
        lines.append("종류 제한: \(kindOK ? "통과" : "걸림 (기본 모드 종류에 없다)")")
        if !kindOK { verdict = verdict ?? "기본 모드 종류 제한" }

        let rejection = plan.filter.rejection(for: path)
        lines.append("경로 규칙: \(rejection.map { "걸림(\($0.rawValue))" } ?? "통과")")
        if let rejection { verdict = verdict ?? "경로 규칙(\(rejection.rawValue))" }

        // 이름 비교만 따로: 부모 폴더 하나를 범위로, 종류 제한 없이
        let parent = [(path as NSString).deletingLastPathComponent]
        let match: FileMatch = parsed.mode == .default ? .wordPrefix : parsed.fileMatch
        let fields = SpotlightProvider.nameFields(for: parsed)
        func check(_ match: FileMatch, _ fields: [String], filtered: Bool = true) -> SpotlightProvider.SearchPlan.Query {
            SpotlightProvider.SearchPlan.Query(
                predicate: SpotlightProvider.predicate(tokens: plan.tokens, match: match, fields: fields, contentTypeTrees: nil),
                nameFilter: filtered ? SpotlightProvider.nameFilter(tokens: plan.tokens, match: match) : nil
            )
        }
        // Spotlight 원래 비교(앱 거르기·음절 상위 집합 없이)도 따로 본다: 한글 형태소 경계 문제를 드러낸다
        func spotlightOnly(_ match: FileMatch, _ field: String) -> SpotlightProvider.SearchPlan.Query {
            SpotlightProvider.SearchPlan.Query(
                predicate: SpotlightProvider.allOf(plan.tokens.map { SpotlightProvider.term(token: $0, match: match, field: field) }),
                nameFilter: nil
            )
        }
        let checks: [(String, SpotlightProvider.SearchPlan.Query)] = [
            ("현재 방식(\(match), 종류 제한 없이)", check(match, fields)),
            ("Spotlight 표시 이름 단어 접두만", spotlightOnly(.wordPrefix, NSMetadataItemDisplayNameKey)),
            ("Spotlight 파일 이름 단어 접두만", spotlightOnly(.wordPrefix, NSMetadataItemFSNameKey)),
            ("Spotlight 파일 이름 CONTAINS 만", spotlightOnly(.substring, NSMetadataItemFSNameKey)),
            ("음절 상위 집합 + 앱 거르기", check(.substring, [NSMetadataItemFSNameKey])),
            ("내용", check(.contents, [])),
        ]
        var unrestricted = plan
        unrestricted.filter = .acceptAll
        for (index, (label, query)) in checks.enumerated() {
            let outcome = await provider.run(query, plan: unrestricted, deadline: .now + .seconds(5), scopes: parent)
            let found = outcome.items.contains { $0.path == path }
            lines.append("이름 비교 \(label): \(found ? "맞음" : "안 맞음")")
            if index == 0, !found { verdict = verdict ?? "이름이 질의와 맞지 않음 (\(match))" }
        }

        lines.append("본 질의: \(primary.report.traceFate ?? "?")\(primary.report.traceIndex.map { " (\($0)번째)" } ?? "")")
        if let augment { lines.append("보강 질의: \(augment.report.traceFate ?? "?")") }
        let inPrimary = primary.items.contains { $0.path == path } || (augment?.items.contains { $0.path == path } ?? false)
        if !inPrimary {
            verdict = verdict ?? "Spotlight 결과 단계 (\(primary.report.traceFate ?? "?"))"
        }
        if let rank = ranked.firstIndex(where: { $0.path == path }) {
            lines.append("사전 순위: \(rank + 1)위로 통과")
        } else if inPrimary {
            lines.append("사전 순위: 상위 \(ranked.count)개에서 잘림")
            verdict = verdict ?? "사전 순위에서 잘림"
        }
        lines.append("결론: \(verdict ?? "프로바이더 단계는 통과. 최종 순위는 일반 probe 로 확인")")
        return lines
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = ContinuousClock.now - start
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}
#endif
