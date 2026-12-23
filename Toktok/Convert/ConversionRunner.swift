import AppKit

/// 실행 하나의 진행·결과를 보여 주는 쪽. 기본은 ConversionHUD, 테스트는 기록용으로 바꿔 끼운다 (`ConversionRunner.presenterFactory`).
@MainActor
protocol ConversionRunPresenter: AnyObject {
    /// 실행 중에 사용자가 취소를 고르면 부른다
    var onCancel: (() -> Void)? { get set }
    func finish(success message: String, outputs: [URL])
    func finish(failure message: String, outputs: [URL])
    /// 취소로 끝났지만 이미 만들거나 옮긴 결과가 있다 (클릭하면 그 결과를 보여 준다)
    func finish(cancelled message: String, outputs: [URL])
    func dismiss()
}

extension ConversionHUD: ConversionRunPresenter {}

/// 표시 수단을 만드는 함수 (작업에 묶어 테스트마다 따로 쓴다)
final class ConversionPresenterFactory: @unchecked Sendable {
    typealias Make = @MainActor (_ title: String, _ symbol: String, _ progress: ConversionProgress, _ point: NSPoint) -> any ConversionRunPresenter
    let make: Make

    init(_ make: @escaping Make) {
        self.make = make
    }
}

/// 파일 액션 실행의 공용 경로 (휠 F-30 과 검색창의 → 액션이 같이 쓴다).
///
/// - 진행 HUD 를 띄우고 perform 한다. 진행을 알리는 액션(ProgressReportingFileAction)이면 진행률도 보인다.
/// - 성공하면 결과 이름, 실패하면 오류 문구(일부 실패면 만든 결과도 클릭으로)를 HUD 에 보인다.
/// - 취소(CancellationError, HUD 클릭)로 끝나면: 그때까지 만들거나 옮긴 결과가 없으면 조용히 닫고, 있으면 "취소됨 · N개는 이미 처리됨" 을 보인다
///   (클릭하면 Finder 에서 보여 준다). 취소를 눌렀는데 진행 중이던 항목이 끝까지 처리돼 성공으로 돌아와도 '완료' 가 아니라 이렇게 보인다.
/// - 같은 액션 인스턴스를 겹쳐 실행해도 된다: 실행별 값(시트 값, 만든 결과)은 실행마다 따로 있다 (ConversionAction.prepare, ConversionProgress.produced).
/// - 실행 Task 를 `runningTasks` 에 보관한다: HUD 를 클릭하면 그 실행을 취소하고, 앱이 끝날 때 `cancelAll()` 로 모두 취소한다
///   (Shell 이 띄운 외부 도구는 취소되면 끝난다. 앱 종료 때는 Shell.terminateAll 이 마지막으로 남은 프로세스를 끝낸다).
@MainActor
enum ConversionRunner {
    /// 테스트용: HUD 대신 쓸 표시 수단 (nil 이면 ConversionHUD)
    @TaskLocal static var presenterFactory: ConversionPresenterFactory?

    /// 진행 중인 실행
    private(set) static var runningTasks: [UUID: Task<Void, Never>] = [:]

