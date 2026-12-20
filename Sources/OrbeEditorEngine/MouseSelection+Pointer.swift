import AppKit
import OrbeEditorCore

extension MouseSelection {
  /// 絵の差し込みの選べる文・行の頭の印・畳みの帯・押せる場所 `target` を押した（受け始めた後）——押しているものを覚え、
  /// 選べる文なら選択を、行の頭の印なら引く操作を始める。
  func press(_ target: SurfaceTarget, _ event: NSEvent) {
    guard let surface else { return }
    switch target {
    case .zoneText(let entry, let text, let offset):
      drag = .zoneText
      surface.beginZoneSelection(
        entry, text: text, offset: offset, clicks: event.clickCount,
        extending: event.modifierFlags.contains(.shift))
    case .leadingMark(let spot):
      drag = .leadingMark
      surface.beginLeadingMarkDrag(spot)
    case .foldBand(let index):
      drag = .foldBand(index, surface.rows.fold(index))
    case .gutterButton(let id):
      drag = .gutterButton(id, rowsVersion: surface.rows.version)
    case .numberSelect(let spot):
      if surface.pressNumberSelect(spot, extending: event.modifierFlags.contains(.shift)) {
        drag = .numberSelect
      }
    case .button(let entry, let button):
      let zone = ObjectIdentifier(entry.zone)
      drag = .button(
        ZonePress(
          zone: zone, id: button.id, down: event.locationInWindow,
          text: surface.zonePoint(point, in: zone).flatMap { entry.hits.text(at: $0) }))
    case .body, .zoneSpace, .field, .rowBand, .gutterSpace: break
    }
  }

  /// ポインタの形と URL の下線——行番号と印の列は矢印、本文は I ビーム、⌘ を押して URL の上なら指（面に焦点があるとき）。
  /// 絵の差し込みの押せる場所は載せる側が決めた形、行の頭の印は指、絵の差し込みの入力欄・選べる文・ほかに当たらない所は
  /// I ビーム。
  /// ⌘ を押している間は、面に焦点があれば本文の上のポインタの位置を面へ渡し、下線はその位置の下の URL に描画スレッドが
  /// そのコマの配置で引く（指カーソル・⌘クリックと同じ、面の焦点の判定）。スクロールで URL の矩形が動くので、矩形は登録せずその場の当たりで決める。
  func updatePointer(
    at windowPoint: NSPoint, flags: NSEvent.ModifierFlags, of surface: MetalTextSurface,
    in view: NSView
  ) {
    let point = surface.local(view.convert(windowPoint, from: nil))
    if surface.bounds.contains(point) {
      switch surface.target(at: point) {
      case .body: break
      case .button(_, let button):
        surface.setLinkPointer(nil)
        return button.cursor.set()
      case .leadingMark, .foldBand, .gutterButton, .numberSelect:
        surface.setLinkPointer(nil)
        return NSCursor.pointingHand.set()
      case .rowBand, .gutterSpace:
        surface.setLinkPointer(nil)
        return NSCursor.arrow.set()
      case .field, .zoneText, .zoneSpace:
        surface.setLinkPointer(nil)
        return NSCursor.iBeam.set()
      }
    }
    let hit = surface.bounds.contains(point) ? surface.hit(point) : nil
    let armed = flags.contains(.command) && hit?.area == .text
    surface.setLinkPointer(armed && surface.focused ? point : nil)
    guard let hit else { return }
    if hit.area != .text {
      NSCursor.arrow.set()
    } else if armed, surface.focused, surface.link(at: point) != nil {
      NSCursor.pointingHand.set()
    } else {
      NSCursor.iBeam.set()
    }
  }

  /// 面 `surface` の窓座標 `windowPoint`・修飾キー `flags` におけるリンクホバープレビュー対象を返す。
  /// 優先順: 絵の差し込みのリンクボタン（通常ホバー）→ 本文の URL（`⌘` 押下かつ焦点あり、元記述文字列）。
  func hoveredLink(
    at windowPoint: NSPoint, flags: NSEvent.ModifierFlags, of surface: MetalTextSurface,
    in view: NSView
  ) -> (url: String, requiresCommand: Bool)? {
    let point = surface.local(view.convert(windowPoint, from: nil))
    guard surface.bounds.contains(point) else { return nil }
    switch surface.target(at: point) {
    case .button(_, let button):
      return button.linkPreview.map { ($0, false) }
    case .body:
      break
    case .leadingMark, .foldBand, .gutterButton, .numberSelect, .rowBand, .gutterSpace, .field,
      .zoneText, .zoneSpace:
      return nil
    }
    guard flags.contains(.command), surface.focused,
      surface.hit(point)?.area == .text,
      let match = surface.linkMatch(at: point)
    else { return nil }
    return (match.raw, true)
  }

  /// 押せる場所か畳みの帯を押していたなら、離した点 `up`（面の座標）が同じものの上のときだけ押下を知らせる（帯は、
  /// 押してから並びの畳みが替わっていれば知らせない）。行の頭の印を引いていたなら、離した所に依らず範囲を知らせる。どれかを
  /// 押していたなら true。
  func releasePress(at up: CGPoint) -> Bool {
    guard let surface else { return false }
    switch drag {
    case .button(let press):
      guard case .button(let entry, let button) = surface.target(at: up),
        ObjectIdentifier(entry.zone) == press.zone, button.id == press.id
      else { return true }
      surface.transact { entry.zone.zone(.pressed(press.id)) }
      return true
    case .leadingMark:
      surface.finishLeadingMarkDrag()
      return true
    case .foldBand(let index, let lines):
      guard case .foldBand(index) = surface.target(at: up), surface.rows.fold(index) == lines
      else { return true }
      surface.pressFoldBand(index)
      return true
    case .gutterButton(let id, let rowsVersion):
      if case .gutterButton(id) = surface.target(at: up), surface.rows.version == rowsVersion {
        surface.pressGutterButton(id)
      }
      return true
    case .numberSelect:
      surface.finishNumberSelectDrag()
      return true
    default:
      return false
    }
  }
}
