import AppKit
import ToktokCore

/// Caffeinate 항목(kind .command)의 payload 키와 값
enum CaffeinatePayload {
    static let command = "caffeinate"
    static let indefinite = "indefinite"
    static let off = "off"
    static let help = "help"
    /// 시간 지정은 초 단위 정수 문자열 (예: "3600")
    static func timed(_ seconds: TimeInterval) -> String { String(Int(seconds)) }
    /// 조건부: "until:pid:123", "until:app:Xcode"
    static func until(_ target: CaffeinateProcessTarget) -> String {
        switch target {
        case .pid(let pid): return "until:pid:\(pid)"
        case .app(let name): return "until:app:" + name
        }
    }

    static func parse(_ value: String) -> CaffeinateCommand? {
        switch value {
        case indefinite: return .indefinite
        case off: return .off
        default:
            if value.hasPrefix("until:pid:") {
                guard let pid = Int32(value.dropFirst("until:pid:".count)), pid > 0 else { return nil }
                return .untilProcess(.pid(pid))
            }
            if value.hasPrefix("until:app:") {
                let name = String(value.dropFirst("until:app:".count))
                return name.isEmpty ? nil : .untilProcess(.app(name))
            }
            guard let seconds = TimeInterval(value), seconds > 0 else { return nil }
            return .timed(seconds)
        }
    }
}

/// ↩ (caf 항목): 잠자기 방지 켜기/끄기 (SPEC F-08)
@MainActor
final class CaffeinateAction: ItemAction {
    let id = "caffeinate"
    let title = "실행"
    let symbol = "cup.and.saucer"
    let shortcutHint: String? = "↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .command && item.payload[CaffeinatePayload.command] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let value = item.payload[CaffeinatePayload.command], let command = CaffeinatePayload.parse(value) else {
            throw ActionError.failed("사용법: caf (무기한), caf 1h, caf 30m, caf 1h30m, caf off, caf until 앱 이름, caf until pid 123")
        }
        try CaffeinateController.shared.apply(command)
    }
}
