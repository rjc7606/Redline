import UIKit
import PDFKit
import RedlineCore

// MARK: - Keys & helpers

extension PDFAnnotationKey {
    static let inReplyTo = PDFAnnotationKey(rawValue: "/IRT")
    static let replyType = PDFAnnotationKey(rawValue: "/RT")
    static let state = PDFAnnotationKey(rawValue: "/State")
    static let stateModel = PDFAnnotationKey(rawValue: "/StateModel")
    static let intent = PDFAnnotationKey(rawValue: "/IT")
    static let calloutLine = PDFAnnotationKey(rawValue: "/CL")
    static let creationDate = PDFAnnotationKey(rawValue: "/CreationDate")
    static let opacity = PDFAnnotationKey(rawValue: "/CA")
    /// Redline's own copy of the opacity: PDFKit does not reliably hand /CA back, which drew markers solid.
    static let redlineOpacity = PDFAnnotationKey(rawValue: "/RedlineOpacity")
    /// Redline's own copy of the line style ("solid" / "dash" / "dot"): PDFKit rounds dash lengths to whole points,
    /// which turned thin dashes solid and dots into dashes. Lengths are recomputed from the width when drawing.
    static let redlineLineStyle = PDFAnnotationKey(rawValue: "/RedlineLineStyle")
    static let redlineTool = PDFAnnotationKey(rawValue: "/RedlineTool")
    static let redlineGroup = PDFAnnotationKey(rawValue: "/RedlineGroup")
}

