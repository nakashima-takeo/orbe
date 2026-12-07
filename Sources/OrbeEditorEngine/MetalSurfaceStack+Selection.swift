import AppKit
import OrbeEditorCore

/// 並びが描く絵（見出しと絵だけの区画）の選べる文の選択（main）。値と計算は絵の差し込みと同じ部品（→ `ZoneTextSelection`）で、
/// 並びが持つのは、絵の当たりの表の引き方と、選択の地を置き場の材料へ書くことだけ。選べる文の上を押すと、主が並びの絵の文に
/// なる（→ `SurfacePlace.primary`）。選択の地は、絵の箱の上・字の下に描く（置き場に焦点があれば焦点のある選択の色）。
extension MetalSurfaceStack {
  var isBodyPrimary: Bool {
    place.primary == .keySurface && keySurfaceIfMounted?.primary == .body
  }

  func focusBody(of surface: (any TextSurface)?) {
    let previous = keySurfaceIfMounted
    if let surface {
      let target = (surface as? MetalTextSurface).flatMap {
        indexBySurface[ObjectIdentifier($0)] != nil ? $0 : nil
      }
      if let previous, previous !== target, previous.primary != .body {
        previous.setPrimary(.body)
      }
      if let target, target.primary != .body {
        target.setPrimary(.body)
      }
      makeKey(target)
      place.returnPrimaryToKeySurface()
    } else {
      place.returnPrimaryToKeySurface()
      if let previous, previous.primary != .body {
        previous.setPrimary(.body)
      }
    }
  }

  /// 絵 `zone` の今の写し（見出しは描いているときだけ）。
  func drawnEntry(of zone: ObjectIdentifier) -> ZoneEntry? {
    guard let index = indexByZone[zone] else { return nil }
    if case .picture(let entry) = sections[index].body, ObjectIdentifier(entry.zone) == zone {
      return entry
    }
    if let entry = headers[index], ObjectIdentifier(entry.zone) == zone { return entry }
    return nil
  }

  /// 点（並びの view の座標）の下の、並びが描く絵の選べる文（絵と、まとまり・いちばん近い位置）。押せる場所の上は含めない。
  func text(at point: CGPoint) -> (entry: ZoneEntry, spot: (text: AnyHashable, offset: Int))? {
    guard let (entry, local) = entry(of: hit(at: point)), entry.hits.button(at: local) == nil,
      let (text, offset) = entry.hits.text(at: local)
    else { return nil }
    return (entry, (text, offset))
  }

  /// 絵 `entry` のまとまり `text` の位置 `offset` を押した——主を並びの絵の文にして選ぶ（→ `ZoneTextSelection.pressed`）。
  func beginTextSelection(
    _ entry: ZoneEntry, text: AnyHashable, offset: Int, clicks: Int, extending: Bool
  ) {
    let press = ZoneTextSelection.Press(
      zone: ObjectIdentifier(entry.zone), text: text, offset: offset, clicks: clicks,
      extending: extending)
    guard let next = ZoneTextSelection.pressed(press, in: entry.hits, current: textSelection)
    else { return }
    textSelection = next
    textSelectionRects = next.rects(in: entry.hits)
    place.stackTextDidTakePrimary()
    invalidate()
  }

  /// ドラッグ——選択の動く端を、点（並びの view の座標）にいちばん近いまとまりの位置へ伸ばす（点が絵の外なら、まとまりの
  /// 端）。
  func extendTextSelection(to point: CGPoint) {
    guard let selection = textSelection, let (entry, local) = local(point, in: selection.zone),
      let next = selection.extended(toward: local, in: entry.hits), next != selection
    else { return }
    textSelection = next
    textSelectionRects = next.rects(in: entry.hits)
    invalidate()
  }

  /// ⌘A——まとまり全体を選ぶ。
  func selectAllText() {
    guard let selection = textSelection, let entry = drawnEntry(of: selection.zone),
      let next = selection.selectingAll(in: entry.hits)
    else { return }
    textSelection = next
    textSelectionRects = next.rects(in: entry.hits)
    invalidate()
  }

  /// 選んでいる文（空なら nil）。
  var selectedText: String? {
    guard let selection = textSelection, let entry = drawnEntry(of: selection.zone) else {
      return nil
    }
    return selection.selectedText(in: entry.hits)
  }

  /// 選択を解く（主がキーの行き先の面へ戻った）。
  func clearTextSelection() {
    guard textSelection != nil else { return }
    textSelection = nil
    textSelectionRects = []
    invalidate()
  }

  /// 絵 `entry` を描き直した——選んだまとまりが残らなければ主を面へ戻し、行が変わりうるなら選択の地を作り直して描き直す。
  func validateTextSelection(_ entry: ZoneEntry, previous: ZoneHits) {
    guard let selection = textSelection, selection.zone == ObjectIdentifier(entry.zone) else {
      return
    }
    switch selection.repaint(entry.hits, previous: previous) {
    case .unchanged: break
    case .moved:
      textSelectionRects = selection.rects(in: entry.hits)
      invalidate()
    case .lost: place.returnPrimaryToKeySurface()
    }
  }

  /// 区画の列や描いている見出しが変わった——選んだ絵が描かれなくなったら、主を面へ戻す。
  func dropTextSelectionIfRemoved() {
    guard let selection = textSelection, drawnEntry(of: selection.zone) == nil else { return }
    place.returnPrimaryToKeySurface()
  }

  /// 置き場の焦点が変わった——選択の地の色を替える。
  func textSelectionFocusDidChange() {
    if textSelection != nil { invalidate() }
  }

  /// 選択の地の材料（選んでいなければ nil）。区画の番号は出すときの番号。
  func textSelectionMaterial() -> StackTextSelection? {
    guard let selection = textSelection, let index = indexByZone[selection.zone],
      let entry = drawnEntry(of: selection.zone)
    else { return nil }
    return StackTextSelection(
      index: index, header: sections[index].header?.zone === entry.zone,
      rects: textSelectionRects, focused: place.isFocused)
  }

  /// 点（並びの view の座標）の、絵 `zone` の中の座標（絵を描いていなければ nil）。見出しは今描いている上端（上端に
  /// 留まっていれば、留まった位置）から数える。
  private func local(_ point: CGPoint, in zone: ObjectIdentifier) -> (ZoneEntry, CGPoint)? {
    guard let index = indexByZone[zone], let entry = drawnEntry(of: zone) else { return nil }
    let position = place.scroll.peek(at: CACurrentMediaTime()).position.y
    let header = sections[index].header?.height ?? 0
    let placed = geometry.placement(of: index, header: header, position: position)
    let top = sections[index].header?.zone === entry.zone ? placed.headerTop : placed.top + header
    return (entry, CGPoint(x: point.x, y: point.y - CGFloat(top)))
  }
}

/// 並びが描く絵の文の選択の地——区画 `index` の見出しか絵だけの区画の絵の中の矩形（pt）と、置き場に焦点があるか。
struct StackTextSelection: Sendable {
  var index: Int
  var header: Bool
  var rects: [CGRect]
  var focused: Bool
}
