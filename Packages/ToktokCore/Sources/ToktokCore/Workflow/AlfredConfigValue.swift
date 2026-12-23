import Foundation

/// plist·JSON 설정 값 하나를 원래 모양 그대로 담는다 (값 타입, Sendable).
///
/// 쓰임: 객체의 `config` 사전 원문 보존, Run Script 출력·JSON Configuration 의 `{"alfredworkflow": {"config": {...}}}` 가 다음 객체의
/// 설정 필드를 그 실행에 한해 덮어쓰는 것 (workflows-18). 덮어쓴 사전은 `foundationValue` 로 되돌려 파서에 다시 넘긴다.
public indirect enum AlfredConfigValue: Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([AlfredConfigValue])
    case dictionary([String: AlfredConfigValue])

    /// plist·JSONSerialization 이 만든 Foundation 값 → 값. 날짜·데이터 같은 그 밖의 타입은 nil.
    /// NSNumber 의 불리언(CFBoolean)은 `.bool` 로, 나머지 숫자는 `.number` 로 읽는다.
    public init?(foundation raw: Any) {
        switch raw {
        case let string as String:
            self = .string(string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else {
                self = .number(number.doubleValue)
            }
        case let list as [Any]:
            self = .array(list.compactMap { AlfredConfigValue(foundation: $0) })
        case let dictionary as [String: Any]:
            self = .dictionary(AlfredConfigValue.dictionary(foundation: dictionary))
        default:
            return nil
        }
    }

    /// Foundation 사전 → 값 사전 (읽을 수 없는 값은 뺀다)
    public static func dictionary(foundation raw: [String: Any]) -> [String: AlfredConfigValue] {
        var result: [String: AlfredConfigValue] = [:]
        for (key, value) in raw {
            if let converted = AlfredConfigValue(foundation: value) { result[key] = converted }
        }
        return result
    }

    /// 다시 Foundation 값으로 (파서에 넘길 때). 정수로 떨어지는 숫자는 Int 로 돌려 plist 의 integer 와 같게 읽히게 한다.
    public var foundationValue: Any {
        switch self {
        case .string(let string): return string
        case .number(let number):
            if number.rounded() == number, abs(number) < 1e15 { return Int(number) }
            return number
        case .bool(let bool): return bool
        case .array(let list): return list.map(\.foundationValue)
        case .dictionary(let dictionary): return dictionary.mapValues(\.foundationValue)
        }
    }

    /// 값 사전 → Foundation 사전
    public static func foundation(_ dictionary: [String: AlfredConfigValue]) -> [String: Any] {
        dictionary.mapValues(\.foundationValue)
    }
}
