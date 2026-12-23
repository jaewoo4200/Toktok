import AppKit
import Foundation
import ImageIO
import Testing
import ToktokCore
import UniformTypeIdentifiers
@testable import Toktok

/// 결과 아이콘(IconProvider)의 이미지 데이터 처리: 연락처 사진만 동그랗게 자르고, 나머지(워크플로·파일 형식 아이콘, 클립보드 미리보기)는
/// 비율을 지킨 둥근 모서리 썸네일. 캐시 키는 항목 ID 가 아니라 이미지 내용이다.
/// 매 테스트 새 IconProvider 를 써서 앱(host)의 공용 캐시와 섞이지 않게 한다.
@Suite("IconProvider")
@MainActor
struct IconProviderTests {
    private let provider = IconProvider()
    private let side = 32

    /// 한 색으로 꽉 찬(네 모서리까지 불투명한) width×height PNG
    private static func solidPNG(red: CGFloat, green: CGFloat, blue: CGFloat, width: Int = 64, height: Int = 64) throws -> Data {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// 아이콘을 side×side 픽셀(1배) 투명 비트맵에 그린다
    private func render(_ image: NSImage) throws -> NSBitmapImageRep {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = NSSize(width: side, height: side)
        let rect = NSRect(x: 0, y: 0, width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.clear.set()
        rect.fill(using: .copy)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private func item(id: String = "workflow:demo:item0", kind: ItemKind, data: Data) -> SearchItem {
        SearchItem(id: id, title: "아이콘", kind: kind, icon: .imageData(data))
    }

    private func alpha(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> CGFloat {
        rep.colorAt(x: x, y: y)?.alphaComponent ?? -1
    }

    @Test(arguments: [ItemKind.other, .clipboard, .file])
    func nonContactImagesKeepTheirCorners(kind: ItemKind) throws {
        let icon = provider.icon(for: item(kind: kind, data: try Self.solidPNG(red: 1, green: 0, blue: 0)), size: CGFloat(side))
        let rep = try render(icon)
        // 모서리를 4pt 로만 둥글리므로 (1,1) 은 그림 안이다. 원으로 잘랐다면 투명이다.
        #expect(alpha(rep, 1, 1) > 0, "\(kind) 는 동그랗게 자르지 않는다")
        #expect(alpha(rep, side - 2, side - 2) > 0)
        let center = try #require(rep.colorAt(x: side / 2, y: side / 2)?.usingColorSpace(.sRGB))
        #expect(center.redComponent > 0.8 && center.greenComponent < 0.2)
    }

    @Test func contactPhotosAreCircular() throws {
        let icon = provider.icon(for: item(id: "contact:1", kind: .contact, data: try Self.solidPNG(red: 1, green: 0, blue: 0)), size: CGFloat(side))
        let rep = try render(icon)
        for (x, y) in [(0, 0), (1, 1), (side - 1, 0), (0, side - 1), (side - 2, side - 2)] {
            #expect(alpha(rep, x, y) == 0, "모서리 (\(x),\(y)) 는 원 밖이라 투명")
        }
        #expect(alpha(rep, side / 2, side / 2) > 0.99)
    }

    @Test func wideImagesKeepTheirAspectRatio() throws {
        // 2:1 그림은 32×16 으로 가운데 맞춘다 (위아래 여백). 원으로 잘랐다면 (16, 3) 이 채워졌을 것이다.
        let icon = provider.icon(for: item(kind: .other, data: try Self.solidPNG(red: 0, green: 0, blue: 1, width: 64, height: 32)), size: CGFloat(side))
        let rep = try render(icon)
        #expect(alpha(rep, side / 2, 3) == 0)
        #expect(alpha(rep, side / 2, side - 4) == 0)
        #expect(alpha(rep, 1, side / 2) > 0)
        #expect(alpha(rep, side / 2, side / 2) > 0.99)
    }

    @Test func cacheIsKeyedByContentNotItemID() throws {
        // uid 없는 워크플로 항목은 결과마다 "item0" 같은 같은 ID 를 받을 수 있다. 그림이 바뀌면 새 아이콘이어야 한다.
        let red = provider.icon(for: item(kind: .other, data: try Self.solidPNG(red: 1, green: 0, blue: 0)), size: CGFloat(side))
        let blue = provider.icon(for: item(kind: .other, data: try Self.solidPNG(red: 0, green: 0, blue: 1)), size: CGFloat(side))
        let redCenter = try #require(try render(red).colorAt(x: side / 2, y: side / 2)?.usingColorSpace(.sRGB))
        let blueCenter = try #require(try render(blue).colorAt(x: side / 2, y: side / 2)?.usingColorSpace(.sRGB))
        #expect(redCenter.redComponent > 0.8 && redCenter.blueComponent < 0.2)
        #expect(blueCenter.blueComponent > 0.8 && blueCenter.redComponent < 0.2, "같은 ID 라도 다른 그림이면 옛 아이콘을 돌려주지 않는다")

        // 같은 내용은 캐시에서 같은 이미지를 돌려준다
        let again = provider.icon(for: item(id: "workflow:other:item0", kind: .other, data: try Self.solidPNG(red: 1, green: 0, blue: 0)), size: CGFloat(side))
        #expect(again === red)
    }

    @Test func fingerprintLooksAtLengthAndBothEnds() {
        let base = Data(repeating: 7, count: 5000)
        var tail = base
        tail[4999] = 8
        var head = base
        head[0] = 8
        let longer = Data(repeating: 7, count: 5001)
        let fingerprints = [base, tail, head, longer].map(IconProvider.fingerprint(of:))
        #expect(Set(fingerprints).count == 4)
        #expect(IconProvider.fingerprint(of: base) == IconProvider.fingerprint(of: Data(repeating: 7, count: 5000)))
    }
}