extension PDFAnnotation {
    /// Subtype without the leading slash ("Ink", "FreeText"…).
    var subtype: String { (type ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")) }

    /// The Redline tool that created it (stored in a private key) or a best guess from the subtype.
    var redlineTool: Tool {
        if let raw = value(forAnnotationKey: .redlineTool) as? String, let t = Tool(rawValue: raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) { return t }
        switch subtype {
        case "Ink": return .pen
        case "Highlight": return .highlighter
        case "Underline": return .underline
        case "StrikeOut": return .strike
        case "Squiggly": return .squiggly
        case "Square": return .rect
        case "Circle": return .ellipse
        case "Line": return (endLineStyle == .closedArrow || endLineStyle == .openArrow) ? .arrow : .line
        case "FreeText": return .textbox
        case "Text": return .note
        case "Stamp": return .stamps
        case "Widget": return .ftext
        default: return .pen
        }
    }

    var isReply: Bool { value(forAnnotationKey: .inReplyTo) != nil && subtype == "Text" && value(forAnnotationKey: .state) == nil }
    var isStateAnnotation: Bool { value(forAnnotationKey: .state) != nil }
    var isPopup: Bool { subtype == "Popup" }
    var isWidget: Bool { subtype == "Widget" }
    var isLink: Bool { subtype == "Link" }
    /// Grouped child (e.g. a callout's leader line) — RT /Group.
    var isGroupChild: Bool { (value(forAnnotationKey: .replyType) as? String)?.contains("Group") == true }

    /// A comment-bearing, user-visible annotation (what the sidebar lists).
    var isPrimary: Bool { !isReply && !isStateAnnotation && !isPopup && !isLink && !isGroupChild }

    var stableID: String { ObjectIdentifier(self).debugDescription }

    var opacityValue: Double {
        get {
            if let n = value(forAnnotationKey: .redlineOpacity) as? NSNumber { return n.doubleValue }
            if let n = value(forAnnotationKey: .opacity) as? NSNumber { return n.doubleValue }
            if let s = value(forAnnotationKey: .opacity) as? String, let d = Double(s) { return d }
            return 1
        }
        set {
            setValue(NSNumber(value: newValue), forAnnotationKey: .opacity)          // the standard key, for other readers
            setValue(NSNumber(value: newValue), forAnnotationKey: .redlineOpacity)   // the one Redline reads back
        }
    }

    /// Forgets the stored appearance so PDFKit re-renders from the properties (used after an edit).
    func dropAppearance() { removeValue(forAnnotationKey: .appearanceDictionary) }
}

enum PDFColors {
    static func uiColor(_ hex: String, alpha: Double = 1) -> UIColor { UIColor(hex: hex, alpha: alpha) }
    static func hex(_ c: UIColor?) -> String {
        guard let c else { return "#FF3B30" }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if c.getRed(&r, green: &g, blue: &b, alpha: &a) { return HexColor.format(RGB(Double(r), Double(g), Double(b))) }
        var w: CGFloat = 0
        if c.getWhite(&w, alpha: &a) { return HexColor.format(RGB(Double(w), Double(w), Double(w))) }
        return "#FF3B30"
    }
}

// MARK: - Factories (page space, y up)

enum AnnotationFactory {
    /// Line style → PDF border. Dotted = tiny dashes with the gap sized to the width; round caps turn them into dots.
    static func applyLineStyle(_ ls: LineStyle?, width w: CGFloat, to border: PDFBorder) {
        switch ls ?? .solid {
        case .solid: border.style = .solid
        case .dash: border.style = .dashed; border.dashPattern = [NSNumber(value: Double(w) * 3), NSNumber(value: Double(w) * 2)]
        case .dot: border.style = .dashed; border.dashPattern = [NSNumber(value: 0.01), NSNumber(value: Double(w) * 2.2)]
        }
    }
    /// Records the style on the annotation (own key) and on its border (for other readers).
    static func setLineStyle(_ ls: LineStyle?, on a: PDFAnnotation) {
        a.setValue(NSString(string: (ls ?? .solid).rawValue), forAnnotationKey: .redlineLineStyle)
        if let b = a.border { applyLineStyle(ls, width: b.lineWidth, to: b); a.border = b }
    }
    /// The annotation's line style: Redline's key first, then the border (a first dash under half a point = dotted).
    static func lineStyle(of a: PDFAnnotation) -> LineStyle {
        if let raw = a.value(forAnnotationKey: .redlineLineStyle) as? String, let ls = LineStyle(rawValue: raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) { return ls }
        guard let b = a.border, b.style == .dashed else { return .solid }
        if let first = (b.dashPattern as? [NSNumber])?.first?.doubleValue, first < 0.5 { return .dot }
        return .dash
    }
    /// CG dash lengths for drawing, computed from the current width (never read back from the border), or nil when solid.
    static func dashLengths(of a: PDFAnnotation) -> [CGFloat]? {
        let w = max(0.5, a.border?.lineWidth ?? 1)
        switch lineStyle(of: a) {
        case .solid: return nil
        case .dash: return [w * 3, w * 2]
        case .dot: return [0.01, w * 2.2]
        }
    }

    private static func stamp(_ a: PDFAnnotation, tool: Tool, author: String, contents: String = "") {
        a.userName = author
        a.modificationDate = Date()
        a.setValue(NSString(string: "/" + tool.rawValue), forAnnotationKey: .redlineTool)
        if !contents.isEmpty { a.contents = contents }
    }

    /// The endings a line / arrow gets: the preset's choice, else the tool's default.
    static func endings(tool: Tool, style: StylePreset) -> (start: LineEnding, end: LineEnding) {
        switch tool {
        case .arrow: return (style.lineStart ?? .plain, style.lineEnd ?? .open)
        case .dblarrow: return (.open, .open)   // older documents
        default: return (.plain, .plain)        // plain lines have no endings
        }
    }

    /// Bounds enclosing points with a margin for the stroke width.
    static func bounds(for pts: [CGPoint], inset: CGFloat) -> CGRect {
        guard let f = pts.first else { return .zero }
        var r = CGRect(origin: f, size: .zero)
        for p in pts { r = r.union(CGRect(origin: p, size: .zero)) }
        return r.insetBy(dx: -inset, dy: -inset)
    }

    static func ink(paths: [[CGPoint]], tool: Tool, style: StylePreset, author: String) -> PDFAnnotation {
        let w = CGFloat(style.width)
        let all = paths.flatMap { $0 }
        let b = bounds(for: all, inset: w / 2 + 2)
        let a = RedlineInk(bounds: b, forType: .ink, withProperties: nil)
        a.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID)
        a.color = PDFColors.uiColor(style.color)
        let border = PDFBorder()
        border.lineWidth = w
        applyLineStyle(style.lineStyle, width: w, to: border)
        a.border = border
        a.setValue(NSString(string: (style.lineStyle ?? .solid).rawValue), forAnnotationKey: .redlineLineStyle)
        for p in paths { a.add(bezier(for: p, in: b)) }
        if let op = style.opacity, op < 1 { a.opacityValue = op }
        stamp(a, tool: tool, author: author)
        return a
    }

    /// Appends a path to an existing Ink annotation (pen strokes chaining into one comment).
    static func append(path pts: [CGPoint], to a: PDFAnnotation) {
        let w = a.border?.lineWidth ?? 2
        let old = a.bounds
        let newBounds = old.union(bounds(for: pts, inset: w / 2 + 2))
        if newBounds != old {
            // Re-base existing paths on the enlarged bounds.
            let dx = old.minX - newBounds.minX, dy = old.minY - newBounds.minY
            let existing = a.paths ?? []
            for p in existing { a.remove(p) }
            a.bounds = newBounds
            for p in existing { p.apply(CGAffineTransform(translationX: dx, y: dy)); a.add(p) }
        }
        a.add(bezier(for: pts, in: a.bounds))
        a.modificationDate = Date()
        a.dropAppearance()
    }

    static func bezier(for pts: [CGPoint], in b: CGRect) -> UIBezierPath {
        let path = UIBezierPath()
        guard let f = pts.first else { return path }
        path.move(to: CGPoint(x: f.x - b.minX, y: f.y - b.minY))
        if pts.count == 1 { path.addLine(to: CGPoint(x: f.x - b.minX + 0.1, y: f.y - b.minY)) }
        for p in pts.dropFirst() { path.addLine(to: CGPoint(x: p.x - b.minX, y: p.y - b.minY)) }
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }

    /// Points of every path of an Ink annotation in page space.
    static func inkPaths(_ a: PDFAnnotation) -> [[CGPoint]] {
        (a.paths ?? []).map { path in
            var pts: [CGPoint] = []
            path.cgPath.applyWithBlock { el in
                let e = el.pointee
                switch e.type {
                case .moveToPoint, .addLineToPoint: pts.append(e.points[0])
                case .addQuadCurveToPoint: pts.append(e.points[1])
                case .addCurveToPoint: pts.append(e.points[2])
                default: break
                }
            }
            return pts.map { CGPoint(x: $0.x + a.bounds.minX, y: $0.y + a.bounds.minY) }
        }
    }

    /// Replaces an Ink annotation's paths (partial erase / handle edits).
    static func setInkPaths(_ a: PDFAnnotation, _ paths: [[CGPoint]]) {
        let w = a.border?.lineWidth ?? 2
        for p in a.paths ?? [] { a.remove(p) }
        let b = bounds(for: paths.flatMap { $0 }, inset: w / 2 + 2)
        a.bounds = b
        for p in paths { a.add(bezier(for: p, in: b)) }
        a.modificationDate = Date()
        a.dropAppearance()
    }

    static func textMarkup(quads: [CGRect], tool: Tool, style: StylePreset, author: String) -> PDFAnnotation {
        let sub: PDFAnnotationSubtype = tool == .highlighter ? .highlight : (tool == .underline ? .underline : (tool == .strike ? .strikeOut : PDFAnnotationSubtype(rawValue: "/Squiggly")))
        var b = quads[0]
        for q in quads { b = b.union(q) }
        let a = RedlineMarkup(bounds: b, forType: sub, withProperties: nil)
        a.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID)
        a.color = PDFColors.uiColor(style.color)
        var pts: [NSValue] = []
        for q in quads {
            // Quad order per PDF spec: upper-left, upper-right, lower-left, lower-right (relative to bounds origin).
            pts.append(NSValue(cgPoint: CGPoint(x: q.minX - b.minX, y: q.maxY - b.minY)))
            pts.append(NSValue(cgPoint: CGPoint(x: q.maxX - b.minX, y: q.maxY - b.minY)))
            pts.append(NSValue(cgPoint: CGPoint(x: q.minX - b.minX, y: q.minY - b.minY)))
            pts.append(NSValue(cgPoint: CGPoint(x: q.maxX - b.minX, y: q.minY - b.minY)))
        }
        a.quadrilateralPoints = pts
        if tool == .highlighter, let op = style.opacity, op < 1 { a.opacityValue = op }
        stamp(a, tool: tool, author: author)
        return a
    }

