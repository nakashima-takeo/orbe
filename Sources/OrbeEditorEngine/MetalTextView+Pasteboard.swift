import AppKit
import OrbeEditorCore

/// コピー・カット・ペースト（VS Code の既定）、サービス、右クリックのメニュー。どれも主の場で動き、IME 以外の入口なので、
/// 先に変換を確定してから動く（何も動かさない右クリックを除く → `menuAnswered`）。
extension MetalTextView {
  /// 行ごと写した印（Orbe の型。中身は空）。
  static let entireLineType = NSPasteboard.PasteboardType("dev.orbe.editor.line")
  /// 写した断片（Orbe の型。選択を 2 つ以上写したときの、文書の順の文字列の列）。他のアプリが書けば型ごと消えるので、
  /// 古い断片を取り違えない。
  static let piecesType = NSPasteboard.PasteboardType("dev.orbe.editor.pieces")

  // MARK: - コピー・カット・ペースト

  /// 選択を写す。選択が空ならキャレットの行を写し、行ごと写した印を付ける。選択を 2 つ以上写せば断片も載せる。色の付く
  /// 文書で、写したものが本文の 1 つの範囲（選択 1 つか、選択が空のときの 1 行）で 64KB 未満なら、構文色付きの HTML も
  /// 載せる。主が選べる文（絵の差し込みの文か、面の並びが描く絵の文）なら、選んだまとまりの文の部分を平文で写す（折り
  /// 返しで改行は入らない。選択が空なら何もしない）。
  @objc func copy(_ sender: Any?) {
    command {
      guard zoneTextIsPrimary else { return writeCopy() }
      guard let text = zoneSelectedText else { return }
      pasteboard.declareTypes([.string], owner: nil)
      pasteboard.setString(text, forType: .string)
    }
  }

  /// 写してから消す。選択が空なら行を消す。主の場が読むだけなら何もしない。
  @objc func cut(_ sender: Any?) {
    guard editable else { return }
    command {
      surface?.transact {
        writeCopy()
        surface?.primarySite?.editor.perform(.cut)
      }
    }
  }

  /// 平文を貼る（Finder でコピーしたファイルならパス）。改行は文書の作法へ揃え、行ごと写した文字列は条件が揃えば行の上へ
  /// 入れ、写した断片か行の数がカーソルの数と同じなら 1 つずつ配る。RTF と HTML は読まない。
  @objc func paste(_ sender: Any?) {
    guard let surface, let site = surface.primarySite else { return }
    let editor = site.editor
    command {
      surface.transact {
        editor.finishComposition(.commit, interacted: true)
        if let host = surface.host, let urls = fileURLs(on: pasteboard) {
          editor.perform(.paste(host.insertionText(forFiles: urls), entireLine: false))
          return
        }
        guard let string = pasteboard.string(forType: .string) else { return }
        editor.perform(
          .paste(
            string, entireLine: pasteboard.availableType(from: [Self.entireLineType]) != nil,
            pieces: pasteboard.propertyList(forType: Self.piecesType) as? [String]))
      }
    }
  }

  /// ペーストと同じ（書式を持たないので揃える書式が無い）。
  @objc func pasteAsPlainText(_ sender: Any?) {
    paste(sender)
  }

  /// 貼れるもの（平文かファイル）があるか。
  var canPaste: Bool {
    pasteboard.availableType(from: [.string]) != nil || fileURLs(on: pasteboard) != nil
  }

  private func writeCopy() {
    guard let surface, let site = surface.primarySite else { return }
    site.editor.finishComposition(.commit, interacted: true)
    guard let content = site.currentContent else { return }
    let copied = ClipboardText.copy(
      site.editor.state.cursors, content.text, lineBreak: site.lineBreak)
    let html = copied.range.flatMap { range in
      site.isBody
        ? HTMLCopy.html(content.text, range, roles: content.roles, style: surface.htmlStyle()) : nil
    }
    var types: [NSPasteboard.PasteboardType] = [.string]
    if copied.entireLine { types.append(Self.entireLineType) }
    if copied.pieces != nil { types.append(Self.piecesType) }
    if html != nil { types.append(.html) }
    pasteboard.declareTypes(types, owner: nil)
    pasteboard.setString(copied.text, forType: .string)
    if copied.entireLine { pasteboard.setData(Data(), forType: Self.entireLineType) }
    if let pieces = copied.pieces { pasteboard.setPropertyList(pieces, forType: Self.piecesType) }
    // 文字コードの指定が無いと、Cocoa のリッチテキストの貼り先は HTML を UTF-8 でなく読んで化ける（Chromium と同じく、
    // 書く側で前に置く）。
    if let html { pasteboard.setString("<meta charset='utf-8'>" + html, forType: .html) }
  }

