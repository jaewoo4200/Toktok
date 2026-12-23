import AppKit

/// 스니펫 붙여넣기(전역 자동 확장·런처 ↩)가 클립보드에 잠깐 쓴 내용을 일정 시간 뒤 원래 내용으로 되돌리는 곳. 두 경로가 하나를 같이 쓴다.
///
/// 계약:
/// - 임시 쓰기 직전에 `beginTemporaryWrite()` 로 되돌릴 원래 내용을 받고, 쓰기 뒤 `scheduleRestore` 에 그 내용과 쓴 직후의 changeCount 를 넘긴다.
/// - 앞 붙여넣기의 복원이 기다리는 동안 다음 붙여넣기가 오면(보드가 아직 앞의 임시 내용이면) 새로 스냅샷을 뜨지 않고 앞의 원래 내용을 이어 쓴다.
///   그래서 1초 안에 두 번 확장해도 마지막에 돌아오는 것은 사용자의 원래 내용이다 (앞 스니펫이 '원래 내용'으로 남지 않는다).
/// - 그 사이 사용자가 새로 복사했으면(changeCount 가 다르면) 되돌리지 않는다. 다음 붙여넣기는 그 새 내용을 원래 내용으로 삼는다.
/// - 원래 내용이 비밀번호 관리자의 숨김 표식(`PasteboardSnapshot.isConcealed`)을 달고 있으면 되돌리지 않는다: 비밀값을 다시 쓰면
///   changeCount 로 자동 지우기를 판정하는 관리자가 지우지 않게 된다. 보드에는 임시 내용(스니펫, TransientType)이 남는다.
/// - 스냅샷은 되살릴 수 없는 형식(약속형·'dyn.')과 상한을 넘는 형식만 빼고 뜬다 (`PasteboardSnapshot.capture`). 남길 형식이 하나도 없어
///   뜨지 못했으면 되돌리지 않지만, 대기 상태는 기록해 다음 붙여넣기가 앞 스니펫을 원래 내용으로 잡지 않게 한다.
///   자동 확장은 표준 텍스트·URL 형식만 뜬다 (`PasteboardSnapshot.Scope.standardOnly`: 지연 제공 클립보드가 ⌫ 를 늦추지 않게).
/// - 되돌린 직후 `afterRestore` 를 부른다 (클립보드 기록이 되돌린 내용을 새 복사로 세지 않게 `ClipboardHistory.noteSelfWrite`).
/// - 되돌리기까지의 시간은 `scheduleRestore` 마다 새로 읽는다 (설정 `SnippetSettings.clipboardRestoreDelay`, 기본 1초. 바꾸면 다음 붙여넣기부터).
/// - 앱이 끝날 때 기다리는 복원이 있으면 기다리지 않고 바로 되돌린다 (`restorePendingNow`, `AppDelegate.applicationWillTerminate`).
/// - 내용은 메모리에만 두고 로그에 쓰지 않는다.
@MainActor
final class ClipboardRestoreScheduler {
    static let shared = ClipboardRestoreScheduler(delayProvider: { SnippetSettings.shared.clipboardRestoreDuration })

    let pasteboard: NSPasteboard
    private let delayProvider: @MainActor () -> Duration
    /// 복원까지 기다리는 방법. 테스트는 요청한 시간을 기록하고 바로 돌아오는 가짜를 넣는다 (실제 시간에 기대지 않게).
    /// 취소되면 일찍 돌아와도 된다 (돌아온 뒤 취소 여부를 본다).
    private let sleep: @MainActor (Duration) async -> Void

    /// 지금 설정의 복원 지연 (`scheduleRestore` 가 부를 때마다 읽는다)
    var delay: Duration { delayProvider() }

    private struct Pending {
        /// 되돌릴 원래 내용 (뜨지 못했으면 nil)
        var snapshot: PasteboardSnapshot?
        /// 임시 내용을 쓴 직후의 changeCount
        var changeCount: Int
        /// 되돌린 직후 부를 것 (`restorePendingNow` 가 기다리지 않고 되돌릴 때도 부른다)
        var afterRestore: @MainActor () -> Void
    }

    private var pending: Pending?
    private var task: Task<Void, Never>?

