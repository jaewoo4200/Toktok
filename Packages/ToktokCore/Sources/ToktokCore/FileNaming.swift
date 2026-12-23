import Foundation

/// 변환 결과 파일의 이름 규칙 (SPEC F-31). 원본은 절대 덮어쓰지 않는다: 같은 폴더에 새 파일을 만들고, 이름이 겹치면 "이름 2.ext", "이름 3.ext" … 를 쓴다.
public enum FileNaming {
    /// 이름을 (확장자 뺀 부분, 확장자) 로 나눈다. 마지막 점 기준. 숨김 파일(".zshrc")과 점 없는 이름은 확장자가 없는 것으로 본다.
    /// 확장자에 공백이 들어가면("a. b") 확장자가 아니다. ".tar.gz" 같은 두 겹 압축 확장자는 하나로 본다 ("사진.tar.gz" → "사진", "tar.gz").
    public static func split(_ name: String) -> (base: String, extension: String) {
        let lowered = name.lowercased()
        for compound in compoundExtensions where lowered.hasSuffix("." + compound) && name.count > compound.count + 1 {
            let base = String(name.dropLast(compound.count + 1))
            return (base, String(name.suffix(compound.count)))
        }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else {
            return (name, "")
        }
        let ext = String(name[name.index(after: dot)...])
        guard !ext.isEmpty, !ext.contains(" "), !ext.contains("/") else {
            return (name, "")
        }
        return (String(name[..<dot]), ext)
    }

    /// 하나로 보는 두 겹 확장자
    public static let compoundExtensions = ["tar.gz", "tar.bz2", "tar.xz", "tar.zst"]

    /// 원본 이름의 확장자를 바꾸고(필요하면 접미사를 붙여) 출력 이름을 만든다.
    /// "photo.heic" + "jpg" → "photo.jpg"; "photo.jpg" + 접미사 " 1920" + "jpg" → "photo 1920.jpg"; 확장자 없는 "notes" + "txt" → "notes.txt".
    /// 빈 확장자를 주면 확장자 없이 돌려준다 (폴더 이름 등).
    public static func outputName(from sourceName: String, suffix: String? = nil, extension newExtension: String) -> String {
        var base = split(sourceName).base
        if base.isEmpty { base = sourceName }
        if let suffix, !suffix.isEmpty { base += suffix }
        return newExtension.isEmpty ? base : "\(base).\(newExtension)"
    }

    /// `preferred` 가 비어 있지 않으면 그대로, 이미 있으면 "이름 2.ext" 부터 차례로 올려 비어 있는 첫 이름을 돌려준다.
    /// `isTaken` 은 그 이름이 이미 쓰이고 있는지 (대소문자 구분은 호출자 몫. APFS 기본 볼륨은 대소문자를 구분하지 않으므로 `uniqueName(preferred:existing:)` 은 소문자로 비교한다).
    public static func uniqueName(preferred: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(preferred) else { return preferred }
        let (base, ext) = split(preferred)
        var counter = 2
        while counter < 100_000 {
            let candidate = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            if !isTaken(candidate) { return candidate }
            counter += 1
        }
        // 사실상 도달하지 않지만, 무한 루프 대신 고유한 이름을 돌려준다
        return ext.isEmpty ? "\(base) \(UUID().uuidString)" : "\(base) \(UUID().uuidString).\(ext)"
    }

    /// 같은 폴더의 기존 이름 집합으로 판단하는 편의 함수 (대소문자 무시)
    public static func uniqueName(preferred: String, existing: Set<String>) -> String {
        let lowered = Set(existing.map { $0.lowercased() })
        return uniqueName(preferred: preferred) { lowered.contains($0.lowercased()) }
    }
}
