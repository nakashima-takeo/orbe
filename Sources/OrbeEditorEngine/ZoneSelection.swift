import AppKit
import OrbeEditorCore
import simd

/// 絵の文の選択——絵 1 つの、選べる文のまとまり 1 つの中のカーソル（本文と同じ形。語・段落の単位で伸ばせる）。位置は
/// まとまりの文の UTF-16。絵の差し込み（面が持つ）と、面の並びが描く絵（並びが持つ）は、同じ値と計算を使う——持ち主が
/// 持つのは、絵の当たりの表の引き方と、選択の地を書く先だけ。
///
/// 選択はまとまりの中だけで伸びる（まとまりをまたがない）。語の境は本文と同じ規則（`EditCommands`）。絵を描き直しても、
/// まとまりと範囲が残っていれば選択は残る。
struct ZoneTextSelection: Equatable {
  var zone: ObjectIdentifier
  var text: AnyHashable
  var cursor: Cursor

  var range: NSRange { cursor.selection }

  /// 絵 `zone` のまとまり `text` の位置 `offset` が選択の範囲内（両端を含む）にあるか。
  func contains(zone: ObjectIdentifier, text: AnyHashable, offset: Int) -> Bool {
    self.zone == zone && self.text == text
      && (NSLocationInRange(offset, range) || offset == NSMaxRange(range))
  }

  /// 絵を描き直した後の選択の扱い。
  enum Repaint {
    /// まとまりの層も原点も前と同じ（文も行も変わらない）。
    case unchanged
    /// まとまりと範囲は残ったが、行が変わりうる（選択の地を描き直す）。
    case moved
    /// まとまりが消えたか、範囲がまとまりの文の外になった。
    case lost
  }

  /// 選べる文の上の押下——絵・まとまり・位置・押した回数・⇧ を押していたか。
  struct Press {
    var zone: ObjectIdentifier
    var text: AnyHashable
    var offset: Int
    var clicks: Int
    var extending: Bool
  }

  /// 当たりの表 `hits` の絵への押下 `press` の選択——押した回数で単位（字・語・段落）を決めて選ぶ。⇧ を押していて、今の
  /// 選択 `current` が同じまとまりなら、起点を保って伸ばす。まとまりが無ければ nil。
  static func pressed(_ press: Press, in hits: ZoneHits, current: ZoneTextSelection?)
    -> ZoneTextSelection?
  {
    guard let rope = hits.rope(of: press.text) else { return nil }
    if press.extending, var current, current.zone == press.zone, current.text == press.text {
      current.cursor = extend(current.cursor, to: press.offset, rope)
      return current
    }
    let cursor: Cursor
    switch press.clicks {
    case ...1: cursor = Cursor(press.offset)
    case 2: cursor = EditCommands.wordSelection(at: press.offset, rope)
    default:
      let row = rope.row(containing: press.offset)
      let range = NSRange(
        location: rope.lineStart(row), length: rope.lineEnd(row) - rope.lineStart(row))
      cursor = Cursor(selectionStart: range, unit: .line, position: NSMaxRange(range))
    }
    return ZoneTextSelection(zone: press.zone, text: press.text, cursor: cursor)
  }

  /// 動く端を、絵の中の点 `point` にいちばん近いまとまりの位置へ伸ばした選択（点が絵の外なら、まとまりの端。まとまりが
  /// 無ければ nil）。
  func extended(toward point: CGPoint, in hits: ZoneHits) -> ZoneTextSelection? {
    guard let rope = hits.rope(of: text), let offset = hits.offset(in: text, at: point) else {
      return nil
    }
    var next = self
    next.cursor = Self.extend(cursor, to: offset, rope)
    return next
  }

  /// まとまり全体を選んだ選択（まとまりが無ければ nil）。
  func selectingAll(in hits: ZoneHits) -> ZoneTextSelection? {
    guard let rope = hits.rope(of: text) else { return nil }
    var next = self
    next.cursor = .selecting(NSRange(location: 0, length: rope.length))
    return next
  }

  /// 選んでいる文（空か、まとまりが無ければ nil）。
  func selectedText(in hits: ZoneHits) -> String? {
    guard range.length > 0, let rope = hits.rope(of: text) else { return nil }
    return rope.substring(range)
  }

  /// 絵の中の点 `point` の右クリックで、絵に渡す選んでいる文（空なら nil）。選んだ文の中のリンクの上も、選択の上とする。
  /// リンクの枠は字の帯より縦に広いので、押せる場所の上では、枠の縦の中央の高さで字を引く。
  func menuSelection(at point: CGPoint, in hits: ZoneHits) -> ZoneMenuSelection? {
    guard let selected = selectedText(in: hits) else { return nil }
    let at = hits.button(at: point).map { CGPoint(x: point.x, y: $0.frame.midY) } ?? point
    let spot = hits.text(at: at)
    return ZoneMenuSelection(
      id: text, text: selected,
      containsPoint: spot.map { contains(zone: zone, text: $0.0, offset: $0.1) } ?? false)
  }

