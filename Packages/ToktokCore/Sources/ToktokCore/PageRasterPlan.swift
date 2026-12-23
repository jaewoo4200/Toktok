import Foundation

/// PDF 쪽을 비트맵(JPG·PNG)으로 그릴 때 한 쪽의 크기 상한 (SPEC F-31).
/// 설정의 해상도가 높아도 쪽 하나가 이 상한을 넘으면 그 쪽만 해상도를 낮춘다 (`PageRasterPlan`).
public struct PageRasterLimits: Sendable, Equatable {
    /// 한 변의 최대 픽셀. JPEG 는 한 변이 65,535 를 넘을 수 없어 조금 아래로 둔다.
    /// PNG 는 더 크게 쓸 수 있지만 같은 값을 쓴다 (형식에 따라 결과 해상도가 달라지지 않게).
    public static let maximumLongSide = 65_000
    /// 한 쪽의 최대 픽셀 수. 그리는 동안 RGBA 비트맵을 통째로 잡으므로 1억 5천만 픽셀 ≈ 600MB 다.
    /// A0 300 DPI(약 1억 4천만 픽셀)는 그대로 두고, A0 600 DPI(약 5억 6천만 픽셀)는 311 DPI 로 낮춘다.
    public static let maximumPixelCount = 150_000_000
    public static let standard = PageRasterLimits(longSide: maximumLongSide, pixelCount: maximumPixelCount)

    public let longSide: Int
    public let pixelCount: Int

    public init(longSide: Int, pixelCount: Int) {
        self.longSide = longSide
        self.pixelCount = pixelCount
    }
}

/// PDF 쪽 하나를 그릴 해상도와 픽셀 크기. 값 입력 → 값 출력 (쪽 크기는 포인트, 1/72인치).
///
/// 요청한 해상도로 상한(`PageRasterLimits`) 안에 들면 그대로, 넘으면 상한 안에 드는 가장 큰 정수 DPI 로 낮춘다.
/// 픽셀 수는 `max(1, round(포인트 × DPI / 72))` 다 (반올림한 픽셀로 상한을 잰다). 낮춘 DPI 는 파일의 해상도 정보에 그대로 쓴다.
public struct PageRasterPlan: Sendable, Equatable {
    public static let pointsPerInch = 72.0

    /// 설정에서 요청한 해상도 (1 보다 작으면 1)
    public let requestedDPI: Int
    /// 실제로 쓰는 해상도
    public let dpi: Int
    public let pixelWidth: Int
    public let pixelHeight: Int

    /// 상한 때문에 해상도를 낮췄는지
    public var isReduced: Bool { dpi < requestedDPI }

    init(requestedDPI: Int, dpi: Int, pixelWidth: Int, pixelHeight: Int) {
        self.requestedDPI = requestedDPI
        self.dpi = dpi
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    /// `pageWidth`×`pageHeight` 포인트 쪽을 `requestedDPI` 로 그릴 계획. 크기가 숫자가 아니거나 음수면 0 으로 본다(1픽셀).
    /// 1 DPI 로도 상한을 넘는 쪽(비정상적인 크기)이나 상한이 1 보다 작으면 nil.
    public init?(pageWidth: Double, pageHeight: Double, requestedDPI: Int, limits: PageRasterLimits = .standard) {
        let width = Self.sanitized(pageWidth)
        let height = Self.sanitized(pageHeight)
        let requested = max(requestedDPI, 1)
        let fits = { (dpi: Int) in Self.fits(width: width, height: height, dpi: dpi, limits: limits) }
        guard fits(1) else { return nil }
        // 픽셀 수는 DPI 에 대해 줄지 않으므로 '들어가는가' 는 어느 DPI 까지만 참이다: 그 경계를 이분 탐색으로 찾는다
        var dpi = requested
        if !fits(requested) {
            var low = 1
            var high = requested
            while high - low > 1 {
                let middle = low + (high - low) / 2
                if fits(middle) { low = middle } else { high = middle }
            }
            dpi = low
        }
        self.init(
            requestedDPI: requested,
            dpi: dpi,
            pixelWidth: Int(Self.pixels(width, dpi: dpi)),
            pixelHeight: Int(Self.pixels(height, dpi: dpi))
        )
    }

    /// 포인트 → 픽셀 (Double 로 계산해 아주 큰 값에서도 넘치지 않는다)
    private static func pixels(_ points: Double, dpi: Int) -> Double {
        max(1, (points * (Double(dpi) / pointsPerInch)).rounded())
    }

    private static func fits(width: Double, height: Double, dpi: Int, limits: PageRasterLimits) -> Bool {
        let pixelWidth = pixels(width, dpi: dpi)
        let pixelHeight = pixels(height, dpi: dpi)
        return max(pixelWidth, pixelHeight) <= Double(limits.longSide) && pixelWidth * pixelHeight <= Double(limits.pixelCount)
    }

    /// NaN·음수는 0 (무한대는 그대로 두어 어떤 해상도로도 들지 않게 한다)
    private static func sanitized(_ points: Double) -> Double {
        points.isNaN || points < 0 ? 0 : points
    }
}

/// 해상도를 낮춘 쪽 하나 (쪽 번호는 1부터)
public struct ReducedRasterPage: Sendable, Equatable {
    public let pageNumber: Int
    public let dpi: Int

    public init(pageNumber: Int, dpi: Int) {
        self.pageNumber = pageNumber
        self.dpi = dpi
    }
}

/// 해상도를 낮춘 쪽을 알리는 말 (변환 결과 HUD 에 덧붙는다).
/// "doc.pdf 의 2·5쪽은 너무 커서 150 DPI 로 낮췄습니다", 쪽마다 다르면 "120~311 DPI 로", 쪽이 많으면 "12개 쪽은".
public enum PageRasterNote {
    /// 이보다 많은 쪽은 번호를 늘어놓지 않고 개수로 말한다
    public static let listedPageLimit = 5

    /// 낮춘 쪽이 없으면 nil
    public static func message(fileName: String, reduced: [ReducedRasterPage]) -> String? {
        guard let lowest = reduced.map(\.dpi).min(), let highest = reduced.map(\.dpi).max() else { return nil }
        let pages = reduced.map(\.pageNumber).sorted()
        let pageText = pages.count > listedPageLimit
            ? "\(pages.count)개 쪽"
            : pages.map(String.init).joined(separator: "·") + "쪽"
        let dpiText = lowest == highest ? "\(lowest) DPI" : "\(lowest)~\(highest) DPI"
        return "\(fileName) 의 \(pageText)은 너무 커서 \(dpiText) 로 낮췄습니다"
    }
}
