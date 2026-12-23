import Foundation
import ToktokCore
import UniformTypeIdentifiers

extension FileDescriptor {
    /// URL 의 UTType 과 확장자로 Core 의 파일 요약을 만든다 (적용 가능 판정용).
    /// 형식 표에 없는 파일도 UTType 적합성으로 큰 분류(이미지, 영상, 음성, PDF, 문서, 압축)를 매긴다.
    init(url: URL) {
        let name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey, .isPackageKey])
        let type = values?.contentType
        let isPlainFolder = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
        if isPlainFolder {
            self.init(name: name, isDirectory: true)
            return
        }
        let format = FileFormat(typeIdentifier: type?.identifier, fileName: name)
        self.init(name: name, format: format, family: format?.family ?? Self.family(of: type))
    }

    /// 여러 URL 을 한 번에. `FileInspection.scoped` 안이면 같은 입력의 판정을 한 번만 계산한다.
    @MainActor
    static func descriptors(for urls: [URL]) -> [FileDescriptor] {
        FileInspection.descriptors(for: urls)
    }

    private static func family(of type: UTType?) -> MediaFamily {
        guard let type else { return .other }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .presentation) { return .presentation }
        if type.conforms(to: .spreadsheet) { return .spreadsheet }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) { return .archive }
        if type.conforms(to: .text) || type.conforms(to: .rtfd) || type.conforms(to: .flatRTFD) { return .document }
        return .other
    }
}

/// 파일 판정(FileDescriptor 계산, 존재 검사)의 메모 범위 (PERF-1).
/// 휠을 띄우거나 묶음에 들어갈 때 같은 파일 목록을 액션·묶음 멤버·칸마다 다시 검사하지 않게, 그 동기 구간을 `scoped` 로 감싼다.
/// 범위 밖이나 다른 입력이면 매번 바로 계산한다 (메모는 범위가 끝나면 버린다: 파일이 바뀌어도 낡은 값을 들고 있지 않는다).
@MainActor
enum FileInspection {
    private struct Memo {
        let urls: [URL]
        var descriptors: [FileDescriptor]?
        var allExist: Bool?
    }

    private static var memo: Memo?

    #if DEBUG
    /// 테스트용: 실제로 계산한 FileDescriptor 수와 존재 검사한 URL 수
    static var descriptorComputations = 0
    static var existenceChecks = 0
    #endif

    /// `urls` 에 대한 판정을 `body` 동안 한 번만 계산한다. 끝나면 이전 범위로 돌아간다.
    static func scoped<T>(_ urls: [URL], _ body: () throws -> T) rethrows -> T {
        let previous = memo
        memo = Memo(urls: urls)
        defer { memo = previous }
        return try body()
    }

    static func descriptors(for urls: [URL]) -> [FileDescriptor] {
        if let memo, isSame(memo.urls, urls) {
            if let cached = memo.descriptors { return cached }
            let computed = computeDescriptors(urls)
            self.memo?.descriptors = computed
            return computed
        }
        return computeDescriptors(urls)
    }

    /// 모두 파일 URL 이고 디스크에 있는지 (빈 목록은 참)
    static func allExist(_ urls: [URL]) -> Bool {
        if let memo, isSame(memo.urls, urls) {
            if let cached = memo.allExist { return cached }
            let computed = computeAllExist(urls)
            self.memo?.allExist = computed
            return computed
        }
        return computeAllExist(urls)
    }

    private static func computeDescriptors(_ urls: [URL]) -> [FileDescriptor] {
        #if DEBUG
        descriptorComputations += urls.count
        #endif
        return urls.map(FileDescriptor.init(url:))
    }

    private static func computeAllExist(_ urls: [URL]) -> Bool {
        urls.allSatisfy { url in
            #if DEBUG
            existenceChecks += 1
            #endif
            return url.isFileURL && FileManager.default.fileExists(atPath: url.path)
        }
    }

    /// 같은 배열인지. 휠은 같은 배열(같은 저장소)을 넘기므로 저장소 주소부터 비교하고, 다르면 원소를 비교한다.
    private static func isSame(_ a: [URL], _ b: [URL]) -> Bool {
        guard a.count == b.count else { return false }
        let sameStorage = a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in pa.baseAddress == pb.baseAddress }
        }
        return sameStorage || a == b
    }
}