    static func shape(rect: CGRect, tool: Tool, style: StylePreset, author: String) -> PDFAnnotation {
        let w = CGFloat(style.width)
        let a = RedlineShape(bounds: rect.insetBy(dx: -w / 2, dy: -w / 2), forType: tool == .ellipse ? .circle : .square, withProperties: nil)
        a.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID)
        a.color = PDFColors.uiColor(style.color)
        let border = PDFBorder()
        border.lineWidth = w
        applyLineStyle(style.lineStyle, width: w, to: border)
        a.border = border
        a.setValue(NSString(string: (style.lineStyle ?? .solid).rawValue), forAnnotationKey: .redlineLineStyle)
        if let fp = style.fillPattern, fp != FillPattern.none { a.interiorColor = PDFColors.uiColor(style.fill ?? style.color, alpha: style.fillOpacity ?? 0.5) }
        if let op = style.opacity, op < 1 { a.opacityValue = op }
        stamp(a, tool: tool, author: author)
        return a
    }

    /// Bucket fill inside a closed outline: a /Polygon grouped under `root` (RT /Group), drawn beneath it.
    static func fillPolygon(points: [CGPoint], colorHex: String, alpha: Double, root: PDFAnnotation, author: String) -> PDFAnnotation {
        let b = bounds(for: points, inset: 1)
        let a = RedlinePolygon(bounds: b, forType: PDFAnnotationSubtype(rawValue: "/Polygon"), withProperties: nil)
        a.polygonVertices = points
        a.color = PDFColors.uiColor(colorHex)
        a.interiorColor = PDFColors.uiColor(colorHex)
        a.opacityValue = alpha
        let border = PDFBorder(); border.lineWidth = 0; a.border = border
        a.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID)
        var gid = root.value(forAnnotationKey: .redlineGroup) as? String
        if gid == nil { gid = IDGen.make(); root.setValue(NSString(string: gid!), forAnnotationKey: .redlineGroup) }
        a.setValue(NSString(string: gid!), forAnnotationKey: .redlineGroup)
        a.setValue(root, forAnnotationKey: .inReplyTo)
        a.setValue(NSString(string: "/Group"), forAnnotationKey: .replyType)
        stamp(a, tool: .fill, author: author)
        return a
    }

    /// Makes `child` a group member of `root` (same /RedlineGroup, IRT with RT /Group): selected, moved and deleted together.
    static func group(_ child: PDFAnnotation, under root: PDFAnnotation) {
        var gid = root.value(forAnnotationKey: .redlineGroup) as? String
        if gid == nil { gid = IDGen.make(); root.setValue(NSString(string: gid!), forAnnotationKey: .redlineGroup) }
        child.setValue(NSString(string: gid!), forAnnotationKey: .redlineGroup)
        child.setValue(root, forAnnotationKey: .inReplyTo)
        child.setValue(NSString(string: "/Group"), forAnnotationKey: .replyType)
    }

    /// Moves an annotation's geometry by an offset (bounds, ink paths, polygon vertices; line points are relative).
    static func translate(_ a: PDFAnnotation, dx: CGFloat, dy: CGFloat) {
        a.bounds = a.bounds.offsetBy(dx: dx, dy: dy)
        if a.subtype == "Ink" { setInkPaths(a, inkPaths(a).map { $0.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }) }
        if a.subtype == "Polygon" { a.polygonVertices = a.polygonVertices.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
    }

    static func redaction(rect: CGRect, author: String) -> PDFAnnotation {
        let a = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
        a.color = .black
        a.interiorColor = .black
        let border = PDFBorder(); border.lineWidth = 0; a.border = border
        stamp(a, tool: .redact, author: author)
        return a
    }

    static func line(from p0: CGPoint, to p1: CGPoint, tool: Tool, style: StylePreset, author: String) -> PDFAnnotation {
        let w = CGFloat(style.width)
        // A standard Line annotation (readers keep it editable as a line); Redline draws it with round caps and
        // joins on screen and writes that look as its appearance stream, like text boxes.
        let b = bounds(for: [p0, p1], inset: max(w * 4, 14))
        let a = RedlineLine(bounds: b, forType: .line, withProperties: nil)
        a.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID)
        a.color = PDFColors.uiColor(style.color)
        let border = PDFBorder()
        border.lineWidth = w
        applyLineStyle(style.lineStyle, width: w, to: border)
        a.border = border
        a.setValue(NSString(string: (style.lineStyle ?? .solid).rawValue), forAnnotationKey: .redlineLineStyle)
        a.startPoint = CGPoint(x: p0.x - b.minX, y: p0.y - b.minY)
        a.endPoint = CGPoint(x: p1.x - b.minX, y: p1.y - b.minY)
        let e = endings(tool: tool, style: style)
        a.startLineStyle = e.start.pdfStyle
        a.endLineStyle = e.end.pdfStyle
        if let op = style.opacity, op < 1 { a.opacityValue = op }
        stamp(a, tool: tool, author: author)
        return a
    }

    /// Text box with Redline's own appearance (drawn on screen by `RedlineFreeText`, saved as an appearance stream).
    static func freeText(rect: CGRect, text: String, tool: Tool, style: StylePreset, author: String, fontSize: CGFloat? = nil) -> PDFAnnotation {
        let a = RedlineFreeText(bounds: rect, forType: .freeText, withProperties: nil)
        let size = fontSize ?? CGFloat(10 + style.width)
        a.font = fontFor(style, size: size)
        a.fontColor = PDFColors.uiColor(style.color)
        let bgAlpha = style.backgroundOpacity ?? 1
        a.color = (style.background != nil && bgAlpha > 0) ? PDFColors.uiColor(style.background!, alpha: bgAlpha) : UIColor.clear
        a.interiorColor = nil
        let border = PDFBorder(); border.lineWidth = CGFloat(style.borderWidth ?? 1); a.border = border
        a.borderColorHex = style.borderColor ?? style.color
        a.cornerRadius = 6
        a.contents = text
        a.alignment = .left
        a.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID)
        stamp(a, tool: tool, author: author)
        return a
    }

    /// Any installed font (family + weight); the appearance stream embeds it.
    static func fontFor(_ style: StylePreset, size: CGFloat) -> UIFont {
        let weight: UIFont.Weight
        switch style.fontWeight { case .regular: weight = .regular; case .medium: weight = .medium; case .bold: weight = .bold; default: weight = .semibold }
        _ = weight
        // A family from Redline's own list; the Weight setting picks the face.
        if let name = style.font, !name.isEmpty { return RedlineFonts.face(name, size: size, weight: style.fontWeight) }
        return RedlineFonts.page(size: size, weight: style.fontWeight)
    }

    /// Stamp-like text (APPROVED, date, initials): bordered bold FreeText so every reader shows it.
    static func stampText(center: CGPoint, text: String, colorHex: String, author: String, tool: Tool, rotation: CGFloat = -2) -> PDFAnnotation {
        // Single-glyph marks (✓ ✗) are bigger; everything else is bold caps with a border, tilted like the preview.
        let font = RedlineFonts.page(size: text.count == 1 ? 30 : 18, weight: .bold)
        let size = (text as NSString).size(withAttributes: [.font: font])
        let inner = CGSize(width: size.width + 24, height: size.height + 12)
        let outer = TextBoxRenderer.outerSize(inner: inner, rotation: rotation)
        let rect = CGRect(x: center.x - outer.width / 2, y: center.y - outer.height / 2, width: outer.width, height: outer.height)
        let a = RedlineFreeText(bounds: rect, forType: .freeText, withProperties: nil)
        a.rotationDegrees = rotation
        a.font = font
        a.fontColor = PDFColors.uiColor(colorHex)
        a.color = UIColor.white.withAlphaComponent(0.85)   // box fill
        a.interiorColor = nil
        let border = PDFBorder(); border.lineWidth = 3; a.border = border
        a.borderColorHex = colorHex
        a.cornerRadius = 5
        a.contents = text
        a.alignment = .center
        a.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID)
        stamp(a, tool: tool, author: author)
        return a
    }

    /// A detached copy of an annotation (not on any page): same look and keys, a fresh Redline id, no replies,
    /// page or appearance references, so it can be added to any page of any document. Group links are rebuilt by
    /// `cloneGroup`.
    static func clone(_ a: PDFAnnotation, keepAppearance: Bool = false) -> PDFAnnotation? {
        var props: [AnyHashable: Any] = [:]
        var dropped: Set<String> = ["/P", "/Popup", "/IRT", "/RT", "/AP", "/AS", "/RedlineID", "/RedlineGroup", "/Parent", "/Kids", "/StructParent", "/NM"]
        if keepAppearance { dropped.remove("/AP"); dropped.remove("/AS") }
        for (k, v) in a.annotationKeyValues {
            let key = (k as? String) ?? (k as? PDFAnnotationKey)?.rawValue ?? ""
            if dropped.contains(key) || dropped.contains("/" + key) { continue }
            props[k] = v
        }
        let sub = PDFAnnotationSubtype(rawValue: "/" + a.subtype)
        let ours = a.redlineID != nil
        let c: PDFAnnotation
        switch a.subtype {
        case "Ink": c = ours ? RedlineInk(bounds: a.bounds, forType: .ink, withProperties: props) : PDFAnnotation(bounds: a.bounds, forType: .ink, withProperties: props)
        case "FreeText": c = ours ? RedlineFreeText(bounds: a.bounds, forType: .freeText, withProperties: props) : PDFAnnotation(bounds: a.bounds, forType: .freeText, withProperties: props)
        case "Text": c = ours ? RedlineNote(bounds: a.bounds, forType: .text, withProperties: props) : PDFAnnotation(bounds: a.bounds, forType: .text, withProperties: props)
        case "Line": c = ours ? RedlineLine(bounds: a.bounds, forType: .line, withProperties: props) : PDFAnnotation(bounds: a.bounds, forType: .line, withProperties: props)
        case "Square", "Circle": c = ours ? RedlineShape(bounds: a.bounds, forType: sub, withProperties: props) : PDFAnnotation(bounds: a.bounds, forType: sub, withProperties: props)
        case "Polygon": c = RedlinePolygon(bounds: a.bounds, forType: sub, withProperties: props)
        case "Highlight", "Underline", "StrikeOut", "Squiggly": c = ours ? RedlineMarkup(bounds: a.bounds, forType: sub, withProperties: props) : PDFAnnotation(bounds: a.bounds, forType: sub, withProperties: props)
        case "Widget": c = RedlineWidget(bounds: a.bounds, forType: .widget, withProperties: props)
        case "Stamp":
            // An image stamp only copies when its pixels are still in the session store (the clone gets its own id).
            guard let img = ImageStore.shared.image(for: a.redlineID) else { return nil }
            let r = RedlineImage(bounds: a.bounds, forType: .stamp, withProperties: props)
            let id = IDGen.make()
            r.setValue(NSString(string: id), forAnnotationKey: .redlineID)
            ImageStore.shared.set(img, for: id)
            r.modificationDate = Date()
            return r
        case "Popup", "Link": return nil
        default: c = PDFAnnotation(bounds: a.bounds, forType: sub, withProperties: props)
        }
        // Geometry PDFKit keeps outside the key dictionary.
        if a.subtype == "Ink" { setInkPaths(c, inkPaths(a)) }
        if a.subtype == "Line" { c.startPoint = a.startPoint; c.endPoint = a.endPoint; c.startLineStyle = a.startLineStyle; c.endLineStyle = a.endLineStyle }
        if let q = a.quadrilateralPoints { c.quadrilateralPoints = q }
        if a.subtype == "Polygon" { c.polygonVertices = a.polygonVertices }
        c.color = a.color
        c.interiorColor = a.interiorColor
        c.fontColor = a.fontColor
        c.font = a.font
        c.contents = a.contents
        c.border = a.border
        c.alignment = a.alignment
        c.shouldDisplay = a.shouldDisplay
        c.modificationDate = Date()
        if a.subtype == "Widget" {
            c.widgetFieldType = a.widgetFieldType; c.widgetControlType = a.widgetControlType
            c.fieldName = (a.fieldName ?? "field") + "_copy"; c.widgetStringValue = a.widgetStringValue; c.choices = a.choices
        }
        if ours || a.subtype == "Polygon" || a.subtype == "Widget" { c.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID) }
        return c
    }

    /// Clones a set of annotations, keeping their groups (callout box + leader, outline + fill, line + label).
    static func cloneGroup(_ annots: [PDFAnnotation], keepAppearance: Bool = false) -> [PDFAnnotation] {
        var map: [ObjectIdentifier: PDFAnnotation] = [:]
        var out: [PDFAnnotation] = []
        for a in annots { if let c = clone(a, keepAppearance: keepAppearance) { map[ObjectIdentifier(a)] = c; out.append(c) } }
        var gids: [String: String] = [:]
        for a in annots {
            guard let c = map[ObjectIdentifier(a)] else { continue }
            if let g = a.value(forAnnotationKey: .redlineGroup) as? String {
                let ng = gids[g] ?? IDGen.make(); gids[g] = ng
                c.setValue(NSString(string: ng), forAnnotationKey: .redlineGroup)
            }
            if let parent = a.value(forAnnotationKey: .inReplyTo) as? PDFAnnotation, let np = map[ObjectIdentifier(parent)] {
                c.setValue(np, forAnnotationKey: .inReplyTo)
                if let rt = a.value(forAnnotationKey: .replyType) as? String { c.setValue(NSString(string: rt), forAnnotationKey: .replyType) }
            }
        }
        return out
    }

    /// Image stamp centred on `p`, `width` points wide (aspect kept).
    static func image(_ img: UIImage, at p: CGPoint, width: CGFloat, author: String) -> PDFAnnotation {
        let aspect = max(0.05, img.size.height / max(1, img.size.width))
        let h = width * aspect
        let a = RedlineImage(bounds: CGRect(x: p.x - width / 2, y: p.y - h / 2, width: width, height: h), forType: .stamp, withProperties: nil)
        let id = IDGen.make()
        a.setValue(NSString(string: id), forAnnotationKey: .redlineID)
        ImageStore.shared.set(img, for: id)
        stamp(a, tool: .image, author: author)
        return a
    }

    /// A saved signature placed as ink, `width` points wide, centred on `p`.
    static func signature(_ sig: SavedSignature, at p: CGPoint, width: CGFloat, style: StylePreset, author: String) -> PDFAnnotation {
        if let data = sig.image, let img = UIImage(data: data) {
            let a = image(img, at: p, width: width, author: author)
            a.setValue(NSString(string: "/" + Tool.signature.rawValue), forAnnotationKey: .redlineTool)
            return a
        }
        let k = width / CGFloat(max(1, sig.width))
        let h = CGFloat(sig.height) * k
        // pad space is y-down; page space is y-up
        let paths: [[CGPoint]] = sig.paths.map { $0.map { CGPoint(x: p.x - width / 2 + CGFloat($0.x) * k, y: p.y + h / 2 - CGFloat($0.y) * k) } }
        var st = style; st.width = max(1, min(4, style.width))
        return ink(paths: paths, tool: .signature, style: st, author: author)
    }

    /// Small measurement label (a text box grouped under the measured line so they move together).
    /// Measurement label centred on `center`, tilted to `angle` (degrees, page space, counter-clockwise), grouped under the measurement.
    static func measureLabel(_ text: String, center: CGPoint, angle: CGFloat = 0, color: String, author: String, root: PDFAnnotation) -> PDFAnnotation {
        var st = StylePreset(color: color, width: 1, background: "#FFFFFF", backgroundOpacity: 0.9, borderColor: color, borderOpacity: 1, borderWidth: 1)
        st.fontWeight = .semibold
        let font = RedlineFonts.page(size: 11, weight: .semibold)
        var size = TextBoxRenderer.fittingSize(text: text, font: font)
        size.width += 4
        // Text reads left to right along the line: keep the tilt within ±90°.
        var deg = angle
        while deg > 90 { deg -= 180 }
        while deg <= -90 { deg += 180 }
        let rotation = -deg   // positive = clockwise on screen
        let outer = TextBoxRenderer.outerSize(inner: size, rotation: rotation)
        let a = freeText(rect: CGRect(x: center.x - outer.width / 2, y: center.y - outer.height / 2, width: outer.width, height: outer.height),
                         text: text, tool: .textbox, style: st, author: author, fontSize: 11)
        a.rotationDegrees = rotation
        a.isManuallySized = true
        a.cornerRadius = 4
        a.alignment = .center
        var gid = root.value(forAnnotationKey: .redlineGroup) as? String
        if gid == nil { gid = IDGen.make(); root.setValue(NSString(string: gid!), forAnnotationKey: .redlineGroup) }
        a.setValue(NSString(string: gid!), forAnnotationKey: .redlineGroup)
        a.setValue(root, forAnnotationKey: .inReplyTo)
        a.setValue(NSString(string: "/Group"), forAnnotationKey: .replyType)
        return a
    }

    static func note(at p: CGPoint, style: StylePreset, author: String) -> PDFAnnotation {
        let a = RedlineNote(bounds: CGRect(x: p.x - 12, y: p.y - 12, width: 24, height: 24), forType: .text, withProperties: nil)
        a.color = PDFColors.uiColor(style.color)
        a.iconType = .comment   // fallback icon for readers that ignore the appearance stream
        a.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID)
        stamp(a, tool: .note, author: author)
        return a
    }

    /// Callout = FreeText box + a grouped Line (tip → elbow → box) that every reader draws.
    static func callout(tip: CGPoint, elbow: CGPoint, attach: CGPoint, box: CGRect, text: String, style: StylePreset, author: String) -> (box: PDFAnnotation, leader: PDFAnnotation) {
        let boxA = freeText(rect: box, text: text, tool: .callout, style: style, author: author)
        let leader = inkLeader(tip: tip, elbow: elbow, attach: attach, style: style, author: author)
        let gid = IDGen.make()
        boxA.setValue(NSString(string: gid), forAnnotationKey: .redlineGroup)
        leader.setValue(NSString(string: gid), forAnnotationKey: .redlineGroup)
        leader.setValue(NSString(string: "/Group"), forAnnotationKey: .replyType)
        return (boxA, leader)
    }

    /// Leader as an Ink polyline with an arrowhead (Ink renders everywhere; the group key ties it to its box).
    static func inkLeader(tip: CGPoint, elbow: CGPoint, attach: CGPoint, style: StylePreset, author: String) -> PDFAnnotation {
        let w = max(1.5, CGFloat(style.width) * 0.35)
        var st = style; st.width = Double(w); st.fillPattern = nil
        let ang = atan2(tip.y - elbow.y, tip.x - elbow.x)
        let size = max(10, w * 4)
        let h1 = CGPoint(x: tip.x - size * cos(ang - 0.45), y: tip.y - size * sin(ang - 0.45))
        let h2 = CGPoint(x: tip.x - size * cos(ang + 0.45), y: tip.y - size * sin(ang + 0.45))
        let a = ink(paths: [[attach, elbow, tip], [h1, tip, h2]], tool: .callout, style: st, author: author)
        a.color = PDFColors.uiColor(style.borderColor ?? style.color)
        return a
    }

    static func widget(rect: CGRect, type: FieldType, name: String, author: String) -> PDFAnnotation {
        let a = RedlineWidget(bounds: rect, forType: .widget, withProperties: nil)
        a.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID)
        switch type {
        case .check: a.widgetFieldType = .button; a.widgetControlType = .checkBoxControl
        case .radio: a.widgetFieldType = .button; a.widgetControlType = .radioButtonControl
        case .toggle: a.widgetFieldType = .button; a.widgetControlType = .checkBoxControl
        case .drop, .list: a.widgetFieldType = .choice; a.choices = ["Option A", "Option B"]
        case .sig: a.widgetFieldType = .signature
        default: a.widgetFieldType = .text
        }
        a.fieldName = name
        // /MK colours for readers that build their own field appearance: the same tint and border Redline draws.
        a.backgroundColor = WidgetRenderer.fill
        a.color = WidgetRenderer.border
        let border = PDFBorder(); border.lineWidth = 1; a.border = border
        stamp(a, tool: ToolCatalog.tool(for: type), author: author)
        return a
    }

    // MARK: replies & review state

    /// Replies and review states are bookkeeping, not marks: a hair-sized rect at the parent's corner plus a blank
    /// appearance stream (written on save), so no reader draws a note icon for them.
    private static func hiddenNote(for parent: PDFAnnotation) -> PDFAnnotation {
        let a = PDFAnnotation(bounds: CGRect(x: parent.bounds.minX, y: parent.bounds.maxY, width: 0.5, height: 0.5), forType: .text, withProperties: nil)
        a.setValue(NSString(string: IDGen.make()), forAnnotationKey: .redlineID)
        a.shouldDisplay = false
        return a
    }

    static func reply(to parent: PDFAnnotation, text: String, author: String) -> PDFAnnotation {
        let a = hiddenNote(for: parent)
        a.contents = text
        a.userName = author
        a.modificationDate = Date()
        a.setValue(parent, forAnnotationKey: .inReplyTo)
        a.setValue(NSString(string: "/R"), forAnnotationKey: .replyType)
        a.shouldDisplay = false
        return a
    }

    static func stateAnnotation(for parent: PDFAnnotation, status: CommentStatus, author: String) -> PDFAnnotation {
        let a = hiddenNote(for: parent)
        a.userName = author
        a.modificationDate = Date()
        a.setValue(parent, forAnnotationKey: .inReplyTo)
        a.setValue(NSString(string: "/R"), forAnnotationKey: .replyType)
        a.setValue(NSString(string: "/Review"), forAnnotationKey: .stateModel)
        a.setValue(NSString(string: "/" + stateName(status)), forAnnotationKey: .state)
        a.contents = status.rawValue
        a.shouldDisplay = false
        return a
    }

    static func stateName(_ s: CommentStatus) -> String {
        switch s { case .open: "None"; case .accepted: "Accepted"; case .rejected: "Rejected"; case .completed: "Completed" }
    }
    static func status(fromState raw: String?) -> CommentStatus? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        switch s { case "Accepted": return .accepted; case "Rejected": return .rejected; case "Completed": return .completed; case "None": return .open; default: return nil }
    }
}

