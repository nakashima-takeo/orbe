import AppKit
import OrbeEditorCore
import QuartzCore
import simd

/// スクロール——main の操作（区間を見せる・俯瞰の操作で決めた位置）と、取引の終わりに当てる見せ方（指の出来事とスクロールだけのキーは並びが受ける）。
/// 位置は載っている並びのもので、載っていない面への位置の操作は何もしない。
extension MetalTextSurface {
  /// 利用者が面を操作したことを、載っている並びと、面の受け手へ知らせる。
  func userDidInput() {
    stack?.userDidInput()
    delegate?.surfaceDidReceiveUserInput(self)
  }

  /// 先頭に見えている所と見えている高さ（表示の単位。差し込みが無ければ行 + 隠れている割合と行数）——俯瞰の式の入力。
  /// 取引の中で置いた位置も当てた今の位置から出す（トラックを押して飛んだ直後の同じ押下の中でも、飛んだ後の値）。端を
  /// 越えて見せている分は端で数える。
  var viewportLines: (first: CGFloat, visible: CGFloat) {
    let (position, limits) = scrollState()
    guard limits.viewport.y > 0, let text = currentContent?.text else { return (0, 0) }
    return limits.viewportLines(at: position, rows: rows, lineCount: text.lineCount)
  }

  /// 縦の全体の量（表示の単位。→ `RowLayout.contentLines`）。
  var contentLines: CGFloat {
    CGFloat(rows.contentLines(lineCount: currentContent?.text.lineCount ?? 1))
  }

  /// 先頭（表示の単位）の位置へ置く（`viewportLines` の逆。最後の項目の上端までに収める。横位置は動かさない）。
  func scroll(toFirstLine line: CGFloat) {
    guard let text = currentContent?.text else { return }
    let last = rows.lastUnit(lineCount: text.lineCount)
    let clamped = min(max(0, Double(line)), last)
    transact { transaction?.scrollTo.y = .offset(clamped * Double(config.lineHeight)) }
  }

  /// 横の位置を置く（縦は動かさない）。
  func scroll(toX x: CGFloat) {
    transact { transaction?.scrollTo.x = Double(x) }
  }

  /// 区間を方針どおりに見せる。縦の位置は取引の終わりに出す前の位置から決め、横は描画スレッドが区間の行を組んで寄せる
  /// （動けば見えている範囲を知らせ直す）。
  func reveal(_ range: NSRange, policy: TextReveal) {
    bodySite.transact(reveal: .showing(policy), of: range)
  }

  /// 縦の並びの中の位置 `position` を上端に置く——位置にするのは取引の確定のとき（→ `ScrollRequest`）。
  func scroll(to position: RowPosition) {
    transact { transaction?.scrollTo.y = .row(position) }
  }

  /// 取引の中で並びが変わっていれば、`viewport` を測った、変わる前の並びで字に直す。
  var readingPosition: ReadingPosition {
    guard let text = currentContent?.text else { return ReadingPosition(offset: 0) }
    return (transaction?.anchor ?? rows).reading(of: viewport.top, in: text)
  }

  func scroll(to reading: ReadingPosition) {
    transact { transaction?.scrollTo.y = .reading(reading) }
  }

  func lineRow(of position: RowPosition) -> LineRow { rows.lineRow(of: position) }

  func position(ofLineRow row: LineRow) -> RowPosition { rows.position(ofLineRow: row) }

  /// 2 つの位置の間を見せる。横は `from` の行の行頭を区間として、本文の横の寄せに渡す。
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

  /// 位置 `p` を、載っている並びの範囲（面の座標で）に収める。
  func clampedScroll(_ p: SIMD2<Double>) -> SIMD2<Double> {
    stack?.clamp(p, of: self) ?? p
  }

  /// 位置を置く（アニメーションしない。取引の終わりに置く）。
  func place(_ p: SIMD2<Double>) {
    transact(scrollTo: p)
  }

  /// 今の位置（取引の中で置いた位置・まだ出していない位置を当てたもの）。
  var scrollPosition: SIMD2<Double> { scrollState().position }

  // MARK: - 位置の計算