  /// ペーストボードのファイルの URL（無ければ nil）。
  func fileURLs(on pasteboard: NSPasteboard) -> [URL]? {
    let urls =
      pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      as? [URL] ?? []
    return urls.isEmpty ? nil : urls
  }

  // MARK: - サービス

  /// 平文を送る（選択があるとき）と受ける（主が編集の場のとき）。選べる文が主の間は送るだけ。
  override func validRequestor(
    forSendType sendType: NSPasteboard.PasteboardType?,
    returnType: NSPasteboard.PasteboardType?
  ) -> Any? {
    let selected =
      zoneTextIsPrimary
      ? zoneSelectedText != nil
      : (surface?.primarySite?.editor.state.cursors.primary.selection.length ?? 0) > 0
    let sends = sendType == nil || (sendType == .string && selected)
    let returns = returnType == nil || (returnType == .string && editable)
    guard sends, returns, sendType != nil || returnType != nil else {
      return super.validRequestor(forSendType: sendType, returnType: returnType)
    }
    return self
  }

  // MARK: - 右クリック

  /// 右クリック・⌃クリックのメニュー（項目は載せる側か絵が、押した所の事実から決める）。面の並びが描く絵と絵の差し込みの
  /// 上では、何も動かさずに先に絵に問う（→ `menuAnswered`）。絵が答えなければ、選べる文の上でだけ、選択の外なら押した点を
  /// 選んで、その文のメニューを出す。本文と入力欄は、先に変換を確定し、焦点を取り、点の下の行き先を主にする——選択の外で
  /// 押せばキャレットをそこへ動かし、選択の中（両端を含む）なら選択を保つ。行番号の列と git ガターは、選択の行の外で押せば
  /// その行を選ぶ（行番号で選べる変更行の番号の列なら、行の先頭へキャレットを置く）。本文と行番号の列の、行番号で選んだ行の
  /// 上では、選択を保たずにキャレットを置く（→ `placeBodySelection`）。絵の差し込みの押せる場所には、選んでいる文の上の
  /// リンクを除いて、メニューを出さない。右クリックは、押下と同じくどこを押しても利用者の操作として知らせるが、本文への
  /// 利用者操作（→ `SurfaceStackDelegate.stack(_:didInteractWithBodyOf:)`）には数えない。
  override func menu(for event: NSEvent) -> NSMenu? {
    clearHoveredLink()
    let viewPoint = convert(event.locationInWindow, from: nil)
    userDidInput(on: place?.surface(at: viewPoint))
    guard overview.area(at: viewPoint) == nil, let place else { return nil }
    if let menu = stackZoneMenu(at: viewPoint, in: place) { return menu }
    if let found = place.stack.text(at: viewPoint) { return stackTextMenu(for: found, in: place) }
    guard let surface = place.surface(at: viewPoint), let host = surface.host else { return nil }
    let point = surface.local(viewPoint)
    switch surface.target(at: point) {
    case .leadingMark, .foldBand, .rowBand, .gutterButton, .gutterSpace:
      return nil
    case .button(let entry, _):
      return zoneMenu(at: point, of: entry, on: surface, in: place, onlyOnSelection: true)
    case .zoneText(let entry, _, _), .zoneSpace(let entry):
      return zoneMenu(at: point, of: entry, on: surface, in: place)
    case .field(let site):
      takeKey(surface, in: place) {
        if let field = site.field { surface.setPrimary(.field(field.id)) }
        placeSelection(at: point, in: site)
      }
      return Self.contextMenu(from: host, for: .field, on: surface)
    case .body:
      return bodyMenu(at: point, on: surface, in: place, selectsLine: true)
    case .numberSelect:
      return bodyMenu(at: point, on: surface, in: place, selectsLine: false)
    }
  }

  /// 変換を確定し、焦点を取り、面 `surface` をキーの行き先にしてから、`body` で主と選択を置く。
  private func takeKey(
    _ surface: MetalTextSurface, in place: SurfacePlace, _ body: () -> Void
  ) {
    surface.input {
      self.surface?.primarySite?.editor.finishComposition(.commit)
      window?.makeFirstResponder(self)
      place.stack.makeKey(surface)
      body()
    }
  }

  /// 本文を主にし、選択を置いてから（→ `placeBodySelection`）出す、本文のメニュー。
  private func bodyMenu(
    at point: CGPoint, on surface: MetalTextSurface, in place: SurfacePlace, selectsLine: Bool
  ) -> NSMenu? {
    takeKey(surface, in: place) {
      surface.setPrimary(.body)
      placeBodySelection(at: point, in: surface, selectsLine: selectsLine)
    }
    guard let host = surface.host, let body = bodyMenuTarget(at: point, in: surface) else {
      return nil
    }
    return Self.contextMenu(from: host, for: .body(body), on: surface)
  }

