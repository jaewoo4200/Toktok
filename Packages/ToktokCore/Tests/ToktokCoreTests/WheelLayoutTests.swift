import Foundation
import Testing
@testable import ToktokCore

@Suite("WheelLayout")
struct WheelLayoutTests {
    @Test(arguments: [
        (0, [Int]()), (1, [1]), (4, [4]), (6, [6]),
        (7, [4, 3]), (8, [4, 4]), (10, [5, 5]), (12, [6, 6]), (14, [6, 8]), (18, [6, 12]),
        (25, [6, 12]),
    ])
    func ringSplit(count: Int, expected: [Int]) {
        #expect(WheelLayout.ringCounts(for: min(count, WheelLayout.maxSlots)) == expected)
        #expect(WheelLayout(count: count).ringCounts == expected)
    }

    @Test func slotsAreNumberedInnerFirstClockwiseFromTop() {
        let layout = WheelLayout(count: 4)
        #expect(layout.slots.count == 4)
        #expect(layout.slots[0].midAngle == 0)
        #expect(layout.slots[1].midAngle == 90)
        #expect(layout.slots[2].midAngle == 180)
        #expect(layout.slots[3].midAngle == 270)
        // 0번 칸은 12시를 가운데 두고 양쪽으로 45° 씩
        #expect(layout.slots[0].startAngle == 315)
        #expect(layout.slots[0].endAngle == 45)
        // 3시 방향 칸의 가운데 점은 x 가 +, y 는 0 근처
        let right = layout.slots[1].center
        #expect(right.x > 0)
        #expect(abs(right.y) < 1e-9)
    }

    @Test func hitTestFindsSlotByAngleAndRing() {
        let geometry = WheelGeometry(holeRadius: 30, ringThickness: 50, ringGap: 4)
        let layout = WheelLayout(count: 8, geometry: geometry) // 안쪽 4, 바깥 4
        // 안쪽 링 (반지름 30…80)
        #expect(layout.slotIndex(atX: 0, y: 55) == 0)      // 12시
        #expect(layout.slotIndex(atX: 55, y: 0) == 1)      // 3시
        #expect(layout.slotIndex(atX: 0, y: -55) == 2)     // 6시
        #expect(layout.slotIndex(atX: -55, y: 0) == 3)     // 9시
        // 바깥 링 (반지름 84…134)
        #expect(layout.slotIndex(atX: 0, y: 110) == 4)
        #expect(layout.slotIndex(atX: 110, y: 0) == 5)
        #expect(layout.slotIndex(atX: -110, y: 0) == 7)
        // 구멍 안과 휠 밖
        #expect(layout.slotIndex(atX: 0, y: 10) == nil)
        #expect(layout.slotIndex(atX: 0, y: 200) == nil)
        #expect(layout.isOutside(x: 0, y: 135))
        #expect(!layout.isOutside(x: 0, y: 135, margin: 10))
        #expect(!layout.isOutside(x: 0, y: 100))
        // 링 사이 간격(80…84)은 안쪽 링으로 친다
        #expect(layout.slotIndex(atX: 0, y: 82) == 0)
    }

    @Test func hitTestWrapsAroundTop() {
        let layout = WheelLayout(count: 6, geometry: WheelGeometry(holeRadius: 30, ringThickness: 50))
        // 0번 칸은 330°…30°. 350° 와 10° 는 둘 다 0번
        let left = WheelLayout.point(angle: 350, radius: 55)
        let right = WheelLayout.point(angle: 10, radius: 55)
        #expect(layout.slotIndex(atX: left.x, y: left.y) == 0)
        #expect(layout.slotIndex(atX: right.x, y: right.y) == 0)
        let next = WheelLayout.point(angle: 40, radius: 55)
        #expect(layout.slotIndex(atX: next.x, y: next.y) == 1)
        let last = WheelLayout.point(angle: 320, radius: 55)
        #expect(layout.slotIndex(atX: last.x, y: last.y) == 5)
    }

    @Test func angleConventions() {
        #expect(WheelLayout.angle(x: 0, y: 1) == 0)
        #expect(WheelLayout.angle(x: 1, y: 0) == 90)
        #expect(WheelLayout.angle(x: 0, y: -1) == 180)
        #expect(WheelLayout.angle(x: -1, y: 0) == 270)
        let p = WheelLayout.point(angle: 90, radius: 10)
        #expect(abs(p.x - 10) < 1e-9 && abs(p.y) < 1e-9)
    }

    @Test func outerRadiusGrowsWithRings() {
        let g = WheelGeometry(holeRadius: 30, ringThickness: 50, ringGap: 4)
        #expect(WheelLayout(count: 3, geometry: g).outerRadius == 80)
        #expect(WheelLayout(count: 9, geometry: g).outerRadius == 134)
        #expect(WheelLayout(count: 0, geometry: g).outerRadius == 30)
    }

    @Test func singleSlotCoversWholeRing() {
        let layout = WheelLayout(count: 1)
        for angle in stride(from: 0.0, to: 360, by: 45) {
            let p = WheelLayout.point(angle: angle, radius: 60)
            #expect(layout.slotIndex(atX: p.x, y: p.y) == 0)
        }
    }
}

@Suite("WheelPaging")
struct WheelPagingTests {
    @Test func fitsOnOnePageWithoutMoreSlot() {
        let paging = WheelPaging(total: 18)
        #expect(paging.pageCount == 1)
        #expect(!paging.hasMore)
        #expect(paging.slotCount(onPage: 0) == 18)
        #expect(paging.moreSlotIndex(onPage: 0) == nil)
        #expect(paging.itemIndex(slot: 17, onPage: 0) == 17)
        #expect(paging.itemIndex(slot: 18, onPage: 0) == nil)
    }

    @Test func splitsIntoPagesOfSeventeenPlusMore() {
        let paging = WheelPaging(total: 20)
        #expect(paging.pages == [0..<17, 17..<20])
        #expect(paging.slotCount(onPage: 0) == 18)
        #expect(paging.slotCount(onPage: 1) == 4)
        #expect(paging.moreSlotIndex(onPage: 0) == 17)
        #expect(paging.moreSlotIndex(onPage: 1) == 3)
        #expect(paging.itemIndex(slot: 0, onPage: 1) == 17)
        #expect(paging.itemIndex(slot: 3, onPage: 1) == nil) // 더 보기 칸
        // 쪽 순환
        #expect(paging.normalizedPage(2) == 0)
        #expect(paging.normalizedPage(-1) == 1)
    }

    @Test func emptyAndSmallCapacity() {
        let empty = WheelPaging(total: 0)
        #expect(empty.pageCount == 0)
        #expect(empty.slotCount(onPage: 0) == 0)
        let tiny = WheelPaging(total: 5, capacity: 2)
        #expect(tiny.pages == [0..<1, 1..<2, 2..<3, 3..<4, 4..<5])
    }
}
