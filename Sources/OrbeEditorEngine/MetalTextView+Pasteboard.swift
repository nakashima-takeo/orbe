import AppKit
import OrbeEditorCore

/// コピー・カット・ペースト（VS Code の既定）、サービス、右クリックのメニュー。どれも主の場で動き、IME 以外の入口なので、
/// 先に変換を確定してから動く。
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
    guard !zoneTextIsPrimary else {
      guard let text = zoneSelectedText else { return }
      pasteboard.declareTypes([.string], owner: nil)
      pasteboard.setString(text, forType: .string)
      return
    }
    surface?.inputScope { writeCopy() }
  }

  /// 写してから消す。選択が空なら行を消す。主の場が読むだけなら何もしない。
  @objc func cut(_ sender: Any?) {
    guard editable else { return }
    surface?.input {
      writeCopy()
      surface?.primarySite?.editor.perform(.cut)
    }
  }

  /// 平文を貼る（Finder でコピーしたファイルならパス）。改行は文書の作法へ揃え、行ごと写した文字列は条件が揃えば行の上へ
  /// 入れ、写した断片か行の数がカーソルの数と同じなら 1 つずつ配る。RTF と HTML は読まない。
  @objc func paste(_ sender: Any?) {
    guard let surface, let site = surface.primarySite else { return }
    let editor = site.editor
    surface.input {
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

  /// 右クリック・⌃クリックのメニュー（項目は載せる側が、押した所の事実から決める）。先に変換を確定し、焦点を取り、点の下の
  /// 行き先を主にする。本文と入力欄は、選択の外で押せばキャレットをそこへ動かし、選択の中（両端を含む）なら選択を保つ。
  /// 行番号の列と git ガターは、選択の行の外で押せばその行を選ぶ。絵の差し込みと面の並びの絵の選べる文は、選択の外で押せば
  /// 押した点を選ぶ。絵の差し込みの、ほかに当たらない所は本文を主にするだけ。押せる場所にはメニューを出さない。
  override func menu(for event: NSEvent) -> NSMenu? {
    clearHoveredLink()
    let viewPoint = convert(event.locationInWindow, from: nil)
    guard overview.area(at: viewPoint) == nil else { return nil }
    if let place, let found = place.stack.text(at: viewPoint) {
      return stackTextMenu(for: found, in: place)
    }
    guard let surface = place?.surface(at: viewPoint), let host = surface.host else { return nil }
    let point = surface.local(viewPoint)
    let target = surface.target(at: point)
    switch target {
    case .button, .leadingMark, .foldBand, .rowBand, .gutterButton, .gutterSpace, .numberSelect:
      return nil
    case .body, .field, .zoneText, .zoneSpace:
      break
    }
    surface.input {
      self.surface?.primarySite?.editor.finishComposition(.commit)
      window?.makeFirstResponder(self)
      place?.press(surface, target)
      switch target {
      case .body:
        surface.setPrimary(.body)
        placeSelection(at: point, in: surface.bodySite)
      case .field(let site):
        if let field = site.field { surface.setPrimary(.field(field.id)) }
        placeSelection(at: point, in: site)
      case .zoneText(let entry, let text, let offset):
        if surface.zoneSelection?.contains(
          zone: ObjectIdentifier(entry.zone), text: text, offset: offset) != true
        {
          surface.beginZoneSelection(entry, text: text, offset: offset, clicks: 1, extending: false)
        }
        surface.setPrimary(.zoneText)
      case .zoneSpace:
        surface.setPrimary(.body)
      case .button, .leadingMark, .foldBand, .rowBand, .gutterButton, .gutterSpace, .numberSelect:
        break
      }
    }
    switch surface.primary {
    case .field: return Self.contextMenu(from: host, for: .field)
    case .zoneText: return Self.contextMenu(from: host, for: .zoneText)
    case .body:
      guard let body = bodyMenuTarget(at: point, in: surface) else { return nil }
      return Self.contextMenu(from: host, for: .body(body))
    }
  }

  /// 本文の場の今の選択と、点 `point` の下の事実（写しが無ければ nil）。
  private func bodyMenuTarget(at point: CGPoint, in surface: MetalTextSurface)
    -> SurfaceMenuTarget.Body?
  {
    let site = surface.bodySite
    guard let text = site.currentContent?.text else { return nil }
    let selection = site.editor.state.cursors.primary.selection
    let area = site.hit(point)?.area
    return SurfaceMenuTarget.Body(
      isOnLineNumbers: area == .numbers || area == .marks, rows: text.rows(of: selection),
      selection: selection,
      word: selection.length == 0 ? EditCommands.regularWord(at: selection.location, text) : nil,
      link: surface.link(at: point)?.raw, canPaste: site.isEditable && canPaste)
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
    return Self.contextMenu(from: host, for: .zoneText)
  }

  /// 載せる側 `host` の、押した所 `target` のメニュー。Writing Tools を抑止する。
  private static func contextMenu(from host: any TextSurfaceHost, for target: SurfaceMenuTarget)
    -> NSMenu
  {
    let menu = host.contextMenu(for: target)
    menu.automaticallyInsertsWritingToolsItems = false
    return menu
  }

  /// 右クリックの点で場の選択を置く。字の所は、選択の外ならキャレットをそこへ動かす。行番号の列と git ガターは、空でない
  /// 選択の行の外なら、その行を改行まで選ぶ（文書の行の上でなければ動かさない）。
  private func placeSelection(at point: CGPoint, in site: EditingSite) {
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
      cursor = MouseSelection.line(hit.row, text)
    }
    site.markBodyInteracted()
    if selection.length == 0 || !inside {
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
    guard let surface, let site = surface.primarySite, site.isEditable,
      let string = pboard.string(forType: .string)
    else { return false }
    surface.inputScope { site.editor.perform(.paste(string, entireLine: false)) }
    return true
  }
}
