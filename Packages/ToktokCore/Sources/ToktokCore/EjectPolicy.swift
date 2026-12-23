import Foundation

/// `eject` 가 보여줄 볼륨의 범위 (SPEC F-11, Alfred 의 Eject 범위 설정 대응)
public enum EjectScope: String, Codable, Sendable, CaseIterable, Hashable {
    /// 기본: 꺼낼 수 있는 볼륨 — 외장·이동식 디스크, 디스크 이미지, 네트워크 볼륨
    case ejectable
    /// 이동식 미디어만 (USB 메모리, SD 카드, 광학 디스크)
    case removableOnly
    /// `/Volumes` 아래 모든 볼륨 (시동 디스크 제외)
    case allVolumes

    public var title: String {
        switch self {
        case .ejectable: return "꺼낼 수 있는 볼륨"
        case .removableOnly: return "이동식 미디어만"
        case .allVolumes: return "/Volumes 전부"
        }
    }
}

/// 마운트된 볼륨 하나의 정보 (앱 계층이 URLResourceValues 로 채운다)
public struct MountedVolume: Sendable, Equatable {
    public var path: String
    public var name: String
    public var isEjectable: Bool
    public var isRemovable: Bool
    public var isInternal: Bool
    public var isLocal: Bool
    public var isRootFileSystem: Bool

    public init(path: String, name: String, isEjectable: Bool = false, isRemovable: Bool = false, isInternal: Bool = true, isLocal: Bool = true, isRootFileSystem: Bool = false) {
        self.path = path
        self.name = name
        self.isEjectable = isEjectable
        self.isRemovable = isRemovable
        self.isInternal = isInternal
        self.isLocal = isLocal
        self.isRootFileSystem = isRootFileSystem
    }
}

/// 추출 목록 거르기. 순수 함수.
///
/// - 언제나: 시동 디스크와 `/Volumes/` 밖의 마운트는 뺀다.
/// - `scope`: `.ejectable` 은 꺼낼 수 있거나·이동식이거나·외장이거나·네트워크인 것, `.removableOnly` 는 이동식인 것, `.allVolumes` 는 모두.
/// - `exclusions`: 셸 와일드카드 패턴(`*`, `?`, `[Bb]ackup`, `[!a]`, `GlobPattern`). 볼륨 이름이나 폴더 이름이 하나라도 맞으면 뺀다 (대소문자 구분).
public enum EjectPolicy {
    public static func filter(_ volumes: [MountedVolume], scope: EjectScope, exclusions: [String]) -> [MountedVolume] {
        let patterns = exclusions.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return volumes.filter { volume in
            guard !volume.isRootFileSystem, volume.path.hasPrefix("/Volumes/") else { return false }
            guard isInScope(volume, scope) else { return false }
            let folderName = (volume.path as NSString).lastPathComponent
            return !patterns.contains { matches($0, volume.name) || matches($0, folderName) }
        }
    }

    static func isInScope(_ volume: MountedVolume, _ scope: EjectScope) -> Bool {
        switch scope {
        case .ejectable: return volume.isEjectable || volume.isRemovable || !volume.isInternal || !volume.isLocal
        case .removableOnly: return volume.isRemovable
        case .allVolumes: return true
        }
    }

    public static func matches(_ pattern: String, _ name: String) -> Bool {
        GlobPattern.matches(pattern, name)
    }
}
