import AppKit
import ToktokCore
import UniformTypeIdentifiers

/// 스니펫 모음 내보내기·가져오기 (백로그 clipboard-snippets-ui-13). 파일은 톡톡 자체 JSON (`SnippetCollectionArchive`),
/// 확장자 `.toktoksnippets` (JSON 계열 UTType). Alfred 의 내보내기 형식은 공개 도움말에 없어 읽거나 만들지 않는다.
///
/// 저장·열기 패널은 주입한다 (`panels` 가 실제 NSSavePanel/NSOpenPanel). 테스트는 경로를 바로 돌려주는 가짜를 넣어 패널을 띄우지 않는다.
/// 가져오기 검사(크기·개수 상한, 서식과 글자 맞추기)는 `SnippetArchiveImport`.
@MainActor
struct SnippetArchiveTransfer {
    static let fileExtension = "toktoksnippets"

    /// `.toktoksnippets` 의 UTType (JSON 계열). 앱이 선언하지 않은 확장자라 시스템이 만든 동적 형식이다.
    static var contentType: UTType {
        UTType(filenameExtension: fileExtension, conformingTo: .json) ?? .json
    }

    /// 내보낼 파일 위치를 고른다 (제안 파일 이름을 받는다). 취소하면 nil.
    var chooseExportURL: @MainActor (_ suggestedFileName: String) -> URL?
    /// 가져올 파일을 고른다. 취소하면 nil.
    var chooseImportURL: @MainActor () -> URL?
    var writeData: @MainActor (Data, URL) throws -> Void = { data, url in try data.write(to: url, options: .atomic) }
    /// 가져올 파일의 크기 (바이트, 모르면 nil). 읽기 전에 상한을 본다.
    var fileSize: @MainActor (URL) throws -> Int? = { url in try url.resourceValues(forKeys: [.fileSizeKey]).fileSize }
    /// 가져올 파일 읽기. 메인 스레드 밖에서 부른다.
    var readData: @Sendable (URL) throws -> Data = { url in try Data(contentsOf: url) }

    enum Outcome: Equatable {
        case cancelled
        case exported(URL)
        case imported(SnippetCollection)
        /// 설정 창에 보일 한국어 문장
        case failed(String)
    }

    /// 모음 하나를 파일로 내보낸다
    func export(collectionID: String, from store: SnippetStore) -> Outcome {
        guard let archive = store.archive(collectionID: collectionID) else {
            return .failed("내보낼 모음을 찾지 못했습니다")
        }
        guard let url = chooseExportURL(Self.suggestedFileName(for: archive.collection)) else { return .cancelled }
        do {
            try writeData(archive.encoded(), url)
            DebugLog.log("snippet collection exported: \(archive.snippets.count) snippet(s)")
            return .exported(url)
        } catch {
            DebugLog.log("snippet collection export failed: \(error)")
            return .failed("모음을 내보내지 못했습니다: \(error.localizedDescription)")
        }
    }

    /// 파일을 읽어 새 모음으로 더한다 (ID 가 겹치면 새로 만든다).
    /// 순서: 저장할 수 있는지 → 파일 크기(읽기 전) → 메인 스레드 밖에서 읽기·해석·검사(`SnippetArchiveImport.load`) → 저장소에 더하기.
    /// 가져온 스니펫은 자동 확장 허용이 꺼진 채로 들어온다 (`SnippetStore.importArchive`).
    func importCollection(into store: SnippetStore) async -> Outcome {
        guard let url = chooseImportURL() else { return .cancelled }
        if let rejection = rejectionBeforeReading(url, store: store) {
            DebugLog.log("snippet collection import rejected before reading: \(rejection.logLabel)")
            return .failed(rejection.message)
        }
        let read = readData
        let loaded = await Task.detached(priority: .userInitiated) {
            SnippetArchiveImport.load(from: url, read: read)
        }.value
        switch loaded {
        case .failure(let rejection):
            DebugLog.log("snippet collection import rejected: \(rejection.logLabel)")
            return .failed(rejection.message)
        case .success(let archive):
            // 저장 막힘은 저장소를 열 때 정해지지만, 성공을 알리기 전에 한 번 더 본다
            guard store.canSave else { return .failed(SnippetImportRejection.saveBlocked.message) }
            let collection = store.importArchive(archive)
            DebugLog.log("snippet collection imported: \(archive.snippets.count) snippet(s)")
            return .imported(collection)
        }
    }

