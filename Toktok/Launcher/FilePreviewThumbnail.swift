import AppKit
import QuickLookThumbnailing
import SwiftUI
import ToktokCore

/// → 액션 목록 머리의 파일 미리보기 (Alfred 의 Previews 대응). Quick Look 썸네일을 만들어 보여주고, 만드는 동안·실패하면 파일 아이콘.
/// 클립 항목(이미지·텍스트·파일)은 `ClipboardPreviewFiles` 가 정한 파일로 만든다.
/// 썸네일은 경로·수정 시각·크기별로 캐시한다 (`ThumbnailCache`). 뷰가 사라지면(패널 숨김, 다른 항목) 진행 중인 생성을 취소한다.
struct FilePreviewThumbnail: View {
    let item: SearchItem
    let size: CGSize
    @State private var thumbnail: NSImage?

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(.rect(cornerRadius: Theme.actionPreviewCornerRadius))
            } else {
                Image(nsImage: IconProvider.shared.icon(for: item, size: 64))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
            }
        }
        .frame(width: size.width, height: size.height)
        .task(id: "\(item.id)\u{0}\(item.path ?? "")") {
            thumbnail = nil
            // 런처를 숨겨 미리보기 파일을 지운 뒤에 늦게 시작한 작업이 텍스트 클립 파일을 다시 쓰지 않게
            guard !Task.isCancelled, let path = Self.previewPath(for: item) else { return }
            let image = await ThumbnailCache.shared.thumbnail(forPath: path, size: size)
            if !Task.isCancelled { thumbnail = image }
        }
    }

    /// 썸네일을 만들 파일: 클립 항목은 Quick Look 과 같은 파일(이미지 PNG, 첫 파일, 전체 텍스트를 쓴 임시 파일), 그 밖에는 항목의 경로
    @MainActor
    static func previewPath(for item: SearchItem, clipboardFiles: ClipboardPreviewFiles = .shared) -> String? {
        if item.kind == .clipboard { return clipboardFiles.url(for: item)?.path }
        return item.path
    }
}

/// Quick Look 썸네일 캐시. 키는 경로 + 수정 시각 + 파일 크기 + 요청 크기라 파일이 바뀌면 다시 만든다.
/// 생성은 QLThumbnailGenerator 가 밖에서 하고, 기다리는 작업이 취소되면 생성 요청도 취소한다 (취소된 결과는 캐시하지 않는다).
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    func thumbnail(forPath path: String, size: CGSize) async -> NSImage? {
        let url = URL(fileURLWithPath: path)
        guard let key = Self.cacheKey(for: url, size: size) else { return nil }
        if let cached = cache.object(forKey: key as NSString) { return cached }

        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
        let image: NSImage? = await withTaskCancellationHandler {
            (try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request))?.nsImage
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
        }
        guard !Task.isCancelled, let image else { return nil }
        cache.setObject(image, forKey: key as NSString)
        return image
    }

    /// 캐시 키: 경로 | 수정 시각 | 파일 크기 | 요청 크기. 파일이 없으면 nil.
    /// (URL.resourceValues 는 URL 값에 캐시돼 같은 URL 로 다시 물으면 옛 수정 시각이 나오므로 FileManager 로 읽는다.)
    static func cacheKey(for url: URL, size: CGSize) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        return "\(url.path)|\(modified)|\(bytes)|\(Int(size.width))x\(Int(size.height))"
    }
}
