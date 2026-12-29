import AppKit
import OrbeEditorCore
import QuartzCore
import simd

struct Transaction {
  var marks: LineMarks?
  var writes: [@Sendable (inout FrameMaterial) -> Void] = []
  var reveal = Reveal.none
  var revealing: NSRange?
  var revealingUpstream = false
  var revealSite: EditingSite?
  var revealingRows: (from: RowPosition, to: RowPosition)?
  var revealingZone: ZoneSpan?
  var revealsRange: Bool { revealingRows != nil || revealingZone != nil }
  var glide: ScrollGlide?
  var scrollTo = ScrollRequest()
  var keystroke: Double?
  var anchor: RowLayout?
  var touched: [EditingSite] = []
  var held = false
  var unpaired = Unpaired()
  var leftPartner = false
  var foldsSettled = false
  var bodyInteracted = false
  let focused: Bool
  let primary: Primary
}

struct ScrollRequest {
  enum Vertical {
    case offset(Double)
    case row(RowPosition)
    case reading(ReadingPosition)
  }

  var x: Double?
  var y: Vertical?

  var isEmpty: Bool { x == nil && y == nil }
}

extension MetalTextSurface {
  var currentContent: SurfaceContent? { bodySite.currentContent }

  var currentLineCount: Int { bodySite.currentLineCount }

  func transact(
    scrollTo: SIMD2<Double>? = nil, keystroke: Double? = nil, _ body: () -> Void = {}
  ) {
    let opens = transaction == nil
    if opens {
      openTransaction()
      SurfaceTransactions.began()
    }
    if let scrollTo {
      transaction?.scrollTo.x = scrollTo.x
      transaction?.scrollTo.y = .offset(scrollTo.y)
    }
    if let keystroke { transaction?.keystroke = keystroke }
    body()
    guard opens else { return }
    SurfaceTransactions.finished(self)
  }

  func write(_ body: @escaping @Sendable (inout FrameMaterial) -> Void) {
    transact { transaction?.writes.append(body) }
  }

  var bodyFocused: Bool { focused && primary == .body }

  func openTransaction() {
    transaction = Transaction(focused: focused, primary: primary)
    bodySite.change = SiteChange(bodySite.editor)
  }

  func discardTransaction() {
    transaction = nil
    bodySite.change = nil
  }

  func closeTransaction() -> Transaction? {
    guard let finished = transaction else { return nil }
    transaction = nil
    return finished
  }

  func settleLayout(
    _ finished: Transaction, rewrapped: RowLayout?, partner: PartnerRows?, shown: StackShownCache
  ) -> SettledLayout? {
    guard let change = bodySite.change else { return nil }
    let span =
      finished.reveal == .none
      ? nil
      : finished.revealSite?.revealSpan(
        finished.revealing, upstream: finished.revealingUpstream, rows: finished.revealingRows,
        zone: finished.revealingZone)
    editor.noteTransaction(
      from: change.cursors, edited: change.edited, restored: change.restoresCursors)
    if change.remeasure, let content = change.content { pending.remeasure = content.version }
    let lineCount = currentLineCount
    settleRows(
      finished, lineCount: lineCount, rewrapped: rewrapped, partner: partner, shown: shown)
    pending.limits = limits(lineCount: lineCount)
    let layout = PointerLayout(rows: rows.version, lineCount: lineCount, targets: pointerTargets)
    let reshaped = layout != pointerLayout
    pointerLayout = layout
    return SettledLayout(finished: finished, change: change, span: span, reshaped: reshaped)
  }

  func settleScrollAndWrites(_ settled: SettledLayout, shown: StackShownCache) -> Announcement {
    let finished = settled.finished
    let change = settled.change
    let p = position(after: finished, span: settled.span, text: currentContent?.text, shown: shown)
    if let span = settled.span, finished.revealsRange {
      let target = revealTarget(finished, span: span, lineCount: currentLineCount)
      stack?.reveal(at: p, from: self, target: target, glide: finished.glide)
    } else if let p {
      stack?.place(p, from: self)
    }
    if let content = change.content { pending.content = content }
    bodySite.change = nil
    let cursors = editor.state.cursors
    let composing = editor.isComposing || change.composing
    let refocused = focused != finished.focused || primary != finished.primary
    let restarts =
      change.edited || cursors != change.cursors || composing || refocused
    pending.writes.append(bodyWrite(change, finished, restarts: restarts))
    commitFields(finished, refocused: refocused)
    flushLater()
    let selectionChanged =
      cursors.selections != change.cursors.selections
      || editor.state.continuation != change.continuation
    return Announcement(
      selectionChanged: selectionChanged,
      composing: composing || primarySite?.editor.isComposing == true,
      bodyInteracted: finished.bodyInteracted, reshaped: settled.reshaped)
  }

  private func revealTarget(_ finished: Transaction, span: Range<Double>, lineCount: Int)
    -> SurfaceAnchor.Target
  {
    if let zone = finished.revealingZone { return .zone(zone.zone) }
    let y = span.lowerBound * rows.lineHeight
    if case .block(let block) = rows.item(atY: y) {
      switch rows.contents[block] {
      case .zone(let id), .gap(let id): return .zone(id)
      case .lines, .rowBand: break
      }
    }
    if let from = finished.revealingRows?.from, from.offset == .min || from.offset == .max {
      return .position(from)
    }
    return .row(rows.lineRow(atY: y, lineCount: lineCount))
  }

