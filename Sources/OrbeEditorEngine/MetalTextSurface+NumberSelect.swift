import AppKit
import OrbeEditorCore
import simd

/// 変更行の番号列ドラッグプレビューの材料（並びの順の最初と最後・組・選択か解除か）。
struct NumberSelectDragMaterial: Equatable, Sendable {
  var first: LeadingMarkRow
  var last: LeadingMarkRow
  var group: Int
  var selecting: Bool
}

/// 変更行の番号列ドラッグの状態。
struct NumberSelectDrag {
  var anchor: NumberSelectSpot
  var end: NumberSelectSpot
  var selecting: Bool
  var moved: Bool
  var version: Int?

  /// 並びの順で最初と最後の行。
  func ordered(in rows: RowLayout) -> (first: NumberSelectSpot, last: NumberSelectSpot) {
    rows.precedes(end.row, anchor.row) ? (end, anchor) : (anchor, end)
  }
}

/// 変更行の行番号選択（→ `SurfaceNumberSelectTarget`）——当たり・ホバー・クリック・⇧ 拡張・ドラッグプレビューと確定。
extension MetalTextSurface {
  /// 点（面の座標）が、行番号選択できる変更行の番号列の上なら、その行を返す。
  func numberSelectTarget(at point: CGPoint) -> NumberSelectSpot? {
    guard rows.hasNumberSelect, let text = currentContent?.text,
      overviewArea(at: point) == nil, point.y >= topInset
    else { return nil }
    let gutter = surfaceLayout.gutter
    guard point.x >= gutter.numbersStart, point.x < gutter.width - gutter.numbersInset else {
      return nil
    }
    let y = Double(point.y - topInset) + scrollPosition.y
    return rows.numberSelectSpot(atY: y, lineCount: text.lineCount)
  }

  /// 点（面の座標）の高さにある行と、その行番号選択の組（→ `RowLayout.pressedRow`）。
  func pressedRow(at point: CGPoint) -> (row: NumberSelectRow, group: Int?)? {
    guard let text = currentContent?.text, point.y >= topInset else { return nil }
    return rows.pressedRow(
      atY: Double(point.y - topInset) + scrollPosition.y, lineCount: text.lineCount)
  }

  /// 点（面の座標）の高さにある行が、行番号で選んだ行か。
  func isNumberRowSelected(at point: CGPoint) -> Bool {
    guard let pressed = pressedRow(at: point), let group = pressed.group else { return false }
    return numberSelectTarget?.surface(self, isNumberRowSelected: pressed.row, group: group)
      ?? false
  }

  /// ポインタ（面の座標。面の外なら nil）の下へ番号列ホバーを移す。ドラッグ中はポインタの下までプレビュー範囲を伸ばす。
  func hoverNumberSelect(at point: CGPoint?) {
    if numberSelectHeld {
      if numberSelectDrag != nil, let point { extendNumberSelectDrag(to: point) }
      return
    }
    let next = point.flatMap { numberSelectTarget(at: $0) }
    guard next != numberSelectHover else { return }
    numberSelectHover = next
    publishNumberSelect()
  }

  /// 変更行の番号列 `spot` を押した。⇧ なら直ちに拡張を知らせ、そうでなければ現在の選択状態の反転でドラッグを始める。
  func pressNumberSelect(_ spot: NumberSelectSpot, extending: Bool) -> Bool {
    if extending {
      transact {
        numberSelectTarget?.surface(
          self, didSelectNumbers: .extend(to: spot.target, group: spot.group))
      }
      return false
    }
    let selected =
      numberSelectTarget?.surface(self, isNumberRowSelected: spot.target, group: spot.group)
      ?? false
    beginNumberSelectDrag(spot, selecting: !selected)
    return true
  }

  /// 番号列ドラッグを始める（ホバーを消し、押した 1 行をプレビューへ載せる）。
  func beginNumberSelectDrag(_ spot: NumberSelectSpot, selecting: Bool) {
    numberSelectHeld = true
    numberSelectHover = nil
    numberSelectDrag = NumberSelectDrag(
      anchor: spot, end: spot, selecting: selecting, moved: false, version: currentContent?.version)
    publishNumberSelect()
  }

  /// ドラッグ範囲を点（面の座標。上下端に収める）の下の同一組の行まで伸ばす。
  func extendNumberSelectDrag(to point: CGPoint, position: SIMD2<Double>? = nil) {
    guard var drag = numberSelectDrag, let text = currentContent?.text else { return }
    guard drag.version == currentContent?.version else { return cancelNumberSelectDrag() }
    let clamped = min(max(point.y, topInset), max(topInset, size.height - 0.5))
    let y = Double(clamped - topInset) + (position ?? scrollPosition).y
    let row = rows.reach(from: drag.anchor, towardY: y, lineCount: text.lineCount)
    guard row != drag.end.row, let end = rows.numberSelectSpot(of: row, lineCount: text.lineCount)
    else { return }
    drag.end = end
    drag.moved = true
    numberSelectDrag = drag
    publishNumberSelect()
  }

  /// 離した。プレビューを下ろし、動かしていなければ `.toggle`、動かしていれば `.drag` を 1 回だけ受け手へ知らせる。
  func finishNumberSelectDrag() {
    numberSelectHeld = false
    guard let drag = numberSelectDrag else { return }
    transact {
      numberSelectDrag = nil
      publishNumberSelect()
      guard drag.version == currentContent?.version else { return }
      if drag.moved {
        let (first, last) = drag.ordered(in: rows)
        numberSelectTarget?.surface(
          self,
          didSelectNumbers: .drag(
            from: first.target, to: last.target, group: drag.anchor.group,
            selecting: drag.selecting))
      } else {
        numberSelectTarget?.surface(
          self, didSelectNumbers: .toggle(drag.anchor.target, group: drag.anchor.group))
      }
    }
  }

  /// 押している間に窓から外れた。ドラッグを知らせずに終える。
  func releaseNumberSelect() {
    numberSelectHeld = false
    cancelNumberSelectDrag()
  }

  /// 番号列ドラッグを知らせずに終える（並びの置き直し・本文変化）。
  func cancelNumberSelectDrag() {
    guard numberSelectDrag != nil else { return }
    numberSelectDrag = nil
    publishNumberSelect()
  }

  /// 番号列ホバーとドラッグプレビューを材料へ書く。
  func publishNumberSelect() {
    let hover = numberSelectHover?.row
    let drag = numberSelectDrag.map { drag in
      let (first, last) = drag.ordered(in: rows)
      return NumberSelectDragMaterial(
        first: first.row, last: last.row, group: drag.anchor.group, selecting: drag.selecting)
    }
    write {
      $0.numberSelectHover = hover
      $0.numberSelectDrag = drag
    }
  }

  /// 行番号選択行 `target`（組 `group`）の上端の面内 Y 座標（pt、スクロール前）。
  func contentTop(of target: NumberSelectRow, group: Int) -> Double? {
    guard let text = currentContent?.text else { return nil }
    switch target {
    case .document(let line):
      guard (0..<text.lineCount).contains(line),
        rows.lineSpan(ofLine: line)?.numberSelectGroup == group
      else { return nil }
      return rows.extent(of: .document(line)).top
    case .inserted(let source, let line):
      for block in rows.contents.indices {
        guard case .lines(let run) = rows.contents[block] else { continue }
        for offset in run.indices
        where run[offset].source == source && run[offset].line == line
          && run[offset].numberSelectGroup == group
        {
          return rows.extent(of: .inserted(block: block, line: offset)).top
        }
      }
      return nil
    }
  }
}
