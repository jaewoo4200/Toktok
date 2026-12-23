import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 그림 → 최소 PresentationML 패키지(.pptx). PDF → PPTX(쪽 그림) 변환에 쓴다.
///
/// 규칙
/// - 슬라이드마다 그림 하나를 비율을 지켜 슬라이드에 맞추고 가운데 둔다. 크기는 ImageIO 로 읽은 픽셀 크기
///   (EXIF 방향 5–8 은 가로세로를 바꾼다)로 비율만 쓴다. 형식은 데이터에서 알아낸 것을 쓰고(`kind` 와 달라도),
///   PNG·JPEG 가 아니면 `unreadableImage`.
/// - 슬라이드 크기는 포인트 (EMU = pt × 12,700). PowerPoint 한도 1–56인치(72–4,032pt)에 들도록 비율을 지켜 맞춘다.
///   크기가 잘못되면 16:9 (960 × 540pt).
/// - 발표자 노트가 있는 슬라이드만 notesSlide 를 만들고, 그때만 notesMaster(+ 전용 theme2)를 넣는다. 줄마다 문단.
/// - 부품: presentation.xml(sldMasterIdLst·notesMasterIdLst·sldIdLst·sldSz·notesSz), slideMaster 1 + 빈 slideLayout 1,
///   theme1.xml, slides, media, presProps·viewProps·tableStyles, docProps, [Content_Types].xml.
///   PowerPoint·Keynote·LibreOffice·Quick Look 이 여는 구성이다. 그림은 이미 압축돼 있으므로 ZIP 에 저장(stored)만 한다.
enum PPTXWriter {
    enum ImageKind: Sendable {
        case png, jpeg

        var fileExtension: String { self == .png ? "png" : "jpeg" }
        var contentType: String { self == .png ? "image/png" : "image/jpeg" }
    }

    struct Slide: Sendable {
        var imageData: Data
        var kind: ImageKind
        var notes: String?
    }

    static let emuPerPoint = 12_700
    static let defaultSlideSize = CGSize(width: 960, height: 540)
    /// 노트 쪽 (세로 7.5 × 10인치)
    static let notesSize = (cx: 6_858_000, cy: 9_144_000)

