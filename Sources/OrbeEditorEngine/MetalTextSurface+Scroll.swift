import AppKit
import OrbeEditorCore
import QuartzCore
import simd

extension MetalTextSurface {
  func userDidInput() {
    stack?.userDidInput()
    delegate?.surfaceDidReceiveUserInput(self)
  }

  var viewportLines: (first: CGFloat, visible: CGFloat) {
    let (position, limits) = scrollState()
    guard limits.viewport.y > 0, let text = currentContent?.text else { return (0, 0) }
    return limits.viewportLines(at: position, rows: rows, lineCount: text.lineCount)
  }

  var contentLines: CGFloat {
    CGFloat(rows.contentLines(lineCount: currentContent?.text.lineCount ?? 1))
  }

  func scroll(toFirstLine line: CGFloat) {
    guard let text = currentContent?.text else { return }
    let last = rows.lastUnit(lineCount: text.lineCount)
    let clamped = min(max(0, Double(line)), last)
    transact { transaction?.scrollTo.y = .offset(clamped * Double(config.lineHeight)) }
  }

  func scroll(toX x: CGFloat) {
    transact { transaction?.scrollTo.x = Double(x) }
  }

  func reveal(_ range: NSRange, policy: TextReveal) {
    bodySite.transact(reveal: .showing(policy), of: range)
  }

  func scroll(to position: RowPosition) {
    transact { transaction?.scrollTo.y = .row(position) }
  }

  var readingPosition: ReadingPosition {
    guard let text = currentContent?.text else { return ReadingPosition(offset: 0) }
    return (transaction?.anchor ?? rows).reading(of: viewport.top, in: text)
  }

  func scroll(to reading: ReadingPosition) {
    transact { transaction?.scrollTo.y = .reading(reading) }
  }

  func lineRow(of position: RowPosition) -> LineRow { rows.lineRow(of: position) }

  func position(ofLineRow row: LineRow) -> RowPosition { rows.position(ofLineRow: row) }

  func reveal(from: RowPosition, to: RowPosition, policy: TextReveal, motion: ScrollMotion) {
    guard let text = currentContent?.text else { return }
    let head = text.lineStart(min(max(0, from.line), text.lineCount - 1))
    bodySite.transact(
      reveal: .showing(policy), of: NSRange(location: head, length: 0),
      glide: place?.resolveGlide(motion)
    ) {
      transaction?.revealingRows = (from, to)
    }
  }

  func reveal(
    _ zone: SurfaceZone, from top: CGFloat, to bottom: CGFloat, policy: TextReveal,
    motion: ScrollMotion
  ) {
    guard let text = currentContent?.text, let block = rows.block(ofZone: ObjectIdentifier(zone))
    else { return }
    let line = min(max(0, rows.boundaries[block]), text.lineCount - 1)
    bodySite.transact(
      reveal: .showing(policy), of: NSRange(location: text.lineStart(line), length: 0),
      glide: place?.resolveGlide(motion)
    ) {
      transaction?.revealingZone = ZoneSpan(zone: ObjectIdentifier(zone), top: top, bottom: bottom)
    }
  }

  func clampedScroll(_ p: SIMD2<Double>) -> SIMD2<Double> {
    stack?.clamp(p, of: self) ?? p
  }

  func place(_ p: SIMD2<Double>) {
    transact(scrollTo: p)
  }

  var scrollPosition: SIMD2<Double> { scrollState().position }

  func position(
    after transaction: Transaction, span: Range<Double>?, text: TextRope?, shown: StackShownCache
  ) -> SIMD2<Double>? {
    let view = surfaceView(in: shown)
    let now = view.position
    var p = position(transaction.scrollTo, over: now, in: text)
    let stopsGlide =
      transaction.glide == nil
      && (place?.scroll.isGliding(at: CACurrentMediaTime()) == true
        || stack?.hasPendingGlide == true)
    let lineHeight = Double(config.lineHeight)
    let policy: TextReveal
    switch transaction.reveal {
    case .none:
      return p == now && (!stopsGlide || transaction.scrollTo.isEmpty) ? nil : p
    case .showing(let shown): policy = shown
    case .page(let lines):
      if transaction.revealSite?.isBody != false { p.y += Double(lines) * lineHeight }
      policy = .minimal
    }
    guard let span else { return p == now && !stopsGlide ? nil : p }
    let current = p.y / lineHeight
    let first = policy.firstLine(
      showing: span, first: current, visible: view.limits.viewport.y / lineHeight)
    if first != current { p.y = first * lineHeight }
    return p == now && !stopsGlide ? nil : p
  }

