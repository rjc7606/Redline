import SwiftUI
import UIKit
import RedlineCore

/// Colours the on-page chrome draws with, resolved from the theme tokens.
struct ChromePalette {
    var accent: UIColor, onAccent: UIColor
    var ink1: UIColor, ink2: UIColor, ink3: UIColor
    var card: UIColor, line2: UIColor, pop: UIColor
    init(_ t: ThemeTokens) {
        accent = UIColor(hex: t.accent); onAccent = UIColor(hex: t.onAccent)
        ink1 = UIColor(hex: t.ink1); ink2 = UIColor(hex: t.ink2); ink3 = UIColor(hex: t.ink3)
        card = UIColor(hex: t.card)
        line2 = UIColor(hex: t.overlayBase, alpha: t.line2Alpha)
        pop = UIColor(hex: t.pop, alpha: t.popAlpha)
    }
}

/// What the app draws over the page, shared by the PDF overlay (Core Graphics) and the sheet canvas (SwiftUI):
/// the design system's SelectionChrome, Handle, CommentBadge and Ruler. The page zooms; the chrome does not.
/// Every size here is in screen points; callers pass `u`, the drawing units one screen point covers.
enum PageChrome {
    // SelectionChrome / Handle
    static let handleSize: CGFloat = 22        // handle-size
    static let handleRing: CGFloat = 2         // handle-ring
    static let handleHit: CGFloat = 22         // tool-hit 44 / 2
    static let outlineInset: CGFloat = 3       // outline 3 pt outside the bounds
    static let resizeOffset: CGFloat = 8       // resize-offset
    static let rotateOffset: CGFloat = 26      // rotate-offset
    static let lockTab = CGSize(width: 22, height: 18)
    // CommentBadge
    static let badgeSize: CGFloat = 20         // badge
    static let badgeOffset: CGFloat = 4        // badge-offset
    static let badgeHit: CGFloat = 22
    static let badgeFillMix: CGFloat = 0.72
    static let badgeStrokeMix: CGFloat = 0.28
    // CalloutLeader
    static let leaderHit: CGFloat = 18         // leader-hit
    // Ruler (page units, page width = 1000)
    static let rulerLength: CGFloat = 820
    static let rulerHeight: CGFloat = 72
    static let rulerHandleInset: CGFloat = 30  // screen points in from each end
    static let lockCapsuleHeight: CGFloat = 28

    enum HandleGlyph { case rotate }

    // MARK: colour

    static func mix(_ c: UIColor, towardWhite t: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        if !c.getRed(&r, green: &g, blue: &b, alpha: &a) { var w: CGFloat = 0; _ = c.getWhite(&w, alpha: &a); r = w; g = w; b = w }
        return UIColor(red: r + (1 - r) * t, green: g + (1 - g) * t, blue: b + (1 - b) * t, alpha: 1)
    }

    static func mix(hex: String, towardWhite t: Double) -> Color {
        let c = HexColor.parse(hex) ?? RGB(0, 0, 0)
        return Color(.sRGB, red: c.r + (1 - c.r) * t, green: c.g + (1 - c.g) * t, blue: c.b + (1 - c.b) * t, opacity: 1)
    }

    // MARK: handles, lock tab, outlines (Core Graphics, y-down context)

