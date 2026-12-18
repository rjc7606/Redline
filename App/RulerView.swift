import SwiftUI
import RedlineCore

/// On-page ruler for sheets and notebook pages (display only — WorkspaceModel handles the finger gestures): drag to
/// move, drag the end handles to rotate (snaps every 15°), tap the Lock capsule to lock. Pens draw along its edge
/// when a stroke starts next to it; with Lock on every stroke is parallel or perpendicular to it.
/// The same PageChrome ruler is drawn over PDF pages by MarkupOverlayView.
struct RulerView: View {
    @Environment(\.theme) private var theme
    var editor: WorkspaceModel
    var pageIndex: Int

    var body: some View {
        let r = editor.ruler
        let z = editor.zoom
        let f = editor.frameSize(page: pageIndex)
        let size = CGSize(width: f.width * z, height: f.height * z)
        let center = editor.viewPoint(fromPage: Point(r.x, r.y), page: pageIndex)
        let pageRot = Double(editor.doc.pages[min(pageIndex, editor.pageCount - 1)].rotation)
        let scale = editor.rulerScale(page: pageIndex) * z
        let deg = Int((r.angle > 90 ? 180 - r.angle : r.angle).rounded())
        let palette = ChromePalette(theme.tokens)
        Canvas { ctx, _ in
            ctx.withCGContext { cg in
                let g = PageChrome.RulerGeometry(center: center, angle: (r.angle + pageRot) * .pi / 180, scale: scale, unit: 1,
                                                 lock: r.lock, degrees: deg, flipLabels: r.angle > 90)
                PageChrome.drawRuler(cg, g, palette: palette)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityLabel("Ruler")
    }
}
