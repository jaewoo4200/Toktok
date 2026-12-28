import Foundation

/// 문서(DOCX·ODT·RTF)에 든 그림 하나. 크기 단위는 포인트이고, 돌리기 전 기준이다. 자르기 → 뒤집기 → 회전 순으로 적용한다.
public struct EmbeddedPicture: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// 문서 묶음 안을 가리키는 참조 (DOCX 는 관계 ID, ODT 는 경로). 여럿이면 같은 그림의 다른 형식이라 앞에서부터 시도한다.
        case references([String])
        /// 문서 글 안에 바로 든 PNG·JPEG (RTF)
        case data(Data)
        /// 그릴 수 없는 것: 문서 밖 그림 링크, 차트·SmartArt, 메타파일(WMF·EMF). 빠진 수를 세려고 목록에 둔다.
        case unsupported
    }

    public var source: Source
    public var width: Double?
    public var height: Double?
    /// 들어갈 자리(본문이나 표 칸) 너비에 대한 비율. 있으면 `width` 보다 우선한다 (pandoc 의 `width=50%`).
    public var relativeWidth: Double?
    /// 표 칸 안에 있다 (ODT). `relativeWidth` 가 본문이 아니라 칸 너비에 대한 것인지 알려 준다.
    public var isInTableCell: Bool
    public var crop: PictureCrop
    /// 시계 방향 90° 회전 수 (0…3). 90° 단위가 아닌 기울기는 무시한다.
    public var quarterTurns: Int
    public var flipsHorizontally: Bool
    public var flipsVertically: Bool

    public init(
        source: Source, width: Double? = nil, height: Double? = nil, relativeWidth: Double? = nil, isInTableCell: Bool = false,
        crop: PictureCrop = .none, quarterTurns: Int = 0, flipsHorizontally: Bool = false, flipsVertically: Bool = false
    ) {
        self.source = source
        self.width = width
        self.height = height
        self.relativeWidth = relativeWidth
        self.isInTableCell = isInTableCell
        self.crop = crop
        self.quarterTurns = quarterTurns
        self.flipsHorizontally = flipsHorizontally
        self.flipsVertically = flipsVertically
    }
}

/// 그림의 네 변에서 잘라 낸 만큼
public struct PictureInsets: Equatable, Sendable {
    public var left: Double
    public var top: Double
    public var right: Double
    public var bottom: Double

    public init(left: Double, top: Double, right: Double, bottom: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    var isZero: Bool { left == 0 && top == 0 && right == 0 && bottom == 0 }
}

public enum PictureCrop: Equatable, Sendable {
    case none
    /// 그림 너비·높이에 대한 비율 (0…1)
    case fraction(PictureInsets)
    /// 그림 본래 크기에서의 길이 (포인트)
    case points(PictureInsets)
}

/// 그림에서 보이는 부분. 왼쪽 위가 원점이고 너비·높이 전체가 1.
public struct PictureRegion: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let full = PictureRegion(x: 0, y: 0, width: 1, height: 1)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// 그림을 어디까지 보이고 얼마나 크게 놓을지. `width`·`height` 는 돌린 뒤 차지하는 크기(포인트).
public struct PicturePlacement: Equatable, Sendable {
    public var visible: PictureRegion
    public var width: Double
    public var height: Double
    public var quarterTurns: Int
    public var flipsHorizontally: Bool
    public var flipsVertically: Bool

    public init(
        visible: PictureRegion, width: Double, height: Double, quarterTurns: Int, flipsHorizontally: Bool = false, flipsVertically: Bool = false
    ) {
        self.visible = visible
        self.width = width
        self.height = height
        self.quarterTurns = quarterTurns
        self.flipsHorizontally = flipsHorizontally
        self.flipsVertically = flipsVertically
    }

    /// `naturalWidth`·`naturalHeight` 는 그림 파일의 본래 크기(포인트, 0 보다 커야 한다).
    /// 문서에 크기가 없으면 보이는 부분의 본래 크기로, 한 변만 있으면 비율을 지켜 채운다.
    public init(_ picture: EmbeddedPicture, naturalWidth: Double, naturalHeight: Double) {
        let visible = Self.region(of: picture.crop, naturalWidth: naturalWidth, naturalHeight: naturalHeight)
        let shown = (width: naturalWidth * visible.width, height: naturalHeight * visible.height)
        let width = picture.width.flatMap(Self.usableLength)
        let height = picture.height.flatMap(Self.usableLength)
        let size: (width: Double, height: Double)
        switch (width, height) {
        case let (width?, height?): size = (width, height)
        case let (width?, nil): size = (width, width * shown.height / shown.width)
        case let (nil, height?): size = (height * shown.width / shown.height, height)
        case (nil, nil): size = shown
        }
        let sideways = picture.quarterTurns % 2 != 0
        self.init(
            visible: visible,
            width: sideways ? size.height : size.width,
            height: sideways ? size.width : size.height,
            quarterTurns: picture.quarterTurns,
            flipsHorizontally: picture.flipsHorizontally, flipsVertically: picture.flipsVertically
        )
    }

    private static func usableLength(_ value: Double) -> Double? {
        value.isFinite && value > 0 ? value : nil
    }

