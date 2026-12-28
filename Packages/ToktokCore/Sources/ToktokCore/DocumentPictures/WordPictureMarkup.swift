import Foundation

/// DOCX 본문(`word/document.xml`)의 그림 자리에 표식을 끼운다.
///
/// - 새 방식(`w:drawing` 의 `a:blip`)과 옛 방식(`w:pict`·`w:object` 의 `v:imagedata`)을 모두 본다.
/// - Word 는 같은 그림을 `mc:Choice` 와 `mc:Fallback` 에 두 번 적는다. 그릴 수 있는 그림이 든 첫 갈래만 쓴다.
/// - 도형에 무늬로 깐 그림(`a:tile`)은 그리지 못한 것으로 센다.
/// - 변경 추적으로 지운 그림(`w:del`, `w:moveFrom`), 숨긴 글자(`w:vanish`), 필드 명령 안의 그림은 목록에도 넣지 않는다.
/// - 머리글·바닥글·각주는 다른 부품이라 보지 않는다 (AppKit 도 읽지 않는다).
public enum WordPictureMarkup {
    /// 올바른 XML 이 아니면 nil (그림 없이 원래대로 읽으면 된다)
    public static func extract(from document: Data, marker: PictureMarker = PictureMarker()) -> PictureMarkup? {
        var parser = Parser(marker: marker, scanner: XMLTagScanner([UInt8](document)))
        return parser.run()
    }

    /// 켜고 끄는 값(ST_OnOff). 값을 적지 않은 요소는 켠 것이다.
    static func isOn(_ value: String) -> Bool {
        !["0", "false", "off"].contains(value.lowercased())
    }

    /// 크기와 방향
    private struct Shape {
        var width: Double?
        var height: Double?
        var orientation = PictureOrientation()
    }

    /// `a:blip`·`v:imagedata`·`v:fill` 하나
    private struct Blip {
        /// 아무것도 가리키지 않으면 nil: 그림은 아니지만, 뒤따르는 자르기와 모양이 앞 그림에 붙지 않게 자리를 지킨다
        var source: EmbeddedPicture.Source?
        var crop = PictureCrop.none
        var shape: Shape
        /// 그림 안쪽에서 열린 `mc:AlternateContent` 의 어느 갈래에 있는지
        var branch: Int?

        var isDrawable: Bool { source != nil && source != .unsupported }
    }

    /// 도형 묶음(`wpg:wgp`, `wpg:grpSp`, `lc:lockedCanvas`, `v:group`). 자식의 크기는 묶음 안 좌표라 배율을 곱해야 포인트가 된다.
    private struct Group {
        var depth: Int
        var scaleX: Double
        var scaleY: Double
        var orientation = PictureOrientation()
        /// `grpSpPr` 의 ext (배율의 분자)
        var extent: (width: Double, height: Double)?
    }

    /// 열려 있는 `w:drawing`·`w:pict`·`w:object`
    private struct Drawing {
        var depth: Int
        var insertion: Int?
        var runPrefix: String
        var isSkipped: Bool
        /// 문서에 놓인 크기 (`wp:extent`, 묶음이면 묶음 전체)
        var width: Double?
        var height: Double?
        var isGroup = false
        /// 위 크기는 돌리기 전 것이다. 묶음 전체가 돌아간 수.
        var frameTurns = 0
        var groups: [Group] = []
        /// 그림보다 먼저 적힌 도형의 모양 (VML 도형, 그림으로 채운 `wps:wsp`)
        var shape = Shape()
        var blips: [Blip] = []
    }

    /// 열려 있는 `mc:AlternateContent`. 갈래(Choice·Fallback)는 시작 자리로 가린다.
    private struct Alternate {
        var depth: Int
        /// 열릴 때 바깥 그림에 있던 `Blip` 의 수
        var blipCount: Int
        /// 그릴 수 있는 그림이 든 첫 갈래. 있으면 다른 갈래는 보지 않는다.
        var usedBranch: Int?
        /// 갈래마다 그릴 수 없는 것의 수 (나온 순서)
        var unsupported: [(branch: Int, count: Int)] = []

        /// 쓰는 갈래에서 빠진 수. 쓸 갈래가 없으면 같은 것이 겹쳐 적힌 셈이라 첫 갈래만 센다.
        var missing: Int {
            guard let usedBranch else { return unsupported.first?.count ?? 0 }
            return unsupported.first { $0.branch == usedBranch }?.count ?? 0
        }
    }

