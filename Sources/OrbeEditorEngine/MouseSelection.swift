import AppKit
import OrbeEditorCore
import QuartzCore
import simd

/// マウスの選択の状態機械——クリックの回数で単位（文字・語・行・全体）を決め、その後のドラッグと ⇧クリックは起点の範囲と
/// 単位を保って伸ばす（VS Code の `SelectionStartKind`）。4 回以上のクリックの全体はドラッグで縮めない。行番号の列は行の
/// 単位。ドラッグが本文の上下左右の外へ出ると、ポインタが止まっていても VS Code の速さの式で自動スクロールし、選択が伸び
/// 続ける（刻みは view の display link。外へ出たときに伸ばす先は仕様の docs/spec/editor/code.md の **マウス**）。⌘だけのクリックが URL に当たれば、
/// 離したときに開く（動けば開かない。その間は選択が伸びない）。選択の字の上の 1 回のクリック（⇧・⌘ なし）は本文のドラッグ
/// の候補で、押した位置から 4pt を越えて動かせば文字のドラッグが始まり（時間の待ちは置かない）、越えずに離せばその位置に
/// キャレットを置く。
///
/// ⌥（⌘・⇧・⌃ なし）の押下はカーソルを足す（VS Code の `CreateCursor` と `LastCursor*Select`）。押したときに「押す前の他の
/// カーソル」と「動かす 1 本」に分け、ドラッグと自動スクロールは動かす 1 本だけを今の単位で伸ばして、その都度 2 つを合わせて
/// 置く（途中で重なってまとまっても、戻せば元に分かれる）。素の押下は他のカーソルが空の同じ形。⌥ の 2 回目・3 回目の押下は、
/// 1 回目の押下の前の列に、押した位置の語・行を足し直す。カーソルが 2 本以上で、足すはずのカーソルの動く端がどれかの選択の
/// 中（両端を含む）なら、足さずにそのカーソルを外す（その後のドラッグは無い）。⌥ の押下は選択の上でも本文のドラッグの候補に
/// しない。
///
/// 押下は、押した点の行き先（→ `SurfaceTarget`）で振り分ける。本文・行番号の列・絵の差し込みの、ほかに当たらない所は
/// 本文の場、入力欄はその場で選ぶ（どちらも主をその場にする）。行の頭の印は、押した行から引いた所の同じ組の行までを範囲に
/// し、離せばどこでも並びの受け手へ知らせる（選択も主も変えない。上下の外へ出れば縦にだけ同じ自動スクロールで伸びる）。
/// 絵の差し込みの選べる文は、その文の選択になる（主を絵の差し込みの文にする。ドラッグは同じ自動スクロールで伸びる）。
/// 押せる場所は押下を数え、同じ押せる場所で離せば載せる側へ知らせる（主は変えない。選べる文に重なる押せる場所は、4pt を
/// 越えてドラッグすれば選択になる）。畳みの帯は押せる場所と同じく、同じ帯の上で離せば畳みの受け手へ知らせる（選択も主も
/// 焦点も変えない）。
@MainActor
final class MouseSelection: NSObject {
  weak var surface: MetalTextSurface?
  /// 押して選んでいる場（押してから離すまで）。
  weak var site: EditingSite?

  enum Drag {
    case text
    case numbers
    case link(MetalTextSurface.LinkHit, NSPoint)
    /// 選択の字の上を押した（本文のドラッグの候補）。離したらキャレットを置く位置とその付きと、押した位置（窓の座標）。
    case candidate(Int, upstream: Bool, NSPoint)
    /// 絵の差し込みの選べる文を選んでいる。
    case zoneText
    /// 押せる場所を押している。
    case button(ZonePress)
    /// 行の頭の印を押して引いている（範囲は面が持つ）。
    case leadingMark
    /// 畳み（添字と、押したときの行の範囲）の帯を押している。
    case foldBand(Int, Range<Int>)
    /// 単一面の操作ガターのボタンを押している（ボタン id と押したときの並びの版）。
    case gutterButton(Int, rowsVersion: Int)
    /// 変更行の番号列を押して引いている（範囲は面が持つ）。
    case numberSelect
  }

  /// 押している押せる場所——絵の差し込み・id・押した位置（窓の座標）と、重なる選べる文（まとまりと位置）。
  struct ZonePress {
    var zone: ObjectIdentifier
    var id: AnyHashable
    var down: NSPoint
    var text: (AnyHashable, Int)?
  }

