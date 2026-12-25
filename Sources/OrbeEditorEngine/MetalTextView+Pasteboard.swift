import AppKit
import OrbeEditorCore

extension MetalTextView {
  static let entireLineType = NSPasteboard.PasteboardType("dev.orbe.editor.line")
  static let piecesType = NSPasteboard.PasteboardType("dev.orbe.editor.pieces")

  @objc func copy(_ sender: Any?) {
    command {
      guard zoneTextIsPrimary else { return writeCopy() }
      guard let text = zoneSelectedText else { return }
      pasteboard.declareTypes([.string], owner: nil)
      pasteboard.setString(text, forType: .string)
    }
  }

  @objc func cut(_ sender: Any?) {
    guard editable else { return }
    command {
      surface?.transact {
        writeCopy()
        surface?.primarySite?.editor.perform(.cut)
      }
    }
  }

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

  @objc func pasteAsPlainText(_ sender: Any?) {
    paste(sender)
  }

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
    if let html { pasteboard.setString("<meta charset='utf-8'>" + html, forType: .html) }
  }

  func fileURLs(on pasteboard: NSPasteboard) -> [URL]? {
    let urls =
      pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      as? [URL] ?? []
    return urls.isEmpty ? nil : urls
  }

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

  private static func contextMenu(
    from host: any TextSurfaceHost, for target: SurfaceMenuTarget, on surface: MetalTextSurface?
  ) -> NSMenu {
    let menu = host.contextMenu(for: target, on: surface)
    menu.automaticallyInsertsWritingToolsItems = false
    return menu
  }

  private func placeBodySelection(
    at point: CGPoint, in surface: MetalTextSurface, selectsLine: Bool
  ) {
    let isNumberSelected = surface.isNumberRowSelected(at: point)
    placeSelection(
      at: point, in: surface.bodySite, selectsLine: selectsLine && !isNumberSelected,
      keepsSelection: !isNumberSelected)
  }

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

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)
    menu.removeAutoFillItems()
  }
}

extension MetalTextView: @preconcurrency NSServicesMenuRequestor {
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

  func readSelection(from pboard: NSPasteboard) -> Bool {
    guard let site = surface?.primarySite, site.isEditable,
      let string = pboard.string(forType: .string)
    else { return false }
    command { site.editor.perform(.paste(string, entireLine: false)) }
    return true
  }
}