    /// 열려 있는 필드(`w:fldChar` begin). 명령 부분이 끝난 것을 확인한 뒤에야 그 안의 그림을 버린다: 닫히지 않은 필드의 뒤는 본문이다.
    private struct Field {
        var pictureCount: Int
        var editCount: Int
        var isInstruction = true
    }

    private struct Parser: XMLPictureParser {
        let marker: PictureMarker
        var scanner: XMLTagScanner
        var path: [XMLElement] = []
        var pictures: [EmbeddedPicture] = []
        var edits = ByteEdits()
        private var drawings: [Drawing] = []
        private var alternates: [Alternate] = []
        /// 숨긴 글자인 `w:r` 들의 깊이
        private var hiddenRuns: [Int] = []
        private var fields: [Field] = []

        init(marker: PictureMarker, scanner: XMLTagScanner) {
            self.marker = marker
            self.scanner = scanner
        }

        // MARK: 요소

        mutating func open(_ tag: XMLTag) {
            switch tag.name {
            case "drawing", "pict", "object":
                drawings.append(Drawing(depth: path.count, insertion: insertionPoint(for: tag), runPrefix: tag.prefix, isSkipped: isSkipped))
            case "AlternateContent":
                alternates.append(Alternate(depth: path.count, blipCount: drawings.last?.blips.count ?? 0))
            case "vanish":
                guard ancestor(0) == "rPr", ancestor(1) == "r" else { return }
                if isOn(scanner.attributes(of: tag)["val"] ?? "1") { hiddenRuns.append(path.count - 2) }
            case "fldChar":
                switch scanner.attributes(of: tag)["fldCharType"] {
                case "begin": fields.append(Field(pictureCount: pictures.count, editCount: edits.count))
                case "separate": endInstruction()
                case "end":
                    endInstruction()
                    _ = fields.popLast()
                default: break
                }
            default:
                if !drawings.isEmpty { openInsideDrawing(tag, drawings.count - 1) }
            }
        }

        private mutating func openInsideDrawing(_ tag: XMLTag, _ index: Int) {
            let attributes = scanner.attributes(of: tag)
            switch tag.name {
            case "extent":
                guard ancestor(0) == "inline" || ancestor(0) == "anchor" else { return }
                drawings[index].width = Self.emu(attributes["cx"])
                drawings[index].height = Self.emu(attributes["cy"])
            case "wpc":
                drawings[index].isGroup = true
            case "wgp", "grpSp", "lockedCanvas":
                drawings[index].isGroup = true
                pushGroup(index, scaleX: 1, scaleY: 1)
            case "xfrm" where ancestor(0) == "spPr":
                drawings[index].shape = Shape(orientation: placed(orientation(attributes), index))
                applyShapeToPicture(index)
            case "xfrm" where ancestor(0) == "grpSpPr" && !drawings[index].groups.isEmpty:
                setGroupOrientation(orientation(attributes), index)
            case "ext" where ancestor(0) == "xfrm" && ancestor(1) == "spPr":
                let scale = scale(index)
                drawings[index].shape.width = Self.emu(attributes["cx"]).map { $0 * scale.x }
                drawings[index].shape.height = Self.emu(attributes["cy"]).map { $0 * scale.y }
                applyShapeToPicture(index)
            case "ext" where ancestor(0) == "xfrm" && ancestor(1) == "grpSpPr" && !drawings[index].groups.isEmpty:
                guard let width = Self.emu(attributes["cx"]), let height = Self.emu(attributes["cy"]) else { return }
                drawings[index].groups[drawings[index].groups.count - 1].extent = (width, height)
            case "chExt" where ancestor(1) == "grpSpPr" && !drawings[index].groups.isEmpty:
                let last = drawings[index].groups.count - 1
                guard let extent = drawings[index].groups[last].extent,
                      let width = Self.emu(attributes["cx"]), let height = Self.emu(attributes["cy"]) else { return }
                drawings[index].groups[last].scaleX = extent.width / width
                drawings[index].groups[last].scaleY = extent.height / height
            case "blip":
                // 그림으로 채운 도형은 모양이 먼저, `pic:pic` 은 그림이 먼저 적힌다
                add(attributes["embed"], link: attributes["link"], shape: path.contains { $0.name == "pic" } ? Shape() : drawings[index].shape)
            case "tile" where ancestor(0) == "blipFill" && ancestor(1) != "pic":
                // 무늬. 그림의 뒤에 깐 것은 그림에 가린다.
                guard let last = drawings[index].blips.indices.last, drawings[index].blips[last].source != nil else { return }
                drawings[index].blips[last].source = path.contains { $0.name == "pic" } ? nil : .unsupported
            case "srcRect" where !drawings[index].blips.isEmpty:
                drawings[index].blips[drawings[index].blips.count - 1].crop = crop(attributes, ["l", "t", "r", "b"], Self.percentage)
            case "chart" where ancestor(0) == "graphicData", "relIds" where ancestor(0) == "graphicData":
                add(.unsupported, shape: Shape())
            case "imagedata":
                add(
                    attributes["id"], link: attributes["href"] ?? attributes["src"], shape: drawings[index].shape,
                    crop: crop(attributes, ["cropleft", "croptop", "cropright", "cropbottom"], Self.vmlFraction)
                )
            case "fill" where attributes["type"] == "frame":
                add(attributes["id"], link: attributes["href"] ?? attributes["src"], shape: drawings[index].shape)
            default:
                if tag.prefix == "v" { openVMLShape(tag.name, attributes, index) }
            }
        }