// MARK: - Snapshots for undo

/// Copy of an annotation's editable properties (restored on undo).
struct AnnotationSnapshot {
    var bounds: CGRect
    var color: UIColor
    var interiorColor: UIColor?
    var fontColor: UIColor?
    var font: UIFont?
    var contents: String?
    var lineWidth: CGFloat?
    var dashPattern: [NSNumber]?
    var borderStyle: PDFBorderStyle?
    var opacity: Double
    var paths: [[CGPoint]]?
    var startPoint: CGPoint?
    var endPoint: CGPoint?
    var quads: [NSValue]?
    var iconType: PDFTextAnnotationIconType?
    var vertices: [CGPoint]?
    /// The appearance stream at snapshot time (restored on undo so a foreign annotation keeps its original look).
    var appearance: Any?
    var rotation: CGFloat = 0
    var flipH = false
    var flipV = false
    var flags: Any?

    @MainActor
    init(_ a: PDFAnnotation) {
        bounds = a.bounds; color = a.color; interiorColor = a.interiorColor; fontColor = a.fontColor; font = a.font; contents = a.contents
        lineWidth = a.border?.lineWidth; dashPattern = a.border?.dashPattern as? [NSNumber]; borderStyle = a.border?.style
        opacity = a.opacityValue
        paths = a.subtype == "Ink" ? AnnotationFactory.inkPaths(a) : nil
        startPoint = a.subtype == "Line" ? a.startPoint : nil
        endPoint = a.subtype == "Line" ? a.endPoint : nil
        quads = a.quadrilateralPoints as? [NSValue]
        iconType = a.subtype == "Text" ? a.iconType : nil
        vertices = a.subtype == "Polygon" ? a.polygonVertices : nil
        appearance = a.value(forAnnotationKey: .appearanceDictionary)
        rotation = a.rotationDegrees; flipH = a.flipH; flipV = a.flipV
        flags = a.value(forAnnotationKey: .flags)
    }

