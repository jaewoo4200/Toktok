import Observation
import SwiftUI
import ToktokCore

/// 파일 시스템 탐색(`/`·`~` 로 시작하는 입력, SPEC F-04)의 설정. UserDefaults 에 `fileBrowser.*` 키로 저장하고 @Observable 로 알린다.
/// `SettingsStore.fileBrowser` 가 같은 UserDefaults 로 하나 만들어 들고 있다 (테스트의 격리된 설정이 그대로 이어진다).
/// SettingsStore 와 파일을 나눈 것은 다른 기능 세션과의 병합 충돌을 줄이기 위해서다. 모든 접근은 메인 액터에서.
@MainActor
@Observable
final class FileBrowserSettings {
    private let defaults: UserDefaults

    /// 목록 정렬: 이름(기본) / 만든 날짜 / 고친 날짜 (날짜는 최근 것부터)
    var sortOrder: DirectorySortOrder {
        didSet { defaults.set(sortOrder.rawValue, forKey: Keys.sortOrder) }
    }
    /// 폴더를 파일보다 먼저 (기본 켬)
    var foldersFirst: Bool {
        didSet { defaults.set(foldersFirst, forKey: Keys.foldersFirst) }
    }
    /// 숨김 파일(이름이 `.` 으로 시작)을 늘 보인다. 끄면(기본) 조각을 `.` 으로 시작할 때만 ("~/.z").
    var showsHiddenFiles: Bool {
        didSet { defaults.set(showsHiddenFiles, forKey: Keys.showsHiddenFiles) }
    }
    /// 마지막으로 탐색한 폴더의 입력 ("~/Documents/"). ⌥⌘/ 와 `previous` 가 이 폴더로 돌아간다.
    /// 탐색하는 폴더가 바뀔 때마다 기록한다 (`/` 를 칠 때만 바뀌므로 키 입력마다 쓰지 않는다).
    var lastBrowsedInput: String? {
        didSet {
            guard lastBrowsedInput != oldValue else { return }
            defaults.set(lastBrowsedInput, forKey: Keys.lastBrowsedInput)
        }
    }
    /// `~` 가 가리키는 폴더 (저장하지 않는다. 테스트는 임시 폴더로 바꾼다)
    @ObservationIgnored var homeDirectory = FileManager.default.homeDirectoryForCurrentUser.path

    private enum Keys {
        static let sortOrder = "fileBrowser.sortOrder"
        static let foldersFirst = "fileBrowser.foldersFirst"
        static let showsHiddenFiles = "fileBrowser.showsHiddenFiles"
        static let lastBrowsedInput = "fileBrowser.lastBrowsedInput"
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        sortOrder = DirectorySortOrder(rawValue: defaults.string(forKey: Keys.sortOrder) ?? "") ?? .name
        foldersFirst = defaults.object(forKey: Keys.foldersFirst) as? Bool ?? true
        showsHiddenFiles = defaults.object(forKey: Keys.showsHiddenFiles) as? Bool ?? false
        // 손으로 고친 값 등 탐색 입력이 아닌 것은 버린다
        lastBrowsedInput = defaults.string(forKey: Keys.lastBrowsedInput).flatMap { PathQuery.parse($0) == nil ? nil : $0 }
    }
}

extension DirectorySortOrder {
    /// 설정 창 표시 이름
    var title: String {
        switch self {
        case .name: return "이름"
        case .created: return "만든 날짜"
        case .modified: return "고친 날짜"
        }
    }
}

/// 설정 창 '검색 범위' 섹션에 붙는 파일 탐색 줄들 (정렬, 폴더 먼저, 숨김 파일, 키 안내)
struct FileBrowserSettingsRows: View {
    @Bindable var settings: FileBrowserSettings

    var body: some View {
        Picker("파일 탐색 정렬", selection: $settings.sortOrder) {
            ForEach(DirectorySortOrder.allCases, id: \.self) { order in
                Text(order.title).tag(order)
            }
        }
        .pickerStyle(.segmented)
        Toggle("파일 탐색에서 폴더를 먼저", isOn: $settings.foldersFirst)
        Toggle("파일 탐색에서 숨김 파일 늘 보기", isOn: $settings.showsHiddenFiles)
        Text(Self.keyGuide)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    /// 글자 그대로 보이는 안내 (마크다운을 해석하지 않는 Text(String) 이라 따옴표로 적는다)
    static let keyGuide = "‘/’ 나 ‘~’ 로 시작하면 그 폴더를 탐색합니다. 폴더에서 ↩·⌘↓ 는 안으로, ⌫(입력이 / 로 끝날 때)·⌘↑ 는 상위로, "
        + "⇥ 는 경로 채우기, ‘.’ 으로 시작하면 숨김 파일, →·⌃ 는 액션 목록, ⌘⇧I 는 미리보기. "
        + "⌥⌘/ 또는 ‘previous’ 는 마지막 탐색 폴더로 돌아갑니다. "
        + "파일 버퍼: ⌥↑ 넣기·빼기, ⌥↓ 넣고 다음 줄, ⌥→ 버퍼 전체에 액션, ⌥← 마지막 빼기, ⌥⌫ 비우기."
}
