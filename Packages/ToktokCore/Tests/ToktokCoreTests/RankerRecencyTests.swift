import Foundation
import Testing
@testable import ToktokCore

/// 학습 기록이 없는 파일·폴더 결과를 같은 매칭 종류 안에서 최근 사용·수정 순으로 (백로그 results-nav-1, SPEC F-05).
/// 정렬 뒤 날짜 재배치: `recency` 가 있고 학습 키·매칭 종류·이름 매칭 여부(`matchedByName`)가 같은 후보들이 연속으로 이어진 구간의 자리를 최근 것부터 다시 채운다.
/// 다른 무리의 후보·날짜 없는 후보(앱 등)와의 상대 순서는 바뀌지 않는다. `Ranker.recencyAdjustedScore`(띠 안 재배치)는 SpotlightProvider.preRank 만 쓴다.
@Suite("Ranker recency")
struct RankerRecencyTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let day: TimeInterval = 24 * 3600

    /// 실제 매처로 만든 이름 매칭 후보. `daysAgo` 가 nil 이면 날짜 없음(앱처럼).
    private func named(
        _ title: String,
        query: String,
        daysAgo: Double?,
        priority: Int = 40,
        usage: UsageStats? = nil,
        id: String? = nil
    ) throws -> RankCandidate<String> {
        let match = try #require(FuzzyMatcher.match(query, in: title), "\(query) → \(title)")
        return RankCandidate(
            id: id ?? title,
            match: match,
            kindPriority: priority,
            usage: usage,
            title: title,
            recency: daysAgo.map { now.addingTimeInterval(-$0 * day) }
        )
    }

    private func ids(_ candidates: [RankCandidate<String>], query: String, config: RankingConfig = RankingConfig()) -> [String] {
        Ranker.rank(candidates, query: query, now: now, config: config).map(\.id)
    }

    private func isClose(_ lhs: Double, _ rhs: Double) -> Bool { abs(lhs - rhs) < 1e-9 }

    // MARK: - 띠

    @Test func matchKindBandsArePublicAndDoNotOverlap() {
        #expect(MatchKind.exact.scoreFloor == 1.0 && MatchKind.exact.scoreCeiling == 1.0)
        #expect(MatchKind.prefix.scoreFloor == 0.85 && MatchKind.prefix.scoreCeiling == 0.95)
        #expect(MatchKind.wordStart.scoreFloor == 0.60 && MatchKind.wordStart.scoreCeiling == 0.80)
        #expect(MatchKind.fuzzy.scoreFloor == 0.20 && MatchKind.fuzzy.scoreCeiling == 0.58)
        let ordered: [MatchKind] = [.fuzzy, .wordStart, .prefix, .exact]
        for (lower, upper) in zip(ordered, ordered.dropFirst()) {
            #expect(lower.scoreCeiling < upper.scoreFloor)
        }
    }

    // MARK: - 같은 띠 안

    @Test func recentFileBeatsShorterNameInSameBandWithoutLearning() throws {
        // 두 파일 모두 prefix 띠, 날짜 있음 → 자리는 짧은 이름이 앞이지만 그 자리를 최근 파일이 차지한다
        let shortOld = try named("Report.pdf", query: "re", daysAgo: 400)
        let longNew = try named("Research notes final draft.docx", query: "re", daysAgo: 1)
        #expect(shortOld.match.kind == .prefix && longNew.match.kind == .prefix)
        #expect(shortOld.match.score > longNew.match.score, "날짜가 없으면 짧은 이름이 이긴다")

        var undated = [shortOld, longNew]
        for index in undated.indices { undated[index].recency = nil }
        #expect(ids(undated, query: "re") == ["Report.pdf", "Research notes final draft.docx"])

        #expect(ids([shortOld, longNew], query: "re") == ["Research notes final draft.docx", "Report.pdf"])
    }

    @Test func recencyBeatsDepthWithinSameMatchKind() throws {
        // 깊이 감점(kindPriority 36 대 40)은 자리(base)를 정하지만, 같은 띠의 파일끼리는 그 자리를 최근 것부터 다시 채운다
        // → 더 깊고 이름이 길어도 하루 전 파일이 석 달 전 파일보다 위. 날짜 차이의 크기는 상관없다 (순서만 본다).
        let deepNew = try named("report-q3-summary.txt", query: "repo", daysAgo: 1, priority: 36)
        let shallowOld = try named("report.txt", query: "repo", daysAgo: 90, priority: 40)
        #expect(ids([shallowOld, deepNew], query: "repo") == ["report-q3-summary.txt", "report.txt"])
        let shallowSlightlyOlder = try named("report.txt", query: "repo", daysAgo: 1.1, priority: 40)
        #expect(ids([shallowSlightlyOlder, deepNew], query: "repo") == ["report-q3-summary.txt", "report.txt"])

        // 날짜가 같으면 원래 자리 순서 (얕은 경로·짧은 이름이 앞)
        let deepSameDay = try named("report-q3-summary.txt", query: "repo", daysAgo: 1, priority: 36)
        let shallowSameDay = try named("report.txt", query: "repo", daysAgo: 1, priority: 40)
        #expect(ids([deepSameDay, shallowSameDay], query: "repo") == ["report.txt", "report-q3-summary.txt"])
    }

    @Test func recentFileTakesOlderFolderSlotInSameBand() throws {
        // 폴더(60)가 파일(40)보다 앞자리지만, 둘 다 prefix 띠의 날짜 있는 후보라 최근 파일이 폴더의 자리를 차지한다
        let oldFolder = try named("Reports", query: "re", daysAgo: 200, priority: 60)
        let newFile = try named("Report.pdf", query: "re", daysAgo: 0)
        #expect(ids([oldFolder, newFile], query: "re") == ["Report.pdf", "Reports"])
        #expect(ids([newFile, oldFolder], query: "re") == ["Report.pdf", "Reports"])
    }

    @Test func sameDateFallsBackToNameScore() throws {
        // 날짜와 우선순위가 같으면 base 가 같다 → 원래 매처 점수(짧은 이름)가 가른다
        let long = try named("Research notes.md", query: "re", daysAgo: 3)
        let short = try named("Report.md", query: "re", daysAgo: 3)
        #expect(ids([long, short], query: "re") == ["Report.md", "Research notes.md"])
    }

    @Test func exactSameNameFilesOrderByRecency() throws {
        // exact 띠는 폭이 0 이라 base 가 같다 → recency 키가 가른다 (없는 것은 뒤)
        let old = try named("Notes", query: "notes", daysAgo: 30, id: "old")
        let undated = try named("Notes", query: "notes", daysAgo: nil, id: "undated")
        let new = try named("Notes", query: "notes", daysAgo: 2, id: "new")
        #expect(old.match.kind == .exact)
        #expect(ids([old, undated, new], query: "notes") == ["new", "old", "undated"])
    }

    @Test func recencyKeyComesBeforeToktokLastUsed() throws {
        // 둘 다 7일 창 밖에서 한 번 쓴 적이 있다 (질의 무관) → 같은 base 에서 파일 날짜가 톡톡 lastUsed 보다 먼저 본다
        let usedRecently = UsageStats(count: 1, lastUsed: now.addingTimeInterval(-8 * day))
        let usedLongAgo = UsageStats(count: 1, lastUsed: now.addingTimeInterval(-300 * day))
        let a = try named("Notes", query: "notes", daysAgo: 40, usage: usedRecently, id: "a")
        let b = try named("Notes", query: "notes", daysAgo: 5, usage: usedLongAgo, id: "b")
        #expect(ids([a, b], query: "notes") == ["b", "a"])
    }

    // MARK: - 띠 사이·다른 종류

    @Test func appVersusFileOrderIsUnchangedByRecency() throws {
        // 날짜는 같은 띠의 파일끼리 자리를 바꿀 뿐이라, 앱(날짜 없음) 대 파일의 순서는 어느 띠(prefix·wordStart·fuzzy·exact)에서도
        // 파일의 날짜와 무관하다 — 날짜가 있든 없든, 오늘이든 10년 전이든 같은 순서.
        let pairs: [(app: String, file: String, query: String)] = [
            ("Remote Desktop Connection", "Re.txt", "re"),                                   // prefix 대 prefix
            ("Visual Studio Code", "codebase-notes-for-the-quarterly-review.md", "code"),    // wordStart 앱 대 prefix 파일
            ("Microsoft Remote Desktop", "My desk setup.md", "desk"),                        // wordStart 대 wordStart
            ("Reminders", "Research notes final draft.docx", "rnd"),                         // fuzzy 대 fuzzy
            ("Notes", "Notes", "notes"),                                                     // exact 대 exact
        ]
        for pair in pairs {
            let app = try named(pair.app, query: pair.query, daysAgo: nil, priority: 100, id: "app")
            let undated = try named(pair.file, query: pair.query, daysAgo: nil, id: "file")
            let expected = ids([undated, app], query: pair.query)
            for daysAgo in [0.0, 7, 3000] {
                let dated = try named(pair.file, query: pair.query, daysAgo: daysAgo, id: "file")
                #expect(ids([dated, app], query: pair.query) == expected, "\(pair.query): \(pair.file) \(daysAgo)일 전")
                #expect(ids([app, dated], query: pair.query) == expected, "\(pair.query): \(pair.file) \(daysAgo)일 전 (입력 순서 반대)")
            }
        }
        // 같은 base(exact 띠)에서는 날짜 있는 쪽이 nil 보다 앞 (키 5) — 앱이 먼저인 것은 종류 가중치 때문
        let exactApp = try named("Notes", query: "notes", daysAgo: nil, priority: 100, id: "app")
        let exactFile = try named("Notes", query: "notes", daysAgo: 0, id: "file")
        #expect(ids([exactFile, exactApp], query: "notes") == ["app", "file"])
    }

    private func dated(_ id: String, _ match: MatchResult, priority: Int = 40, daysAgo: Double?) -> RankCandidate<String> {
        RankCandidate(id: id, match: match, kindPriority: priority, usage: nil, title: id, recency: daysAgo.map { now.addingTimeInterval(-$0 * day) })
    }

    private func prefix(_ score: Double) -> MatchResult { MatchResult(kind: .prefix, score: score, ranges: [0..<2]) }

    @Test func filesDoNotCrossAnUndatedItem() throws {
        // 날짜 없는 항목이 두 파일 사이에 있으면 구간이 끊겨 파일끼리 자리를 바꾸지 않는다 (아래 파일이 그 항목을 뛰어넘지 않는다)
        let oldHigh = dated("oldHigh", prefix(0.90), daysAgo: 300)
        let undated = dated("undated", prefix(0.88), daysAgo: nil)
        let newLow = dated("newLow", prefix(0.86), daysAgo: 0)
        #expect(Ranker.rank([oldHigh, undated, newLow], query: "x", now: now).map(\.id) == ["oldHigh", "undated", "newLow"])

        // 항목 양쪽의 구간은 각각 날짜순이 된다. 자리의 점수를 받으므로 목록을 따라 점수가 오르지 않는다
        let oldA = dated("oldA", prefix(0.92), daysAgo: 300)
        let newB = dated("newB", prefix(0.91), daysAgo: 1)
        let oldC = dated("oldC", prefix(0.87), daysAgo: 100)
        let newD = dated("newD", prefix(0.86), daysAgo: 0)
        let ranked = Ranker.rank([oldA, newB, undated, oldC, newD], query: "x", now: now)
        #expect(ranked.map(\.id) == ["newB", "oldA", "undated", "newD", "oldC"])
        #expect(ranked.map(\.score).map { ($0 * 1000).rounded() } == [1020, 1010, 980, 970, 960])

        // 날짜 없는 항목이 없으면 prefix 파일 넷이 한 구간이라 전부 날짜순. 다른 띠(wordStart)의 최근 파일은 자기 띠(아래)에 남는다
        let newWordStart = dated("ws", MatchResult(kind: .wordStart, score: 0.70, ranges: [3..<5]), daysAgo: 0)
        #expect(Ranker.rank([oldA, newB, newWordStart, oldC, newD], query: "x", now: now).map(\.id) == ["newD", "newB", "oldC", "oldA", "ws"])
    }

    @Test func filesNeverCrossAnAppInAnyBand() throws {
        // 띠 폭이 앱·파일 가중치 차이(0.15)보다 넓은 wordStart(0.20)·fuzzy(0.38)에서도: 옛 파일(띠 천장) > 앱 > 새 파일(띠 바닥)이면 그대로
        let cases: [(kind: MatchKind, fileHigh: Double, app: (MatchKind, Double), fileLow: Double)] = [
            (.fuzzy, 0.58, (.fuzzy, 0.30), 0.21),
            (.wordStart, 0.80, (.wordStart, 0.62), 0.61),
            (.prefix, 0.95, (.wordStart, 0.78), 0.86),
        ]
        for c in cases {
            let oldFile = dated("oldFile", MatchResult(kind: c.kind, score: c.fileHigh, ranges: [0..<1]), daysAgo: 500)
            let app = dated("app", MatchResult(kind: c.app.0, score: c.app.1, ranges: [0..<1]), priority: 100, daysAgo: nil)
            let newFile = dated("newFile", MatchResult(kind: c.kind, score: c.fileLow, ranges: [0..<1]), daysAgo: 0)
            let order = Ranker.rank([oldFile, app, newFile], query: "x", now: now).map(\.id)
            #expect(order == ["oldFile", "app", "newFile"], "\(c.kind)")
            // 앱이 없으면 두 파일은 날짜순
            #expect(Ranker.rank([oldFile, newFile], query: "x", now: now).map(\.id) == ["newFile", "oldFile"], "\(c.kind)")
        }
    }

    @Test func differentMatchKindsNeverCrossEvenWhenBasesInterleave() throws {
        // 깊이 감점으로 띠끼리 base 가 겹쳐도(wordStart 폴더 0.95 > 깊은 prefix 파일 0.90 > wordStart 파일 0.71) 종류가 다르면 자리를 바꾸지 않는다
        let oldFolder = dated("folder", MatchResult(kind: .wordStart, score: 0.80, ranges: [2..<4]), priority: 60, daysAgo: 400)
        let deepPrefix = dated("deepPrefix", prefix(0.85), priority: 20, daysAgo: 50)
        let newWordStart = dated("newWS", MatchResult(kind: .wordStart, score: 0.61, ranges: [2..<4]), daysAgo: 0)
        #expect(Ranker.rank([oldFolder, deepPrefix, newWordStart], query: "x", now: now).map(\.id) == ["folder", "deepPrefix", "newWS"])
        // 바닥 매칭(내용 일치, matchedByName=false)도 이름 매칭과 섞이지 않는다. (폴더 가중치 탓에 바닥 매칭 폴더가 깊은 fuzzy 파일보다 앞인 것은
        // 종류 가중치의 원래 동작이고, 여기서 보는 것은 재배치가 그 순서를 바꾸지 않는다는 점이다)
        let floor = MatchResult(kind: .fuzzy, score: 0.15, ranges: [])
        var floorFolder = dated("floorFolder", floor, priority: 60, daysAgo: 400)
        floorFolder.matchedByName = false
        let fuzzyName = dated("fuzzyName", MatchResult(kind: .fuzzy, score: 0.22, ranges: [0..<1]), priority: 20, daysAgo: 100)
        var newFloorFile = dated("newFloorFile", floor, daysAgo: 0)
        newFloorFile.matchedByName = false
        #expect(Ranker.rank([floorFolder, fuzzyName, newFloorFile], query: "x", now: now).map(\.id) == ["floorFolder", "fuzzyName", "newFloorFile"])
        // 정규화로 ranges 가 빈 이름 매칭(matchedByName=true)은 바닥 매칭과 다른 무리다: 더 최근인 내용 일치 항목이 그 위로 올라가지 않는다
        let rangelessName = dated("rangelessName", MatchResult(kind: .fuzzy, score: 0.20, ranges: []), daysAgo: 300)
        var newContent = dated("newContent", floor, daysAgo: 0)
        newContent.matchedByName = false
        #expect(Ranker.rank([rangelessName, newContent], query: "x", now: now).map(\.id) == ["rangelessName", "newContent"])
    }

    @Test func bandOrderIsKeptAcrossKinds() throws {
        // 아주 오래된 prefix 파일 > 방금 고친 wordStart 파일 > 방금 고친 fuzzy 파일
        let oldPrefix = try named("Budget 2019.xlsx", query: "bud", daysAgo: 3000)
        let newWordStart = try named("Team budget.xlsx", query: "bud", daysAgo: 0)
        let newFuzzy = try named("abundant.txt", query: "bud", daysAgo: 0)
        #expect(oldPrefix.match.kind == .prefix)
        #expect(newWordStart.match.kind == .wordStart)
        #expect(newFuzzy.match.kind < .wordStart)
        #expect(ids([newFuzzy, newWordStart, oldPrefix], query: "bud") == ["Budget 2019.xlsx", "Team budget.xlsx", "abundant.txt"])
    }

    // MARK: - 다시 매기지 않는 경우

    @Test func floorMatchWithoutNameRangesStaysBelowNameMatches() throws {
        // 코디네이터가 이름 외 필드(내용 일치 등)로 찾은 항목에 주는 바닥 매칭: preRank 의 띠 안 재배치에서도 제외되고,
        // rank 의 날짜 재배치에서는 이름 매칭과 다른 무리라 자리를 바꾸지 않는다
        let floor = MatchResult(kind: .fuzzy, score: 0.15, ranges: [])
        #expect(Ranker.recencyAdjustedScore(floor, recency: now, now: now) == 0.15)
        let contentOnlyNew = RankCandidate(id: "contentNew", match: floor, kindPriority: 40, usage: nil, title: "Minutes.txt", recency: now, matchedByName: false)
        let contentOnlyOld = RankCandidate(id: "contentOld", match: floor, kindPriority: 40, usage: nil, title: "Agenda.txt", recency: now.addingTimeInterval(-50 * day), matchedByName: false)
        let oldFuzzyName = try named("abundant.txt", query: "bud", daysAgo: 3000)
        // 같은 우선순위에서는 이름으로 맞은 아주 오래된 파일도 내용으로만 맞은 새 파일보다 위. 바닥 매칭끼리는 날짜 순 (제목 순이 아니라)
        #expect(ids([contentOnlyOld, contentOnlyNew, oldFuzzyName], query: "bud") == ["abundant.txt", "contentNew", "contentOld"])
        #expect(isClose(Ranker.score(contentOnlyNew, query: "bud", now: now), 0.15 + RankingConfig().kindWeight * 0.4))
    }

    @Test func candidatesWithoutRecencyKeepMatchScore() throws {
        let app = try named("Reminders", query: "re", daysAgo: nil, priority: 100)
        #expect(Ranker.recencyAdjustedScore(app.match, recency: nil, now: now) == app.match.score)
        #expect(isClose(Ranker.score(app, query: "re", now: now), app.match.score + RankingConfig().kindWeight))
    }

    // MARK: - 학습이 날짜보다 우선

    @Test func sameQueryCountBeatsRecency() throws {
        let picked = UsageStats(count: 1, lastUsed: now.addingTimeInterval(-30 * day), queryHits: ["re": 1])
        let oldPicked = try named("Report.pdf", query: "re", daysAgo: 500, usage: picked)
        let brandNew = try named("Resume.pdf", query: "re", daysAgo: 0)
        #expect(ids([brandNew, oldPicked], query: "re") == ["Report.pdf", "Resume.pdf"])
    }

    @Test func recentUseCountBeatsRecency() throws {
        let used = UsageStats(count: 1, lastUsed: now.addingTimeInterval(-day), recentUses: [now.addingTimeInterval(-day)])
        let oldUsed = try named("Report.pdf", query: "re", daysAgo: 500, usage: used)
        let brandNew = try named("Resume.pdf", query: "re", daysAgo: 0)
        #expect(ids([brandNew, oldUsed], query: "re") == ["Report.pdf", "Resume.pdf"])
    }

    // MARK: - 공식

    @Test func remapFollowsDocumentedFormula() throws {
        let file = try named("Research notes.md", query: "re", daysAgo: 7)
        // 7일(척도) 지난 것은 띠 한가운데 (preRank 용 값). rank 의 자기 점수는 날짜와 무관하게 매처 점수 그대로다
        #expect(isClose(Ranker.recencyAdjustedScore(file.match, recency: file.recency, now: now), 0.90))
        #expect(isClose(Ranker.score(file, query: "re", now: now), file.match.score + RankingConfig().kindWeight * 0.4))
        // 지금이면 천장, 아주 오래되면 바닥에 가까워진다
        #expect(isClose(Ranker.recencyAdjustedScore(file.match, recency: now, now: now), 0.95))
        let ancient = Ranker.recencyAdjustedScore(file.match, recency: now.addingTimeInterval(-10_000 * day), now: now)
        #expect(ancient > 0.85 && ancient < 0.8501)
    }

    @Test func futureRecencyCountsAsNow() throws {
        let file = try named("Report.pdf", query: "re", daysAgo: nil)
        let future = Ranker.recencyAdjustedScore(file.match, recency: now.addingTimeInterval(30 * day), now: now)
        #expect(isClose(future, MatchKind.prefix.scoreCeiling))
        #expect(Ranker.recencyQuality(age: -5, scale: 7 * day) == 1)
        #expect(Ranker.recencyQuality(age: 0, scale: 7 * day) == 1)
    }

    @Test func recencyScaleIsConfigurable() throws {
        #expect(RankingConfig().recencyScale == 7 * day)
        #expect(isClose(Ranker.recencyQuality(age: day, scale: day), 0.5))
        // 척도 0 이하: 지금만 1, 나머지 0 (나눗셈 없음)
        #expect(Ranker.recencyQuality(age: 0, scale: 0) == 1)
        #expect(Ranker.recencyQuality(age: 1, scale: 0) == 0)
        #expect(Ranker.recencyQuality(age: 1, scale: -3) == 0)

        let file = try named("Research notes.md", query: "re", daysAgo: 1)
        let oneDay = RankingConfig(recencyScale: day)
        #expect(isClose(Ranker.recencyAdjustedScore(file.match, recency: file.recency, now: now, config: oneDay), 0.90))
    }

    @Test func scoreNeverRisesDownTheRecencyOrderedList() throws {
        let candidates = [
            try named("Report.pdf", query: "re", daysAgo: 400),
            try named("Research notes final draft.docx", query: "re", daysAgo: 1),
            try named("Reminders", query: "re", daysAgo: nil, priority: 100),
            try named("Re.txt", query: "re", daysAgo: 20, priority: 36),
            try named("Team review.key", query: "re", daysAgo: 0),
            RankCandidate(id: "content", match: MatchResult(kind: .fuzzy, score: 0.15, ranges: []), kindPriority: 40, usage: nil, title: "Minutes", recency: now),
        ]
        let ranked = Ranker.rank(candidates, query: "re", now: now)
        #expect(ranked.map(\.id) == ["Reminders", "Research notes final draft.docx", "Re.txt", "Report.pdf", "Team review.key", "content"])
        for (upper, lower) in zip(ranked, ranked.dropFirst()) {
            #expect(upper.score >= lower.score, "\(upper.id) \(upper.score) ≥ \(lower.id) \(lower.score)")
        }
        // match 는 다시 매기기 전 그대로 넘긴다 (하이라이트용)
        for item in ranked {
            #expect(item.match == candidates.first { $0.id == item.id }!.match)
        }
    }
}
