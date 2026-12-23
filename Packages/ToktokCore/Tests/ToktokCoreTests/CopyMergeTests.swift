import Foundation
import Testing
@testable import ToktokCore

@Suite("CopyMerge")
struct CopyMergeTests {
    @Test func twoQuickCommandCsTriggerOnce() {
        var detector = CopyMergeDetector()
        #expect(detector.feed(.commandC(at: 10.0)) == nil)
        #expect(detector.feed(.commandC(at: 10.3)) == CopyMergeTrigger(firstPressAt: 10.0, secondPressAt: 10.3))
        #expect(detector.feed(.commandC(at: 10.5)) == nil, "세 번째는 새 시퀀스의 첫 눌림")
        #expect(detector.feed(.commandC(at: 10.9)) == CopyMergeTrigger(firstPressAt: 10.5, secondPressAt: 10.9))
    }

    @Test(arguments: [
        ([CopyMergeEvent.commandC(at: 1.0), .commandC(at: 1.51)], false),   // 간격 초과
        ([.commandC(at: 1.0), .commandC(at: 1.5)], true),                     // 경계 포함
        ([.commandC(at: 1.0), .commandReleased, .commandC(at: 1.2)], false),  // ⌘ 를 뗐다 (⌘C 두 번 따로)
        ([.commandC(at: 1.0), .interruption, .commandC(at: 1.2)], false),     // 사이에 다른 키·클릭
        ([.commandC(at: 1.0), .commandC(at: 0.9)], false),                    // 시각이 거꾸로
        ([.commandC(at: 1.0), .commandC(at: 2.0), .commandC(at: 2.2)], true), // 늦은 눌림이 새 시퀀스를 시작
    ] as [([CopyMergeEvent], Bool)])
    func sequenceRules(events: [CopyMergeEvent], triggers: Bool) {
        var detector = CopyMergeDetector()
        let results = events.map { detector.feed($0) }
        #expect((results.last.flatMap { $0 } != nil) == triggers)
    }

    @Test func mergedTextUsesOneNewlineBetween() {
        #expect(CopyMerge.merged(previous: "첫째", current: "둘째") == "첫째\n둘째")
        #expect(CopyMerge.merged(previous: "첫째\n", current: "둘째") == "첫째\n둘째", "이미 줄바꿈으로 끝나면 하나만")
        #expect(CopyMerge.merged(previous: "a", current: "b", separator: " ") == "a b")
    }

    @Test func previousTextEntryIsTheNewestTextCopiedBeforeTheFirstPress() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        func entry(_ id: String, _ kind: ClipboardContentKind, _ offset: TimeInterval) -> ClipboardEntry {
            ClipboardEntry(id: id, kind: kind, copiedAt: base.addingTimeInterval(offset), fingerprint: id)
        }
        let entries = [
            entry("selection", .text, 10),   // 첫 ⌘C 가 만든 항목
            entry("image", .image, -1),
            entry("previous", .text, -5),
            entry("older", .text, -50),
        ]
        #expect(CopyMerge.previousTextEntry(in: entries.shuffled(), copiedBefore: base)?.id == "previous")
        #expect(CopyMerge.previousTextEntry(in: entries, copiedBefore: base.addingTimeInterval(-60)) == nil)
    }
}
