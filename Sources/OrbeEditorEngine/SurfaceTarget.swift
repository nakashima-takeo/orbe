import AppKit
import OrbeEditorCore

/// 面の主——キー・IME・コマンドのセレクタ・メニューの有効判定・undo の入れ物・サービスが効く先。面に 1 つだけある。
enum Primary: Equatable {
  /// 本文の場。
  case body
  /// 絵の差し込みの選べる文（選択は `MetalTextSurface.zoneSelection`）。⌘C・⌘A・Esc だけが効く。
  case zoneText
  /// 入力欄の場（入力欄の id）。
  case field(AnyHashable)
}

/// 点の下の行き先。行の頭の印（印を出せる行の頭の列）が何より先に当たり、畳みの帯は帯の全体が 1 つの押せる場所。
/// 絵の差し込みの上では、入力欄 → 押せる場所 → 選べる文 の順に当たる。
/// どれにも当たらない所（箱・画像・選べない字の行の上を含む）は、絵の差し込みの、ほかに当たらない所。
enum SurfaceTarget {
  case body
  case field(EditingSite)
  case button(ZoneEntry, ZoneHits.Button)
  /// 絵の差し込みの選べる文のまとまり `text` の位置 `offset`。
  case zoneText(ZoneEntry, text: AnyHashable, offset: Int)
  /// 絵の差し込みの、ほかに当たらない所。
  case zoneSpace(ZoneEntry)
  /// 行の頭の印（点の行の印）。
  case leadingMark(LeadingMarkSpot)
  /// 畳みの帯（畳みの添字）。
  case foldBand(Int)
  /// 行の境に置く非インタラクティブな飾り帯。
  case rowBand
  /// 単一面の操作ガターのボタン（id）。
  case gutterButton(Int)
  /// 単一面の操作ガターのボタン以外の余白。
  case gutterSpace
  /// 変更行の番号列の選択対象。
  case numberSelect(NumberSelectSpot)
}

/// 行き先を決める 1 段——並びの view の入口が、点の下の面を決めた後に最初に通る。点を持つ入口（押す・ドラッグ・右クリック・落とす・字の位置・
/// ポインタの形）は点の下の行き先（`target(at:)`）へ（字の位置は IME への答えなので、点の下が主の場のときだけ答える）、
/// 点を持たない入口（キー・IME・コマンドのセレクタ・メニューの有効判定・undo の入れ物・サービス）は主（`primary`）へ
/// 振り分ける。主の遷移は入口で明示して起こす（`setPrimary`）——カーソルの値の
/// 変化からは推し量らない。
extension MetalTextSurface {
  /// 点（面の座標、pt）の下の行き先。
  /// 優先順: 1) 行の頭の印 2) 畳み帯・飾り帯 3) 単一面操作ガター 4) 変更行の番号列 5) 絵の差し込み 6) 本文。
  func target(at point: CGPoint) -> SurfaceTarget {
    if let spot = leadingMarkTarget(at: point) { return .leadingMark(spot) }
    guard overviewArea(at: point) == nil, point.y >= topInset else { return .body }
    let layout = surfaceLayout
    let y = Double(point.y - topInset) + scrollPosition.y
    let item = rows.item(atY: y)
    if case .band(let index) = item, rows.hasBand(index) {
      return point.x >= 0 && point.x < layout.text.maxX ? .foldBand(index) : .body
    }
    if case .block(let index) = item, case .rowBand = rows.contents[index] {
      return point.x >= 0 && point.x < layout.text.maxX ? .rowBand : .body
    }
    if !arrangement.placing.isPaired, layout.gutter.action > 0,
      point.x >= 0, point.x < layout.gutter.action
    {
      if let id = gutterButton(atGutterX: point.x, contentY: y) { return .gutterButton(id) }
      return .gutterSpace
    }
    if let spot = numberSelectTarget(at: point) { return .numberSelect(spot) }
    guard rows.hasZones, case .block(let index) = item else { return .body }
    return zoneTarget(at: point, y: y, block: index, layout: layout)
  }

  /// 絵の差し込みブロック `block` 上の行き先（入力欄 → 押せる場所 → 選べる文 → 余白）。
  private func zoneTarget(at point: CGPoint, y: Double, block: Int, layout: SurfaceLayout)
    -> SurfaceTarget
  {
    guard case .zone(let id) = rows.contents[block], let entry = zones[id] else { return .body }
    let left = layout.text.minX
    guard point.x >= left, point.x < layout.text.maxX else { return .body }
    let local = CGPoint(x: point.x - left, y: CGFloat(y - rows.top(ofBlock: block)))
    if let field = entry.hits.field(at: local), let site = fields[field.field.id] {
      return .field(site)
    }
    if let button = entry.hits.button(at: local) { return .button(entry, button) }
    if let (text, offset) = entry.hits.text(at: local) {
      return .zoneText(entry, text: text, offset: offset)
    }
    return .zoneSpace(entry)
  }

  /// 点（面の座標）の、絵の差し込み `zone` の中の座標（並びに無ければ nil）。`position` はスクロールの位置。
  func zonePoint(
    _ point: CGPoint, in zone: ObjectIdentifier, position: SIMD2<Double>? = nil
  ) -> CGPoint? {
    guard let block = rows.block(ofZone: zone), zones[zone] != nil else { return nil }
    let p = position ?? scrollPosition
    return CGPoint(
      x: point.x - surfaceLayout.text.minX,
      y: CGFloat(Double(point.y - topInset) + p.y - rows.top(ofBlock: block)))
  }

  /// 主の場——キー・IME・コマンドが効く場（主が絵の差し込みの文なら nil）。
  var primarySite: EditingSite? {
    switch primary {
    case .body: bodySite
    case .zoneText: nil
    case .field(let id): fields[id]
    }
  }

  /// 主を `next` にする（取引の中）。離れる場の変換を確定し、⌘D の続きを終え、AppKit に入力の文脈を取り直させる。
  /// 絵の差し込みの文から離れれば、その選択を解く。入力欄には主になった・外れたを知らせる。面の並びのキーの行き先の面なら、
  /// 同じ主を置き直すときも、主を並びの絵の文から面へ戻す（→ `SurfacePlace.returnPrimaryToKeySurface`）。
  func setPrimary(_ next: Primary) {
    if let place, place.keySurface === self { place.returnPrimaryToKeySurface() }
    guard next != primary else { return }
    transact {
      let leaving = primarySite
      leaving?.editor.finishComposition(.commit)
      leaving?.editor.focusDidLeave()
      let before = primary
      primary = next
      if next != .zoneText { clearZoneSelection() }
      place?.syncInputContext()
      if case .field(let id) = before, let field = fields[id]?.field {
        field.didChangePrimary?(field, false)
      }
      if case .field(let id) = next, let field = fields[id]?.field {
        field.didChangePrimary?(field, true)
      }
    }
  }
}
