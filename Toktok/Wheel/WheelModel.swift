import AppKit
import Observation
import ToktokCore

/// 휠의 칸 하나에 보이는 항목. `action` 이 nil 이면 "더 보기" 또는 "뒤로" 칸이다.
/// `action` 이 FileActionMenu 면 묶음 칸이다 (머무르거나 놓으면 하위 항목으로 바뀐다).
struct WheelItem: Identifiable {
    let id: String
    let title: String
    let symbol: String
    /// 적용은 되지만 지금 실행할 수 없는 이유 (ffmpeg 없음 등). 흐리게 보여 준다.
    let unavailableReason: String?
    let action: (any FileAction)?
    /// 묶음에서 위 단으로 돌아가는 칸
    private(set) var isBack = false

    var isMore: Bool { action == nil && !isBack }
    var isGroup: Bool { action is any FileActionMenu }

    /// `files` 는 지금 드래그 중인 파일들 (실행 가능 여부가 입력에 따라 다르다)
    @MainActor
    init(action: any FileAction, files: [URL]) {
        id = action.id
        title = action.title
        symbol = action.symbol
        unavailableReason = action.unavailableReason(for: files)
        self.action = action
    }

    static let more = WheelItem(id: "wheel.more", title: "더 보기", symbol: "ellipsis", unavailableReason: nil, action: nil)

    static let back: WheelItem = {
        var item = WheelItem(id: "wheel.back", title: "뒤로", symbol: "chevron.backward", unavailableReason: nil, action: nil)
        item.isBack = true
        return item
    }()

    private init(id: String, title: String, symbol: String, unavailableReason: String?, action: (any FileAction)?) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.unavailableReason = unavailableReason
        self.action = action
    }
}

/// 클릭 메뉴 모드에서 키 하나가 하는 일 (tangerine-7). 칸은 휠 둘레 순서다.
enum WheelKeyCommand: Equatable {
    case previous, next, choose, close

    /// ←·↑·⇧Tab 이전 칸, →·↓·Tab 다음 칸, ↩·키패드 Enter·Space 고르기, Esc 닫기 (Esc 는 수정키와 상관없이).
    /// ⌘·⌥·⌃ 가 눌린 키와 나머지 키는 nil (그대로 보낸다: ⌘↩ 같은 다른 창의 단축키를 가로채지 않는다).
    init?(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        if keyCode == 53 {
            self = .close
            return
        }
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        guard flags.isDisjoint(with: [.command, .option, .control]) else { return nil }
        switch keyCode {
        case 123, 126: self = .previous
        case 48: self = flags.contains(.shift) ? .previous : .next
        case 124, 125: self = .next
        case 36, 76, 49: self = .choose
        default: return nil
        }
    }
}

/// 휠 화면 상태 (F-30). 분류, 파일, 항목, 쪽, 호버. 기하는 Core 의 `WheelLayout` 이 정한다.
@MainActor
@Observable
final class WheelModel {
    /// 구멍은 작게: 휠이 커서 자리에 뜨므로 사용자는 30 pt 안팎만 움직여 놓는다 (실측: 첫 두 번의 드롭이 반지름 36 구멍 안에 떨어졌다).
    static let geometry = WheelGeometry(holeRadius: 26, ringThickness: 64, ringGap: 4)
    /// 항목이 없을 때 보여 주는 최소 원판 반지름
    static let minimumDiscRadius = 72.0
    /// 패널 가장자리 여유 (그림자, 튀어나오는 애니메이션, 아래쪽 파일 요약 캡션)
    static let panelPadding: CGFloat = 28

    private(set) var category: ActionCategory = .convert
    private(set) var modifierSymbol = ""
    private(set) var files: [URL] = []
    private(set) var allItems: [WheelItem] = []
    private(set) var page = 0
    private(set) var paging = WheelPaging(total: 0)
    private(set) var layout = WheelLayout(count: 0, geometry: WheelModel.geometry)
    /// 지금 쪽의 칸 순서대로의 항목 (마지막이 "더 보기" 일 수 있다)
    private(set) var slotItems: [WheelItem] = []
    /// 커서(드래그)가 올라가 있는 칸
    var hoveredSlot: Int?
    /// 보여 줄 때마다 1 씩 올라간다. 뷰가 등장 애니메이션을 다시 돌리는 데 쓴다.
    private(set) var presentation = 0
    /// 들어간 묶음들 (2단 메뉴). 비어 있으면 첫 단.
    private var menuStack: [(title: String, items: [WheelItem], page: Int)] = []
    /// 지금 보이는 묶음의 이름 (첫 단이면 nil)
    private(set) var groupTitle: String?

