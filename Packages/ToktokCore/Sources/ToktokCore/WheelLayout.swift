import Foundation

/// 휠의 치수 (포인트). 가운데 구멍, 링 두께, 링 사이 간격.
public struct WheelGeometry: Sendable, Hashable {
    public var holeRadius: Double
    public var ringThickness: Double
    public var ringGap: Double

    public init(holeRadius: Double = 34, ringThickness: Double = 62, ringGap: Double = 4) {
        self.holeRadius = holeRadius
        self.ringThickness = ringThickness
        self.ringGap = ringGap
    }

    public func innerRadius(ofRing ring: Int) -> Double {
        holeRadius + Double(ring) * (ringThickness + ringGap)
    }

    public func outerRadius(ofRing ring: Int) -> Double {
        innerRadius(ofRing: ring) + ringThickness
    }

    /// 링이 `ringCount` 개일 때 휠 전체의 반지름
    public func outerRadius(ringCount: Int) -> Double {
        ringCount <= 0 ? holeRadius : outerRadius(ofRing: ringCount - 1)
    }
}

/// 휠의 칸 하나. 각도는 **12시 방향이 0°, 시계 방향으로 증가** (도 단위, 0 ≤ 각 < 360). 좌표는 휠 중심 기준, y 는 위가 +.
public struct WheelSlot: Sendable, Hashable, Identifiable {
    public var index: Int
    public var ring: Int
    /// 칸이 차지하는 각도 범위. `startAngle` 이 `endAngle` 보다 클 수 있다 (0° 를 가로지르는 칸).
    public var startAngle: Double
    public var endAngle: Double
    public var midAngle: Double
    public var innerRadius: Double
    public var outerRadius: Double

    public var id: Int { index }

    /// 칸 한가운데 점 (휠 중심 기준, y 위가 +)
    public var center: (x: Double, y: Double) {
        let r = (innerRadius + outerRadius) / 2
        return WheelLayout.point(angle: midAngle, radius: r)
    }
}

/// 원형 메뉴의 배치와 맞히기 판정 (SPEC F-30). 값 입력 → 값 출력.
///
/// 규칙:
/// - 6개 이하는 한 링. 7~18개는 두 링으로 나눈다: 안쪽 = ceil(n/2) 를 최대 6개, 바깥쪽 = 나머지 (최대 12개).
/// - 번호는 안쪽 링부터, 각 링 안에서는 12시에서 시계 방향으로. 각 링의 0번 칸은 12시에 가운데가 온다.
/// - 18개를 넘기면 `WheelPaging` 으로 쪽을 나눈다 (이 타입은 최대 18개만 받는다; 넘치면 잘라 낸다).
public struct WheelLayout: Sendable, Hashable {
    public static let maxInnerRing = 6
    public static let maxOuterRing = 12
    public static let maxSlots = maxInnerRing + maxOuterRing

    public let geometry: WheelGeometry
    public let count: Int
    /// 링별 칸 수 (안쪽부터)
    public let ringCounts: [Int]
    public let slots: [WheelSlot]

    public init(count: Int, geometry: WheelGeometry = WheelGeometry()) {
        let clamped = min(max(count, 0), Self.maxSlots)
        self.geometry = geometry
        self.count = clamped
        self.ringCounts = Self.ringCounts(for: clamped)
        var slots: [WheelSlot] = []
        var index = 0
        for (ring, n) in ringCounts.enumerated() {
            let step = 360.0 / Double(n)
            for i in 0..<n {
                let mid = Self.normalize(Double(i) * step)
                slots.append(WheelSlot(
                    index: index,
                    ring: ring,
                    startAngle: Self.normalize(mid - step / 2),
                    endAngle: Self.normalize(mid + step / 2),
                    midAngle: mid,
                    innerRadius: geometry.innerRadius(ofRing: ring),
                    outerRadius: geometry.outerRadius(ofRing: ring)
                ))
                index += 1
            }
        }
        self.slots = slots
    }

    public var ringCount: Int { ringCounts.count }

    /// 휠 전체 반지름 (바깥 링의 바깥 가장자리)
    public var outerRadius: Double { geometry.outerRadius(ringCount: ringCount) }

    /// 링 나누기 규칙
    public static func ringCounts(for count: Int) -> [Int] {
        guard count > 0 else { return [] }
        if count <= maxInnerRing { return [count] }
        let inner = min(maxInnerRing, (count + 1) / 2)
        return [inner, min(count - inner, maxOuterRing)]
    }