  /// 本文の場の今の選択と、点 `point` の下の事実（写しが無ければ nil）。
  private func bodyMenuTarget(at point: CGPoint, in surface: MetalTextSurface)
    -> SurfaceMenuTarget.Body?
  {
    let site = surface.bodySite
    guard let text = site.currentContent?.text else { return nil }
    let selection = site.editor.state.cursors.primary.selection
    let area = site.hit(point)?.area
    let pressed = surface.pressedRow(at: point)
    return SurfaceMenuTarget.Body(
      isOnLineNumbers: area == .numbers || area == .marks, rows: text.rows(of: selection),
      selection: selection,
      word: selection.length == 0 ? EditCommands.regularWord(at: selection.location, text) : nil,
      link: surface.link(at: point)?.raw, canPaste: site.isEditable && canPaste,
      pressedRow: pressed?.row, numberSelectGroup: pressed?.group)
  }

  /// 絵 `entry` が自分で答える、絵の中の点 `point` のメニュー（絵が答えなければ、何も動かさずに nil）。`selection` は、その絵の
  /// 中の今の選択。選んでいる文が対象に入るときだけ、変換を確定し、焦点を取り、`takePrimary` で主をその文にする。入らなければ
  /// 何も動かさず、サービスの項目も足させない（足すと、焦点のある view の選択が対象に見える）。
  private func menuAnswered(
    by entry: ZoneEntry, at point: CGPoint, selection: ZoneMenuSelection?, in place: SurfacePlace,
    takePrimary: () -> Void
  ) -> NSMenu? {
    guard let answer = entry.zone.menu(at: point, selection: selection) else { return nil }
    if answer.includesSelection {
      place.inputScope {
        self.surface?.primarySite?.editor.finishComposition(.commit)
        window?.makeFirstResponder(self)
        takePrimary()
      }
    } else {
      answer.menu.allowsContextMenuPlugIns = false
    }
    answer.menu.automaticallyInsertsWritingToolsItems = false
    return answer.menu
  }

  /// 絵の差し込み `entry` の上の点 `point`（面の座標）のメニュー。絵が答えなければ、選べる文の上でだけ、選択の外なら押した点を
  /// 選んで主を絵の差し込みの文にし、その文のメニューを返す。`onlyOnSelection` なら、選んでいる文の上でなければ、絵に問わずに
  /// nil。
  private func zoneMenu(
    at point: CGPoint, of entry: ZoneEntry, on surface: MetalTextSurface, in place: SurfacePlace,
    onlyOnSelection: Bool = false
  ) -> NSMenu? {
    let zone = ObjectIdentifier(entry.zone)
    guard let local = surface.zonePoint(point, in: zone) else { return nil }
    let selection = surface.zoneSelection.flatMap {
      $0.zone == zone ? $0.menuSelection(at: local, in: entry.hits) : nil
    }
    if onlyOnSelection, selection?.containsPoint != true { return nil }
    let answered = menuAnswered(by: entry, at: local, selection: selection, in: place) {
      place.stack.makeKey(surface)
    }
    if let answered { return answered }
    guard let host = surface.host, let (text, offset) = entry.hits.text(at: local) else {
      return nil
    }
    takeKey(surface, in: place) {
      if surface.zoneSelection?.contains(zone: zone, text: text, offset: offset) != true {
        surface.beginZoneSelection(entry, text: text, offset: offset, clicks: 1, extending: false)
      }
      surface.setPrimary(.zoneText)
    }
    return Self.contextMenu(from: host, for: .zoneText, on: surface)
  }

  /// 並びが描く絵が自分で答えるメニュー（絵の上でないか、絵が答えなければ、何も動かさずに nil）。
  private func stackZoneMenu(at viewPoint: CGPoint, in place: SurfacePlace) -> NSMenu? {
    let stack = place.stack
    guard let (entry, point) = stack.entry(of: stack.hit(at: viewPoint)) else { return nil }
    let selection = stack.textSelection.flatMap {
      $0.zone == ObjectIdentifier(entry.zone) ? $0.menuSelection(at: point, in: entry.hits) : nil
    }
    return menuAnswered(by: entry, at: point, selection: selection, in: place) {
      place.stackTextDidTakePrimary()
    }
  }

  /// 並びが描く絵の選べる文の上での右クリック——並び（無ければキーの行き先の面）を載せる側が無ければ何も出さず、あれば
  /// 変換を確定し、焦点を取り、選択の外なら押した点を選んで主を並びの絵の文にし、選べる文のメニューを返す。
  private func stackTextMenu(
    for found: (entry: ZoneEntry, spot: (text: AnyHashable, offset: Int)), in place: SurfacePlace
  ) -> NSMenu? {
    guard let host = place.stack.host ?? place.keySurface?.host else { return nil }
    place.inputScope {
      self.surface?.primarySite?.editor.finishComposition(.commit)
      window?.makeFirstResponder(self)
      if place.stack.textSelection?.contains(
        zone: ObjectIdentifier(found.entry.zone), text: found.spot.text, offset: found.spot.offset)
        != true
      {
        place.stack.beginTextSelection(
          found.entry, text: found.spot.text, offset: found.spot.offset, clicks: 1,
          extending: false)
      } else {
        place.stackTextDidTakePrimary()
      }
    }
    return Self.contextMenu(from: host, for: .zoneText, on: nil)
  }

