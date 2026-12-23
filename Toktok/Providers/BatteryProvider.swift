import Foundation
import IOKit
import IOKit.ps
import ToktokCore

/// 전원 정보 읽기 (테스트는 가짜). nil 은 내장 배터리가 없음.
@MainActor
protocol PowerSourceReading: AnyObject {
    func readBattery() -> BatteryStatus?
}

/// IOKit 으로 읽는 기본 구현: `IOPSCopyPowerSourcesInfo` 의 내장 배터리 + AppleSmartBattery 레지스트리(사이클·용량·온도).
/// 권한이 필요 없고 빠르다 (검색할 때마다 새로 읽는다).
@MainActor
final class SystemPowerSourceReader: PowerSourceReading {
    func readBattery() -> BatteryStatus? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        let registry = Self.smartBatteryProperties()
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else { continue }
            if let status = BatteryStatus.parse(powerSource: description, registry: registry) { return status }
        }
        return nil
    }

    /// AppleSmartBattery 서비스의 속성 사전 (없으면 nil: 데스크톱 Mac)
    private static func smartBatteryProperties() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return properties?.takeRetainedValue() as? [String: Any]
    }
}

/// 배터리 항목의 payload 키
enum BatteryPayload {
    /// 배터리 줄 표시 (값은 줄 ID)
    static let row = "battery"
}

/// SPEC F-10 배터리 (`battery`, `bat`). 잔량·충전 상태·남은 시간 한 줄과 상태(최대 용량·사이클·온도) 한 줄.
///
/// 계약:
/// - 키워드 모드에서만 응답하고 인자는 보지 않는다 (`battery 아무거나` 도 같은 줄). 설정에서 끄면 키워드가 사라진다.
/// - 줄은 `BatteryReport.rows` 그대로. ↩ 시스템 설정의 배터리를 연다, ⌘L 큰 글자(payload["largeType"]).
/// - SearchItem.id = "battery:charge" / "battery:health" / "battery:none". kind .command.
@MainActor
final class BatteryProvider: SearchProvider, KeywordSearchProvider {
    let id = "battery"
    private let settings: IntegrationSettings
    private let reader: PowerSourceReading

    init(settings: IntegrationSettings = .shared, reader: PowerSourceReading? = nil) {
        self.settings = settings
        self.reader = reader ?? SystemPowerSourceReader()
    }

    var keywords: Set<String> { settings.batteryKeywords }
    /// `battery report.pdf` 같은 이름 검색을 삼키지 않게 원문 전체로 보통 검색도 함께 돌린다
    func sharesQueryWithPlainSearch(keyword: String) -> Bool { true }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard let keyword = query.keyword, keywords.contains(keyword) else { return [] }
        return BatteryReport.rows(for: reader.readBattery()).map { row in
            SearchItem(
                id: row.id,
                title: row.title,
                subtitle: row.subtitle,
                kind: .command,
                icon: .systemSymbol(row.symbol),
                payload: [
                    BatteryPayload.row: row.id,
                    LargeTypePayload.text: row.largeText,
                    ActionRegistry.defaultActionPayloadKey: OpenBatterySettingsAction.actionID,
                ],
                kindPriority: 100
            )
        }
    }
}