    @MainActor
    func restore(to a: PDFAnnotation) {
        a.bounds = bounds
        a.color = color
        a.interiorColor = interiorColor
        a.fontColor = fontColor
        if let font { a.font = font }
        a.contents = contents
        if let lineWidth {
            let b = PDFBorder(); b.lineWidth = lineWidth; b.style = borderStyle ?? .solid
            if let dashPattern { b.dashPattern = dashPattern }
            a.border = b
        }
        a.opacityValue = opacity
        if let paths { AnnotationFactory.setInkPaths(a, paths) }
        if let startPoint { a.startPoint = startPoint }
        if let endPoint { a.endPoint = endPoint }
        if let quads { a.quadrilateralPoints = quads }
        if let iconType { a.iconType = iconType }
        if let vertices { a.polygonVertices = vertices }
        a.rotationDegrees = rotation; a.flipH = flipH; a.flipV = flipV
        if let flags { a.setValue(flags, forAnnotationKey: .flags) } else { a.removeValue(forAnnotationKey: .flags) }
        if let appearance { a.setValue(appearance, forAnnotationKey: .appearanceDictionary) } else { a.dropAppearance() }
    }
}

/// Reversible edit on the PDF.
indirect enum PDFCommand {
    case add(page: PDFPage, annots: [PDFAnnotation])
    case remove(page: PDFPage, annots: [PDFAnnotation])
    case change(annots: [(PDFAnnotation, AnnotationSnapshot)])
    /// Several edits that undo and redo as one step (an eraser drag that cuts some strokes and removes others).
    case group([PDFCommand])
}


