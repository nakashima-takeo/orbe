import Foundation
import OrbeEditorCore

/// グリフを置く層（本文の切り取りか、行番号の列の切り取りか、面の幅の層か）。
enum FrameBuilderLayer {
  case text, gutter, wide
}

/// 単一面の操作ガター描画・変更行の番号列背景・行の上書き決定（`LeadingMark`・`NumberSelect` ドラッグプレビュー）。
extension FrameBuilder {
  /// 単一面（`!isPaired`）の操作ガターを描く（塗り・右 1px 罫線は `lineBackgrounds`、ボタンは
  /// `gutterBoxes`・`gutterImages`）。
  func drawActionGutter(_ source: Source, lineCount: Int, _ c: Context) {
    guard !c.arrangement.placing.isPaired, c.gutter.action > 0,
      let gutter = c.arrangement.actionGutter, let ink = c.palette.actionGutter
    else { return }
    let g = c.g
    ActionGutterPainter(
      spec: ActionGutterPainter.Spec(
        gutter: gutter, ink: ink, icons: source.material.gutterButtonIcons,
        hoveredButton: source.material.gutterButtonHover),
      layout: ActionGutterPainter.Layout(
        rows: g.rows, lineCount: lineCount, lineHeight: c.config.lineHeight,
        originXPt: 0, widthPt: Double(c.gutter.action),
        drawsLeftBorder: false, drawsRightBorder: true,
        topPx: g.top, scrollYPx: g.scrollY, clipY: g.top..<g.height,
        holes: visibleBandHoles(c), scale: g.scale),
      images: source.zones.images
    ).paint(backgrounds: &lineBackgrounds, boxes: &gutterBoxes, glyphs: &gutterImages)
  }

  /// 変更行の番号列背景（選択上書き `numberBackground`、またはドラッグ外のホバー `numberSelectHover`）を
  /// `lineBackgrounds` 層へ塗る。
  func drawNumberBackground(
    override: OverrideInk?, row: (key: LeadingMarkRow, group: Int?), y: Range<Double>,
    source: Source, _ c: Context
  ) {
    let hovered =
      source.material.numberSelectDrag == nil && row.group != nil
      && source.material.numberSelectHover == row.key
    guard let color = override?.numberBackground ?? (hovered ? c.palette.numberSelectHover : nil),
      y.upperBound > y.lowerBound
    else { return }
    let g = c.g
    let x0 = (Double(c.gutter.numbersStart) * g.scale).rounded()
    let x1 = (g.column - Double(c.gutter.numbersInset) * g.scale).rounded()
    guard x1 > x0 else { return }
    lineBackgrounds.append(
      ShapeInstance(
        rect: SIMD4(
          Float(x0), Float(y.lowerBound), Float(x1 - x0), Float(y.upperBound - y.lowerBound)),
        color: color.packed, radius: 0, kind: 0))
  }

  /// 行の上書き——`LeadingMark` ドラッグ範囲・`NumberSelect` ドラッグ範囲のプレビューを優先し、
  /// 該当しなければ行自身の上書き `override` を返す。
  func lineOverride(
    _ override: Int?, row: LeadingMarkRow, groups: (mark: Int?, number: Int?),
    source: Source, _ c: Context
  ) -> OverrideInk? {
    if let range = source.material.leadingMark?.range, groups.mark != nil,
      let drag = c.arrangement.leadingMark?.dragOverride,
      c.g.rows.contains(row, from: range.first, to: range.last)
    {
      return c.palette.lineOverride(drag)
    }
    if let drag = source.material.numberSelectDrag, let numberGroup = groups.number,
      numberGroup == drag.group,
      c.g.rows.contains(row, from: drag.first, to: drag.last)
    {
      guard drag.selecting else { return nil }
      return c.arrangement.numberSelectDragOverride.flatMap(c.palette.lineOverride)
        ?? OverrideInk(numberBackground: c.palette.numberSelectHover)
    }
    return c.palette.lineOverride(override)
  }

  /// 行の地を、`fromX`（既定は操作ガターの右端）から面の右端（縦スクロールバーの列の下）まで塗る（切り取りは上端の余白の下）。
  /// 斜線の模様は、本文の縦の位置に付ける。
  func drawLineBackground(
    _ fill: LineFill?, fromX: Double? = nil, top: Double, bottom: Double, _ c: Context
  ) {
    guard let fill, bottom > top else { return }
    let startX = fromX ?? (Double(c.gutter.action) * c.g.scale).rounded()
    let width = c.g.width - startX
    guard width > 0 else { return }
    let rect = SIMD4(Float(startX), Float(top), Float(width), Float(bottom - top))
    switch fill {
    case .color(let color):
      lineBackgrounds.append(ShapeInstance(rect: rect, color: color.packed, radius: 0, kind: 0))
    case .hatch(let color, let period, let width):
      lineBackgrounds.append(
        ShapeInstance.hatch(
          rect: rect, contentTop: top - c.g.top + c.g.scrollY, color: color.packed,
          period: period, width: width))
    }
  }

  /// 行の下地・地・重ね塗り・左端の縦バーを積む（下地は左端 0 から、行の地と重ね塗りは操作ガター右端から敷く）。
  func drawLineGround(
    _ style: LineInk?, override: OverrideInk?, top: Double, bottom: Double, _ c: Context
  ) {
    if let underlay = style?.underlay {
      drawLineBackground(.color(underlay), fromX: 0, top: top, bottom: bottom, c)
    }
    drawLineBackground(
      override?.background.map(LineFill.color) ?? style?.background, top: top, bottom: bottom, c)
    if let overlay = override?.overlay {
      drawLineBackground(.color(overlay), top: top, bottom: bottom, c)
    }
    if let bar = style?.leadingBar { drawLeadingBar(bar, top: top, bottom: bottom, c) }
  }

  /// 行の左端に縦のバーを描く（行番号の列の幅は変えない）。
  func drawLeadingBar(_ bar: LeadingBarInk, top: Double, bottom: Double, _ c: Context) {
    let width = (Double(bar.width) * c.g.scale).rounded()
    guard width > 0, bottom > top else { return }
    shapes.append(
      ShapeInstance(
        rect: SIMD4(0, Float(top), Float(width), Float(bottom - top)), color: bar.color.packed,
        radius: 0, kind: 0))
  }

  /// 印を出せる行の頭の線を、頭の列の左端に行の上端から下端まで描く（色は `color`、無ければ頭の印の色。続く行の線は 1 本に
  /// 繋がる）。構成が頭の印を持たなければ描かない。
  func drawMarkLine(_ color: FrameColor?, top: Double, bottom: Double, _ c: Context) {
    guard let mark = c.arrangement.leadingMark, let ink = color ?? c.palette.leadingMark else {
      return
    }
    let x = (Double(c.gutter.action) * c.g.scale).rounded()
    let width = (Double(mark.lineWidth) * c.g.scale).rounded()
    shapes.append(
      ShapeInstance(
        rect: SIMD4(Float(x), Float(top), Float(width), Float(bottom - top)), color: ink.packed,
        radius: 0, kind: 0))
  }
}