    static func data(slides: [Slide], slideSize: CGSize) throws -> Data {
        let slideEMU = slideSizeEMU(slideSize)
        let now = Date()

        // 그림 검사 먼저 (실패하면 아무것도 만들지 않는다)
        struct Prepared {
            var kind: ImageKind
            var frame: (x: Int, y: Int, cx: Int, cy: Int)
            var notes: String?
        }
        var prepared: [Prepared] = []
        for (index, slide) in slides.enumerated() {
            guard let info = imageInfo(slide.imageData) else { throw ContainerFormatError.unreadableImage(slide: index + 1) }
            let rect = fit(info.size, into: CGSize(width: slideEMU.cx, height: slideEMU.cy))
            let notes = slide.notes.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            prepared.append(Prepared(
                kind: info.kind,
                frame: (Int(rect.minX.rounded()), Int(rect.minY.rounded()), Int(rect.width.rounded()), Int(rect.height.rounded())),
                notes: notes
            ))
        }
        let hasNotes = prepared.contains { $0.notes != nil }

        var zip = ZipWriter()
        zip.addFile("[Content_Types].xml", data: contentTypes(prepared.map { $0.notes != nil }, hasNotes: hasNotes), modified: now)
        zip.addFile("_rels/.rels", data: OOXMLPackage.rootRelationshipsXML(mainPart: "ppt/presentation.xml"), modified: now)
        let noteCount = prepared.filter { $0.notes != nil }.count
        zip.addFile("docProps/app.xml", data: OOXMLPackage.appPropertiesXML(
            extra: "<PresentationFormat>Custom</PresentationFormat><Slides>\(slides.count)</Slides><Notes>\(noteCount)</Notes>"
        ), modified: now)
        zip.addFile("docProps/core.xml", data: OOXMLPackage.corePropertiesXML(date: now), modified: now)

        // 프레젠테이션 관계: rId1 마스터, rId2… 슬라이드, 그다음 속성·테마·(노트 마스터)
        var relationships = [rel("rId1", "slideMaster", "slideMasters/slideMaster1.xml")]
        for index in slides.indices {
            relationships.append(rel("rId\(index + 2)", "slide", "slides/slide\(index + 1).xml"))
        }
        var next = slides.count + 2
        for (type, target) in [("presProps", "presProps.xml"), ("viewProps", "viewProps.xml"),
                               ("theme", "theme/theme1.xml"), ("tableStyles", "tableStyles.xml")] {
            relationships.append(rel("rId\(next)", type, target))
            next += 1
        }
        let notesMasterID = "rId\(next)"
        if hasNotes { relationships.append(rel(notesMasterID, "notesMaster", "notesMasters/notesMaster1.xml")) }

        zip.addFile("ppt/presentation.xml", data: Data(presentationXML(
            slideCount: slides.count, size: slideEMU, notesMasterID: hasNotes ? notesMasterID : nil
        ).utf8), modified: now)
        zip.addFile("ppt/_rels/presentation.xml.rels", data: OOXMLPackage.relationshipsXML(relationships), modified: now)
        zip.addFile("ppt/presProps.xml", data: Data(presPropsXML.utf8), modified: now)
        zip.addFile("ppt/viewProps.xml", data: Data(viewPropsXML.utf8), modified: now)
        zip.addFile("ppt/tableStyles.xml", data: Data(tableStylesXML.utf8), modified: now)
        zip.addFile("ppt/theme/theme1.xml", data: Data(themeXML(name: "Toktok").utf8), modified: now)
        zip.addFile("ppt/slideMasters/slideMaster1.xml", data: Data(slideMasterXML.utf8), modified: now)
        zip.addFile("ppt/slideMasters/_rels/slideMaster1.xml.rels", data: OOXMLPackage.relationshipsXML([
            rel("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"),
            rel("rId2", "theme", "../theme/theme1.xml"),
        ]), modified: now)
        zip.addFile("ppt/slideLayouts/slideLayout1.xml", data: Data(slideLayoutXML.utf8), modified: now)
        zip.addFile("ppt/slideLayouts/_rels/slideLayout1.xml.rels", data: OOXMLPackage.relationshipsXML([
            rel("rId1", "slideMaster", "../slideMasters/slideMaster1.xml"),
        ]), modified: now)
        if hasNotes {
            zip.addFile("ppt/theme/theme2.xml", data: Data(themeXML(name: "Toktok Notes").utf8), modified: now)
            zip.addFile("ppt/notesMasters/notesMaster1.xml", data: Data(notesMasterXML(slide: slideEMU).utf8), modified: now)
            zip.addFile("ppt/notesMasters/_rels/notesMaster1.xml.rels", data: OOXMLPackage.relationshipsXML([
                rel("rId1", "theme", "../theme/theme2.xml"),
            ]), modified: now)
        }

        for (index, slide) in slides.enumerated() {
            let number = index + 1
            let item = prepared[index]
            let media = "image\(number).\(item.kind.fileExtension)"
            zip.addFile("ppt/media/\(media)", data: slide.imageData, compress: false, modified: now)
            zip.addFile("ppt/slides/slide\(number).xml", data: Data(slideXML(number: number, frame: item.frame).utf8), modified: now)
            var slideRelationships = [
                rel("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"),
                rel("rId2", "image", "../media/\(media)"),
            ]
            if let notes = item.notes {
                slideRelationships.append(rel("rId3", "notesSlide", "../notesSlides/notesSlide\(number).xml"))
                zip.addFile("ppt/notesSlides/notesSlide\(number).xml", data: Data(notesSlideXML(notes).utf8), modified: now)
                zip.addFile("ppt/notesSlides/_rels/notesSlide\(number).xml.rels", data: OOXMLPackage.relationshipsXML([
                    rel("rId1", "notesMaster", "../notesMasters/notesMaster1.xml"),
                    rel("rId2", "slide", "../slides/slide\(number).xml"),
                ]), modified: now)
            }
            zip.addFile("ppt/slides/_rels/slide\(number).xml.rels", data: OOXMLPackage.relationshipsXML(slideRelationships), modified: now)
        }
        return try zip.archiveData()
    }