    /// 휠 중심 기준 점(y 위가 +)이 어느 칸 위인지. 구멍 안이나 휠 밖이면 nil.
    public func slotIndex(atX x: Double, y: Double) -> Int? {
        let radius = (x * x + y * y).squareRoot()
        guard radius >= geometry.holeRadius else { return nil }
        var base = 0
        for (ring, n) in ringCounts.enumerated() {
            // 링의 바깥 경계: 마지막 링은 바깥 반지름, 그 안쪽 링은 다음 링이 시작하기 전까지 (링 사이 간격은 안쪽 링에 붙인다)
            let isLast = ring == ringCounts.count - 1
            let bound = isLast ? geometry.outerRadius(ofRing: ring) : geometry.innerRadius(ofRing: ring + 1)
            if radius < bound {
                let angle = Self.angle(x: x, y: y)
                let step = 360.0 / Double(n)
                let i = Int(((angle + step / 2) / step).rounded(.down)) % n
                return base + i
            }
            base += n
        }
        return nil
    }

    /// 휠 밖(바깥 반지름 바깥)인지. 휠을 닫을지 판단할 때 쓴다 (여유 `margin` 포인트).
    public func isOutside(x: Double, y: Double, margin: Double = 0) -> Bool {
        (x * x + y * y).squareRoot() > outerRadius + margin
    }

    /// 점 → 각도(12시 0°, 시계 방향, [0, 360))
    public static func angle(x: Double, y: Double) -> Double {
        normalize(atan2(x, y) * 180 / .pi)
    }

    /// 각도·반지름 → 점 (y 위가 +)
    public static func point(angle: Double, radius: Double) -> (x: Double, y: Double) {
        let rad = angle * .pi / 180
        return (sin(rad) * radius, cos(rad) * radius)
    }

    static func normalize(_ angle: Double) -> Double {
        var a = angle.truncatingRemainder(dividingBy: 360)
        if a < 0 { a += 360 }
        if a >= 360 { a -= 360 }
        return a
    }
}

/// 휠에 다 들어가지 않는 항목은 쪽으로 나눈다. 쪽이 둘 이상이면 각 쪽의 마지막 칸은 "더 보기"(다음 쪽, 마지막 쪽에서는 첫 쪽으로) 다.
public struct WheelPaging: Sendable, Hashable {
    public let total: Int
    public let capacity: Int
    /// 쪽마다 들어가는 항목 범위 ("더 보기" 칸 제외)
    public let pages: [Range<Int>]

    public init(total: Int, capacity: Int = WheelLayout.maxSlots) {
        let capacity = max(2, capacity)
        self.total = max(0, total)
        self.capacity = capacity
        if self.total <= capacity {
            pages = self.total == 0 ? [] : [0..<self.total]
        } else {
            let perPage = capacity - 1
            var pages: [Range<Int>] = []
            var start = 0
            while start < self.total {
                let end = min(start + perPage, self.total)
                pages.append(start..<end)
                start = end
            }
            self.pages = pages
        }
    }

    public var pageCount: Int { pages.count }
    public var hasMore: Bool { pageCount > 1 }

    /// 쪽 번호가 범위를 벗어나면 0 으로 돌린다 (다음 쪽으로 순환)
    public func normalizedPage(_ page: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        return ((page % pageCount) + pageCount) % pageCount
    }

    /// 그 쪽에 보일 항목 범위
    public func items(onPage page: Int) -> Range<Int> {
        guard pageCount > 0 else { return 0..<0 }
        return pages[normalizedPage(page)]
    }

    /// 그 쪽의 휠 칸 수 (항목 + 더 보기 칸)
    public func slotCount(onPage page: Int) -> Int {
        items(onPage: page).count + (hasMore ? 1 : 0)
    }

    /// 그 쪽에서 "더 보기" 칸의 번호 (없으면 nil). 마지막 칸이다.
    public func moreSlotIndex(onPage page: Int) -> Int? {
        hasMore ? items(onPage: page).count : nil
    }

    /// 쪽 안의 칸 번호 → 전체 항목 번호 ("더 보기" 칸이면 nil)
    public func itemIndex(slot: Int, onPage page: Int) -> Int? {
        let range = items(onPage: page)
        guard slot >= 0, slot < range.count else { return nil }
        return range.lowerBound + slot
    }
}