  func position(_ request: ScrollRequest, over now: SIMD2<Double>, in text: TextRope?)
    -> SIMD2<Double>
  {
    var p = now
    if let x = request.x { p.x = x }
    switch request.y {
    case .none: break
    case .offset(let y): p.y = y
    case .row(let position): p.y = top(of: position, lineCount: text?.lineCount ?? 1)
    case .reading(let reading):
      guard let text else { break }
      p.y = top(of: rows.position(ofReading: reading, in: text), lineCount: text.lineCount)
    }
    return p
  }

  private func top(of position: RowPosition, lineCount: Int) -> Double {
    min(
      max(0, rows.unit(of: position, lineCount: lineCount)), rows.lastUnit(lineCount: lineCount))
      * Double(config.lineHeight)
  }

  func limits(lineCount: Int) -> LimitsUpdate {
    let text = config.layout(
      size: size, lineCount: lineCount, rows: rows, arrangement: arrangement
    ).text
    return LimitsUpdate(
      lastTop: rows.lastTop(lineCount: lineCount), lineHeight: Double(config.lineHeight),
      viewport: SIMD2(Double(text.width), Double(max(0, text.height - topInset))),
      cell: Double(config.cell), wraps: rows.wrapping != nil)
  }

  var surfaceLayout: SurfaceLayout {
    config.layout(
      size: size, lineCount: currentContent?.text.lineCount ?? 1, rows: rows,
      arrangement: arrangement)
  }

  func surfaceView(in shown: StackShownCache, applyingPendingPlace: Bool = true) -> SurfaceView {
    guard let stack else {
      return SurfaceView(position: .zero, clampedY: 0, limits: ScrollPhysics.Limits())
    }
    return stack.surfaceView(
      of: self, in: shown.shown(of: stack), applyingPendingPlace: applyingPendingPlace)
  }

  func refreshViewport(in shown: StackShownCache) {
    let view = surfaceView(in: shown)
    if let stack { stack.place.viewportDidRefresh(in: shown.shown(of: stack)) }
    refreshViewport(position: view.position, clampedY: view.clampedY, limits: view.limits)
  }

  func refreshViewport(position: SIMD2<Double>, clampedY: Double, limits: ScrollPhysics.Limits) {
    if let current = measureViewport(y: clampedY, limits: limits), current != viewport {
      viewport = current
      delegate?.surfaceDidChangeViewport(self)
    }
    inputMethodScrollDidChange(position)
  }

  private func inputMethodScrollDidChange(_ position: SIMD2<Double>) {
    guard position != inputMethodPosition else { return }
    inputMethodPosition = position
    guard primarySite?.editor.isComposing == true, let context = place?.viewIfLoaded?.inputContext
    else {
      return
    }
    context.invalidateCharacterCoordinates()
    context.textInputClientDidScroll()
  }

  private func measureViewport(y: Double, limits: ScrollPhysics.Limits) -> TextViewport? {
    guard limits.viewport.y > 0, let text = currentContent?.text else { return nil }
    let lineCount = text.lineCount
    let top = max(0, y)
    let height = min(rows.totalHeight(lineCount: lineCount), y + limits.viewport.y) - top
    guard height > 0 else { return .empty }
    let first = rows.item(atY: top)
    let key = ViewportLineRunsKey(
      top: top, height: height, lineCount: lineCount, rows: rows.version)
    let lines: [ClosedRange<Int>]
    if let cached = viewportLineRuns, cached.key == key {
      lines = cached.lines
    } else {
      lines =
        rows.lines(from: first, to: top + height, lineCount: lineCount)
        .map(rows.visibleRuns(in:)) ?? []
      viewportLineRuns = (key, lines)
    }
    return TextViewport(
      top: rows.position(of: first, atY: top, lineCount: lineCount),
      visibleLines: CGFloat(height / limits.lineHeight), lines: lines)
  }
}

struct ViewportLineRunsKey: Equatable {
  var top: Double
  var height: Double
  var lineCount: Int
  var rows: Int
}