    // MARK: - 계산

    /// 비율을 지켜 상자 안에 맞추고 가운데 둔다. 크기가 잘못되면 상자 전체.
    static func fit(_ image: CGSize, into box: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0, box.width > 0, box.height > 0,
              image.width.isFinite, image.height.isFinite else { return CGRect(origin: .zero, size: box) }
        let scale = min(box.width / image.width, box.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// 포인트 → EMU. 72–4,032pt 안으로 비율을 지켜 맞춘다 (극단적인 비율은 한쪽이 잘린다).
    static func slideSizeEMU(_ size: CGSize) -> (cx: Int, cy: Int) {
        var width = size.width, height = size.height
        if !(width.isFinite && height.isFinite && width > 0 && height > 0) {
            width = defaultSlideSize.width
            height = defaultSlideSize.height
        }
        let longest = max(width, height)
        if longest > 4_032 { width *= 4_032 / longest; height *= 4_032 / longest }
        let shortest = min(width, height)
        if shortest < 72 { width *= 72 / shortest; height *= 72 / shortest }
        width = min(max(width, 72), 4_032)
        height = min(max(height, 72), 4_032)
        return (Int((width * CGFloat(emuPerPoint)).rounded()), Int((height * CGFloat(emuPerPoint)).rounded()))
    }

    /// 픽셀 크기(방향 반영)와 실제 형식
    static func imageInfo(_ data: Data) -> (size: CGSize, kind: ImageKind)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let typeIdentifier = CGImageSourceGetType(source) as String?,
              let type = UTType(typeIdentifier),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let kind: ImageKind
        if type.conforms(to: .png) {
            kind = .png
        } else if type.conforms(to: .jpeg) {
            kind = .jpeg
        } else {
            return nil
        }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let size = orientation >= 5 && orientation <= 8
            ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        return (size, kind)
    }

    // MARK: - 부품

    private static let namespaces = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" "
        + "xmlns:r=\"\(OOXMLPackage.relationshipNamespace)\" "
        + "xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\""

    private static let groupShape = "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>"
        + "<p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/>"
        + "<a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr>"

    private static let colorMap = "<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" "
        + "accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" "
        + "hlink=\"hlink\" folHlink=\"folHlink\"/>"

    private static func rel(_ id: String, _ type: String, _ target: String) -> OOXMLPackage.Relationship {
        OOXMLPackage.Relationship(id: id, type: OOXMLPackage.relationshipNamespace + "/" + type, target: target)
    }

    private static func contentTypes(_ notesFlags: [Bool], hasNotes: Bool) -> Data {
        let presentationML = "application/vnd.openxmlformats-officedocument.presentationml"
        var overrides: [(String, String)] = [
            ("/ppt/presentation.xml", presentationML + ".presentation.main+xml"),
            ("/ppt/slideMasters/slideMaster1.xml", presentationML + ".slideMaster+xml"),
            ("/ppt/slideLayouts/slideLayout1.xml", presentationML + ".slideLayout+xml"),
            ("/ppt/theme/theme1.xml", "application/vnd.openxmlformats-officedocument.theme+xml"),
            ("/ppt/presProps.xml", presentationML + ".presProps+xml"),
            ("/ppt/viewProps.xml", presentationML + ".viewProps+xml"),
            ("/ppt/tableStyles.xml", presentationML + ".tableStyles+xml"),
        ]
        if hasNotes {
            overrides.append(("/ppt/theme/theme2.xml", "application/vnd.openxmlformats-officedocument.theme+xml"))
            overrides.append(("/ppt/notesMasters/notesMaster1.xml", presentationML + ".notesMaster+xml"))
        }
        for (index, hasSlideNotes) in notesFlags.enumerated() {
            overrides.append(("/ppt/slides/slide\(index + 1).xml", presentationML + ".slide+xml"))
            if hasSlideNotes {
                overrides.append(("/ppt/notesSlides/notesSlide\(index + 1).xml", presentationML + ".notesSlide+xml"))
            }
        }
        overrides.append(("/docProps/core.xml", OOXMLPackage.corePropertiesContentType))
        overrides.append(("/docProps/app.xml", OOXMLPackage.extendedPropertiesContentType))
        return OOXMLPackage.contentTypesXML(
            defaults: [
                ("rels", "application/vnd.openxmlformats-package.relationships+xml"),
                ("xml", "application/xml"),
                ("png", "image/png"),
                ("jpeg", "image/jpeg"),
                ("jpg", "image/jpeg"),
            ],
            overrides: overrides
        )
    }

    private static func presentationXML(slideCount: Int, size: (cx: Int, cy: Int), notesMasterID: String?) -> String {
        var xml = ContainerXML.declaration
        xml += "<p:presentation \(namespaces) saveSubsetFonts=\"1\">"
        xml += "<p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst>"
        if let notesMasterID {
            xml += "<p:notesMasterIdLst><p:notesMasterId r:id=\"\(notesMasterID)\"/></p:notesMasterIdLst>"
        }
        if slideCount > 0 {
            xml += "<p:sldIdLst>"
            for index in 0..<slideCount {
                xml += "<p:sldId id=\"\(256 + index)\" r:id=\"rId\(index + 2)\"/>"
            }
            xml += "</p:sldIdLst>"
        }
        xml += "<p:sldSz cx=\"\(size.cx)\" cy=\"\(size.cy)\"/>"
        xml += "<p:notesSz cx=\"\(notesSize.cx)\" cy=\"\(notesSize.cy)\"/>"
        xml += "<p:defaultTextStyle><a:lvl1pPr marL=\"0\" algn=\"l\" defTabSz=\"914400\">"
        xml += "<a:defRPr sz=\"1800\" kern=\"1200\"><a:solidFill><a:schemeClr val=\"tx1\"/></a:solidFill>"
        xml += "<a:latin typeface=\"+mn-lt\"/><a:ea typeface=\"+mn-ea\"/><a:cs typeface=\"+mn-cs\"/></a:defRPr>"
        xml += "</a:lvl1pPr></p:defaultTextStyle>"
        xml += "</p:presentation>"
        return xml
    }

    private static let presPropsXML = ContainerXML.declaration + "<p:presentationPr \(namespaces)/>"

    private static let viewPropsXML = ContainerXML.declaration + "<p:viewPr \(namespaces)>"
        + "<p:normalViewPr><p:restoredLeft sz=\"15620\"/><p:restoredTop sz=\"94660\"/></p:normalViewPr>"
        + "<p:gridSpacing cx=\"76200\" cy=\"76200\"/></p:viewPr>"

    private static let tableStylesXML = ContainerXML.declaration
        + "<a:tblStyleLst xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" "
        + "def=\"{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}\"/>"

    private static func themeXML(name: String) -> String {
        func color(_ slot: String, _ hex: String) -> String { "<a:\(slot)><a:srgbClr val=\"\(hex)\"/></a:\(slot)>" }
        let solid = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>"
        let line = "<a:ln w=\"9525\" cap=\"flat\" cmpd=\"sng\" algn=\"ctr\">\(solid)<a:prstDash val=\"solid\"/></a:ln>"
        let effect = "<a:effectStyle><a:effectLst/></a:effectStyle>"
        let font = "<a:latin typeface=\"Calibri\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/>"
        var xml = ContainerXML.declaration
        xml += "<a:theme xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" name=\"\(name)\"><a:themeElements>"
        xml += "<a:clrScheme name=\"Toktok\">"
        xml += color("dk1", "000000") + color("lt1", "FFFFFF") + color("dk2", "1F2937") + color("lt2", "F3F4F6")
        xml += color("accent1", "2563EB") + color("accent2", "F97316") + color("accent3", "10B981")
        xml += color("accent4", "EAB308") + color("accent5", "8B5CF6") + color("accent6", "EF4444")
        xml += color("hlink", "2563EB") + color("folHlink", "7C3AED")
        xml += "</a:clrScheme>"
        xml += "<a:fontScheme name=\"Toktok\"><a:majorFont>\(font)</a:majorFont><a:minorFont>\(font)</a:minorFont></a:fontScheme>"
        xml += "<a:fmtScheme name=\"Toktok\">"
        xml += "<a:fillStyleLst>\(solid)\(solid)\(solid)</a:fillStyleLst>"
        xml += "<a:lnStyleLst>\(line)\(line)\(line)</a:lnStyleLst>"
        xml += "<a:effectStyleLst>\(effect)\(effect)\(effect)</a:effectStyleLst>"
        xml += "<a:bgFillStyleLst>\(solid)\(solid)\(solid)</a:bgFillStyleLst>"
        xml += "</a:fmtScheme></a:themeElements><a:objectDefaults/><a:extraClrSchemeLst/></a:theme>"
        return xml
    }

    private static let textLevel = "<a:lvl1pPr marL=\"0\" algn=\"l\" defTabSz=\"914400\">"

    private static let slideMasterXML: String = {
        var xml = ContainerXML.declaration
        xml += "<p:sldMaster \(namespaces)>"
        xml += "<p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"FFFFFF\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>"
        xml += "<p:spTree>\(groupShape)</p:spTree></p:cSld>"
        xml += colorMap
        xml += "<p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst>"
        xml += "<p:txStyles>"
        xml += "<p:titleStyle>\(textLevel)<a:defRPr sz=\"4400\" kern=\"1200\"><a:solidFill><a:schemeClr val=\"tx1\"/></a:solidFill>"
        xml += "<a:latin typeface=\"+mj-lt\"/><a:ea typeface=\"+mj-ea\"/><a:cs typeface=\"+mj-cs\"/></a:defRPr></a:lvl1pPr></p:titleStyle>"
        xml += "<p:bodyStyle>\(textLevel)<a:defRPr sz=\"2800\" kern=\"1200\"><a:solidFill><a:schemeClr val=\"tx1\"/></a:solidFill>"
        xml += "<a:latin typeface=\"+mn-lt\"/><a:ea typeface=\"+mn-ea\"/><a:cs typeface=\"+mn-cs\"/></a:defRPr></a:lvl1pPr></p:bodyStyle>"
        xml += "<p:otherStyle>\(textLevel)<a:defRPr sz=\"1800\" kern=\"1200\"><a:solidFill><a:schemeClr val=\"tx1\"/></a:solidFill>"
        xml += "<a:latin typeface=\"+mn-lt\"/><a:ea typeface=\"+mn-ea\"/><a:cs typeface=\"+mn-cs\"/></a:defRPr></a:lvl1pPr></p:otherStyle>"
        xml += "</p:txStyles></p:sldMaster>"
        return xml
    }()

    private static let slideLayoutXML = ContainerXML.declaration
        + "<p:sldLayout \(namespaces) type=\"blank\" preserve=\"1\">"
        + "<p:cSld name=\"Blank\"><p:spTree>\(groupShape)</p:spTree></p:cSld>"
        + "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"

    private static func slideXML(number: Int, frame: (x: Int, y: Int, cx: Int, cy: Int)) -> String {
        var xml = ContainerXML.declaration
        xml += "<p:sld \(namespaces)><p:cSld><p:spTree>\(groupShape)"
        xml += "<p:pic><p:nvPicPr><p:cNvPr id=\"2\" name=\"Picture \(number)\"/>"
        xml += "<p:cNvPicPr><a:picLocks noChangeAspect=\"1\"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>"
        xml += "<p:blipFill><a:blip r:embed=\"rId2\"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>"
        xml += "<p:spPr><a:xfrm><a:off x=\"\(frame.x)\" y=\"\(frame.y)\"/><a:ext cx=\"\(frame.cx)\" cy=\"\(frame.cy)\"/></a:xfrm>"
        xml += "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr></p:pic>"
        xml += "</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>"
        return xml
    }

    /// 노트 마스터: 위에 슬라이드 그림 자리(슬라이드 비율), 아래에 노트 본문 자리
    private static func notesMasterXML(slide: (cx: Int, cy: Int)) -> String {
        let image = fit(
            CGSize(width: slide.cx, height: slide.cy),
            into: CGSize(width: 5_486_400, height: 3_429_000)
        )
        let imageX = 685_800 + Int(image.minX.rounded())
        let imageY = 685_800 + Int(image.minY.rounded())
        var xml = ContainerXML.declaration
        xml += "<p:notesMaster \(namespaces)>"
        xml += "<p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"FFFFFF\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>"
        xml += "<p:spTree>\(groupShape)"
        xml += "<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Slide Image Placeholder 1\"/>"
        xml += "<p:cNvSpPr><a:spLocks noGrp=\"1\" noRot=\"1\" noChangeAspect=\"1\"/></p:cNvSpPr>"
        xml += "<p:nvPr><p:ph type=\"sldImg\" idx=\"2\"/></p:nvPr></p:nvSpPr>"
        xml += "<p:spPr><a:xfrm><a:off x=\"\(imageX)\" y=\"\(imageY)\"/>"
        xml += "<a:ext cx=\"\(Int(image.width.rounded()))\" cy=\"\(Int(image.height.rounded()))\"/></a:xfrm>"
        xml += "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom><a:noFill/>"
        xml += "<a:ln w=\"12700\"><a:solidFill><a:srgbClr val=\"000000\"/></a:solidFill></a:ln></p:spPr></p:sp>"
        xml += "<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"Notes Placeholder 2\"/>"
        xml += "<p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr><p:nvPr><p:ph type=\"body\" sz=\"quarter\" idx=\"3\"/></p:nvPr></p:nvSpPr>"
        xml += "<p:spPr><a:xfrm><a:off x=\"685800\" y=\"4400550\"/><a:ext cx=\"5486400\" cy=\"3600450\"/></a:xfrm>"
        xml += "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>"
        xml += "<p:txBody><a:bodyPr vert=\"horz\" lIns=\"91440\" tIns=\"45720\" rIns=\"91440\" bIns=\"45720\" rtlCol=\"0\"/>"
        xml += "<a:lstStyle/><a:p><a:endParaRPr/></a:p></p:txBody></p:sp>"
        xml += "</p:spTree></p:cSld>"
        xml += colorMap
        xml += "<p:notesStyle>\(textLevel)<a:defRPr sz=\"1200\" kern=\"1200\"><a:solidFill><a:schemeClr val=\"tx1\"/></a:solidFill>"
        xml += "<a:latin typeface=\"+mn-lt\"/><a:ea typeface=\"+mn-ea\"/><a:cs typeface=\"+mn-cs\"/></a:defRPr></a:lvl1pPr></p:notesStyle>"
        xml += "</p:notesMaster>"
        return xml
    }

    private static func notesSlideXML(_ notes: String) -> String {
        let lines = notes.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        let paragraphs = lines.map { line -> String in
            line.isEmpty ? "<a:p><a:endParaRPr/></a:p>" : "<a:p><a:r><a:t>\(ContainerXML.escapeText(line))</a:t></a:r></a:p>"
        }.joined()
        var xml = ContainerXML.declaration
        xml += "<p:notes \(namespaces)><p:cSld><p:spTree>\(groupShape)"
        xml += "<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Slide Image Placeholder 1\"/>"
        xml += "<p:cNvSpPr><a:spLocks noGrp=\"1\" noRot=\"1\" noChangeAspect=\"1\"/></p:cNvSpPr>"
        xml += "<p:nvPr><p:ph type=\"sldImg\"/></p:nvPr></p:nvSpPr><p:spPr/></p:sp>"
        xml += "<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"Notes Placeholder 2\"/>"
        xml += "<p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr><p:nvPr><p:ph type=\"body\" idx=\"1\"/></p:nvPr></p:nvSpPr>"
        xml += "<p:spPr/><p:txBody><a:bodyPr/><a:lstStyle/>\(paragraphs)</p:txBody></p:sp>"
        xml += "</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:notes>"
        return xml
    }
}
