import Foundation
import Observation

/// 여러 파일·긴 변환의 진행 상태. 휠의 진행 표시(F-30)와 액션 구현이 공유한다. 메인 액터에서만 갱신한다.
@MainActor
@Observable
final class ConversionProgress {
    /// 처리할 파일 수 (0 이면 아직 모름)
    var total = 0
    /// 끝난 파일 수
    var completed = 0
    /// 지금 처리 중인 파일 이름
    var currentName = ""
    /// 지금 파일 안에서의 진행률 0…1 (영상 변환처럼 알 수 있을 때만, 모르면 nil)
    var fraction: Double?
    /// 결과에 덧붙일 안내 (예: "그림 2개는 넣지 않았습니다 (입력 폴더 밖)"). 백엔드가 `ConversionNotes.add` 로 남긴 것을 실행이 끝날 때 모은다.
    var notes: [String] = []
    /// 이 실행에서 지금까지 만들거나 옮긴 결과 (파일마다 처리하는 액션이 채운다). 취소·일부 실패로 끝나도 남아
    /// 실행기가 "취소됨 · N개는 이미 처리됨" 을 알릴 때 쓴다. 실행마다 따로 있으므로 같은 액션을 겹쳐 실행해도 섞이지 않는다.
    var produced: [URL] = []

    init() {}

    /// 전체 진행률 0…1 (파일 단위 + 현재 파일 안의 진행률)
    var overallFraction: Double {
        guard total > 0 else { return fraction ?? 0 }
        let inner = min(max(fraction ?? 0, 0), 1)
        return min(1, (Double(completed) + inner) / Double(total))
    }

    func begin(total: Int) {
        self.total = total
        completed = 0
        currentName = ""
        fraction = nil
    }

    func start(file name: String) {
        currentName = name
        fraction = nil
    }

    func finishFile() {
        completed += 1
        fraction = nil
    }
}

/// 진행 상태를 알려 줄 수 있는 파일 액션. 휠은 이 프로토콜을 채택한 액션이면 진행 표시를 띄운다.
/// 기본 `perform(_:)` 은 버리는 진행 객체로 호출한다.
@MainActor
protocol ProgressReportingFileAction: FileAction {
    func perform(_ urls: [URL], progress: ConversionProgress) async throws -> [URL]
}

extension ProgressReportingFileAction {
    func perform(_ urls: [URL]) async throws -> [URL] {
        try await perform(urls, progress: ConversionProgress())
    }
}

/// 변환 중에 백엔드가 사용자에게 알릴 말을 남기는 통로 (결과는 만들었지만 일부를 뺐을 때 등).
/// `ConversionAction.perform` 이 실행마다 하나를 작업(Task) 지역값으로 걸어 두고, 끝나면 `ConversionProgress.notes` 로 옮긴다.
/// 백엔드는 `ConversionNotes.add("…")` 만 부른다 (현재 실행이 없으면 버려진다). `Task.detached`(runDetached) 안에서는 지역값이 보이지 않으므로
/// 그 밖에서 부른다. 같은 문구는 한 번만 남는다.
final class ConversionNotes: @unchecked Sendable {
    @TaskLocal static var current: ConversionNotes?

    private let lock = NSLock()
    private var storage: [String] = []

    init() {}

    var all: [String] { lock.withLock { storage } }

    func append(_ note: String) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.withLock { if !storage.contains(trimmed) { storage.append(trimmed) } }
    }

    /// 지금 실행의 안내에 한 줄 덧붙인다
    static func add(_ note: String) {
        current?.append(note)
    }
}