        /// 문서 안 그림의 관계 ID. 문서 밖을 가리키기만 하면 그릴 수 없다.
        private mutating func add(_ id: String?, link: String?, shape: Shape, crop: PictureCrop = .none) {
            if let id, !id.isEmpty { return add(.references([id]), shape: shape, crop: crop) }
            add((link ?? "").isEmpty ? nil : .unsupported, shape: shape, crop: crop)
        }

        private mutating func add(_ source: EmbeddedPicture.Source?, shape: Shape, crop: PictureCrop = .none) {
            drawings[drawings.count - 1].blips.append(Blip(source: source, crop: crop, shape: shape, branch: alternates.last.flatMap(branch(of:))))
        }

        mutating func close(_ element: XMLElement) {
            if hiddenRuns.last == path.count { hiddenRuns.removeLast() }
            if let alternate = alternates.last, alternate.depth == path.count {
                alternates.removeLast()
                keepOneBranch(of: alternate)
                addUnsupported(alternate.missing)
            }
            guard let drawing = drawings.last else { return }
            if drawing.depth == path.count {
                drawings.removeLast()
                finish(drawing)
            } else if drawing.groups.last?.depth == path.count {
                drawings[drawings.count - 1].groups.removeLast()
            }
        }

        /// 그림(묶음) 하나의 안쪽에서 갈라진 것이면 그릴 수 있는 그림이 든 첫 갈래의 것만 남긴다
        private mutating func keepOneBranch(of alternate: Alternate) {
            guard let index = drawings.indices.last, drawings[index].depth < alternate.depth else { return }
            let inside = drawings[index].blips[alternate.blipCount...]
            let kept = alternate.usedBranch ?? (inside.first(where: \.isDrawable) ?? inside.first { $0.source != nil })?.branch
            let outer = alternates.last.flatMap(branch(of:))
            drawings[index].blips.replaceSubrange(alternate.blipCount..., with: inside.filter { $0.branch == kept }.map { blip in
                var blip = blip
                blip.branch = outer
                return blip
            })
        }

        private mutating func finish(_ drawing: Drawing) {
            guard !drawing.isSkipped else { return }
            addUnsupported(drawing.blips.count { $0.source == .unsupported })
            for blip in drawing.blips where blip.isDrawable {
                guard let source = blip.source else { continue }
                if let insertion = drawing.insertion {
                    let name = drawing.runPrefix.isEmpty ? "t" : "\(drawing.runPrefix):t"
                    edits.insert("<\(name)>\(marker.text(pictures.count))</\(name)>", at: insertion)
                }
                let size = Self.size(of: blip, in: drawing)
                pictures.append(EmbeddedPicture(
                    source: source, width: size.width, height: size.height, crop: blip.crop, quarterTurns: blip.shape.orientation.quarterTurns,
                    flipsHorizontally: blip.shape.orientation.flipsHorizontally, flipsVertically: blip.shape.orientation.flipsVertically
                ))
                for index in alternates.indices where alternates[index].usedBranch == nil {
                    alternates[index].usedBranch = branch(of: alternates[index])
                }
            }
        }

