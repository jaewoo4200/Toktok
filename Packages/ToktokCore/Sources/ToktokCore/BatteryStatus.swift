import Foundation

/// 내장 배터리 상태 (SPEC F-10 `battery`). 앱이 IOKit 전원 정보(`IOPSGetPowerSourceDescription`)와
/// AppleSmartBattery 레지스트리 속성을 사전으로 넘기면 여기서 값으로 바꾼다. 순수 함수.
public struct BatteryStatus: Sendable, Equatable {
    public enum PowerSource: Sendable, Equatable {
        case battery
        case ac
        case unknown
    }

    public enum Health: Sendable, Equatable {
        case normal
        case fair
        case poor
        /// 서비스 권장 (`BatteryHealthCondition` 이 있을 때)
        case serviceRecommended
        case other(String)
    }

    /// 잔량 0…100
    public var percent: Int
    public var powerSource: PowerSource
    public var isCharging: Bool
    /// 완충 (전원 연결 중)
    public var isCharged: Bool
    /// 배터리로 남은 시간(분). nil 은 계산 중이거나 모름.
    public var minutesToEmpty: Int?
    /// 완충까지 남은 시간(분). nil 은 계산 중이거나 모름.
    public var minutesToFull: Int?
    public var cycleCount: Int?
    /// 설계 용량 대비 지금 최대 용량 (%), 100 을 넘지 않게 자른다
    public var maximumCapacityPercent: Int?
    public var health: Health?
    /// 섭씨 온도
    public var temperature: Double?

    public init(
        percent: Int,
        powerSource: PowerSource,
        isCharging: Bool = false,
        isCharged: Bool = false,
        minutesToEmpty: Int? = nil,
        minutesToFull: Int? = nil,
        cycleCount: Int? = nil,
        maximumCapacityPercent: Int? = nil,
        health: Health? = nil,
        temperature: Double? = nil
    ) {
        self.percent = min(max(percent, 0), 100)
        self.powerSource = powerSource
        self.isCharging = isCharging
        self.isCharged = isCharged
        self.minutesToEmpty = minutesToEmpty
        self.minutesToFull = minutesToFull
        self.cycleCount = cycleCount
        self.maximumCapacityPercent = maximumCapacityPercent
        self.health = health
        self.temperature = temperature
    }

    /// IOPS 전원 정보 사전 (전원 하나) + AppleSmartBattery 속성 → 상태.
    /// 내장 배터리가 아니거나(`Type` 이 InternalBattery 가 아님: 데스크톱 Mac 의 UPS 등) 잔량을 읽을 수 없으면 nil.
    /// 시간 값 -1(계산 중)이나 0 은 nil 로 둔다. 레지스트리가 없으면 사이클·최대 용량·온도는 nil.
    public static func parse(powerSource description: [String: Any], registry: [String: Any]? = nil) -> BatteryStatus? {
        if let type = description[Key.type] as? String, type != Key.internalBattery { return nil }
        if let present = description[Key.isPresent] as? Bool, !present { return nil }
        guard let current = int(description[Key.currentCapacity]) else { return nil }
        let maximum = int(description[Key.maxCapacity]) ?? 100
        let percent = maximum > 0 ? Int((Double(current) * 100 / Double(maximum)).rounded()) : current

        let source: PowerSource
        switch description[Key.powerSourceState] as? String {
        case Key.acPower?: source = .ac
        case Key.batteryPower?: source = .battery
        default: source = .unknown
        }

        var status = BatteryStatus(
            percent: percent,
            powerSource: source,
            isCharging: description[Key.isCharging] as? Bool ?? false,
            isCharged: description[Key.isCharged] as? Bool ?? false,
            minutesToEmpty: positive(description[Key.timeToEmpty]),
            minutesToFull: positive(description[Key.timeToFull]),
            health: health(description)
        )
        if let registry {
            status.cycleCount = int(registry[Key.cycleCount])
            status.maximumCapacityPercent = maximumCapacity(registry)
            if let raw = int(registry[Key.temperature]), raw > 0 {
                // AppleSmartBattery 의 Temperature 는 0.01 °C 단위
                status.temperature = Double(raw) / 100
            }
        }
        return status
    }

    /// 설계 용량 대비 최대 용량. Apple Silicon 은 `AppleRawMaxCapacity`(mAh), 그 밖은 `NominalChargeCapacity` 나
    /// mAh 로 적힌 `MaxCapacity` 를 쓴다 (Apple Silicon 의 `MaxCapacity` 는 퍼센트라 100 이하면 쓰지 않는다).
    static func maximumCapacity(_ registry: [String: Any]) -> Int? {
        guard let design = int(registry[Key.designCapacity]), design > 0 else { return nil }
        let legacyMax = int(registry[Key.registryMaxCapacity]).flatMap { $0 > 100 ? $0 : nil }
        let candidates = [int(registry[Key.rawMaxCapacity]), int(registry[Key.nominalChargeCapacity]), legacyMax]
        guard let full = candidates.compactMap({ $0 }).first(where: { $0 > 0 }) else { return nil }
        return min(100, Int((Double(full) * 100 / Double(design)).rounded()))
    }

