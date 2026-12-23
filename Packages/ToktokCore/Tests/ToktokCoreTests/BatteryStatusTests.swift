import Foundation
import Testing
@testable import ToktokCore

/// SPEC F-10 `battery`: IOKit 전원 정보 사전(가짜) → 상태 → 결과 줄
@Suite("BatteryStatus")
struct BatteryStatusTests {
    private func source(
        current: Int = 82, max: Int = 100, state: String = "Battery Power", charging: Bool = false, charged: Bool = false,
        toEmpty: Int = 200, toFull: Int = -1, health: String? = "Good", condition: String? = nil
    ) -> [String: Any] {
        var dict: [String: Any] = [
            "Type": "InternalBattery", "Is Present": true,
            "Current Capacity": current, "Max Capacity": max, "Power Source State": state,
            "Is Charging": charging, "Is Charged": charged, "Time to Empty": toEmpty, "Time to Full Charge": toFull,
        ]
        if let health { dict["BatteryHealth"] = health }
        if let condition { dict["BatteryHealthCondition"] = condition }
        return dict
    }

    @Test func parsesDischarging() throws {
        let status = try #require(BatteryStatus.parse(powerSource: source()))
        #expect(status.percent == 82)
        #expect(status.powerSource == .battery)
        #expect(!status.isCharging)
        #expect(status.minutesToEmpty == 200)
        #expect(status.minutesToFull == nil) // -1 = 계산 중
        #expect(status.health == .normal)
    }

    @Test func percentFromRawCapacity() throws {
        // 오래된 기종: Current/Max 가 mAh
        let status = try #require(BatteryStatus.parse(powerSource: source(current: 2500, max: 5000)))
        #expect(status.percent == 50)
    }

    @Test func nonInternalOrMissingIsNil() {
        var ups = source()
        ups["Type"] = "UPS"
        #expect(BatteryStatus.parse(powerSource: ups) == nil)
        var absent = source()
        absent["Is Present"] = false
        #expect(BatteryStatus.parse(powerSource: absent) == nil)
        #expect(BatteryStatus.parse(powerSource: ["Type": "InternalBattery"]) == nil)
    }

    @Test func registryAddsCyclesCapacityTemperature() throws {
        let registry: [String: Any] = [
            "CycleCount": 123, "DesignCapacity": 5000, "AppleRawMaxCapacity": 4550, "MaxCapacity": 100, "Temperature": 3062,
        ]
        let status = try #require(BatteryStatus.parse(powerSource: source(), registry: registry))
        #expect(status.cycleCount == 123)
        #expect(status.maximumCapacityPercent == 91)
        #expect(status.temperature == 30.62)
    }

    @Test func capacityFallsBackAndCaps() {
        #expect(BatteryStatus.maximumCapacity(["DesignCapacity": 4000, "NominalChargeCapacity": 3000]) == 75)
        // Intel: MaxCapacity 가 mAh
        #expect(BatteryStatus.maximumCapacity(["DesignCapacity": 4000, "MaxCapacity": 3800]) == 95)
        // Apple Silicon 의 MaxCapacity 100 (퍼센트) 만 있으면 모른다
        #expect(BatteryStatus.maximumCapacity(["DesignCapacity": 4000, "MaxCapacity": 100]) == nil)
        // 새 배터리는 설계보다 클 수 있다 → 100 으로
        #expect(BatteryStatus.maximumCapacity(["DesignCapacity": 4000, "AppleRawMaxCapacity": 4200]) == 100)
        #expect(BatteryStatus.maximumCapacity(["AppleRawMaxCapacity": 4200]) == nil)
    }

    @Test func healthCondition() throws {
        let status = try #require(BatteryStatus.parse(powerSource: source(condition: "Check Battery")))
        #expect(status.health == .serviceRecommended)
        let fair = try #require(BatteryStatus.parse(powerSource: source(health: "Fair")))
        #expect(fair.health == .fair)
    }

    @Test func rowsWhileDischarging() throws {
        let status = try #require(BatteryStatus.parse(powerSource: source(), registry: ["CycleCount": 50]))
        let rows = BatteryReport.rows(for: status)
        #expect(rows.count == 2)
        #expect(rows[0].title == "82% · 배터리 사용 중")
        #expect(rows[0].subtitle == "남은 시간 3시간 20분")
        #expect(rows[0].symbol == "battery.75percent")
        #expect(rows[0].largeText == "82%\n배터리 사용 중 · 남은 시간 3시간 20분")
        #expect(rows[1].title == "배터리 상태 정상")
        #expect(rows[1].subtitle == "사이클 50회")
    }

    @Test func rowsWhileCharging() throws {
        let status = try #require(BatteryStatus.parse(powerSource: source(current: 40, state: "AC Power", charging: true, toEmpty: -1, toFull: 45, health: nil)))
        let rows = BatteryReport.rows(for: status)
        #expect(rows.count == 1) // 건강 정보 없음
        #expect(rows[0].title == "40% · 충전 중")
        #expect(rows[0].subtitle == "완충까지 45분")
        #expect(rows[0].symbol == "battery.100percent.bolt")
    }

    @Test func stateTexts() {
        #expect(BatteryReport.stateText(BatteryStatus(percent: 100, powerSource: .ac, isCharged: true)) == "충전 완료")
        #expect(BatteryReport.stateText(BatteryStatus(percent: 80, powerSource: .ac)) == "전원 연결됨 (충전 안 함)")
        #expect(BatteryReport.timeText(BatteryStatus(percent: 80, powerSource: .ac)) == "전원 어댑터 연결됨")
        #expect(BatteryReport.timeText(BatteryStatus(percent: 80, powerSource: .battery)) == "남은 시간 계산 중")
        #expect(BatteryReport.timeText(BatteryStatus(percent: 80, powerSource: .ac, isCharging: true)) == "완충 시간 계산 중")
    }

    @Test func noBatteryRow() {
        let rows = BatteryReport.rows(for: nil)
        #expect(rows.map(\.id) == ["battery:none"])
        #expect(rows[0].title == "배터리 없음")
    }

    @Test func serviceRecommendedRow() {
        let rows = BatteryReport.rows(for: BatteryStatus(percent: 10, powerSource: .battery, health: .serviceRecommended))
        #expect(rows[1].title == "배터리 상태 서비스 권장")
        #expect(rows[1].subtitle == "자세한 정보 없음")
        #expect(rows[0].symbol == "battery.0percent")
    }
}