    /// 남는 것이 없는 자르기는 잘못 적힌 것으로 보고 그림 전체를 쓴다. 바깥으로 넓히는 음수 값은 0 으로 본다.
    private static func region(of crop: PictureCrop, naturalWidth: Double, naturalHeight: Double) -> PictureRegion {
        let insets: PictureInsets
        switch crop {
        case .none: return .full
        case .fraction(let value): insets = value
        case .points(let value):
            insets = PictureInsets(
                left: value.left / naturalWidth, top: value.top / naturalHeight,
                right: value.right / naturalWidth, bottom: value.bottom / naturalHeight
            )
        }
        let left = max(0, insets.left), top = max(0, insets.top)
        let width = 1 - left - max(0, insets.right), height = 1 - top - max(0, insets.bottom)
        guard width > 0.001, height > 0.001 else { return .full }
        return PictureRegion(x: left, y: top, width: width, height: height)
    }
}

/// 그림 자리에 끼우는 표식 글자. AppKit 은 문서 속 그림을 흔적 없이 버리므로, 읽기 전에 표식을 넣고 읽은 뒤 그림으로 바꾼다.
/// 문서마다 새로 만드는 무작위 값이라 본문 글과 겹치지 않는다. 영문 대문자와 숫자만 써서 어느 형식에도 그대로 넣을 수 있다.
public struct PictureMarker: Equatable, Sendable {
    let token: String

    public init() {
        self.init(token: "TKPIC" + UUID().uuidString.filter(\.isHexDigit).prefix(16))
    }

    init(token: String) {
        self.token = token
    }

    /// `index` 번째 그림의 표식. 토큰에는 "N" 이 없어 번호가 어디서 시작하는지 분명하다.
    public func text(_ index: Int) -> String {
        "\(token)N\(index)E"
    }

    /// 글에 남아 있는 표식들 (앞에서부터). 대문자·소문자 꾸밈이 글자를 바꾸었어도 찾는다.
    public func matches(in string: String) -> [(index: Int, range: NSRange)] {
        guard let pattern = try? NSRegularExpression(pattern: "\(token)N([0-9]+)E", options: .caseInsensitive) else { return [] }
        let whole = NSRange(location: 0, length: (string as NSString).length)
        return pattern.matches(in: string, range: whole).compactMap { match in
            Int((string as NSString).substring(with: match.range(at: 1))).map { ($0, match.range) }
        }
    }
}

/// 표식을 끼운 문서 글과 그 순서대로의 그림들 (`pictures[i]` 의 표식은 `marker.text(i)`).
/// 그릴 수 없거나 표식을 놓을 수 없는 그림도 목록에는 있다: 읽은 글에서 표식을 못 찾으면 빠진 그림으로 센다.
public struct PictureMarkup: Equatable, Sendable {
    public var data: Data
    public var pictures: [EmbeddedPicture]
    public var marker: PictureMarker
}

/// 바이트 단위 고치기: 같은 자리의 것은 넣은 순서대로 들어간다
struct ByteEdits {
    private var edits: [(range: Range<Int>, bytes: [UInt8])] = []

    var count: Int { edits.count }

    /// `count` 번째 뒤에 더한 것을 없던 일로 한다
    mutating func truncate(to count: Int) {
        edits.removeSubrange(count...)
    }

    mutating func insert(_ text: String, at offset: Int) {
        edits.append((offset..<offset, Array(text.utf8)))
    }

    mutating func replace(_ range: Range<Int>, with text: String) {
        edits.append((range, Array(text.utf8)))
    }

    /// 앞의 것과 겹치는 고치기는 버린다 (잘못된 문서)
    func applied(to source: [UInt8]) -> Data {
        var result = Data(capacity: source.count + edits.count * 40)
        var cursor = 0
        let ordered = edits.enumerated().sorted {
            ($0.element.range.lowerBound, $0.element.range.upperBound, $0.offset) < ($1.element.range.lowerBound, $1.element.range.upperBound, $1.offset)
        }
        for (_, edit) in ordered where edit.range.lowerBound >= cursor {
            result.append(contentsOf: source[cursor..<edit.range.lowerBound])
            result.append(contentsOf: edit.bytes)
            cursor = edit.range.upperBound
        }
        result.append(contentsOf: source[cursor...])
        return result
    }
}

/// 자르기 뒤의 방향: 뒤집은 다음 돌린다
struct PictureOrientation {
    var quarterTurns = 0
    var flipsHorizontally = false
    var flipsVertically = false

    /// 이 방향인 묶음 안에 놓인 `inner` 의 방향. 거울에 비친 회전은 반대로 돈다.
    func applied(to inner: PictureOrientation) -> PictureOrientation {
        let turns = flipsHorizontally != flipsVertically ? 4 - inner.quarterTurns : inner.quarterTurns
        return PictureOrientation(
            quarterTurns: (quarterTurns + turns) % 4,
            flipsHorizontally: flipsHorizontally != inner.flipsHorizontally, flipsVertically: flipsVertically != inner.flipsVertically
        )
    }
}

extension EmbeddedPicture {
    var orientation: PictureOrientation {
        get { PictureOrientation(quarterTurns: quarterTurns, flipsHorizontally: flipsHorizontally, flipsVertically: flipsVertically) }
        set { (quarterTurns, flipsHorizontally, flipsVertically) = (newValue.quarterTurns, newValue.flipsHorizontally, newValue.flipsVertically) }
    }
}

/// 각도 → 시계 방향 90° 회전 수. 90° 단위에서 1° 넘게 벗어나면 0.
func quarterTurns(degrees: Double) -> Int {
    guard degrees.isFinite else { return 0 }
    let turns = (degrees / 90).rounded()
    guard abs(turns) < 1_000, abs(degrees - turns * 90) <= 1 else { return 0 }
    return ((Int(turns) % 4) + 4) % 4
}

/// "2in", "2.54cm", "72pt" 같은 길이 → 포인트. 단위가 없거나 모르면 nil.
enum PictureLength {
    private static let units: [String: Double] = [
        "in": 72, "cm": 72 / 2.54, "mm": 72 / 25.4, "pt": 1, "pc": 12, "px": 0.75,
    ]

    static func points(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let factor = units[String(text.suffix(2))], let value = Double(text.dropLast(2)), value.isFinite else { return nil }
        return value * factor
    }
}
