import Foundation

// ⌘C⌘C 클립 이어 붙이기의 순수 판단부 (clipboard-snippets-ui-8, Alfred 의 클립보드 Merging 대응).
// ⌘ 를 누른 채 C 를 빠르게 두 번 누르면, 지금 선택한 텍스트(두 번째 복사의 결과)를 그 전의 마지막 텍스트 클립 뒤에 이어 붙인다.
// 키 입력은 앱 계층(ClipboardMergeMonitor)이 `CopyMergeEvent` 로 바꿔 넘기고, 보드 쓰기·기록 갱신·소리는 앱 계층이 맡는다.

/// 판정에 넣는 사건 하나. 시각은 단조 증가하는 초 (ProcessInfo.systemUptime 등)
public enum CopyMergeEvent: Sendable, Equatable {
    /// ⌘ 만 누른 채(⌥·⌃ 없이) C keyDown (자동 반복 제외)
    case commandC(at: TimeInterval)
    /// ⌘ 를 뗐다
    case commandReleased
    /// 이어 친 것이 아니다: 다른 키, 자동 반복, 마우스 누름, 앱 전환
    case interruption
}

/// 두 번째 ⌘C 를 본 순간의 결과
public struct CopyMergeTrigger: Sendable, Equatable {
    /// 첫 ⌘C 의 시각 (그 전에 복사된 것이 '직전 클립'이다)
    public var firstPressAt: TimeInterval
    public var secondPressAt: TimeInterval

    public init(firstPressAt: TimeInterval, secondPressAt: TimeInterval) {
        self.firstPressAt = firstPressAt
        self.secondPressAt = secondPressAt
    }
}

/// ⌘C⌘C 상태 기계.
///
/// 규칙:
/// 1. ⌘ 를 떼지 않고 C 를 두 번 누르고, 두 눌림 간격이 `maxInterval` 이하이면 두 번째 눌림에서 `CopyMergeTrigger` 를 돌려주고 처음 상태로 간다.
///    (세 번째 ⌘C 는 새 시퀀스의 첫 눌림이다 — 한 번의 두 번 누름이 한 번만 이어 붙인다.)
/// 2. 간격이 길면 두 번째 눌림을 새 시퀀스의 첫 눌림으로 본다.
/// 3. ⌘ 뗌·다른 입력은 시퀀스를 버린다.
public struct CopyMergeDetector: Sendable, Equatable {
    /// 두 눌림 사이 최대 간격 (초). 더블 클릭처럼 빠르게 이어 누르는 정도로, 참고할 값이 없어 호출 더블 탭(0.26초)보다 넉넉히 잡았다.
    public static let defaultMaxInterval: TimeInterval = 0.5

    public let maxInterval: TimeInterval
    /// 첫 ⌘C 의 시각 (시퀀스가 없으면 nil)
    public private(set) var firstPressAt: TimeInterval?

    public init(maxInterval: TimeInterval = CopyMergeDetector.defaultMaxInterval) {
        self.maxInterval = maxInterval
    }

    public mutating func feed(_ event: CopyMergeEvent) -> CopyMergeTrigger? {
        switch event {
        case .commandC(let time):
            if let first = firstPressAt, time >= first, time - first <= maxInterval {
                firstPressAt = nil
                return CopyMergeTrigger(firstPressAt: first, secondPressAt: time)
            }
            firstPressAt = time
            return nil
        case .commandReleased, .interruption:
            firstPressAt = nil
            return nil
        }
    }
}

public enum CopyMerge {
    /// 이어 붙일 때 두 텍스트 사이에 넣는 글자 (Alfred 공개 도움말은 구분자를 말하지 않는다 — 톡톡은 줄바꿈)
    public static let separator = "\n"

    /// 합친 텍스트: 직전 클립 + 구분자 + 새로 복사한 텍스트. 직전 클립이 이미 줄바꿈으로 끝나면 구분자를 더하지 않는다.
    public static func merged(previous: String, current: String, separator: String = CopyMerge.separator) -> String {
        guard !separator.isEmpty, !previous.hasSuffix(separator) else { return previous + current }
        return previous + separator + current
    }

    /// 이어 붙일 대상: `before` 보다 먼저 복사한 가장 최근 텍스트 항목 (첫 ⌘C 가 만든 항목은 그 뒤 시각이라 빠진다). 입력 순서는 상관없다.
    public static func previousTextEntry(in entries: [ClipboardEntry], copiedBefore date: Date) -> ClipboardEntry? {
        entries
            .filter { $0.kind == .text && $0.copiedAt < date }
            .max { $0.copiedAt < $1.copiedAt }
    }
}
