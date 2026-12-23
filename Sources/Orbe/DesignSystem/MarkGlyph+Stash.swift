import SwiftUI

/// Stash の 2 つの印（viewBox 16×16）。面の淡い塗りと線を重ねる。
extension MarkGlyphKind {
  static let stashFillOpacity: Double = 0.14

  /// 重なった控えの最前の 1 枚。
  static func stashCardPath(scale k: CGFloat) -> Path {
    Path(
      roundedRect: CGRect(x: 2.2 * k, y: 2.4 * k, width: 11.6 * k, height: 6.8 * k),
      cornerRadius: 2 * k, style: .circular)
  }

  /// 後ろに重なる 2 枚の縁（奥ほど短く薄い）。
  static func stashEdges(scale k: CGFloat) -> [(path: Path, opacity: Double)] {
    [(y: 11.4, from: 3.6, to: 12.4, opacity: 0.72), (y: 13.7, from: 5.2, to: 10.8, opacity: 0.46)]
      .map { edge in
        var path = Path()
        path.move(to: CGPoint(x: edge.from * k, y: edge.y * k))
        path.addLine(to: CGPoint(x: edge.to * k, y: edge.y * k))
        return (path, edge.opacity)
      }
  }

  /// しおりの輪郭。
  static func stashBookmarkPath(scale k: CGFloat) -> Path {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(4, 2.75))
    path.addCurve(to: p(5, 1.75), control1: p(4, 2.2), control2: p(4.45, 1.75))
    path.addLine(to: p(11, 1.75))
    path.addCurve(to: p(12, 2.75), control1: p(11.55, 1.75), control2: p(12, 2.2))
    path.addLine(to: p(12, 13.8))
    path.addLine(to: p(8, 11.1))
    path.addLine(to: p(4, 13.8))
    path.closeSubpath()
    return path
  }

  /// しおりの中の十字。
  static func stashPlusPath(scale k: CGFloat) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: 8 * k, y: 4.8 * k))
    path.addLine(to: CGPoint(x: 8 * k, y: 8.4 * k))
    path.move(to: CGPoint(x: 6.2 * k, y: 6.6 * k))
    path.addLine(to: CGPoint(x: 9.8 * k, y: 6.6 * k))
    return path
  }

  static func stashPath(scale k: CGFloat) -> Path {
    stashEdges(scale: k).reduce(into: stashCardPath(scale: k)) { $0.addPath($1.path) }
  }

  static func stashSavePath(scale k: CGFloat) -> Path {
    var path = stashBookmarkPath(scale: k)
    path.addPath(stashPlusPath(scale: k))
    return path
  }
}

/// Stash（重なった控え）の印。
struct StashGlyph: View {
  let size: CGFloat
  let color: Color

  var body: some View {
    Canvas { context, _ in
      let k = size / 16
      let style = StrokeStyle(
        lineWidth: MarkGlyphKind.stash.lineWidth * k, lineCap: .round, lineJoin: .round)
      let card = MarkGlyphKind.stashCardPath(scale: k)
      context.fill(card, with: .color(color.opacity(MarkGlyphKind.stashFillOpacity)))
      context.stroke(card, with: .color(color), style: style)
      for edge in MarkGlyphKind.stashEdges(scale: k) {
        context.stroke(edge.path, with: .color(color.opacity(edge.opacity)), style: style)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

/// Stash へ保存（しおりに十字）の印。
struct StashSaveGlyph: View {
  let size: CGFloat
  let color: Color

  var body: some View {
    Canvas { context, _ in
      let k = size / 16
      let bookmark = MarkGlyphKind.stashBookmarkPath(scale: k)
      context.fill(bookmark, with: .color(color.opacity(MarkGlyphKind.stashFillOpacity)))
      context.stroke(
        bookmark, with: .color(color),
        style: StrokeStyle(lineWidth: MarkGlyphKind.stashSave.lineWidth * k, lineJoin: .round))
      context.stroke(
        MarkGlyphKind.stashPlusPath(scale: k), with: .color(color),
        style: StrokeStyle(lineWidth: MarkGlyphKind.stash.lineWidth * k, lineCap: .round))
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}