    /// Handle: 22 pt handle-fill disc, 2 pt accent ring, shadow-badge; optional 12 pt accent glyph.
    static func drawHandle(_ cg: CGContext, at p: CGPoint, palette: ChromePalette, u: CGFloat = 1, glyph: HandleGlyph? = nil) {
        let s = handleSize * u
        let r = CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: 1 * u), blur: 2 * u, color: UIColor.black.withAlphaComponent(0.3).cgColor)
        cg.setFillColor(UIColor.white.cgColor); cg.fillEllipse(in: r)
        cg.restoreGState()
        cg.setStrokeColor(palette.accent.cgColor); cg.setLineWidth(handleRing * u)
        cg.strokeEllipse(in: r.insetBy(dx: handleRing * u / 2, dy: handleRing * u / 2))
        if glyph == .rotate {
            drawSymbol(cg, "arrow.clockwise", at: p, size: 12 * u, color: palette.accent)
        }
    }

    /// Lock tab on the outline's top-left corner: 22 × 18, radius 3 on the top corners, accent fill, lock glyph in on-accent.
    static func lockTabRect(outlineTopLeft o: CGPoint, u: CGFloat = 1) -> CGRect {
        CGRect(x: o.x, y: o.y - lockTab.height * u, width: lockTab.width * u, height: lockTab.height * u)
    }

    static func drawLockTab(_ cg: CGContext, outlineTopLeft o: CGPoint, palette: ChromePalette, u: CGFloat = 1) {
        let rect = lockTabRect(outlineTopLeft: o, u: u)
        let path = UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: 3 * u, height: 3 * u)).cgPath
        cg.setFillColor(palette.accent.cgColor); cg.addPath(path); cg.fillPath()
        drawSymbol(cg, "lock.fill", at: CGPoint(x: rect.midX, y: rect.midY), size: 12 * u, color: palette.onAccent)
    }

    /// Selection outline: 2 pt accent, 3 pt outside the bounds, square corners.
    static func drawOutline(_ cg: CGContext, _ bounds: CGRect, palette: ChromePalette, u: CGFloat = 1) {
        cg.setStrokeColor(palette.accent.cgColor); cg.setLineWidth(2 * u)
        cg.stroke(bounds.insetBy(dx: -outlineInset * u, dy: -outlineInset * u))
    }

    /// Multi-selection: 1 pt dashed accent around the union of the selected items.
    static func drawUnionOutline(_ cg: CGContext, _ union: CGRect, palette: ChromePalette, u: CGFloat = 1) {
        cg.saveGState()
        cg.setStrokeColor(palette.accent.cgColor); cg.setLineWidth(1 * u)
        cg.setLineDash(phase: 0, lengths: [4 * u, 3 * u])
        cg.stroke(union.insetBy(dx: -outlineInset * u, dy: -outlineInset * u))
        cg.restoreGState()
    }

    private static func drawSymbol(_ cg: CGContext, _ name: String, at c: CGPoint, size: CGFloat, color: UIColor) {
        guard let img = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(weight: .bold))?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        UIGraphicsPushContext(cg)
        img.draw(in: CGRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size))
        UIGraphicsPopContext()
    }

    // MARK: comment badge (SwiftUI canvas, page space)

    /// Where a badge hangs from: the topmost ink point of a freehand mark, the top-centre of anything else.
    static func topmostPoint(of s: Stroke) -> CGPoint {
        if s.tool.kind == .ink || s.tool.kind == .highlight, let m = s.points.min(by: { $0.y < $1.y }) { return CGPoint(x: m.x, y: m.y) }
        let b = StrokeGeometry.bounds(of: s)
        return CGPoint(x: b.x + b.w / 2, y: b.y)
    }

    /// CommentBadge for the sheet renderer: a 20 pt bubble centred at `c`, in the annotation's colour mixed toward
    /// white (fill 72 %, stroke 28 %). `k` = page units per screen point.
    static func drawBadge(at c: CGPoint, colorHex: String, scale k: Double, in ctx: GraphicsContext) {
        let fill = mix(hex: colorHex, towardWhite: Double(badgeFillMix)), stroke = mix(hex: colorHex, towardWhite: Double(badgeStrokeMix))
        let s = Double(badgeSize) / 24 * k
        let t = CGAffineTransform(translationX: c.x - 10 * k, y: c.y - 10 * k)
        let body = Path(Glyphs.cgPath(Glyphs.bubble, scale: s)).applying(t)
        let lines = Path(Glyphs.cgPath(Glyphs.bubbleLines, scale: s)).applying(t)
        ctx.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.3), radius: 2 * k, y: 1 * k))
            layer.fill(body, with: .color(fill))
        }
        let style = StrokeStyle(lineWidth: 2 * s, lineCap: .round, lineJoin: .round)
        ctx.stroke(body, with: .color(stroke), style: style)
        ctx.stroke(lines, with: .color(stroke), style: style)
    }

    // MARK: ruler

    struct RulerGeometry {
        /// Centre of the body in drawing coordinates.
        var center: CGPoint
        /// Rotation in radians of a y-down drawing space (positive turns clockwise).
        var angle: CGFloat
        /// Drawing units per page unit (the body, ticks and numerals scale with the page).
        var scale: CGFloat
        /// Drawing units per screen point (handles, angle and capsule keep screen size).
        var unit: CGFloat
        var lock: Bool
        /// The angle shown, 0…90.
        var degrees: Int
        /// Turn the labels 180° so they read upright when the ruler points left.
        var flipLabels: Bool
    }

    /// Ruler: 820 × 72 page units of pop material with a line2 border, ticks every 10 units on both long edges,
    /// numerals 1–7 except 4, two rotate Handles 30 pt in from the ends, and at the centre the angle and a Lock capsule.
    static func drawRuler(_ cg: CGContext, _ g: RulerGeometry, palette: ChromePalette) {
        let s = g.scale, u = g.unit
        let L = rulerLength * s, H = rulerHeight * s
        cg.saveGState()
        cg.translateBy(x: g.center.x, y: g.center.y)
        cg.rotate(by: g.angle)

        // body: pop material, shadow-popover, 1 px line2 border, radius 6
        let body = CGRect(x: -L / 2, y: -H / 2, width: L, height: H)
        let bodyPath = UIBezierPath(roundedRect: body, cornerRadius: 6 * u).cgPath
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: 8 * u), blur: 20 * u, color: UIColor.black.withAlphaComponent(0.16).cgColor)
        cg.setFillColor(palette.pop.cgColor); cg.addPath(bodyPath); cg.fillPath()
        cg.restoreGState()
        cg.setStrokeColor(palette.line2.cgColor); cg.setLineWidth(1 * u); cg.addPath(bodyPath); cg.strokePath()

        // ticks: every 10 units on both long edges, 6 / 10 / 14 units long, ink2
        cg.setStrokeColor(palette.ink2.cgColor); cg.setLineWidth(1 * u)
        let n = Int(rulerLength / 10)
        for i in 0...n {
            let x = -L / 2 + CGFloat(i) * 10 * s
            let len = CGFloat(i % 10 == 0 ? 14 : (i % 5 == 0 ? 10 : 6)) * s
            cg.move(to: CGPoint(x: x, y: -H / 2)); cg.addLine(to: CGPoint(x: x, y: -H / 2 + len))
            cg.move(to: CGPoint(x: x, y: H / 2)); cg.addLine(to: CGPoint(x: x, y: H / 2 - len))
        }
        cg.strokePath()

        // rotate handles
        drawHandle(cg, at: CGPoint(x: -L / 2 + rulerHandleInset * u, y: 0), palette: palette, u: u, glyph: .rotate)
        drawHandle(cg, at: CGPoint(x: L / 2 - rulerHandleInset * u, y: 0), palette: palette, u: u, glyph: .rotate)

        // labels read upright: numerals, the angle and the Lock capsule turn with the ruler's reading direction
        cg.saveGState()
        if g.flipLabels { cg.rotate(by: .pi) }
        UIGraphicsPushContext(cg)
        let numeralFont = UIFont.systemFont(ofSize: 10 * u, weight: .semibold)
        for i in [1, 2, 3, 5, 6, 7] {
            let str = "\(i)" as NSString
            let size = str.size(withAttributes: [.font: numeralFont])
            let x = -L / 2 + CGFloat(i) * 100 * s
            str.draw(at: CGPoint(x: x - size.width / 2, y: -H / 2 + 19 * s + 4 * u - size.height / 2),
                     withAttributes: [.font: numeralFont, .foregroundColor: palette.ink3])
        }
        // centre: angle 15/700 ink1 (tabular digits) set on the body, 8 pt, then the Lock capsule
        let angleFont = UIFont.monospacedDigitSystemFont(ofSize: 15 * u, weight: .bold)
        let angle = "\(g.degrees)°" as NSString
        let angleSize = angle.size(withAttributes: [.font: angleFont])
        let capFont = UIFont.systemFont(ofSize: 12 * u, weight: .bold)
        let word = (g.lock ? "Locked" : "Lock") as NSString
        let wordSize = word.size(withAttributes: [.font: capFont])
        let glyphSize = 12 * u, capH = lockCapsuleHeight * u
        let capW = 11 * u + glyphSize + 6 * u + wordSize.width + 11 * u
        let total = angleSize.width + 8 * u + capW
        var x = -total / 2
        angle.draw(at: CGPoint(x: x, y: -angleSize.height / 2), withAttributes: [.font: angleFont, .foregroundColor: palette.ink1])
        x += angleSize.width + 8 * u
        let cap = CGRect(x: x, y: -capH / 2, width: capW, height: capH)
        let capPath = UIBezierPath(roundedRect: cap, cornerRadius: capH / 2).cgPath
        cg.setFillColor((g.lock ? palette.accent : palette.card).cgColor); cg.addPath(capPath); cg.fillPath()
        cg.setStrokeColor((g.lock ? palette.accent : palette.line2).cgColor); cg.setLineWidth(1 * u); cg.addPath(capPath); cg.strokePath()
        let fg = g.lock ? palette.onAccent : palette.ink2
        drawSymbol(cg, g.lock ? "lock.fill" : "lock.open", at: CGPoint(x: cap.minX + 11 * u + glyphSize / 2, y: 0), size: glyphSize, color: fg)
        word.draw(at: CGPoint(x: cap.minX + 11 * u + glyphSize + 6 * u, y: -wordSize.height / 2), withAttributes: [.font: capFont, .foregroundColor: fg])
        UIGraphicsPopContext()
        cg.restoreGState()
        cg.restoreGState()
    }
}

/// Handle for SwiftUI pages: the same 22 pt disc with a 2 pt accent ring, inside a 44 pt hit area.
struct HandleView: View {
    @Environment(\.theme) private var theme
    var glyph: PageChrome.HandleGlyph? = nil
    var label: String
    var body: some View {
        Circle().fill(Color.white)
            .overlay(Circle().strokeBorder(theme.accent, lineWidth: PageChrome.handleRing))
            .overlay {
                if glyph == .rotate { Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .bold)).foregroundStyle(theme.accent) }
            }
            .frame(width: PageChrome.handleSize, height: PageChrome.handleSize)
            .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
            .frame(width: Metrics.toolHit, height: Metrics.toolHit)
            .contentShape(Circle())
            .accessibilityLabel(label)
    }
}