    /// 읽기 전 검사: 저장이 막혔는지(가져와도 앱을 끄면 사라진다), 파일이 상한보다 큰지
    private func rejectionBeforeReading(_ url: URL, store: SnippetStore) -> SnippetImportRejection? {
        guard store.canSave else { return .saveBlocked }
        do {
            guard let size = try fileSize(url), size > SnippetArchiveImport.maxFileBytes else { return nil }
            return .fileTooLarge(bytes: size)
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    /// 가져오기 성공 안내 (설정 창). 스니펫이 있으면 자동 확장이 꺼진 채로 들어왔다는 것도 알린다.
    static func importedMessage(collectionName: String, snippetCount: Int) -> String {
        let summary = "모음 '\(collectionName)' 와 스니펫 \(snippetCount)개를 가져왔습니다."
        guard snippetCount > 0 else { return summary }
        return summary + " 자동 확장은 꺼진 채로 가져왔습니다 (쓸 스니펫마다 '자동 확장 허용'을 켜세요)."
    }

    /// 파일 이름에 쓸 수 없는 글자(/ :)를 바꾸고 비면 "스니펫 모음"
    static func suggestedFileName(for collection: SnippetCollection) -> String {
        let cleaned = collection.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return "\(cleaned.isEmpty ? "스니펫 모음" : cleaned).\(fileExtension)"
    }

    /// 실제 저장·열기 패널 (설정 창에서만 쓴다)
    static var panels: SnippetArchiveTransfer {
        SnippetArchiveTransfer(
            chooseExportURL: { suggestedFileName in
                let panel = NSSavePanel()
                panel.title = "스니펫 모음 내보내기"
                panel.message = "톡톡에서 다시 가져올 수 있는 스니펫 모음 파일로 저장합니다."
                panel.allowedContentTypes = [contentType]
                panel.nameFieldStringValue = suggestedFileName
                panel.canCreateDirectories = true
                panel.isExtensionHidden = false
                return panel.runModal() == .OK ? panel.url : nil
            },
            chooseImportURL: {
                let panel = NSOpenPanel()
                panel.title = "스니펫 모음 가져오기"
                panel.message = "톡톡에서 내보낸 스니펫 모음 파일(.\(fileExtension))을 고르세요."
                panel.allowedContentTypes = [contentType, .json]
                panel.allowsMultipleSelection = false
                panel.canChooseDirectories = false
                return panel.runModal() == .OK ? panel.url : nil
            }
        )
    }
}

/// 모음 파일을 가져오지 않은 이유. `message` 는 설정 창에 그대로 보일 한국어 문장.
enum SnippetImportRejection: Error, Equatable, Sendable {
    /// 스니펫·모음 파일을 읽지 못해 저장이 멈춰 있다 (`SnippetStore.canSave` false)
    case saveBlocked
    case fileTooLarge(bytes: Int)
    case tooManySnippets(Int)
    /// 스니펫 하나의 text 또는 richText 가 상한을 넘는다 (이름은 안내용)
    case snippetTooLarge(title: String)
    /// 파일 크기를 보거나 읽지 못했다 (시스템 오류 문장)
    case unreadable(String)
    /// 톡톡 모음 파일 형식이 아니다
    case invalidArchive(SnippetCollectionArchiveError)

    var message: String {
        switch self {
        case .saveBlocked:
            "스니펫 파일을 읽지 못해 저장이 멈춰 있어 가져올 수 없습니다. 위 경고의 파일을 확인한 뒤 톡톡을 다시 여세요."
        case .fileTooLarge(let bytes):
            "파일이 너무 큽니다 (\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))). "
                + "스니펫 모음 파일은 \(SnippetArchiveImport.maxFileBytes / SnippetArchiveImport.bytesPerMegabyte)MB 까지 가져올 수 있습니다."
        case .tooManySnippets(let count):
            "스니펫이 너무 많습니다 (\(count)개). 모음 하나에 \(SnippetArchiveImport.maxSnippets)개까지 가져올 수 있습니다."
        case .snippetTooLarge(let title):
            "스니펫 '\(title)' 의 내용이 너무 큽니다. 스니펫 하나의 글자와 서식은 각각 "
                + "\(SnippetArchiveImport.maxSnippetBytes / SnippetArchiveImport.bytesPerMegabyte)MB 까지 가져올 수 있습니다."
        case .unreadable(let reason):
            "파일을 읽지 못했습니다: \(reason)"
        case .invalidArchive(let error):
            // SnippetCollectionArchiveError 는 LocalizedError 라 localizedDescription 이 그 한국어 문장이다
            error.localizedDescription
        }
    }

    /// 로그용 (스니펫 이름·내용은 쓰지 않는다)
    var logLabel: String {
        switch self {
        case .saveBlocked: "save blocked"
        case .fileTooLarge(let bytes): "file too large (\(bytes) bytes)"
        case .tooManySnippets(let count): "too many snippets (\(count))"
        case .snippetTooLarge: "snippet too large"
        case .unreadable(let reason): "unreadable (\(reason))"
        case .invalidArchive(let error): "invalid archive (\(error))"
        }
    }
}

/// 모음 파일 읽기·검사 (메인 스레드 밖에서 돈다. AppKit 은 RTF 읽기만 쓴다).
/// - 크기 상한: 파일 `maxFileBytes`, 스니펫 수 `maxSnippets`, 스니펫 하나의 text(UTF-8)·richText(RTF) 각각 `maxSnippetBytes`.
/// - 서식 있는 스니펫은 RTF 의 글자로 `text` 를 다시 만든다. 붙여넣기는 RTF 를, 목록·검색·미리보기는 `text` 를 쓰므로
///   둘이 어긋난 파일이면 사용자가 본 것과 다른 글이 붙여넣어진다. RTF 를 읽지 못하면 서식을 버리고 `text` 만 남긴다.
enum SnippetArchiveImport {
    static let bytesPerMegabyte = 1024 * 1024
    /// 파일 크기 상한 (읽기 전 파일 크기와 읽은 바이트 수를 둘 다 본다)
    static let maxFileBytes = 5 * bytesPerMegabyte
    /// 모음 하나의 스니펫 수 상한
    static let maxSnippets = 1000
    /// 스니펫 하나의 text(UTF-8)·richText(RTF) 각각의 크기 상한
    static let maxSnippetBytes = 1 * bytesPerMegabyte
    /// 안내에 보일 스니펫 이름 길이
    private static let titleLimit = 40

    /// 읽기 → 크기 확인 → 형식 해석 → 상한 검사·서식 맞추기
    static func load(from url: URL, read: (URL) throws -> Data) -> Result<SnippetCollectionArchive, SnippetImportRejection> {
        let data: Data
        do {
            data = try read(url)
        } catch {
            return .failure(.unreadable(error.localizedDescription))
        }
        // 크기를 알 수 없던 파일(또는 그 사이 커진 파일)도 해석 전에 거른다
        guard data.count <= maxFileBytes else { return .failure(.fileTooLarge(bytes: data.count)) }
        do throws(SnippetCollectionArchiveError) {
            return checked(try SnippetCollectionArchive.decode(data))
        } catch {
            return .failure(.invalidArchive(error))
        }
    }

    /// 해석한 모음의 상한 검사와 서식 맞추기. 하나라도 넘으면 모음 전체를 가져오지 않는다.
    static func checked(_ archive: SnippetCollectionArchive) -> Result<SnippetCollectionArchive, SnippetImportRejection> {
        guard archive.snippets.count <= maxSnippets else { return .failure(.tooManySnippets(archive.snippets.count)) }
        var matched: [Snippet] = []
        matched.reserveCapacity(archive.snippets.count)
        for snippet in archive.snippets {
            // RTF 를 읽기 전에 크기부터 (큰 RTF 를 해석하지 않게)
            if let richText = snippet.richText, richText.count > maxSnippetBytes {
                return .failure(.snippetTooLarge(title: title(of: snippet)))
            }
            let reconciled = matchingRichText(snippet)
            guard reconciled.text.utf8.count <= maxSnippetBytes else {
                return .failure(.snippetTooLarge(title: title(of: reconciled)))
            }
            matched.append(reconciled)
        }
        var result = archive
        result.snippets = matched
        return .success(result)
    }

    /// 서식 있는 스니펫의 `text` 를 RTF 의 글자로 맞춘다. RTF 를 읽지 못하면 서식을 버린다. 서식 없는 스니펫은 그대로.
    static func matchingRichText(_ snippet: Snippet) -> Snippet {
        guard let richText = snippet.richText else { return snippet }
        var copy = snippet
        if let text = SnippetRichText.plainText(fromRTF: richText) {
            copy.text = text
        } else {
            copy.richText = nil
        }
        return copy
    }

    private static func title(of snippet: Snippet) -> String {
        let title = snippet.displayTitle
        return title.count > titleLimit ? String(title.prefix(titleLimit - 1)) + "…" : title
    }
}