    private static func health(_ description: [String: Any]) -> Health? {
        if let condition = description[Key.healthCondition] as? String, !condition.isEmpty { return .serviceRecommended }
        switch description[Key.health] as? String {
        case nil: return nil
        case "Good"?: return .normal
        case "Fair"?: return .fair
        case "Poor"?: return .poor
        case let other?: return .other(other)
        }
    }

    private static func int(_ value: Any?) -> Int? {
        switch value {
        case let number as Int: return number
        case let number as NSNumber: return number.intValue
        case let number as Double: return Int(number)
        default: return nil
        }
    }

    private static func positive(_ value: Any?) -> Int? {
        guard let minutes = int(value), minutes > 0 else { return nil }
        return minutes
    }

    /// IOPSKeys.h 와 AppleSmartBattery 레지스트리의 공개 키 이름
    enum Key {
        static let type = "Type"
        static let internalBattery = "InternalBattery"
        static let isPresent = "Is Present"
        static let currentCapacity = "Current Capacity"
        static let maxCapacity = "Max Capacity"
        static let powerSourceState = "Power Source State"
        static let acPower = "AC Power"
        static let batteryPower = "Battery Power"
        static let isCharging = "Is Charging"
        static let isCharged = "Is Charged"
        static let timeToEmpty = "Time to Empty"
        static let timeToFull = "Time to Full Charge"
        static let health = "BatteryHealth"
        static let healthCondition = "BatteryHealthCondition"
        static let cycleCount = "CycleCount"
        static let designCapacity = "DesignCapacity"
        static let rawMaxCapacity = "AppleRawMaxCapacity"
        static let nominalChargeCapacity = "NominalChargeCapacity"
        static let registryMaxCapacity = "MaxCapacity"
        static let temperature = "Temperature"
    }
}

/// 배터리 결과 줄 (런처에 보일 제목·부제·큰 글자). 순수 함수.
public enum BatteryReport {
    public struct Row: Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var subtitle: String
        /// SF Symbol 이름
        public var symbol: String
        /// ⌘L 로 크게 보일 글자
        public var largeText: String
    }

    /// 상태 → 줄들: 잔량·충전 상태(남은 시간) 한 줄, 건강(상태·최대 용량·사이클·온도)이 하나라도 있으면 한 줄 더.
    /// 배터리가 없으면(nil) 안내 한 줄.
    public static func rows(for status: BatteryStatus?) -> [Row] {
        guard let status else {
            return [Row(id: "battery:none", title: "배터리 없음", subtitle: "이 Mac 에는 내장 배터리가 없습니다", symbol: "powerplug", largeText: "배터리 없음")]
        }
        let state = stateText(status)
        let time = timeText(status)
        var rows = [Row(
            id: "battery:charge",
            title: "\(status.percent)% · \(state)",
            subtitle: time,
            symbol: symbol(for: status),
            largeText: "\(status.percent)%\n\(state) · \(time)"
        )]
        var details: [String] = []
        if let capacity = status.maximumCapacityPercent { details.append("최대 용량 \(capacity)%") }
        if let cycles = status.cycleCount { details.append("사이클 \(cycles)회") }
        if let temperature = status.temperature { details.append(String(format: "%.1f°C", temperature)) }
        if status.health != nil || !details.isEmpty {
            let healthTitle = "배터리 상태 " + (status.health.map(healthText) ?? "정보")
            rows.append(Row(
                id: "battery:health",
                title: healthTitle,
                subtitle: details.isEmpty ? "자세한 정보 없음" : details.joined(separator: " · "),
                symbol: status.health == .serviceRecommended ? "exclamationmark.triangle" : "heart.text.square",
                largeText: ([healthTitle] + details).joined(separator: "\n")
            ))
        }
        return rows
    }

    /// "충전 중", "충전 완료", "전원 연결됨 (충전 안 함)", "배터리 사용 중"
    public static func stateText(_ status: BatteryStatus) -> String {
        if status.isCharging { return "충전 중" }
        if status.isCharged || (status.powerSource == .ac && status.percent >= 100) { return "충전 완료" }
        if status.powerSource == .ac { return "전원 연결됨 (충전 안 함)" }
        return "배터리 사용 중"
    }

    /// "남은 시간 3시간 20분", "완충까지 45분", "남은 시간 계산 중", "전원 어댑터 연결됨"
    public static func timeText(_ status: BatteryStatus) -> String {
        if status.isCharging {
            return status.minutesToFull.map { "완충까지 \(DurationFormatter.korean(TimeInterval($0 * 60)))" } ?? "완충 시간 계산 중"
        }
        if status.powerSource == .ac { return "전원 어댑터 연결됨" }
        return status.minutesToEmpty.map { "남은 시간 \(DurationFormatter.korean(TimeInterval($0 * 60)))" } ?? "남은 시간 계산 중"
    }

    static func healthText(_ health: BatteryStatus.Health) -> String {
        switch health {
        case .normal: return "정상"
        case .fair: return "보통"
        case .poor: return "나쁨"
        case .serviceRecommended: return "서비스 권장"
        case .other(let raw): return raw
        }
    }

    /// 잔량 구간별 배터리 기호, 충전 중이면 번개 붙은 기호
    static func symbol(for status: BatteryStatus) -> String {
        if status.isCharging { return "battery.100percent.bolt" }
        switch status.percent {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}
