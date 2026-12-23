import Foundation
import ToktokCore

/// 여러 파일 중 일부(또는 전부)가 실패했다. 성공한 결과 파일은 그대로 남는다.
enum ConversionError: LocalizedError {
    case partial(produced: [URL], failures: [(url: URL, error: Error)], total: Int)

    /// 실패에도 불구하고 만들어진 결과
    var produced: [URL] {
        switch self {
        case .partial(let produced, _, _): return produced
        }
    }

    var failures: [(url: URL, error: Error)] {
        switch self {
        case .partial(_, let failures, _): return failures
        }
    }

    var errorDescription: String? {
        switch self {
        case .partial(_, let failures, let total):
            let first = failures.first.map { $0.error.localizedDescription } ?? "알 수 없는 오류"
            // 한 개만 처리했으면 그 오류만 보여 준다 ("1개 중 1개 실패" 는 군더더기)
            if total <= 1 { return first }
            return "\(total)개 중 \(failures.count)개 실패: \(first)"
        }
    }
}

/// 파일 하나를 처리하는 함수. `ConversionAction.prepare(for:)` 가 이번 실행의 값(시트에서 고른 크기, 대상 폴더 등)을 붙잡아 만든다.
typealias FileConversion = @MainActor (_ url: URL, _ descriptor: FileDescriptor, _ progress: ConversionProgress) async throws -> [URL]

/// 변환·도구 액션의 공통 바탕 (SPEC F-31, F-32, F-40).
/// - 입력을 하나씩 차례로 처리하며 진행 상태(ConversionProgress)를 알린다. 무거운 일은 메인 액터 밖에서 한다.
/// - 결과는 원본 옆(쓸 수 없으면 ~/Downloads)에 새 이름으로 만들고 원본은 건드리지 않는다 (StagedOutput).
/// - 한 파일이 실패해도 나머지는 계속한다. 끝에 실패가 있으면 `ConversionError.partial` 을 던진다 (만든 파일은 `progress.produced` 에도 남는다).
/// - 실행별 값은 인스턴스에 두지 않는다: 시트에서 고른 값은 `prepare` 가 돌려주는 처리 함수가, 만든 결과는 실행마다 새로 만드는
///   `ConversionProgress` 가 들고 있다. 그래서 레지스트리에 하나뿐인 도구 인스턴스를 겹쳐 실행해도 서로의 값을 덮지 않는다 (WHEEL-1, leftovers-6).
///
/// 하위 클래스는 `canHandle(_:descriptors:)` 와 `convert(_:descriptor:progress:)` 를 재정의한다.
/// 실행 전에 물을 것이 있는 도구는 `prepare(for:)` 를 재정의해 고른 값을 붙잡은 처리 함수를 돌려준다.
/// 여러 입력을 결과 하나로 묶는 액션(합치기, PDF 만들기, ZIP)은 `perform(_:progress:)` 를 재정의한다.
@MainActor
class ConversionAction: FileAction, ItemAction, ProgressReportingFileAction {
    let id: String
    let symbol: String
    let category: ActionCategory
    let shortcutHint: String? = nil
    /// 실행 시점에 값을 읽는다 (품질, ffmpeg 경로)
    let settings: DragWheelSettings
    private let baseTitle: String

    /// `settings` 가 nil 이면 공용 설정(DragWheelSettings.shared)
    init(id: String, title: String, symbol: String, category: ActionCategory, settings: DragWheelSettings?) {
        self.id = id
        self.baseTitle = title
        self.symbol = symbol
        self.category = category
        self.settings = settings ?? .shared
    }

    var title: String { baseTitle }

    /// 파일 내용을 읽는 액션이므로 실제로 있는 파일에만 적용한다 (색인에만 남은 지워진 파일 등은 제외).
    /// 형식 판정이 먼저다: 대부분의 액션은 여기서 걸러지므로 존재 검사(디스크 접근)는 적용되는 액션만 한다.
    /// 판정과 존재 검사는 FileInspection 을 거친다 (휠은 한 번 띄울 때 같은 입력을 한 번만 검사한다).
    func canHandle(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
        guard canHandle(urls, descriptors: FileDescriptor.descriptors(for: urls)) else { return false }
        return FileInspection.allExist(urls)
    }

    /// 적용 가능 판정 (ConversionRules 로). 하위 클래스가 재정의한다.
    func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool { false }

    /// 이 입력으로는 실행할 수 없는 이유 (외부 도구 없음 등. 휠 표시와 perform 첫머리에서 확인). 하위 클래스가 재정의한다.
    func blockingReason(for urls: [URL], descriptors: [FileDescriptor]) -> String? { nil }

    func unavailableReason(for urls: [URL]) -> String? {
        blockingReason(for: urls, descriptors: FileDescriptor.descriptors(for: urls))
    }

    /// 실행 전에 사용자에게 물을 것이 있으면 여기서 묻고 (크기 지정, 대상 폴더 등), 그 값을 붙잡은 처리 함수를 돌려준다. 취소하면 CancellationError.
    /// 값은 돌려준 함수에만 둔다 (인스턴스에 두면 겹친 실행이 앞 실행의 값을 덮는다). 기본은 물을 것이 없는 액션: `convert` 를 그대로 쓴다.
    func prepare(for urls: [URL]) async throws -> FileConversion {
        { [self] url, descriptor, progress in try await convert(url, descriptor: descriptor, progress: progress) }
    }

