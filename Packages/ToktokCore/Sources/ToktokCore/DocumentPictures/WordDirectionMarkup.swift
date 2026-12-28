import Foundation

/// DOCX 본문(`word/document.xml`)에서 꺼 둔 `w:bidi`(오른쪽에서 왼쪽으로 쓰는 문단)를 없앤다.
///
/// LibreOffice 는 왼쪽에서 오른쪽으로 쓰는 문단에도 `<w:bidi w:val="0"/>` 를 적는데, AppKit 과 textutil 은 값을 보지 않고
/// 요소가 있기만 하면 오른쪽에서 왼쪽 문단으로 읽는다 (글이 오른쪽에 붙는다).
///
/// - 문단 속성 안에 든 구역 속성(`w:sectPr`)의 것도 그 문단의 것으로 읽으므로 자리를 가리지 않고 없앤다.
/// - `w:rtl`, `w:bidiVisual`, `w:rtlGutter` 와 스타일·번호 매기기 부품에 적힌 방향은 읽지 않으므로 그대로 둔다.
public enum WordDirectionMarkup {
    /// 없앨 것이 없거나 끝이 잘린 XML 이면 nil (원래대로 읽으면 된다). UTF-8 만 다룬다 (`XMLTagScanner`).
    public static func removingDisabledBidi(from document: Data) -> Data? {
        guard document.range(of: Data("bidi".utf8)) != nil else { return nil }
        var scanner = XMLTagScanner([UInt8](document))
        var edits = ByteEdits()
        /// 바로 앞 태그가 닫는 태그를 따로 적은 것(`<w:bidi w:val="0"></w:bidi>`)이면 그 시작.
        /// 사이에 다른 요소가 있으면 (잘못된 문서) 내용을 잃지 않게 그대로 둔다.
        var openStart: Int?
        while let tag = scanner.next() {
            let start = openStart
            openStart = nil
            guard tag.name == "bidi" else { continue }
            if tag.kind == .close {
                if let start { edits.replace(start..<tag.range.upperBound, with: "") }
            } else if !WordPictureMarkup.isOn(scanner.attributes(of: tag)["val"] ?? "1") {
                if tag.kind == .empty { edits.replace(tag.range, with: "") } else { openStart = tag.range.lowerBound }
            }
        }
        guard edits.count > 0, !scanner.isBroken else { return nil }
        return edits.applied(to: scanner.bytes)
    }
}
