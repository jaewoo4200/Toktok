import CoreGraphics
import Foundation
import ToktokCore
import Vision

/// QR 코드 읽기 (이미지 도구): 이미지마다 Vision 으로 QR 코드를 찾아 내용(글자)을 클립보드에 복사한다. 파일은 만들지 않는다.
/// - 여러 이미지·여러 코드는 위에서 아래, 왼쪽에서 오른쪽 순서로 한 줄에 하나씩 모아 실행이 끝날 때 한 번만 복사한다 (같은 내용은 한 번).
/// - 복사한 내용은 결과 안내에 "클립보드에 복사함: …" 으로 보여 준다 (앞 60자).
/// - 코드를 찾지 못한 이미지는 "QR 코드를 찾지 못했습니다: 이름" 으로 그 파일만 실패한다. 취소하면 아무것도 복사하지 않는다.
/// - 움직이는 이미지는 첫 프레임만, SVG 는 그려서 읽는다.
@MainActor
final class ImageReadQRCodeTool: BaseImageTool {
    /// 클립보드에 글을 쓰는 함수 (테스트는 바꿔 끼워 실제 클립보드를 건드리지 않는다)
    typealias ClipboardWriter = @MainActor (String) -> Void
    /// 파일 하나의 QR 내용을 읽는 함수 (메인 밖에서 부른다. 테스트는 멈춰 세우는 가짜를 넘긴다)
    typealias Reader = @Sendable (URL) throws -> [String]

    private let copyToClipboard: ClipboardWriter
    private let read: Reader

    init(
        settings: DragWheelSettings? = nil,
        copyToClipboard: @escaping ClipboardWriter = { Pasteboard.copy($0) },
        read: @escaping Reader = { try QRCodeReader.read($0) }
    ) {
        self.copyToClipboard = copyToClipboard
        self.read = read
        super.init(id: "tool.image.readQR", title: "QR 코드 읽기", symbol: "qrcode.viewfinder", settings: settings)
    }

    /// 읽은 내용은 이 실행의 모음(`QRCodeRun`)에만 둔다 (겹친 실행끼리 섞이지 않게)
    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let run = QRCodeRun(fileCount: urls.count)
        let read = read
        return { [self] url, _, _ in
            let found: [String]
            do {
                found = try await runDetached { try read(url) }
                try Task.checkCancellation()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 읽는 동안 취소됐으면 이 파일의 실패로 앞 파일들의 내용을 복사하지 않는다 (리뷰 H V3)
                try Task.checkCancellation()
                deliver(run, finishing: [])
                throw error
            }
            deliver(run, finishing: found)
            return []
        }
    }

    /// 파일 하나를 마친다. 마지막 파일이면 모은 내용을 클립보드에 한 번 쓰고 결과 안내에 남긴다 (실패한 파일만 있었으면 아무것도 쓰지 않는다).
    private func deliver(_ run: QRCodeRun, finishing found: [String]) {
        guard run.finishFile(adding: found), !run.payloads.isEmpty else { return }
        copyToClipboard(run.payloads.joined(separator: "\n"))
        ConversionNotes.add(QRCodeReader.note(for: run.payloads))
    }
}

/// 한 실행에서 읽은 QR 코드 내용 (prepare 가 만들어 처리 함수가 붙잡는다)
@MainActor
private final class QRCodeRun {
    private(set) var payloads: [String] = []
    private var remaining: Int

    init(fileCount: Int) {
        remaining = fileCount
    }

    /// 파일 하나를 마쳤다 (읽은 내용을 덧붙인다, 같은 내용은 한 번). 마지막 파일이면 참.
    func finishFile(adding found: [String]) -> Bool {
        for payload in found where !payloads.contains(payload) {
            payloads.append(payload)
        }
        remaining -= 1
        return remaining == 0
    }
}

/// QR 코드 읽기의 처리 (Vision). 동기 함수라 메인 액터 밖(runDetached)에서 부른다.
enum QRCodeReader {
    /// 결과 안내에 보여 줄 내용의 길이 (글자)
    static let previewLength = 60

    static func notFoundMessage(_ name: String) -> String {
        "QR 코드를 찾지 못했습니다: \(name)"
    }

    /// 파일의 (첫 프레임) 이미지에서 QR 코드 내용을 읽는다. 하나도 없으면 `notFoundMessage` 오류.
    static func read(_ url: URL) throws -> [String] {
        let input = try ImageToolEngine.open(url)
        let image = try ImageToolEngine.frame(input, at: input.frames[0])
        let found = try payloads(in: image)
        guard !found.isEmpty else { throw ActionError.failed(notFoundMessage(url.lastPathComponent)) }
        return found
    }

    /// 이미지 안의 QR 코드 내용 (읽는 순서, 같은 내용은 한 번). 글자로 읽을 수 없는(이진) 코드는 뺀다. 없으면 빈 배열.
    static func payloads(in image: CGImage) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            throw ActionError.failed("QR 코드를 읽지 못했습니다: \(error.localizedDescription)")
        }
        let ordered = inReadingOrder(request.results ?? [], box: \.boundingBox)
        var result: [String] = []
        for case let payload? in ordered.map(\.payloadStringValue) where !payload.isEmpty && !result.contains(payload) {
            result.append(payload)
        }
        return result
    }

    /// 읽는 순서: 위 줄부터, 같은 줄은 왼쪽부터. Vision 좌표는 왼쪽 아래가 원점이다 (위쪽이 maxY).
    /// 위 가장자리가 높은 것부터 보며, 가운데가 지금 줄의 첫 상자 아래 가장자리보다 위에 있으면 같은 줄로 본다 (크기가 달라도).
    static func inReadingOrder<Item>(_ items: [Item], box: (Item) -> CGRect) -> [Item] {
        var rows: [[Item]] = []
        var rowBottom = CGFloat.infinity
        for item in items.sorted(by: { box($0).maxY > box($1).maxY }) {
            let rect = box(item)
            if !rows.isEmpty, rect.midY >= rowBottom {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
                rowBottom = rect.minY
            }
        }
        return rows.flatMap { row in row.sorted { box($0).minX < box($1).minX } }
    }

    /// 결과 안내: "클립보드에 복사함: 앞 60자…" (여럿이면 "클립보드에 복사함 (QR 3개): …", 줄바꿈은 " / ")
    static func note(for payloads: [String]) -> String {
        let flat = payloads.joined(separator: "\n").split(whereSeparator: \.isNewline).joined(separator: " / ")
        let preview = flat.count > previewLength ? String(flat.prefix(previewLength)) + "…" : flat
        let head = payloads.count > 1 ? "클립보드에 복사함 (QR \(payloads.count)개)" : "클립보드에 복사함"
        return "\(head): \(preview)"
    }
}