  var drag: Drag?
  /// 押す前の他のカーソル（列の順）と、押して動かしている 1 本。
  private var others: [Cursor] = []
  private var moving: Cursor?
  /// ⌥ の 1 回目の押下がしたこと——足している（2 回目・3 回目の押下が足し直す、1 回目の押下の前の列）か、カーソルを
  /// 外したか。直前の押下が ⌥ の 1 回目でなければ nil。
  private enum OptionPress {
    case adding([Cursor])
    case removed
  }

  private var optionPress: OptionPress?
  /// 押したときの本文の版（押している間に本文が変われば、マウスの操作をそこで終える）。
  private var version: Int?
  var edge: Edge?
  var link: CADisplayLink?
  var lastFrame: CFTimeInterval?
  /// 最後のポインタの位置（押している面の座標）。
  var point = CGPoint.zero
  weak var view: NSView?
  /// 押してからこれ以上動けばドラッグ（URL を開かない・本文のドラッグを始める）。
  private static let clickSlop: CGFloat = 4

  /// 押した。点の下の行き先 `target` で振り分ける（⌃ の押下は右クリックのメニューに任せる）。
  func mouseDown(_ event: NSEvent, in view: NSView, target: SurfaceTarget) {
    guard let surface else { return }
    let control = event.modifierFlags.contains(.control)
    switch target {
    case .body, .zoneSpace:
      if !control { surface.setPrimary(.body) }
      mouseDown(event, in: view, site: surface.bodySite)
    case .field(let site):
      if !control, let field = site.field { surface.setPrimary(.field(field.id)) }
      mouseDown(event, in: view, site: site)
    case .zoneText, .leadingMark, .foldBand, .button, .gutterButton, .numberSelect:
      cancel()
      optionPress = nil
      guard !control else { return }
      let focuses: Bool =
        switch target {
        case .foldBand, .gutterButton, .numberSelect: false
        default: true
        }
      begin(event, in: view, focuses: focuses)
      press(target, event)
    case .rowBand, .gutterSpace:
      cancel()
      optionPress = nil
    }
  }

  /// 押下を受け始める（`focuses` なら焦点を取る）。
  private func begin(_ event: NSEvent, in view: NSView, focuses: Bool) {
    point = local(event.locationInWindow, in: view)
    self.view = view
    if focuses { view.window?.makeFirstResponder(view) }
  }

  private func mouseDown(_ event: NSEvent, in view: NSView, site: EditingSite) {
    cancel()
    let previous = optionPress
    optionPress = nil
    guard let surface else { return }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard !flags.contains(.control) else { return }
    point = local(event.locationInWindow, in: view)
    guard let hit = site.hit(point), hit.area != .marks, hit.area != .overview,
      hit.area != .numbers || hit.onLine, let text = site.editingEnvironment()?.text
    else { return }
    site.markBodyInteracted()
    self.site = site
    self.view = view
    view.window?.makeFirstResponder(view)
    if hit.area == .text, flags.intersection([.command, .shift, .option]) == .command,
      event.clickCount == 1, let linkHit = surface.link(at: point)
    {
      drag = .link(linkHit, event.locationInWindow)
      return
    }
    let current = site.editor.state.cursors
    let primary = current.primary
    let shift = flags.contains(.shift)
    let adds =
      flags.contains(.option) && flags.isDisjoint(with: [.command, .shift])
      && (hit.area == .numbers || event.clickCount <= 3)
    let selection = primary.selection
    if site.isBody, hit.area == .text, event.clickCount == 1,
      flags.isDisjoint(with: [.shift, .command, .option]),
      selection.length > 0, hit.offset >= selection.location, hit.offset <= NSMaxRange(selection),
      site.character(at: point) != nil
    {
      drag = .candidate(hit.offset, upstream: hit.upstream, event.locationInWindow)
      return
    }
    version = site.currentContent?.version
    // 差し込んだ字は選べないので、その上のダブルクリックは、1 回押したときと同じくキャレットだけを置く。
    let clicks =
      event.clickCount == 2 && site.isBody && surface.isOnInsertedCharacter(point)
      ? 1 : event.clickCount
    let (cursor, reveal) = pressed(hit, clicks: clicks, shift: shift, from: primary, text)
    guard adds else { return press(others: [], moving: cursor, reveal: reveal) }
    if event.clickCount == 1 || hit.area == .numbers {
      if removeCursor(at: cursor.position, from: current) {
        optionPress = .removed
        return
      }
      optionPress = .adding(current.all)
      return press(others: current.all, moving: cursor, reveal: reveal)
    }
    optionPress = previous
    switch previous {
    case .adding(let base)?: press(others: base, moving: cursor, reveal: reveal)
    case .removed?: drag = nil
    case nil: press(others: [], moving: cursor, reveal: reveal)
    }
  }

