import AppKit

/// 스니펫 자동 확장 뒤에 내는 짧은 소리 (백로그 clipboard-snippets-ui-14). macOS 시스템 소리(/System/Library/Sounds)만 쓴다 —
/// 다른 앱의 소리 파일은 넣지 않는다. 고른 소리는 `SnippetSettings.expansionSound`, 빈 문자열이면 끔.
enum SnippetSound {
    /// /System/Library/Sounds 에 있는 소리 이름 (macOS 26 에서 확인). 설정 창의 선택지 순서.
    static let systemNames = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero",
        "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink",
    ]

    static let systemSoundsDirectory = URL(fileURLWithPath: "/System/Library/Sounds", isDirectory: true)

    /// 이 Mac 에 실제로 있는 시스템 소리 이름 (설정 창 선택지). 앞으로 OS 가 빼는 소리는 목록에서 빠진다.
    static var availableNames: [String] {
        systemNames.filter { name in
            FileManager.default.fileExists(atPath: systemSoundsDirectory.appending(path: "\(name).aiff").path(percentEncoded: false))
        }
    }

    /// 소리 이름을 받아 재생하는 쪽. 테스트는 이름만 기록하는 가짜를 넣는다 (실제로 소리를 내지 않는다).
    typealias Player = @MainActor (String) -> Void

    /// 실제 재생. 없는 이름이면 조용히 건너뛴다 (로그 한 줄).
    @MainActor
    static func play(_ name: String) {
        guard let sound = NSSound(named: NSSound.Name(name)) else {
            DebugLog.log("snippet sound: no system sound named \(name)")
            return
        }
        // 같은 소리가 아직 울리는 중이면(연달아 확장) 처음부터 다시
        if sound.isPlaying { sound.stop() }
        sound.play()
    }
}
