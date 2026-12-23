import Foundation

/// 문제 추적용 로그 파일. ~/Library/Logs/Toktok/toktok.log 에 한 줄씩 덧붙인다 (unified log 는 NSLog 를 안정적으로 보여주지 않아 따로 둔다).
/// 비용이 작지만 키 입력마다 부르지는 않는다. 1MB 를 넘으면 이전 로그를 .1 로 밀어낸다.
/// 앱 테스트의 host 로 떠 있으면 임시 폴더에 쓴다 (`AppDataLocation`: 사용자의 진단 로그가 테스트 줄로 밀려나지 않게).
///
/// 사용자가 친 원문(검색어·워크플로 인자)은 `sensitive(_:)` 를 거쳐 넣는다: Debug 빌드는 원문을, Release 설치본은 길이와 글자 종류만 남긴다.
enum DebugLog {
    static let url: URL = {
        let dir = AppDataLocation.logs
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("toktok.log")
    }()
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
    private static let queue = DispatchQueue(label: "com.jaewoolee.toktok.debuglog", qos: .utility)

    static func log(_ message: String) {
        let stamp = formatter.string(from: Date())
        queue.async {
            let line = "\(stamp) \(message)\n"
            rotateIfNeeded()
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    private static func rotateIfNeeded() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int), size > 1_000_000 else { return }
        let old = url.deletingPathExtension().appendingPathExtension("1.log")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.moveItem(at: url, to: old)
    }

    // MARK: - 민감한 원문

    /// 이 빌드가 로그에 사용자 원문을 남기는지 (Debug 만)
    static var keepsSensitiveText: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// 사용자가 친 원문을 로그 한 조각으로: Debug 는 `"원문"`, Release 는 `<len=5 hangul+digit>` (길이와 글자 종류만)
    static func sensitive(_ text: String) -> String {
        describe(sensitive: text, keepsText: keepsSensitiveText)
    }

    static func describe(sensitive text: String, keepsText: Bool) -> String {
        if keepsText { return "\"\(text)\"" }
        let kinds = characterKinds(of: text)
        return kinds.isEmpty ? "<len=\(text.count)>" : "<len=\(text.count) \(kinds.joined(separator: "+"))>"
    }

    /// 글자 종류 (나오는 순서가 아니라 정해 둔 순서로): hangul, latin, digit, space, other
    static func characterKinds(of text: String) -> [String] {
        var hangul = false, latin = false, digit = false, space = false, other = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F: hangul = true
            case 0x41...0x5A, 0x61...0x7A: latin = true
            case 0x30...0x39: digit = true
            default:
                if CharacterSet.whitespacesAndNewlines.contains(scalar) { space = true } else { other = true }
            }
        }
        return [("hangul", hangul), ("latin", latin), ("digit", digit), ("space", space), ("other", other)]
            .filter(\.1).map(\.0)
    }
}
