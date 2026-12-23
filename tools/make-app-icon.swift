#!/usr/bin/env swift
// 톡톡 앱 아이콘(AppIcon.appiconset)을 Core Graphics 로 그린다. 다른 앱의 아이콘·이미지는 쓰지 않는다.
//
//   swift tools/make-app-icon.swift                 # Toktok/Resources/Assets.xcassets 에 쓴다
//   swift tools/make-app-icon.swift /tmp/icons      # 다른 폴더에 (미리보기용)
//
// 그림: macOS 아이콘 격자(1024 캔버스, 824 몸통)의 둥근 사각형 위에 "톡, 톡" 두 번 두드린 자리를 뜻하는 원 두 개와 물결 고리.
// 첫 번째 탭은 왼쪽 위에 흐리게, 두 번째 탭은 오른쪽 아래에 또렷하게. 작은 크기(32px 이하)는 바깥 고리를 빼서 뭉개지지 않게 한다.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let catalog = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    : root.appendingPathComponent("Toktok/Resources/Assets.xcassets", isDirectory: true)
let iconSet = catalog.appendingPathComponent("AppIcon.appiconset", isDirectory: true)

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        colorSpace: space,
        components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha]
    )!
}

/// 연속 곡률에 가까운 모서리(초타원, n = 5). 원호 모서리보다 macOS 아이콘 모양에 가깝다.
func squircle(center: CGPoint, halfSize: CGFloat, exponent: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let steps = 720
    for step in 0...steps {
        let t = CGFloat(step) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = pow(abs(c), 2 / exponent) * (c < 0 ? -1 : 1) * halfSize
        let y = pow(abs(s), 2 / exponent) * (s < 0 ? -1 : 1) * halfSize
        let point = CGPoint(x: center.x + x, y: center.y + y)
        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    return path
}

func drawIcon(pixels: Int) -> CGImage {
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    context.interpolationQuality = .high
    context.setShouldAntialias(true)

    let detailed = pixels > 32
    let body = squircle(center: CGPoint(x: 512, y: 512), halfSize: 412)

    // 바닥 그림자 (격자의 아래 여백 안)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.28))
    context.addPath(body)
    context.setFillColor(color(0x3A2FA8))
    context.fillPath()
    context.restoreGState()

    // 몸통: 위 하늘색 → 아래 남보라 대각선 그러데이션
    context.saveGState()
    context.addPath(body)
    context.clip()
    let background = CGGradient(
        colorsSpace: space,
        colors: [color(0x5BC8F5), color(0x5A6CF0), color(0x4B2DB5)] as CFArray,
        locations: [0, 0.5, 1]
    )!
    context.drawLinearGradient(background, start: CGPoint(x: 230, y: 940), end: CGPoint(x: 800, y: 90), options: [])

    // 위쪽 유리 광택
    let sheen = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.30), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(
        sheen, startCenter: CGPoint(x: 400, y: 900), startRadius: 0,
        endCenter: CGPoint(x: 400, y: 900), endRadius: 560, options: []
    )

    // 첫 번째 탭: 왼쪽 위, 흐린 원과 고리 하나
    let first = CGPoint(x: 408, y: 604)
    if detailed {
        context.setStrokeColor(color(0xFFFFFF, 0.20))
        context.setLineWidth(16)
        context.strokeEllipse(in: CGRect(x: first.x - 168, y: first.y - 168, width: 336, height: 336))
    }
    context.setFillColor(color(0xFFFFFF, 0.42))
    context.fillEllipse(in: CGRect(x: first.x - 112, y: first.y - 112, width: 224, height: 224))

    // 두 번째 탭: 오른쪽 아래, 또렷한 원과 물결 고리 둘
    let second = CGPoint(x: 612, y: 424)
    context.setStrokeColor(color(0xFFFFFF, 0.38))
    context.setLineWidth(detailed ? 20 : 30)
    context.strokeEllipse(in: CGRect(x: second.x - 186, y: second.y - 186, width: 372, height: 372))
    if detailed {
        context.setStrokeColor(color(0xFFFFFF, 0.16))
        context.setLineWidth(14)
        context.strokeEllipse(in: CGRect(x: second.x - 252, y: second.y - 252, width: 504, height: 504))
    }
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: color(0x1E1470, 0.35))
    let dot = CGRect(x: second.x - 128, y: second.y - 128, width: 256, height: 256)
    context.addEllipse(in: dot)
    context.setFillColor(color(0xFFFFFF))
    context.fillPath()
    context.restoreGState()
    // 원 안쪽의 은은한 입체감
    context.saveGState()
    context.addEllipse(in: dot)
    context.clip()
    let dotShade = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF), color(0xDCE3FF)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(dotShade, start: CGPoint(x: second.x, y: dot.maxY), end: CGPoint(x: second.x, y: dot.minY), options: [])
    context.restoreGState()

    context.restoreGState()

    // 유리 테두리
    context.addPath(body)
    context.setStrokeColor(color(0xFFFFFF, 0.22))
    context.setLineWidth(detailed ? 4 : 10)
    context.strokePath()

    return context.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

// macOS AppIcon: 16·32·128·256·512 pt 의 1x/2x
let pointSizes = [16, 32, 128, 256, 512]
var images: [[String: String]] = []
try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)
for points in pointSizes {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try writePNG(drawIcon(pixels: points * scale), to: iconSet.appendingPathComponent(name))
        images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}

func writeJSON(_ object: Any, to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try (String(decoding: data, as: UTF8.self) + "\n").write(to: url, atomically: true, encoding: .utf8)
}

let info = ["author": "xcode", "version": 1] as [String: Any]
try writeJSON(["images": images, "info": info], to: iconSet.appendingPathComponent("Contents.json"))
try writeJSON(["info": info], to: catalog.appendingPathComponent("Contents.json"))
print("wrote \(images.count) icons to \(iconSet.path)")