    func perform(_ urls: [URL], progress: ConversionProgress) async throws -> [URL] {
        let descriptors = try begin(urls)
        let conversion = try await prepare(for: urls)
        progress.begin(total: urls.count)
        progress.produced = []
        var produced: [URL] = []
        var failures: [(url: URL, error: Error)] = []
        // 백엔드가 남기는 안내(그림을 뺐다 등)를 이 실행 동안 모아 progress.notes 로 넘긴다
        let notes = ConversionNotes()
        defer { progress.notes = notes.all }
        for (url, descriptor) in zip(urls, descriptors) {
            try Task.checkCancellation()
            progress.start(file: url.lastPathComponent)
            do {
                produced += try await ConversionNotes.$current.withValue(notes) {
                    try await conversion(url, descriptor, progress)
                }
                progress.produced = produced
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append((url, error))
            }
            progress.finishFile()
        }
        return try finish(produced: produced, failures: failures, total: urls.count)
    }

    /// 파일 하나 처리. 만든 결과들을 돌려준다. 하위 클래스가 재정의한다.
    func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        throw ActionError.failed("\(title): 구현되지 않았습니다")
    }

    // MARK: - 하위 클래스용 도우미

    /// 실행 첫머리: 적용 여부와 실행 가능 여부를 확인한 뒤 descriptor 를 돌려준다.
    /// 결과를 쓸 폴더마다 지난 실행이 남긴 오래된 임시 항목(앱이 변환 도중 끝났을 때)을 치운다 (StagingCleanup).
    /// perform 을 재정의한 묶음 액션도 모두 이것을 먼저 부르므로 여기서 한다.
    func begin(_ urls: [URL]) throws -> [FileDescriptor] {
        let descriptors = FileDescriptor.descriptors(for: urls)
        guard !urls.isEmpty, canHandle(urls, descriptors: descriptors) else {
            throw ActionError.failed("\(title): 이 파일에는 쓸 수 없습니다")
        }
        if let reason = blockingReason(for: urls, descriptors: descriptors) {
            throw ActionError.failed(reason)
        }
        StagingCleanup.sweepOutputDirectories(for: urls, waitingUpTo: StagingCleanup.startGrace)  // 메인 밖에서 돌고, 0.1초까지만 기다린다
        return descriptors
    }

    /// 실행 끝: 실패가 있으면 만든 결과와 함께 ConversionError 를 던진다.
    func finish(produced: [URL], failures: [(url: URL, error: Error)], total: Int) throws -> [URL] {
        guard failures.isEmpty else {
            throw ConversionError.partial(produced: produced, failures: failures, total: total)
        }
        return produced
    }

    /// 원본 옆에 `name` 으로 결과 하나를 만든다 (임시 이름 → 최종 이름).
    /// `body` 가 끊기지 않는 작업(runDetached 안의 ImageIO·PDFKit 등)이라 취소 뒤에도 끝까지 돌았으면 확정하지 않는다:
    /// 최종 이름으로 옮기기 전에 취소를 확인하고, 취소됐으면 StagedOutput 이 임시 결과를 지운 뒤 CancellationError.
    func writeOutput(nextTo source: URL, name: String, _ body: (URL) async throws -> Void) async throws -> URL {
        try await StagedOutput.write(in: OutputLocation.directory(for: source), name: name) { temporary in
            try await body(temporary)
            try Task.checkCancellation()
        }
    }

    /// 진행률(현재 파일 안)을 메인 액터에서 갱신하는 콜백. 백그라운드 스레드에서 불러도 된다.
    /// 늦게 도착한 갱신이 다음 파일의 진행률을 덮지 않도록, 만든 시점의 파일 번호가 그대로일 때만 반영한다.
    func fractionReporter(_ progress: ConversionProgress) -> @Sendable (Double) -> Void {
        let fileIndex = progress.completed
        return { value in
            Task { @MainActor in
                guard progress.completed == fileIndex else { return }
                progress.fraction = min(max(value, 0), 1)
            }
        }
    }
}

/// 무거운 동기 작업을 메인 액터 밖(detached)에서 돌리되, 기다리는 쪽이 취소되면 그 detached 작업도 취소한다 (A-backends-3).
/// `runDetached` 는 `Task.detached(...).value` 라 기다리는 쪽의 취소가 전달되지 않는다: HUD 로 취소해도 복사가 끝까지 돌고 결과를 확정했다.
/// 여기서는 작업 안에서 `Task.isCancelled`/`Task.checkCancellation()` 이 참이 된다. 동기 호출(FileManager.copyItem 등) 한가운데서는 멈추지 않으므로
/// 작업은 확인할 수 있는 곳마다(항목 사이, 결과를 확정하기 전) 확인해야 한다. 취소돼도 작업이 끝날 때까지 기다린다 (임시 항목을 치운 뒤 돌아온다).
func runDetachedCancellable<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let task = Task.detached(priority: .userInitiated, operation: work)
    return try await withTaskCancellationHandler {
        try await task.value
    } onCancel: {
        task.cancel()
    }
}