        /// 그릴 수 없는 것을 센다. `mc:AlternateContent` 안이면 닫힐 때까지 미룬다: 다른 갈래에 그림이 있으면 빠진 것이 아니다.
        private mutating func addUnsupported(_ count: Int) {
            guard count > 0 else { return }
            guard let last = alternates.indices.last, let branch = branch(of: alternates[last]) else {
                pictures.append(contentsOf: repeatElement(EmbeddedPicture(source: .unsupported), count: count))
                return
            }
            if let known = alternates[last].unsupported.firstIndex(where: { $0.branch == branch }) {
                alternates[last].unsupported[known].count += count
            } else {
                alternates[last].unsupported.append((branch, count))
            }
        }

        /// 맨 안쪽 필드의 명령 부분이 끝났다: 거기 든 그림은 보이지 않는 것이었다
        private mutating func endInstruction() {
            guard let field = fields.last, field.isInstruction else { return }
            fields[fields.count - 1].isInstruction = false
            pictures.removeSubrange(field.pictureCount...)
            edits.truncate(to: field.editCount)
        }

        /// 그림 하나뿐이면 문서에 놓인 크기(`wp:extent`)를, 묶음이면 그림마다 제 크기를 쓰되 묶음을 넘지 않게 한다
        private static func size(of blip: Blip, in drawing: Drawing) -> (width: Double?, height: Double?) {
            guard drawing.isGroup || drawing.blips.count(where: { $0.source != nil }) > 1 else {
                return (drawing.width ?? blip.shape.width, drawing.height ?? blip.shape.height)
            }
            guard let width = blip.shape.width, let height = blip.shape.height, let maxWidth = drawing.width, let maxHeight = drawing.height,
                  width > 0, height > 0, maxWidth > 0, maxHeight > 0 else { return (blip.shape.width, blip.shape.height) }
            let isSideways = (blip.shape.orientation.quarterTurns - drawing.frameTurns) % 2 != 0
            let scale = min(1, maxWidth / (isSideways ? height : width), maxHeight / (isSideways ? width : height))
            return (width * scale, height * scale)
        }

        // MARK: 자리와 조건

        /// 표식은 그림과 같은 `w:r` 의 바로 아래에 둔다. 그림이 `mc:AlternateContent` 안이면 그 바깥 앞.
        private func insertionPoint(for tag: XMLTag) -> Int? {
            var offset = tag.range.lowerBound
            var index = path.count - 1
            while index >= 0, ["Choice", "Fallback", "AlternateContent"].contains(path[index].name) {
                offset = path[index].start
                index -= 1
            }
            return index >= 0 && path[index].name == "r" ? offset : nil
        }

        private var isSkipped: Bool {
            !hiddenRuns.isEmpty || path.contains { $0.name == "del" || $0.name == "moveFrom" }
                || alternates.contains { $0.usedBranch != nil && $0.usedBranch != branch(of: $0) }
        }

        /// 지금 자리가 든 그 `mc:AlternateContent` 의 갈래
        private func branch(of alternate: Alternate) -> Int? {
            path.count > alternate.depth + 1 ? path[alternate.depth + 1].start : nil
        }

        // MARK: 크기와 모양

        /// `pic:spPr` 의 모양은 앞에 적힌 그림의 것이다
        private mutating func applyShapeToPicture(_ index: Int) {
            guard path.contains(where: { $0.name == "pic" }), !drawings[index].blips.isEmpty else { return }
            drawings[index].blips[drawings[index].blips.count - 1].shape = drawings[index].shape
        }

        private mutating func pushGroup(_ index: Int, scaleX: Double, scaleY: Double) {
            drawings[index].groups.append(Group(depth: path.count, scaleX: scaleX, scaleY: scaleY))
        }

        private mutating func setGroupOrientation(_ orientation: PictureOrientation, _ index: Int) {
            let groups = drawings[index].groups.count
            drawings[index].groups[groups - 1].orientation = orientation
            // 그리기 캔버스(`wpc:wpc`)는 돌지 않고 그 안의 묶음이 돈다
            if groups == 1, !path.contains(where: { $0.name == "wpc" }) { drawings[index].frameTurns = orientation.quarterTurns }
        }

