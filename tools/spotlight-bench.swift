// Spotlight 이름 질의 방식별 응답 시간과 결과 수 (개발용). swift tools/spotlight-bench.swift [질의 ...]
// 홈 범위, 최근 사용순 정렬, 같은 질의 2회 중 빠른 쪽. 결과는 docs/file-search-diagnosis.md 의 "술어별 시간" 표.
//   W  = 단어 접두 `== "q*"wcd`, S = 부분 일치 `== "*q*"cd`, D = kMDItemDisplayName, F = kMDItemFSName
//   SUP = 한글 음절마다 F CONTAINS 를 AND 한 상위 집합 (SpotlightProvider.supersetPredicate), CONTENT = kMDItemTextContent 접두
import Foundation

let queries = CommandLine.arguments.count > 1 ? Array(CommandLine.arguments.dropFirst()) : ["보고서", "머신", "계획서", "final", "report", "2025"]

func isHangul(_ c: Character) -> Bool { c.unicodeScalars.allSatisfy { (0xAC00...0xD7A3).contains($0.value) } }
func raw(_ s: String) -> NSPredicate { NSPredicate(fromMetadataQueryString: s)! }
// NSMetadataQuery 는 하위 술어가 하나뿐인 복합 술어를 거부한다
func any(_ ps: [NSPredicate]) -> NSPredicate { ps.count == 1 ? ps[0] : NSCompoundPredicate(orPredicateWithSubpredicates: ps) }
func all(_ ps: [NSPredicate]) -> NSPredicate { ps.count == 1 ? ps[0] : NSCompoundPredicate(andPredicateWithSubpredicates: ps) }
let D = NSMetadataItemDisplayNameKey, F = NSMetadataItemFSNameKey
func W(_ q: String, _ fields: [String]) -> NSPredicate { any(fields.map { raw("\($0) == \"\(q)*\"wcd") }) }
func S(_ q: String, _ fields: [String]) -> NSPredicate { any(fields.map { raw("\($0) == \"*\(q)*\"cd") }) }
func SUP(_ q: String) -> NSPredicate {
    var seen = Set<Character>()
    let syllables = q.filter { isHangul($0) && seen.insert($0).inserted }.map { S(String($0), [F]) }
    return syllables.isEmpty ? S(q, [F]) : all(syllables)
}
let kinds = any(["public.folder", "public.image", "public.text", "com.adobe.pdf", "public.composite-content",
                 "public.presentation", "public.spreadsheet"].map { NSPredicate(format: "%K == %@", NSMetadataItemContentTypeTreeKey, $0) })

func run(_ predicate: NSPredicate) -> (count: Int, ms: Int) {
    let q = NSMetadataQuery()
    q.predicate = predicate
    q.searchScopes = [NSMetadataQueryUserHomeScope]
    q.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)]
    var finished = false
    let observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { _ in finished = true }
    let start = Date()
    q.start()
    while !finished && Date().timeIntervalSince(start) < 15 { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002)) }
    let ms = Int(Date().timeIntervalSince(start) * 1000)
    q.disableUpdates()
    let count = q.resultCount
    q.stop()
    NotificationCenter.default.removeObserver(observer)
    return (count, ms)
}

let variants: [(String, (String) -> NSPredicate)] = [
    ("W(D)", { W($0, [D]) }),
    ("W(F)", { W($0, [F]) }),
    ("W(F|D)", { W($0, [F, D]) }),
    ("S(D)", { S($0, [D]) }),
    ("S(F)", { S($0, [F]) }),
    ("SUP", { SUP($0) }),
    ("W(F)|SUP", { any([W($0, [F]), SUP($0)]) }),
    ("W(F)|SUP+kinds", { all([any([W($0, [F]), SUP($0)]), kinds]) }),
    ("CONTENT", { raw("kMDItemTextContent == \"\($0)*\"cd") }),
]

for q in queries { _ = run(W(q, [F])) } // 예열
func cell(_ s: String) -> String { s.padding(toLength: 13, withPad: " ", startingAt: 0) }
print(cell("") + "   " + queries.map(cell).joined())
for (label, make) in variants {
    let cells = queries.map { q -> String in
        let a = run(make(q)), b = run(make(q))
        return cell("\(min(a.ms, b.ms))ms/\(a.count)")
    }
    print(cell(label) + "   " + cells.joined())
}
