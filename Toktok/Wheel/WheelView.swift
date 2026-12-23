import SwiftUI
import ToktokCore

/// 원형 메뉴 (F-30). 유리 원판 위에 칸(부채꼴)과 항목 라벨, 가운데에 분류·파일 요약.
/// 입력(드래그 호버, 드롭, 클릭)은 AppKit 쪽(WheelDropView)이 받아 모델에 반영한다. 이 뷰는 그리기만 한다.
struct WheelView: View {
    let model: WheelModel

    @State private var appeared = false

    var body: some View {
        let layout = model.layout
        let radius = CGFloat(model.discRadius)
        let side = model.panelSide
        ZStack {
            Circle()
                .fill(.clear)
                .glassEffect(.regular, in: .circle)
                .frame(width: radius * 2, height: radius * 2)

            if let hovered = model.hoveredSlot, layout.slots.indices.contains(hovered) {
                let slot = layout.slots[hovered]
                let hoveredItem = model.item(atSlot: hovered)
                let isMore = (hoveredItem?.isMore ?? false) || (hoveredItem?.isBack ?? false)
                SectorShape(slot: slot)
                    .fill(isMore ? Color.secondary.opacity(0.25) : Color.accentColor.opacity(0.45))
                    .frame(width: side, height: side)
                    .animation(.easeOut(duration: 0.08), value: hovered)
            }

            WheelGridCanvas(layout: layout, hasItems: !model.isEmpty)
                .frame(width: side, height: side)
                .allowsHitTesting(false)

            ForEach(layout.slots) { slot in
                if let item = model.item(atSlot: slot.index) {
                    SlotLabel(item: item, isHovered: model.hoveredSlot == slot.index, width: Self.labelWidth(for: slot, layout: layout))
                        .position(Self.position(of: slot, side: side))
                }
            }

            centerLabel

            if !model.isEmpty {
                Text(model.fileSummary)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .glassEffect(.regular, in: .capsule)
                    .frame(maxWidth: side - 16)
                    .position(x: side / 2, y: side / 2 + radius + 12)
            }
        }
        .frame(width: side, height: side)
        .scaleEffect(appeared ? 1 : 0.72)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(.spring(duration: 0.26, bounce: 0.22)) { appeared = true }
        }
    }

    private var centerLabel: some View {
        let hole = CGFloat(WheelModel.geometry.holeRadius)
        return VStack(spacing: 1) {
            if model.isEmpty {
                Image(systemName: "nosign")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("\(model.modifierSymbol) \(model.categoryTitle)")
                    .font(.system(size: 12, weight: .semibold))
                Text("적용할 항목 없음")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            } else if model.isInGroup {
                Text(model.centerTitle)
                    .font(.system(size: 9.5, weight: .semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            } else {
                Text(model.modifierSymbol)
                    .font(.system(size: 13, weight: .semibold))
                Text(model.categoryTitle)
                    .font(.system(size: 10, weight: .semibold))
            }
        }
        .multilineTextAlignment(.center)
        .frame(width: model.isEmpty ? CGFloat(model.discRadius) * 1.7 : hole * 2 - 6)
    }

    /// 칸 가운데의 화면 위치 (SwiftUI 좌표, y 아래)
    static func position(of slot: WheelSlot, side: CGFloat) -> CGPoint {
        let c = slot.center
        return CGPoint(x: side / 2 + CGFloat(c.x), y: side / 2 - CGFloat(c.y))
    }

    /// 라벨 너비: 링 두께와 칸의 현(弦) 길이 중 작은 쪽
    static func labelWidth(for slot: WheelSlot, layout: WheelLayout) -> CGFloat {
        let n = layout.ringCounts.indices.contains(slot.ring) ? layout.ringCounts[slot.ring] : 1
        let midRadius = (slot.innerRadius + slot.outerRadius) / 2
        let step = (2 * Double.pi) / Double(max(n, 1))
        let chord = n <= 1 ? midRadius * 2 : 2 * midRadius * sin(step / 2)
        return CGFloat(min(slot.outerRadius - slot.innerRadius - 6, chord * 0.92))
    }
}

/// 칸 라벨: 기호 + 짧은 제목 (두 줄까지). 실행할 수 없는 항목은 흐리게.
private struct SlotLabel: View {
    let item: WheelItem
    let isHovered: Bool
    let width: CGFloat

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: item.symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(isHovered ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            Text(item.isGroup ? "\(item.title) ›" : item.title)
                .font(.system(size: 10.5, weight: .medium))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .foregroundStyle(isHovered ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            if let reason = item.unavailableReason {
                Text(reason)
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: width)
        .opacity(item.unavailableReason == nil ? 1 : 0.45)
        .help(item.unavailableReason ?? item.title)
    }
}

/// 칸 하나의 부채꼴. 각도 규약은 WheelLayout (12시 0°, 시계 방향).
struct SectorShape: Shape {
    var startDegrees: Double
    var spanDegrees: Double
    var innerRadius: Double
    var outerRadius: Double

    init(slot: WheelSlot) {
        startDegrees = slot.startAngle
        var span = slot.endAngle - slot.startAngle
        if span <= 0 { span += 360 }
        spanDegrees = span
        innerRadius = slot.innerRadius
        outerRadius = slot.outerRadius
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        // SwiftUI 각도는 3시가 0°, y 가 아래로 자라는 좌표라 시계 방향이 증가 방향이다. 12시 기준 각도에서 90° 를 뺀다.
        let start = Angle.degrees(startDegrees - 90)
        let end = Angle.degrees(startDegrees + spanDegrees - 90)
        var path = Path()
        path.addArc(center: center, radius: CGFloat(outerRadius), startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: CGFloat(innerRadius), startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// 칸 사이 구분선과 링 경계
private struct WheelGridCanvas: View {
    let layout: WheelLayout
    let hasItems: Bool

    var body: some View {
        Canvas { context, size in
            guard hasItems else { return }
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let line = GraphicsContext.Shading.color(.primary.opacity(0.14))
            // 링 경계 (구멍 둘레, 각 링의 안쪽 둘레)
            for ring in 0..<layout.ringCount {
                let r = CGFloat(layout.geometry.innerRadius(ofRing: ring))
                let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                context.stroke(circle, with: line, lineWidth: 1)
            }
            // 칸 구분선 (칸이 하나뿐인 링은 선이 없다)
            var base = 0
            for (ring, n) in layout.ringCounts.enumerated() {
                defer { base += n }
                guard n > 1 else { continue }
                let inner = CGFloat(layout.geometry.innerRadius(ofRing: ring))
                let outer = CGFloat(layout.geometry.outerRadius(ofRing: ring))
                for slot in layout.slots[base..<(base + n)] {
                    let a = WheelLayout.point(angle: slot.startAngle, radius: 1)
                    var path = Path()
                    path.move(to: CGPoint(x: center.x + CGFloat(a.x) * inner, y: center.y - CGFloat(a.y) * inner))
                    path.addLine(to: CGPoint(x: center.x + CGFloat(a.x) * outer, y: center.y - CGFloat(a.y) * outer))
                    context.stroke(path, with: line, lineWidth: 1)
                }
            }
        }
    }
}
