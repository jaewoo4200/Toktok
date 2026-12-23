import Foundation

/// `>` 명령을 실행할 터미널 앱 (Alfred Terminal 기능 대응)
public enum TerminalApp: String, Codable, Sendable, CaseIterable, Hashable {
    case terminal
    case iTerm
    /// 사용자 AppleScript (`on alfred_script(q) … end alfred_script`). Warp·Ghostty 등 어느 터미널로도 보낼 수 있다.
    case custom

    public var displayName: String {
        switch self {
        case .terminal: return "터미널"
        case .iTerm: return "iTerm"
        case .custom: return "사용자 스크립트"
        }
    }

    /// 설치 여부를 확인할 앱. 사용자 스크립트는 정해진 앱이 없어 nil.
    public var bundleIdentifier: String? {
        switch self {
        case .terminal: return "com.apple.Terminal"
        case .iTerm: return "com.googlecode.iterm2"
        case .custom: return nil
        }
    }
}

/// 터미널 앱에서 명령을 실행하는 AppleScript 원문을 만든다. 순수 함수 (실행은 앱 계층).
///
/// - 명령은 AppleScript 문자열 리터럴로 감싼다: `\` → `\\`, `"` → `\"`, 줄바꿈은 `\n` 이스케이프 (한 줄 명령으로 보낸다).
/// - 터미널: 이미 떠 있으면 새 창에서 `do script`. 막 실행했고 기본 창이 하나 열렸으면 그 창에서 실행한다 (창이 두 개 생기지 않게).
/// - iTerm: 기본 프로필로 새 창을 만들고 `write text`.
/// - 사용자 스크립트: 사용자가 적은 `alfred_script(q)` 핸들러 정의 뒤에 그 핸들러를 명령 문자열로 부르는 줄을 붙인다.
public enum TerminalScript {
    /// 사용자 스크립트가 정의해야 하는 핸들러 이름 (Alfred 터미널 설정의 Custom 과 같은 꼴)
    public static let customHandlerName = "alfred_script"

    /// 사용자 스크립트에 `on alfred_script(…)` 핸들러 정의가 있는지 (대소문자 무시, 줄 첫머리)
    public static func definesCustomHandler(_ script: String) -> Bool {
        script.split(whereSeparator: \.isNewline).contains { line in
            let words = line.trimmingCharacters(in: .whitespaces).lowercased()
            return words.hasPrefix("on \(customHandlerName)(") || words.hasPrefix("on \(customHandlerName) (")
        }
    }

    /// 사용자 스크립트 + 핸들러 호출 줄
    public static func customSource(script: String, command: String) -> String {
        script.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\(customHandlerName)(\(quoted(command)))\n"
    }

    /// 유니코드 스칼라 단위로 이스케이프한다: `"` 나 `\` 뒤에 결합 문자가 붙어 한 글자(Character)로 묶여도 빠지지 않게.
    public static func quoted(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.count + 2)
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return "\"\(escaped)\""
    }

    /// - Parameter customScript: `app == .custom` 일 때 쓰는 사용자 스크립트
    public static func source(for command: String, app: TerminalApp, customScript: String = "") -> String {
        let literal = quoted(command)
        switch app {
        case .custom:
            return customSource(script: customScript, command: command)
        case .terminal:
            return """
            set wasRunning to application id "com.apple.Terminal" is running
            tell application id "com.apple.Terminal"
                activate
                if (not wasRunning) and (count of windows) > 0 then
                    do script \(literal) in front window
                else
                    do script \(literal)
                end if
            end tell
            """
        case .iTerm:
            return """
            tell application id "com.googlecode.iterm2"
                activate
                set newWindow to (create window with default profile)
                tell current session of newWindow
                    write text \(literal)
                end tell
            end tell
            """
        }
    }
}