  /// 前の当たりの表 `previous` から `hits` へ描き直した後の扱い。まとまりを持つ層が前と同じ層・同じ原点なら何もしなくて
  /// よい（ホバーの描き直しで、選んだまとまりの選択の地を計算し直さない）。
  func repaint(_ hits: ZoneHits, previous: ZoneHits) -> Repaint {
    let placed = hits.layer(containing: text)
    if let placed, let before = previous.layer(containing: text),
      placed.layer === before.layer, placed.origin == before.origin
    {
      return .unchanged
    }
    guard let rope = placed?.hits.texts[text]?.rope,
      NSMaxRange(cursor.selectionStart) <= rope.length, cursor.position <= rope.length
    else { return .lost }
    return .moved
  }

  /// 選択の地の矩形（絵の座標）——字の行ごとに、選択と行の範囲の交わりを行の帯の高さで。
  func rects(in hits: ZoneHits) -> [CGRect] {
    let range = range
    guard range.length > 0 else { return [] }
    var rects: [CGRect] = []
    for line in hits.lines(of: text) {
      let lower = max(range.location, line.range.location)
      let upper = min(NSMaxRange(range), NSMaxRange(line.range))
      guard lower < upper else { continue }
      let x0 = line.x(of: lower)
      let x1 = line.x(of: upper)
      rects.append(
        CGRect(
          x: x0, y: line.band.lowerBound, width: x1 - x0,
          height: line.band.upperBound - line.band.lowerBound))
    }
    return rects
  }

  /// 起点の範囲と単位を保って `offset` まで伸ばす（本文のマウスの選択と同じ）。
  private static func extend(_ cursor: Cursor, to offset: Int, _ rope: TextRope) -> Cursor {
    switch cursor.unit {
    case .character: cursor.moved(to: offset, extending: true)
    case .word: EditCommands.extendByWord(cursor, to: offset, rope)
    case .line: EditCommands.extendByLine(cursor, toRow: rope.row(containing: offset), rope)
    }
  }
}

/// 絵の差し込みの文の選択（main）。選べる文の上を押す・ドラッグする・ダブルクリックする・⇧クリックすると、主が
/// 絵の差し込みの文になる。絵の差し込みの外へドラッグすれば本文と同じ自動スクロールで伸び、まとまりの端で止まる。選択の地は、
/// 絵の差し込みの箱の上・字の下に描く（面に焦点があれば焦点のある選択の色）。
extension MetalTextSurface {
  /// 絵の差し込み `entry` のまとまり `text` の位置 `offset` を押した——主を絵の差し込みの文にして選ぶ
  /// （→ `ZoneTextSelection.pressed`）。
  func beginZoneSelection(
    _ entry: ZoneEntry, text: AnyHashable, offset: Int, clicks: Int, extending: Bool
  ) {
    let press = ZoneTextSelection.Press(
      zone: ObjectIdentifier(entry.zone), text: text, offset: offset, clicks: clicks,
      extending: extending)
    guard let selection = ZoneTextSelection.pressed(press, in: entry.hits, current: zoneSelection)
    else { return }
    transact {
      zoneSelection = selection
      setPrimary(.zoneText)
      publishZoneSelection()
    }
  }

  /// ドラッグ——絵の差し込みの文の選択の動く端を、点（view の座標。`position` はスクロールの位置）にいちばん
  /// 近いまとまりの位置へ伸ばす（点が絵の差し込みの外なら、まとまりの端）。
  func extendZoneSelection(to point: CGPoint, position: SIMD2<Double>? = nil) {
    guard let selection = zoneSelection, let entry = zones[selection.zone],
      let local = zonePoint(point, in: selection.zone, position: position),
      let next = selection.extended(toward: local, in: entry.hits), next != selection
    else { return }
    transact {
      zoneSelection = next
      publishZoneSelection()
    }
  }

  /// ⌘A——まとまり全体を選ぶ。
  func selectAllZoneText() {
    guard let selection = zoneSelection, let entry = zones[selection.zone],
      let next = selection.selectingAll(in: entry.hits)
    else { return }
    transact {
      zoneSelection = next
      publishZoneSelection()
    }
  }

  /// 選んでいる絵の差し込みの文（空なら nil）。
  var zoneSelectedText: String? {
    guard let selection = zoneSelection, let entry = zones[selection.zone] else { return nil }
    return selection.selectedText(in: entry.hits)
  }

  /// 絵の差し込みの文の選択を解く（主が絵の差し込みの文から離れた）。
  func clearZoneSelection() {
    guard zoneSelection != nil else { return }
    zoneSelection = nil
    transaction?.writes.append { $0.zoneSelection = nil }
  }

  /// 絵の差し込みを描き直した——選択が残らなければ主を本文に、行が変わりうるなら選択の地を描き直す。
  func validateZoneSelection(_ entry: ZoneEntry, previous: ZoneHits) {
    guard let selection = zoneSelection else { return }
    switch selection.repaint(entry.hits, previous: previous) {
    case .unchanged: break
    case .moved: publishZoneSelection()
    case .lost: setPrimary(.body)
    }
  }

  /// 絵の差し込みの文の選択の地を材料に書く（取引の中）。
  func publishZoneSelection() {
    guard let selection = zoneSelection, let entry = zones[selection.zone] else { return }
    let material = ZoneSelectionMaterial(
      zone: selection.zone, rects: selection.rects(in: entry.hits), focused: focused)
    transaction?.writes.append { $0.zoneSelection = material }
  }

  /// 面に焦点があるかに合わせて、絵の差し込みの文の選択の地の色を替える。
  func zoneSelectionFocusDidChange() {
    guard zoneSelection != nil else { return }
    publishZoneSelection()
  }
}