  /// 取引の後に置く位置——確定の間の並びの見せ方 `shown` で見た今の位置と範囲から、頼まれた位置を当て、見せ方に従って
  /// 縦の範囲 `span`（見せ方を頼んだ場が出した、区間の行の縦の範囲。表示の単位）を縦に置いた位置（本文の横は描画スレッドが
  /// 行を組んで寄せる）。ページ送りの量は本文の場だけが送る。今の位置から動かなければ nil。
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
    // 方針が動かさないときは今の先頭をそのまま返すので、範囲を見せる取引（→ `Transaction.revealsRange`）のほかは置き直さない
    // （行高との往復で 1ulp ずれた位置を置くと、端を越えて見せている間の位置が端へ収められる）。ただし進行中のなめらかな送りは、
    // 一瞬の指示でその位置に止める。
    if first != current { p.y = first * lineHeight }
    return p == now && !stopsGlide ? nil : p
  }

  /// 頼まれた位置 `request` を、今の位置 `now` に当てた位置——頼まれていない軸は今のまま。縦の並びの中の位置と読んでいた所は、
  /// 本文が `text`（写しが無ければ nil）の今の縦の並びで位置にし、最後の項目の上端までに収める。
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

  /// 縦の並びの中の位置 `position` の上端（最後の項目の上端までに収める）。
  private func top(of position: RowPosition, lineCount: Int) -> Double {
    min(
      max(0, rows.unit(of: position, lineCount: lineCount)), rows.lastUnit(lineCount: lineCount))
      * Double(config.lineHeight)
  }

  /// 行の数が `lineCount` のときの範囲の値（縦の端は今の縦の並びの最後の項目）。見えている大きさは本文の区画から上端の
  /// 余白を除いたもの。
  func limits(lineCount: Int) -> LimitsUpdate {
    let text = config.layout(
      size: size, lineCount: lineCount, rows: rows, arrangement: arrangement
    ).text
    return LimitsUpdate(
      lastTop: rows.lastTop(lineCount: lineCount), lineHeight: Double(config.lineHeight),
      viewport: SIMD2(Double(text.width), Double(max(0, text.height - topInset))),
      cell: Double(config.cell), wraps: rows.wrapping != nil)
  }

  /// 今の区画の配置（出す前の写しの行の数で）。
  var surfaceLayout: SurfaceLayout {
    config.layout(
      size: size, lineCount: currentContent?.text.lineCount ?? 1, rows: rows,
      arrangement: arrangement)
  }

  /// 載っている並びの見せ方 `shown` から見た、この面の位置と範囲（載っていなければ原点と空の範囲）。
  func surfaceView(in shown: StackShownCache, applyingPendingPlace: Bool = true) -> SurfaceView {
    guard let stack else {
      return SurfaceView(position: .zero, clampedY: 0, limits: ScrollPhysics.Limits())
    }
    return stack.surfaceView(
      of: self, in: shown.shown(of: stack), applyingPendingPlace: applyingPendingPlace)
  }

  /// 見えている範囲を、並びの見せ方 `shown` から出し直す（→ `refreshViewport(position:clampedY:limits:)`）。位置が変わった
  /// 後の道が最後に通した見せ方と違う見せ方で出し直したなら、その道の打ち切りを解く（次に通すとき、載っている面すべての
  /// 見えている範囲をその時の見せ方へ揃え直す）。
  func refreshViewport(in shown: StackShownCache) {
    let view = surfaceView(in: shown)
    if let stack { stack.place.viewportDidRefresh(in: shown.shown(of: stack)) }
    refreshViewport(position: view.position, clampedY: view.clampedY, limits: view.limits)
  }

  /// 面から見た位置 `position`・見えている範囲を出す縦の位置 `clampedY`・範囲 `limits` で見えている範囲を出し直し、変わって
  /// いれば文書へ知らせる（同期）。本文が動いていれば、変換中の IME にも知らせる（候補窓が追従する）。
  func refreshViewport(position: SIMD2<Double>, clampedY: Double, limits: ScrollPhysics.Limits) {
    if let current = measureViewport(y: clampedY, limits: limits), current != viewport {
      viewport = current
      delegate?.surfaceDidChangeViewport(self)
    }
    inputMethodScrollDidChange(position)
  }

  /// 見せている位置（端を越えて見せている分を含む）が前回から動いたら、変換中の IME へ文字の座標が変わったと知らせる。
  /// 見えている範囲の値では足りない——横だけの動き（キャレットへの横の寄せ・横ホイール・横の弾性の戻り）は先頭行も
  /// 行数も変えない。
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

  /// 見えている範囲——並びの見えている範囲と面の交わり（交わりが無ければ見えている高さ 0）。並びの見えている範囲は、
  /// 並びの位置を並びの範囲に収めたもので、`y` はそれを面の座標にした縦の位置（→ `SurfaceView.clampedY`）。先頭は
  /// 縦の並びで先頭に見えている所（段の粒度の位置）。見えている行の区間の配列は、見えている高さに掛かる文書の行から畳んだ
  /// 行を除いたもの。見えている高さが無ければ nil。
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

/// 見えている範囲の行の区間の配列を出し直すかを決めるキー——縦の位置・見えている高さ・文書の行の数・縦の並びの版。どれも
/// 前と同じなら、前に出した配列を使う。
struct ViewportLineRunsKey: Equatable {
  var top: Double
  var height: Double
  var lineCount: Int
  var rows: Int
}
