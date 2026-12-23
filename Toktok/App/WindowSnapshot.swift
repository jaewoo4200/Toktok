import AppKit

/// 개발용: 창을 PNG 로 저장한다.
/// 1순위: 화면 픽셀(유리 포함). `CGWindowListCreateImage` 는 macOS 26 SDK 에서 컴파일이 막혀 있지만 라이브러리에는 남아 있어 dlsym 으로 부른다
///   (자기 프로세스의 창은 화면 기록 권한 없이 캡처된다). 2순위: 레이어 트리 렌더 (SwiftUI 가 그린 내용은 빠질 수 있다).
@MainActor
enum WindowSnapshot {
    @discardableResult
    static func write(_ window: NSWindow, to url: URL) -> Bool {
        window.displayIfNeeded()
        guard let image = screenImage(of: window) ?? layerImage(of: window) else { return false }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: url)
            return true
        } catch {
            return false
        }
    }

    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// 창의 실제 화면 픽셀. 함수가 없거나(미래 OS) 빈 이미지를 돌려주면 nil.
    private static func screenImage(of window: NSWindow) -> CGImage? {
        guard window.isVisible,
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
        else { return nil }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        let options = CGWindowListOption.optionIncludingWindow.rawValue
        let imageOptions = CGWindowImageOption.boundsIgnoreFraming.rawValue | CGWindowImageOption.bestResolution.rawValue
        guard let image = create(.null, options, CGWindowID(window.windowNumber), imageOptions)?.takeRetainedValue(),
              image.width > 1, image.height > 1
        else { return nil }
        return image
    }

    private static func layerImage(of window: NSWindow) -> CGImage? {
        guard let view = window.contentView, let layer = view.layer else { return nil }
        let scale = window.backingScaleFactor
        let size = view.bounds.size
        guard size.width > 0, size.height > 0,
              let context = CGContext(
                data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        return context.makeImage()
    }
}
