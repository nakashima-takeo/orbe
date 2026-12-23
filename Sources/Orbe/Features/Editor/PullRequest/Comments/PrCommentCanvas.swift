import AppKit
import OrbeEditorCore

/// スレッドの絵の層を積む。描き直しのたびに組む要素（頭・メタの行・欄のブロック・帯。座標は絵の差し込みの左上から）は
/// 本文の層の間ごとに 1 つの層にまとめ、コメントの本文は組んだ本文の層をそのまま置く——箱の重ね順（層の順）は要素を積んだ
/// 順のまま。
@MainActor
struct PrCommentCanvas {
  let state: PrCommentPicture.State
  /// 今の層に積んでいる要素。
  var elements: [ZoneElement] = []
  private var layers: [(origin: CGPoint, layer: ZoneLayer)] = []
  private var links: [String: [Int: URL]] = [:]

  init(state: PrCommentPicture.State) {
    self.state = state
  }

  /// 選べない字の行。
  mutating func label(_ string: String, font: NSFont, color: NSColor, x: CGFloat, baseline: CGFloat)
  {
    guard !string.isEmpty else { return }
    elements.append(
      .text(
        ZoneTextLine(
          origin: CGPoint(x: x, y: baseline), runs: [ZoneTextRun(string, font: font, color: color)])
      ))
  }

  mutating func button(_ control: PrCommentControl, _ frame: CGRect) {
    elements.append(.button(ZoneButton(id: control, frame: frame)))
  }

  /// 押せる姿なら `color`、押せない姿なら薄めた色。
  func enabled(_ color: NSColor, _ enabled: Bool) -> NSColor {
    enabled ? color : EditorStyle.scaledAlpha(color, Theme.Opacity.disabled)
  }

  /// コメント `comment` の組んだ本文の層を、左上 `origin` に置く（それまでに積んだ要素は 1 つの層にして閉じる）。
  mutating func place(_ body: PrCommentBody, comment: String, at origin: CGPoint) {
    close()
    layers.append((origin, body.layer))
    links[comment] = body.links
  }

  /// 積んでいる要素を 1 つの層にして閉じる。
  private mutating func close() {
    guard !elements.isEmpty else { return }
    layers.append((.zero, ZoneLayer(elements: elements)))
    elements = []
  }

  /// 箱（地・枠・影）と、`headLine` なら頭の下縁の線を下に敷き、絵にする。`bottom` は箱の下端。強調している間は、箱の外側に
  /// 輪を足し、枠を内側の強調の枠に、影を強調の影に替える。
  mutating func finish(_ frame: CGRect, bottom: CGFloat, headLine: Bool)
    -> PrCommentPicture.Composed
  {
    close()
    typealias Size = Theme.Layout
    typealias Ink = Theme.Color
    let outer = CGRect(
      x: frame.minX, y: frame.minY, width: frame.width, height: bottom - frame.minY)
    let lit = state.isHighlighted
    var ground: [ZoneElement] = []
    if lit {
      let ring = Size.editorPrThreadHighlightRing
      ground.append(
        .box(
          ZoneBox(
            frame: outer.insetBy(dx: -ring, dy: -ring),
            radius: .init(Size.editorPrThreadRadius + ring),
            stroke: .init(color: Ink.editorPrThreadHighlightRing, width: ring))))
    }
    ground.append(
      .box(
        ZoneBox(
          frame: outer, radius: .init(Size.editorPrThreadRadius), fill: Ink.editorPrThreadGround,
          stroke: lit
            ? .init(color: Ink.accentBright, width: Size.editorPrThreadHighlightStroke)
            : .init(color: Ink.editorPrThreadBorder, width: 1),
          shadow: lit
            ? .init(
              color: Ink.editorPrThreadHighlightShadow, offset: Size.editorPrThreadHighlightShadowY,
              blur: Size.editorPrThreadHighlightShadowBlur)
            : .init(
              color: Ink.editorPrThreadShadow, offset: Size.editorPrThreadShadowY,
              blur: Size.editorPrThreadShadowBlur))))
    if headLine {
      let inner = outer.insetBy(dx: 1, dy: 1)
      ground.append(
        .box(
          ZoneBox(
            frame: CGRect(
              x: inner.minX, y: inner.minY + Theme.Layout.editorPrThreadHead, width: inner.width,
              height: 1),
            fill: EditorStyle.hairline(0.08))))
    }
    return PrCommentPicture.Composed(
      picture: ZonePicture(
        height: outer.maxY + Theme.Layout.editorPrThreadBottom,
        layers: [(.zero, ZoneLayer(elements: ground))] + layers),
      box: outer.minX..<outer.maxX, links: links)
  }
}
