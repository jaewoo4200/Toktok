import AppKit
import ToktokCore
import UniformTypeIdentifiers

/// 결과 아이콘 로딩 + 캐시. 파일 아이콘은 NSWorkspace.shared.icon(forFile:), 심볼은 NSImage(systemSymbolName:).
@MainActor
final class IconProvider {
    static let shared = IconProvider()

    /// 키: "경로|크기" (심볼은 "symbol:이름|크기", 이미지 데이터는 "data:내용 지문|모양|크기", 아이콘 없음은 "none|크기")
    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 600
        return cache
    }()

    func icon(for item: SearchItem, size: CGFloat = 32) -> NSImage {
        // 연락처 사진만 동그랗게 자른다. 나머지(클립보드 이미지, 워크플로 아이콘, 파일 형식 아이콘)는 비율을 지킨 둥근 모서리 썸네일.
        let isCircular = item.kind == .contact
        let key: String
        switch item.icon {
        case .fileAtPath(let path): key = "\(path)|\(size)"
        case .systemSymbol(let name): key = "symbol:\(name)|\(size)"
        // 항목 ID 가 아니라 내용으로 찾는다: 같은 ID 에 다른 그림이 올 수 있다 (uid 없는 워크플로 항목 "item0" 등).
        case .imageData(let data): key = "data:\(Self.fingerprint(of: data))|\(isCircular ? "circle" : "thumb")|\(size)"
        case .none: key = "none|\(size)"
        }
        if let cached = cache.object(forKey: key as NSString) { return cached }

        let image: NSImage
        switch item.icon {
        case .fileAtPath(let path):
            image = sized(NSWorkspace.shared.icon(forFile: path), to: size)
        case .systemSymbol(let name):
            image = symbol(named: name, size: size) ?? genericDocumentIcon(size: size)
        case .imageData(let data):
            if let source = NSImage(data: data) {
                image = isCircular ? circular(source, size: size) : thumbnail(source, size: size)
            } else {
                // 읽을 수 없는 데이터: 연락처는 사람 모양, 나머지는 일반 문서 아이콘
                image = (isCircular ? symbol(named: "person.crop.circle.fill", size: size) : nil) ?? genericDocumentIcon(size: size)
            }
        case .none:
            image = genericDocumentIcon(size: size)
        }
        cache.setObject(image, forKey: key as NSString)
        return image
    }

    /// 이미지 데이터의 내용 지문: 길이 + 앞뒤 1 KB 바이트의 해시 (프로세스 안에서만 쓰는 캐시 키).
    /// 전체를 해시하지 않는 것은 워크플로 아이콘 PNG 가 수백 KB 일 수 있고 이 함수가 행을 그릴 때마다 불리기 때문이다.
    /// `Data` 자체의 `hash(into:)` 는 앞 80 바이트만 보므로 바이트를 직접 넣는다.
    static func fingerprint(of data: Data) -> String {
        let edge = 1024
        var hasher = Hasher()
        hasher.combine(data.count)
        data.prefix(edge).withUnsafeBytes { hasher.combine(bytes: $0) }
        if data.count > edge {
            data.suffix(edge).withUnsafeBytes { hasher.combine(bytes: $0) }
        }
        return "\(data.count):\(hasher.finalize())"
    }

    /// SF Symbol 을 아이콘 칸(size×size) 안에 여백을 두고 들어가는 글자 크기로 만든다.
    private func symbol(named name: String, size: CGFloat) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: size * 0.75, weight: .regular)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }

    private func genericDocumentIcon(size: CGFloat) -> NSImage {
        sized(NSWorkspace.shared.icon(for: .data), to: size)
    }

    /// 연락처 사진처럼 네모난 이미지를 동그랗게 잘라 size×size 로 만든다.
    private func circular(_ source: NSImage, size: CGFloat) -> NSImage {
        let rect = NSRect(x: 0, y: 0, width: size, height: size)
        let result = NSImage(size: rect.size, flipped: false) { _ in
            NSBezierPath(ovalIn: rect).addClip()
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        return result
    }

    /// 이미지(클립보드 미리보기, 워크플로·파일 형식 아이콘)를 비율을 지킨 채 size×size 안에 가운데 맞추고 모서리를 살짝 둥글린다.
    private func thumbnail(_ source: NSImage, size: CGFloat) -> NSImage {
        let rect = NSRect(x: 0, y: 0, width: size, height: size)
        let width = max(source.size.width, 1)
        let height = max(source.size.height, 1)
        let scale = min(size / width, size / height)
        let fitted = NSRect(
            x: (size - width * scale) / 2,
            y: (size - height * scale) / 2,
            width: width * scale,
            height: height * scale
        )
        return NSImage(size: rect.size, flipped: false) { _ in
            NSBezierPath(roundedRect: fitted, xRadius: 4, yRadius: 4).addClip()
            source.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
    }

    /// NSWorkspace 가 돌려준 이미지를 건드리지 않도록 복사본의 크기만 바꾼다 (표현은 공유되어 비용이 거의 없다).
    private func sized(_ image: NSImage, to size: CGFloat) -> NSImage {
        let copy = (image.copy() as? NSImage) ?? image
        copy.size = NSSize(width: size, height: size)
        return copy
    }
}