  /// 押した場所・回数で決まる、動かす 1 本と見せ方（⇧ なら主から伸ばす）。ドラッグの単位も置く。
  private func pressed(
    _ hit: PointerHit, clicks: Int, shift: Bool, from primary: Cursor, _ text: TextRope
  ) -> (Cursor, Reveal) {
    if hit.area == .numbers {
      drag = .numbers
      return (
        shift ? EditCommands.extendByLine(primary, toRow: hit.row, text) : Self.line(hit.row, text),
        .minimal
      )
    }
    drag = .text
    switch clicks {
    case ...1:
      return (
        shift ? Self.extend(primary, to: hit, text) : Cursor(hit.offset, upstream: hit.upstream),
        .minimal
      )
    case 2:
      return (
        shift
          ? EditCommands.extendByWord(primary, to: hit.offset, upstream: hit.upstream, text)
          : EditCommands.wordSelection(at: hit.offset, text), .minimal
      )
    case 3:
      return (
        shift
          ? EditCommands.extendByLine(primary, toRow: hit.row, text) : Self.line(hit.row, text),
        .minimal
      )
    default:
      drag = nil
      return (.selecting(NSRange(location: 0, length: text.length)), .none)
    }
  }

  /// カーソルが 2 本以上で、`offset` を選択の中（両端を含む）に持つカーソルがあれば外す（VS Code の `CreateCursor`）。
  private func removeCursor(at offset: Int, from cursors: CursorList) -> Bool {
    guard cursors.count > 1,
      let index = cursors.all.firstIndex(where: {
        $0.selection.location <= offset && offset <= NSMaxRange($0.selection)
      })
    else { return false }
    drag = nil
    var remaining = cursors.all
    remaining.remove(at: index)
    if let list = CursorList(remaining) { site?.editor.select(list, reveal: .none) }
    return true
  }

  /// 押す前の他のカーソル `others` に、動かす 1 本 `moving` を足して置き、動かす 1 本を見せる。
  private func press(others: [Cursor], moving: Cursor, reveal: Reveal) {
    self.others = others
    self.moving = moving
    place(reveal: reveal)
  }

  /// 他のカーソルと動かす 1 本を合わせて置く（重なればまとまる）。
  private func place(reveal: Reveal) {
    guard let site, let moving, let list = CursorList(others + [moving]) else { return }
    site.editor.select(
      list, reveal: reveal, of: NSRange(location: moving.position, length: 0),
      upstream: moving.upstream)
  }

  func mouseDragged(_ event: NSEvent, in view: NSView) {
    guard let drag, let surface else { return }
    switch drag {
    case .link, .foldBand, .gutterButton: return
    case .leadingMark, .numberSelect:
      return dragVertically(event, in: view)
    case .candidate(_, _, let down):
      guard Self.moved(event, from: down) > Self.clickSlop else { return }
      self.drag = nil
      surface.place?.view.beginTextDrag(from: surface, with: event)
      return
    case .button(let press):
      guard Self.moved(event, from: press.down) > Self.clickSlop, let (text, offset) = press.text,
        let entry = surface.zones[press.zone]
      else { return }
      self.drag = .zoneText
      surface.beginZoneSelection(entry, text: text, offset: offset, clicks: 1, extending: false)
      return dragVertically(event, in: view)
    case .zoneText:
      return dragVertically(event, in: view)
    case .text, .numbers:
      break
    }
    point = local(event.locationInWindow, in: view)
    let area = surface.surfaceLayout.text
    let column = area.minX
    if point.y < surface.topInset {
      autoscroll(.above(surface.topInset - point.y))
    } else if point.y > view.bounds.height {
      autoscroll(.below(point.y - view.bounds.height))
    } else if point.x < column || point.x > area.maxX, surface.rows.wrapping == nil {
      let lineEnd = point.x > area.maxX
      guard site?.isBody == true else {
        stopAutoscroll()
        return extend(to: point, lineEnd: lineEnd, reveal: .minimal)
      }
      autoscroll(lineEnd ? .right(point.x - area.maxX) : .left(column - point.x))
      extend(to: point, lineEnd: lineEnd, reveal: .none)
    } else {
      stopAutoscroll()
      extend(to: point, reveal: .minimal)
    }
  }