  /// 載せる側 `host` の、面 `surface` の押した所 `target` のメニュー。Writing Tools を抑止する。
  private static func contextMenu(
    from host: any TextSurfaceHost, for target: SurfaceMenuTarget, on surface: MetalTextSurface?
  ) -> NSMenu {
    let menu = host.contextMenu(for: target, on: surface)
    menu.automaticallyInsertsWritingToolsItems = false
    return menu
  }

  /// 右クリックの点で本文の選択を置く（→ `placeSelection`）。行番号で選んだ行の上では、選択の中でも外と同じく扱い、キャレットだけを
  /// 置く——本文の選択が残ると、編集の項目だけがほかの項目と違う対象に効く。
  private func placeBodySelection(
    at point: CGPoint, in surface: MetalTextSurface, selectsLine: Bool
  ) {
    let isNumberSelected = surface.isNumberRowSelected(at: point)
    placeSelection(
      at: point, in: surface.bodySite, selectsLine: selectsLine && !isNumberSelected,
      keepsSelection: !isNumberSelected)
  }

  /// 右クリックの点で場の選択を置く。字の所は、選択の外ならキャレットをそこへ動かす。行番号の列と git ガターは、空でない
  /// 選択の行の外なら、その行を改行まで選ぶ（`selectsLine` が偽なら、行の先頭へキャレットを置く。文書の行の上でなければ
  /// 動かさない）。`keepsSelection` が偽なら、選択の中でも外と同じく扱う。
  private func placeSelection(
    at point: CGPoint, in site: EditingSite, selectsLine: Bool = true, keepsSelection: Bool = true
  ) {
    guard let hit = site.hit(point), let text = site.currentContent?.text else { return }
    let selection = site.editor.state.cursors.primary.selection
    let inside: Bool
    let cursor: Cursor
    switch hit.area {
    case .overview:
      return
    case .text:
      inside = hit.offset >= selection.location && hit.offset <= NSMaxRange(selection)
      cursor = Cursor(hit.offset, upstream: hit.upstream)
    case .numbers, .marks:
      guard hit.onLine else { return }
      inside = text.rows(of: selection).contains(hit.row)
      cursor =
        selectsLine ? MouseSelection.line(hit.row, text) : Cursor(text.lineStart(hit.row))
    }
    if selection.length == 0 || !inside || !keepsSelection {
      site.editor.select(CursorList(cursor), reveal: .none)
    }
  }

  /// AppKit が開く直前に足す項目のうち、AutoFill を取り除く（Writing Tools はメニューに足させない。サービスは残す）。
  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)
    for item in menu.items.reversed() where Self.isAutoFill(item) {
      menu.removeItem(item)
    }
  }

  /// AutoFill の項目か（公開の識別子が無いので、AppKit が付ける識別子と操作の名前で見分ける）。
  private static func isAutoFill(_ item: NSMenuItem) -> Bool {
    let names = [item.identifier?.rawValue, item.action.map(NSStringFromSelector)].compactMap { $0 }
    return names.contains { $0.localizedCaseInsensitiveContains("autofill") }
  }
}

extension MetalTextView: @preconcurrency NSServicesMenuRequestor {
  /// サービスへ選択の平文を渡す（主が選べる文なら、選んだその文）。
  func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
    userDidInput(on: surface)
    if zoneTextIsPrimary {
      guard types.contains(.string), let text = zoneSelectedText else { return false }
      pboard.declareTypes([.string], owner: nil)
      return pboard.setString(text, forType: .string)
    }
    guard let surface, let site = surface.primarySite, types.contains(.string),
      let text = site.currentContent?.text
    else { return false }
    if site.editor.isComposing {
      surface.inputScope { site.editor.finishComposition(.commit, interacted: true) }
    }
    let selection = site.editor.state.cursors.primary.selection
    guard selection.length > 0 else { return false }
    pboard.declareTypes([.string], owner: nil)
    return pboard.setString(text.substring(selection), forType: .string)
  }

  /// サービスが返した平文で主の場の選択を置き換える（前後で区切る。主が選べる文か読むだけの場なら受けない）。
  func readSelection(from pboard: NSPasteboard) -> Bool {
    guard let site = surface?.primarySite, site.isEditable,
      let string = pboard.string(forType: .string)
    else { return false }
    command { site.editor.perform(.paste(string, entireLine: false)) }
    return true
  }
}
