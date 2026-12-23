import AppKit

/// 수정키(⌃, 설정에 따라 fn) 단독 탭 판정 (Alfred 의 Show Actions 키). 값 타입이라 테스트가 전이를 직접 넣는다.
///
/// - 아무 수정키도 없던 상태에서 탭 키 하나만 눌렸을 때 시작한다. 다른 수정키와 함께 눌려 있다 그것을 먼저 떼어 탭 키만 남은 경우
///   (⌃⌘X 에서 ⌘ 먼저 뗌, ⌃⇧ 홀드 힌트 보기)는 시작하지 않는다.
/// - 누르고 있는 동안 다른 수정키가 섞이거나 키·클릭이 끼면 무효. 시스템이 가져가 앱에 오지 않는 키(⌃Space 한/영 전환, ⌃← 스페이스 이동)는
///   뗄 때 시스템 전체의 HID 키 눌림 시각으로 한 번 더 확인한다 (`DragModifierTapMonitor` 와 같은 방법).
/// - `maxDuration` 안에 떼야 탭이다.
struct ModifierTapTracker {
    static let maxDuration: TimeInterval = 0.35
    /// HID 확인에 더하는 여유 (이벤트 전달 지연)
    static let hidSlack: TimeInterval = 0.05
    static let relevantFlags: NSEvent.ModifierFlags = [.command, .option, .control, .shift, .function]

    private var previousFlags: NSEvent.ModifierFlags = []
    private var downAt: TimeInterval?
    private var invalidated = false

    /// 누르고 있는 중인지 (테스트·디버그용)
    var isTracking: Bool { downAt != nil && !invalidated }

    /// flagsChanged 한 번. `tapKeys` 는 지금 탭으로 인정하는 단독 수정키들(설정에 따라 ⌃, fn). 탭이 완성됐으면 true.
    mutating func flagsChanged(
        _ modifierFlags: NSEvent.ModifierFlags, at time: TimeInterval,
        tapKeys: [NSEvent.ModifierFlags], hidKeyDownWithin: (TimeInterval) -> Bool
    ) -> Bool {
        let flags = modifierFlags.intersection(Self.relevantFlags)
        defer { previousFlags = flags }
        if flags.isEmpty {
            guard let start = downAt else { return false }
            let wasInvalid = invalidated
            downAt = nil
            invalidated = false
            guard !wasInvalid else { return false }
            let held = time - start
            guard held >= 0, held <= Self.maxDuration else { return false }
            // 사이에 시스템이 가져간 키가 있었으면(⌃Space) 탭이 아니다
            return !hidKeyDownWithin(held + Self.hidSlack)
        }
        if downAt == nil {
            // 시작: 직전에 아무 수정키도 없었고, 지금 눌린 것이 탭 키 하나뿐일 때만
            if previousFlags.isEmpty, tapKeys.contains(flags) {
                downAt = time
                invalidated = false
            }
            return false
        }
        // 누르고 있는 동안 다른 수정키가 섞이면 무효 (떼서 다시 탭 키만 남아도 그대로 무효)
        if !tapKeys.contains(flags) { invalidated = true }
        return false
    }

    /// 키 눌림·클릭이 끼면 무효
    mutating func otherInput() {
        if downAt != nil { invalidated = true }
    }
}