extension LineEnding {
    var pdfStyle: PDFLineStyle {
        switch self { case .plain: .none; case .open: .openArrow; case .closed: .closedArrow; case .dot: .circle; case .square: .square }
    }
    init(_ s: PDFLineStyle) {
        switch s {
        case .openArrow: self = .open
        case .closedArrow: self = .closed
        case .circle: self = .dot
        case .square, .diamond: self = .square
        default: self = .plain
        }
    }
}


/// The "has a comment" bubble, drawn beside an annotation at a constant screen size.
enum BadgeDrawer {
    /// Badge centre: 14 screen points above the topmost ink point (bounds top for other kinds), in page space.
    static func center(for a: PDFAnnotation, unit: CGFloat) -> CGPoint {
        var top = CGPoint(x: a.bounds.midX, y: a.bounds.maxY)
        if a.subtype == "Ink", let m = AnnotationFactory.inkPaths(a).flatMap({ $0 }).max(by: { $0.y < $1.y }) { top = m }
        return CGPoint(x: top.x, y: top.y + 14 * unit)
    }

    /// Draws the bubble centred on `c`. `unit` = page units per screen point; `yUp` for page-space contexts.
    static func draw(_ cg: CGContext, at c: CGPoint, color: UIColor, unit u: CGFloat, yUp: Bool) {
        let fill = PageChrome.mix(color, towardWhite: PageChrome.badgeFillMix), stroke = PageChrome.mix(color, towardWhite: PageChrome.badgeStrokeMix)
        let k: CGFloat = 20 / 24 * u
        cg.saveGState()
        if yUp { cg.translateBy(x: c.x - 10 * u, y: c.y + 10 * u); cg.scaleBy(x: 1, y: -1) }
        else { cg.translateBy(x: c.x - 10 * u, y: c.y - 10 * u) }
        let body = Glyphs.cgPath(Glyphs.bubble, scale: k)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: yUp ? -1 * u : 1), blur: 2 * u, color: UIColor.black.withAlphaComponent(0.3).cgColor)
        cg.setFillColor(fill.cgColor); cg.addPath(body); cg.fillPath()
        cg.restoreGState()
        cg.setStrokeColor(stroke.cgColor); cg.setLineWidth(2 * k); cg.setLineCap(.round); cg.setLineJoin(.round)
        cg.addPath(body); cg.strokePath()
        cg.addPath(Glyphs.cgPath(Glyphs.bubbleLines, scale: k)); cg.strokePath()
        cg.restoreGState()
    }
}