        /// 겹친 묶음의 배율을 모두 곱한 값
        private func scale(_ index: Int) -> (x: Double, y: Double) {
            drawings[index].groups.reduce((1, 1)) { ($0.0 * $1.scaleX, $0.1 * $1.scaleY) }
        }

        private func orientation(_ attributes: [String: String]) -> PictureOrientation {
            PictureOrientation(
                quarterTurns: quarterTurns(degrees: (attributes["rot"].flatMap(Double.init) ?? 0) / 60_000),
                flipsHorizontally: isOn(attributes["flipH"] ?? "0"), flipsVertically: isOn(attributes["flipV"] ?? "0")
            )
        }

        /// 묶음들의 방향까지 더한 방향 (안쪽 묶음부터)
        private func placed(_ orientation: PictureOrientation, _ index: Int) -> PictureOrientation {
            drawings[index].groups.reversed().reduce(orientation) { $1.orientation.applied(to: $0) }
        }

        /// VML 도형의 `style`. 단위 없는 값은 묶음 안 좌표다 (`coordsize` 의 기본값은 1000,1000).
        private mutating func openVMLShape(_ name: String, _ attributes: [String: String], _ index: Int) {
            guard let style = attributes["style"] else { return }
            var values: [String: String] = [:]
            for declaration in style.split(separator: ";") {
                let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                if parts.count == 2 { values[parts[0]] = parts[1] }
            }
            let scale = scale(index)
            func length(_ key: String, _ scale: Double) -> Double? {
                guard let text = values[key] else { return nil }
                return PictureLength.points(text) ?? (drawings[index].groups.isEmpty ? nil : Double(text).map { $0 * scale })
            }
            let flip = values["flip"] ?? ""
            let orientation = PictureOrientation(
                quarterTurns: quarterTurns(degrees: values["rotation"].flatMap(Self.vmlDegrees) ?? 0),
                flipsHorizontally: flip.contains("x"), flipsVertically: flip.contains("y")
            )
            let shape = Shape(width: length("width", scale.x), height: length("height", scale.y), orientation: placed(orientation, index))
            guard name == "group" else {
                drawings[index].shape = shape
                return
            }
            drawings[index].isGroup = true
            if drawings[index].groups.isEmpty { (drawings[index].width, drawings[index].height) = (shape.width, shape.height) }
            let coordinates = (attributes["coordsize"] ?? "").split(separator: ",").compactMap { Double($0) }
            let size = coordinates.count == 2 && coordinates[0] > 0 && coordinates[1] > 0 ? coordinates : [1000, 1000]
            // 배율은 겹쳐 곱해지므로 이 묶음만의 몫을 적는다
            pushGroup(index, scaleX: (shape.width ?? 0) / size[0] / scale.x, scaleY: (shape.height ?? 0) / size[1] / scale.y)
            setGroupOrientation(orientation, index)
        }

        private func crop(_ attributes: [String: String], _ keys: [String], _ parse: (String) -> Double?) -> PictureCrop {
            let values = keys.map { attributes[$0].flatMap(parse) ?? 0 }
            let insets = PictureInsets(left: values[0], top: values[1], right: values[2], bottom: values[3])
            return insets.isZero ? .none : .fraction(insets)
        }

        /// EMU (1pt = 12,700) → 포인트
        private static func emu(_ text: String?) -> Double? {
            text.flatMap(Double.init).flatMap { $0 > 0 ? $0 / 12_700 : nil }
        }

        /// "25000"(1/1000 %) 또는 "25%" → 0.25
        private static func percentage(_ text: String) -> Double? {
            text.hasSuffix("%") ? Double(text.dropLast()).map { $0 / 100 } : Double(text).map { $0 / 100_000 }
        }

        /// "16384f"(1/65536) 또는 "0.25" → 0.25
        private static func vmlFraction(_ text: String) -> Double? {
            text.hasSuffix("f") ? Double(text.dropLast()).map { $0 / 65_536 } : Double(text)
        }

        /// "90" 또는 "5898240f"(1/65536 도) → 90
        private static func vmlDegrees(_ text: String) -> Double? {
            text.hasSuffix("fd") ? Double(text.dropLast(2)).map { $0 / 65_536 } : vmlFraction(text)
        }
    }
}