  /// 自動スクロールが回っているか。
  var isAutoscrolling: Bool { link != nil }

  /// 縦にだけ伸ばすドラッグ（絵の差し込みの文の選択・行の頭の印の範囲）を点まで伸ばす。上下の外では縦にだけ自動スクロール
  /// する（どちらのドラッグも横に送らない）。
  private func dragVertically(_ event: NSEvent, in view: NSView) {
    guard let surface else { return }
    point = local(event.locationInWindow, in: view)
    if point.y < surface.topInset {
      autoscroll(.above(surface.topInset - point.y))
    } else if point.y > view.bounds.height {
      autoscroll(.below(point.y - view.bounds.height))
    } else {
      stopAutoscroll()
      extendVerticalDrag(to: point)
    }
  }

  func mouseUp(_ event: NSEvent, in view: NSView) -> String? {
    stopAutoscroll()
    defer { drag = nil }
    if case .candidate(let offset, let upstream, _) = drag {
      site?.editor.select(CursorList(Cursor(offset, upstream: upstream)), reveal: .minimal)
      return nil
    }
    if releasePress(at: local(event.locationInWindow, in: view)) { return nil }
    guard case .link(let linkHit, let down) = drag, let surface else { return nil }
    guard Self.moved(event, from: down) <= Self.clickSlop,
      surface.link(at: local(event.locationInWindow, in: view)) == linkHit
    else { return nil }
    return linkHit.raw
  }

  /// 押した位置（窓の座標）から動いた距離。
  private static func moved(_ event: NSEvent, from down: NSPoint) -> CGFloat {
    hypot(event.locationInWindow.x - down.x, event.locationInWindow.y - down.y)
  }

  /// 窓の座標の点を、押している面の座標にしたもの（→ `MetalTextSurface.local`）。
  func local(_ windowPoint: NSPoint, in view: NSView) -> CGPoint {
    let point = view.convert(windowPoint, from: nil)
    return surface?.local(point) ?? point
  }

  /// 押している間に窓から外れた（mouse-up が届かない）。
  func cancel() {
    stopAutoscroll()
    if case .leadingMark = drag { surface?.releaseLeadingMark() }
    if case .numberSelect = drag { surface?.releaseNumberSelect() }
    drag = nil
    others = []
    moving = nil
  }

  // MARK: - 伸ばす

  /// 行を改行まで選ぶ（単位は行）。
  private static func line(_ row: Int, _ text: TextRope) -> Cursor {
    let range = NSRange(
      location: text.lineStart(row), length: text.lineEnd(row) - text.lineStart(row))
    return Cursor(selectionStart: range, unit: .line, position: NSMaxRange(range))
  }

  /// 起点の範囲と単位を保って、当たった場所まで伸ばす。
  private static func extend(_ cursor: Cursor, to hit: PointerHit, _ text: TextRope) -> Cursor {
    switch cursor.unit {
    case .character: return cursor.moved(to: hit.offset, extending: true, upstream: hit.upstream)
    case .word:
      return EditCommands.extendByWord(cursor, to: hit.offset, upstream: hit.upstream, text)
    case .line: return EditCommands.extendByLine(cursor, toRow: hit.row, text)
    }
  }

  /// 点の下まで伸ばす。`lineEnd` を与えれば、点の行の行末（true）か、点の段の頭（false。折り返さない行では行頭）まで。
  func extend(
    to point: CGPoint, position: SIMD2<Double>? = nil, lineEnd: Bool? = nil, reveal: Reveal
  ) {
    guard let site, let drag, let moving, let content = site.currentContent,
      var hit = site.hit(point, position: position)
    else { return }
    guard content.version == version else { return cancel() }
    let text = content.text
    if let lineEnd { hit = Self.edge(of: hit, lineEnd: lineEnd, text, site.surface.rows) }
    if case .numbers = drag {
      self.moving = EditCommands.extendByLine(moving, toRow: hit.row, text)
    } else {
      self.moving = Self.extend(moving, to: hit, text)
    }
    place(reveal: reveal)
  }
}