  private func bodyWrite(
    _ change: SiteChange, _ finished: Transaction, restarts: Bool
  ) -> @Sendable (inout FrameMaterial) -> Void {
    let cursors = editor.state.cursors
    let caret = bodySite.caretMaterial(focused: bodyFocused, blinks: caretBlinks)
    let content = change.content
    let marks = finished.marks
    let rowEdits = change.rowEdits
    let writes = finished.writes
    let stroke = finished.keystroke
    let revealsBody = finished.reveal != .none && finished.revealSite === bodySite
    if revealsBody { revealSerial += 1 }
    let caretRange = NSRange(location: cursors.primary.position, length: 0)
    let reveal =
      revealsBody
      ? HorizontalReveal(
        range: finished.revealing ?? caretRange,
        upstream: finished.revealing == nil
          ? cursors.primary.upstream : finished.revealingUpstream,
        serial: revealSerial) : nil
    let edited = change.edited
    return { material in
      for write in writes { write(&material) }
      if let content { material.content = content }
      if let marks { material.marks = marks }
      for edit in rowEdits { material.note(edit) }
      if let stroke { material.keystrokes.append(stroke) }
      if reveal != nil || edited { material.reveal = reveal }
      let epoch = restarts ? caret.epoch : material.caret.epoch
      material.caret = caret
      material.caret.epoch = epoch
    }
  }

  private func commitFields(_ finished: Transaction, refocused: Bool) {
    let sites = refocused ? Array(fields.values) : finished.touched
    for site in sites {
      let change = site.change ?? SiteChange(site.editor)
      site.change = nil
      guard let field = site.field, site.zone != nil, let content = site.currentContent else {
        continue
      }
      site.editor.noteTransaction(
        from: change.cursors, edited: change.edited, restored: change.restoresCursors)
      var reveal: HorizontalReveal?
      if finished.revealSite === site || change.edited
        || change.cursors != site.editor.state.cursors
      {
        site.revealSerial += 1
        let caret = site.editor.state.cursors.primary.position
        reveal = HorizontalReveal(
          range: NSRange(location: caret, length: 0), serial: site.revealSerial)
      }
      let primary = self.primary == .field(field.id)
      let restarts =
        change.edited || change.cursors != site.editor.state.cursors || change.composing
        || site.editor.isComposing || refocused
      let caret = site.caretMaterial(focused: focused && primary, blinks: caretBlinks)
      let fieldMaterial = FieldMaterial(
        content: content, caret: caret, scroll: site.horizontal, reveal: reveal,
        font: field.style.font as CTFont, lineHeight: field.style.lineHeight,
        baseline: site.baseline, tabColumns: site.tabColumns, tabWidth: site.tabWidth,
        palette: fieldPalette(site, field))
      let serial = site.serial
      pending.writes.append { material in
        var written = fieldMaterial
        if !restarts, let epoch = material.fields[serial]?.caret.epoch {
          written.caret.epoch = epoch
        }
        if written.reveal == nil { written.reveal = material.fields[serial]?.reveal }
        material.fields[serial] = written
      }
    }
    for site in finished.touched { site.change = nil }
  }

  private func fieldPalette(_ site: EditingSite, _ field: ZoneTextField) -> FieldPalette {
    if let palette = site.palette { return palette }
    let appearance = appearance
    let style = field.style
    let palette = FieldPalette(
      text: InkColor(style.textColor, appearance: appearance, space: space, scale: scale),
      caret: FrameColor(style.caretColor, appearance: appearance, space: space),
      selection: FrameColor(style.selectionColor, appearance: appearance, space: space),
      inactiveSelection: FrameColor(
        style.inactiveSelectionColor, appearance: appearance, space: space))
    site.palette = palette
    return palette
  }

  private func settleRows(
    _ finished: Transaction, lineCount: Int, rewrapped: RowLayout?, partner: PartnerRows?,
    shown: StackShownCache
  ) {
    if let before = finished.anchor ?? rewrapped, finished.scrollTo.y == nil {
      keepFirstVisibleLine(from: before, lineCount: lineCount, partner: partner, shown: shown)
      stack?.shiftRevealed(from: self) { anchor, visibleTopY, viewportHeight in
        shift(
          of: &anchor, from: before, partner: partner, visibleTopY: visibleTopY,
          viewportHeight: viewportHeight)
      }
    }
    guard rows.version != writtenRows else { return }
    writtenRows = rows.version
    let rows = rows
    pending.writes.append { $0.rows = rows }
  }

  func announce(_ announcement: Announcement, shown: StackShownCache) {
    if announcement.selectionChanged { delegate?.surfaceDidChangeSelection(self) }
    refreshViewport(in: shown)
    if announcement.composing { inputMethodCoordinatesDidChange() }
    if announcement.bodyInteracted { stack?.bodyDidInteract(on: self) }
    if announcement.reshaped, let place, let stack {
      place.refreshPointerNow(reusing: place.viewIfLoaded != nil ? shown.shown(of: stack) : nil)
    }
  }

  func inputMethodCoordinatesDidChange() {
    primarySite?.inputMethodCoordinatesDidChange()
  }
}

struct PartnerRows {
  let before: RowLayout
  let now: RowLayout
}

struct SettledLayout {
  let finished: Transaction
  let change: SiteChange
  let span: Range<Double>?
  let reshaped: Bool
}

struct Announcement {
  var selectionChanged: Bool
  var composing: Bool
  var bodyInteracted: Bool
  var reshaped: Bool
}

struct PointerLayout: Equatable {
  let rows: Int
  let lineCount: Int
  let targets: Int
}

struct ZoneSpan {
  let zone: ObjectIdentifier
  let top: CGFloat
  let bottom: CGFloat
}
