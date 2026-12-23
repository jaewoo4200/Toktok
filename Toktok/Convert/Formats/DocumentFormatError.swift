import Foundation

/// 내장 문서 도우미(DocumentPDFRenderer, PDFTextExtractor, TextClipping)의 실패 이유.
/// 사용자에게 그대로 보여 줄 수 있게 한국어 문장으로 적는다. 파일 이름이 있으면 함께 보여 준다.
enum DocumentFormatError: LocalizedError, Equatable {
    /// 파일이 없거나 읽을 수 없다 (권한, 손상)
    case unreadable(String)
    /// 확장자로 문서 종류를 정할 수 없다
    case unsupportedType(String)
    /// 문서로 읽었지만 내용을 해석하지 못했다 (손상된 RTF/DOCX, 잘못된 HTML 등)
    case cannotParse(String)
    /// 글자 인코딩을 알아내지 못한 텍스트 파일
    case unknownEncoding(String)
    /// 암호가 걸린 PDF
    case lockedPDF(String)
    /// 글자 정보가 없는 PDF (스캔한 이미지만 있는 문서 등)
    case noTextInPDF(String)
    /// PDF 를 만들거나 쓰지 못했다
    case cannotCreatePDF(String)
    /// 텍스트 클리핑에 읽을 수 있는 내용이 없다
    case emptyClipping(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "파일을 읽을 수 없습니다: \(name)"
        case .unsupportedType(let name): return "지원하지 않는 문서 형식입니다: \(name)"
        case .cannotParse(let name): return "문서 내용을 해석하지 못했습니다: \(name)"
        case .unknownEncoding(let name): return "글자 인코딩을 알 수 없는 텍스트 파일입니다: \(name)"
        case .lockedPDF(let name): return "암호가 걸린 PDF 입니다: \(name)"
        case .noTextInPDF(let name): return "글자를 뽑을 수 없는 PDF 입니다 (스캔한 문서일 수 있습니다): \(name)"
        case .cannotCreatePDF(let name): return "PDF 를 만들 수 없습니다: \(name)"
        case .emptyClipping(let name): return "텍스트 클리핑에 읽을 수 있는 내용이 없습니다: \(name)"
        }
    }
}