    func configure(category: ActionCategory, modifierSymbol: String, files: [URL], items: [WheelItem]) {
        self.category = category
        self.modifierSymbol = modifierSymbol
        self.files = files
        menuStack = []
        groupTitle = nil
        show(items, page: 0)
        presentation += 1
    }

    /// 묶음 칸의 하위 항목으로 바꾼다. 첫 칸은 "뒤로".
    func enterGroup(_ item: WheelItem) {
        guard let menu = item.action as? any FileActionMenu else { return }
        // 하위 항목마다 같은 파일 판정을 되풀이하지 않게 한 번만 계산한다 (PERF-1)
        let children = FileInspection.scoped(files) {
            menu.children(for: files).map { WheelItem(action: $0, files: files) }
        }
        guard !children.isEmpty else { return }
        menuStack.append((groupTitle ?? "", allItems, page))
        groupTitle = item.title
        show([.back] + children, page: 0)
    }

    /// 한 단 위로
    func goBack() {
        guard let previous = menuStack.popLast() else { return }
        groupTitle = menuStack.isEmpty ? nil : previous.title
        show(previous.items, page: previous.page)
    }

    var isInGroup: Bool { !menuStack.isEmpty }

    private func show(_ items: [WheelItem], page: Int) {
        allItems = items
        paging = WheelPaging(total: items.count)
        self.page = paging.normalizedPage(page)
        rebuildPage()
    }

    /// 다음 쪽으로 (마지막 쪽에서는 첫 쪽으로)
    func nextPage() {
        guard paging.hasMore else { return }
        page = paging.normalizedPage(page + 1)
        rebuildPage()
    }

    private func rebuildPage() {
        let range = paging.items(onPage: page)
        var items = Array(allItems[range])
        if paging.hasMore { items.append(.more) }
        slotItems = items
        layout = WheelLayout(count: items.count, geometry: Self.geometry)
        hoveredSlot = nil
    }

    /// 키보드로 고른 칸을 옮긴다 (클릭 메뉴 모드의 화살표·Tab, tangerine-7)
    func moveSelection(by step: Int) {
        hoveredSlot = Self.slot(after: hoveredSlot, step: step, count: slotItems.count)
    }

    /// 칸 순서대로 `step` 만큼 옮긴 칸. 끝에서는 반대쪽 끝으로 돈다.
    /// 고른 칸이 없으면 앞으로(+)는 첫 칸, 뒤로(-)는 마지막 칸. 칸이 없으면 nil.
    nonisolated static func slot(after current: Int?, step: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current, (0..<count).contains(current) else { return step >= 0 ? 0 : count - 1 }
        let moved = (current + step) % count
        return moved < 0 ? moved + count : moved
    }

    func item(atSlot slot: Int?) -> WheelItem? {
        guard let slot, slotItems.indices.contains(slot) else { return nil }
        return slotItems[slot]
    }

    var isEmpty: Bool { allItems.isEmpty }

    /// 가운데에 보이는 이름: 묶음 안이면 묶음 이름, 아니면 분류
    var centerTitle: String {
        groupTitle ?? categoryTitle
    }

    var categoryTitle: String {
        switch category {
        case .convert: return "변환"
        case .tool: return "도구"
        case .action: return "액션"
        }
    }

    /// 가운데에 보이는 파일 요약: "photo.heic" 또는 "photo.heic 외 2개"
    var fileSummary: String {
        guard let first = files.first else { return "" }
        return files.count == 1 ? first.lastPathComponent : "\(first.lastPathComponent) 외 \(files.count - 1)개"
    }

    /// 원판 반지름 (항목이 없으면 최소 크기)
    var discRadius: Double {
        isEmpty ? Self.minimumDiscRadius : layout.outerRadius
    }

    /// 패널 한 변의 길이
    var panelSide: CGFloat {
        CGFloat(discRadius) * 2 + Self.panelPadding * 2
    }

    /// 뷰 좌표(원점 좌하단, y 위)의 점이 어느 칸인지. 휠 중심은 bounds 가운데.
    func slot(atViewPoint point: CGPoint, in bounds: CGRect) -> Int? {
        guard !isEmpty else { return nil }
        return layout.slotIndex(atX: Double(point.x - bounds.midX), y: Double(point.y - bounds.midY))
    }

    /// 뷰 좌표의 점이 휠 밖인지 (여유 margin)
    func isOutside(viewPoint point: CGPoint, in bounds: CGRect, margin: Double = 0) -> Bool {
        let dx = Double(point.x - bounds.midX)
        let dy = Double(point.y - bounds.midY)
        return (dx * dx + dy * dy).squareRoot() > discRadius + margin
    }
}