    /// 고정 지연. 테스트는 이름 붙은 보드와 짧은 지연을 넘긴다.
    convenience init(pasteboard: NSPasteboard = .general, delay: Duration = .seconds(1)) {
        self.init(pasteboard: pasteboard, delayProvider: { delay })
    }

    /// 지연을 복원 예약마다 읽는다 (설정이 바뀌면 다음 붙여넣기부터 반영)
    init(
        pasteboard: NSPasteboard = .general,
        delayProvider: @escaping @MainActor () -> Duration,
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.pasteboard = pasteboard
        self.delayProvider = delayProvider
        self.sleep = sleep
    }

    /// 복원이 기다리는 중이고 보드가 아직 그 임시 내용인지
    var hasPendingRestore: Bool {
        guard let pending else { return false }
        return pasteboard.changeCount == pending.changeCount
    }

    /// 임시 쓰기 직전에 부른다. 되돌릴 원래 내용을 돌려준다 (뜨지 못하면 nil). `scope`: 새로 뜰 때 읽을 형식 범위
    /// (자동 확장은 ⌫ 앞이라 `.standardOnly`, `PasteboardSnapshot.Scope`).
    func beginTemporaryWrite(scope: PasteboardSnapshot.Scope = .all) -> PasteboardSnapshot? {
        if let pending, pasteboard.changeCount == pending.changeCount {
            // 보드는 아직 앞 붙여넣기의 임시 내용이다: 앞의 원래 내용을 이어 쓴다 (앞 복원은 scheduleRestore 가 취소한다)
            return pending.snapshot
        }
        cancelPending()
        return PasteboardSnapshot.capture(pasteboard, scope: scope)
    }

    /// 임시 내용을 쓴 뒤 부른다. 그때의 `delay` 뒤 보드가 여전히 그 내용(`changeCount`)이면 `snapshot` 으로 되돌리고 `afterRestore` 를 부른다.
    func scheduleRestore(_ snapshot: PasteboardSnapshot?, changeCount: Int, afterRestore: @escaping @MainActor () -> Void) {
        task?.cancel()
        pending = Pending(snapshot: snapshot, changeCount: changeCount, afterRestore: afterRestore)
        let delay = delayProvider()
        // 기다리는 동안 이 객체를 붙잡는다: 만든 쪽이 먼저 사라져도 약속한 복원은 한다 (작업이 끝나면 놓는다)
        task = Task { @MainActor in
            await self.sleep(delay)
            guard !Task.isCancelled else { return }
            self.finish(changeCount: changeCount, afterRestore: afterRestore)
        }
    }

    /// 기다리는 복원을 지금 한다 (앱이 끝날 때: 기다리는 작업은 프로세스와 함께 사라져 원래 내용이 돌아오지 않는다, leftovers-8).
    /// 되돌릴지는 시간이 다 된 복원과 같은 규칙으로 정한다 (그 사이 사용자가 복사했거나 숨김 표식이면 되돌리지 않는다). 기다리는 것이 없으면 아무 일도 없다.
    func restorePendingNow() {
        guard let pending else { return }
        task?.cancel()
        finish(changeCount: pending.changeCount, afterRestore: pending.afterRestore)
    }

    /// 기다리는 복원을 버린다 (복원하지 않는 붙여넣기가 이어질 때)
    func cancelPending() {
        task?.cancel()
        task = nil
        pending = nil
    }

    /// `{clipboard}` 자리 표시자에 쓸 사용자 클립보드 문자열. 복원이 기다리는 중이면(보드가 임시 내용이면) 원래 내용의 문자열.
    func currentUserString() -> String? {
        if let pending, pasteboard.changeCount == pending.changeCount {
            return pending.snapshot?.string
        }
        return pasteboard.string(forType: .string)
    }

    private func finish(changeCount: Int, afterRestore: @MainActor () -> Void) {
        guard let pending, pending.changeCount == changeCount else { return }
        self.pending = nil
        task = nil
        // 그 사이 사용자가 새로 복사했다
        guard pasteboard.changeCount == changeCount, let snapshot = pending.snapshot else { return }
        guard !snapshot.isConcealed else {
            DebugLog.log("snippet clipboard: original was concealed, not restored")
            return
        }
        snapshot.restore(to: pasteboard)
        afterRestore()
    }
}