    /// `action` 을 `targets` 에 실행한다. HUD 는 `point` 근처에 뜬다. `completion` 은 끝나면(성공 nil, 실패·취소는 그 오류) 메인 액터에서 불린다.
    @discardableResult
    static func run(
        _ action: any FileAction,
        on targets: [URL],
        near point: NSPoint,
        completion: ((Error?) -> Void)? = nil
    ) -> Task<Void, Never>? {
        let progress = ConversionProgress()
        let presenter = makePresenter(title: action.title, symbol: action.symbol, progress: progress, near: point)
        DebugLog.log("run \(action.id) files=\(targets.count)")
        let id = UUID()
        let task = Task { @MainActor in
            let result: Result<[URL], Error>
            // 액션이 이 실행의 HUD 에 덧붙일 안내 (ConversionNotes.add). 변환 액션은 파일마다 따로 모아 progress.notes 로 넘기고,
            // 그 밖의 액션(띄워 두기의 '처음 8개만' 등)은 여기로 남긴다: 안내 HUD 를 따로 띄우지 않고 이 HUD 한 줄로 보인다.
            let runNotes = ConversionNotes()
            do {
                result = .success(try await ConversionNotes.$current.withValue(runNotes) {
                    if let reporting = action as? any ProgressReportingFileAction {
                        return try await reporting.perform(targets, progress: progress)
                    }
                    return try await action.perform(targets)
                })
            } catch {
                result = .failure(error)
            }
            let notes = progress.notes + runNotes.all.filter { !progress.notes.contains($0) }
            let cancelled = Task.isCancelled
            runningTasks[id] = nil
            presenter.onCancel = nil
            switch result {
            case .success(let outputs) where cancelled && !outputs.isEmpty:
                // HUD 로 취소했지만 끊기지 않는 작업(복사·이동, ImageIO 등)이 끝까지 돌아 결과가 남았다: '완료' 가 아니라 취소로 알린다
                DebugLog.log("run \(action.id) cancelled after \(outputs.count) outputs")
                presenter.finish(cancelled: cancelledMessage(processed: outputs.count, notes: notes), outputs: outputs)
                completion?(CancellationError())
            case .success(let outputs):
                presenter.finish(success: successMessage(outputs: outputs, inputs: targets, notes: notes), outputs: outputs)
                completion?(nil)
            case .failure(let error) where error is CancellationError || cancelled:
                // 사용자가 시트·폴더 고르기를 취소했거나 HUD 를 눌러 취소했다: 오류가 아니다.
                // 여러 파일 중 앞의 것들은 이미 처리됐을 수 있다 (이동은 되돌리지 않는다): 있으면 알리고, 없으면 조용히 닫는다.
                let produced = producedBeforeCancellation(progress: progress, error: error)
                DebugLog.log("run \(action.id) cancelled produced=\(produced.count)")
                if produced.isEmpty {
                    presenter.dismiss()
                } else {
                    presenter.finish(cancelled: cancelledMessage(processed: produced.count, notes: notes), outputs: produced)
                }
                completion?(CancellationError())
            case .failure(let error as ConversionError):
                // 일부만 실패: 만든 파일은 남아 있으므로 클릭하면 보여 준다
                DebugLog.log("run \(action.id) partial: \(error.localizedDescription)")
                presenter.finish(failure: withNotes(error.localizedDescription, notes), outputs: error.produced)
                completion?(error)
            case .failure(let error):
                DebugLog.log("run \(action.id) failed: \(error.localizedDescription)")
                presenter.finish(failure: error.localizedDescription, outputs: [])
                completion?(error)
            }
        }
        runningTasks[id] = task
        presenter.onCancel = {
            DebugLog.log("run \(action.id) cancel requested")
            task.cancel()
        }
        return task
    }

    /// 실행하지 않고 실패만 보인다 (휠에서 지금 실행할 수 없는 칸을 골랐을 때 등). 표시 수단은 `run` 과 같다.
    static func showFailure(_ message: String, title: String, symbol: String, near point: NSPoint) {
        makePresenter(title: title, symbol: symbol, progress: ConversionProgress(), near: point).finish(failure: message, outputs: [])
    }

    /// 진행 중인 실행을 모두 취소한다 (앱 종료 때). 취소 처리기(Shell 의 SIGTERM 등)는 여기서 바로 돈다.
    static func cancelAll() {
        guard !runningTasks.isEmpty else { return }
        DebugLog.log("run cancelAll count=\(runningTasks.count)")
        for task in runningTasks.values { task.cancel() }
    }

    /// "완료 · 이름" 뒤에 백엔드가 남긴 안내(`ConversionProgress.notes`)를 " · " 로 잇는다
    static func successMessage(outputs: [URL], inputs: [URL], notes: [String] = []) -> String {
        let base: String
        if let first = outputs.first {
            base = outputs.count == 1 ? "완료 · \(first.lastPathComponent)" : "완료 · \(first.lastPathComponent) 외 \(outputs.count - 1)개"
        } else {
            base = inputs.count == 1 ? "완료 · \(inputs[0].lastPathComponent)" : "완료 · \(inputs.count)개"
        }
        return withNotes(base, notes)
    }

    /// 취소로 끝났지만 결과가 남았을 때: "취소됨 · N개는 이미 처리됨" (+ 안내)
    static func cancelledMessage(processed count: Int, notes: [String] = []) -> String {
        withNotes("취소됨 · \(count)개는 이미 처리됨", notes)
    }

    /// 취소되기 전에 만들거나 옮긴 결과. 일부 실패(ConversionError)면 그 결과, 아니면 이 실행의 진행 객체에 파일마다 남긴 결과.
    static func producedBeforeCancellation(progress: ConversionProgress, error: Error) -> [URL] {
        if let partial = error as? ConversionError { return partial.produced }
        return progress.produced
    }

    static func withNotes(_ message: String, _ notes: [String]) -> String {
        notes.isEmpty ? message : ([message] + notes).joined(separator: " · ")
    }

    private static func makePresenter(title: String, symbol: String, progress: ConversionProgress, near point: NSPoint) -> any ConversionRunPresenter {
        if let factory = presenterFactory {
            return factory.make(title, symbol, progress, point)
        }
        return ConversionHUD(title: title, symbol: symbol, progress: progress, near: point)
    }
}
