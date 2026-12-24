import AppKit
import OrbeEditorCore
import QuartzCore
import simd

/// 面の取引——入力の出来事 1 つ（打鍵・マウスの出来事・IME の呼び出しの一連）で起きたことを、取引の終わりに 1 回だけ確定し、
/// 出す前の状態（→ `Pending`）に積む。出来事の中で呼ばれたコマンドは同じ取引に入り、外側の取引が 1 回だけ確定する（編集の
/// 状態と文書はその場で変わる——出来事の中で続く呼び出しは、それを読み返せる）。箱へ書いて描画スレッドを起こすのは確定の
/// その場ではなく、出す 1 か所（→ `flush`）。確定は、相手の面の取引と、載せる側がまとめた操作の中の
/// ほかの面の取引と、まとめて行う（→ `SurfaceTransactions`）。
///
/// 取引は面のもの（材料への書き込み・置く位置・打鍵の時刻・焦点と主）で、場の差分（取引の前の状態・写し・変わった行）は
/// 場ごとに持つ（→ `SiteChange`）。入力欄の打鍵も面の 1 つの取引で、入力欄の知らせの中で載せる側が絵の差し込みを
/// 描き直せば、伸びた入力欄と打った字が同じコマに出る。
struct Transaction {
  /// 取引の中で届いた行の印。
  var marks: LineMarks?
  /// 取引の中で頼まれた、材料のほかの欄（見え方・焦点・大きさ・絵の差し込み）の書き込み。
  var writes: [@Sendable (inout FrameMaterial) -> Void] = []
  var reveal = Reveal.none
  /// 見せる区間（nil なら見せ方を頼んだ場の主のキャレット）とその付き（空の区間が折り返した行の段の境なら、上の段の
  /// 終わりを見せる）と、見せ方を頼んだ場。
  var revealing: NSRange?
  var revealingUpstream = false
  var revealSite: EditingSite?
  /// 見せる縦の範囲を縦の並びの中の位置で頼んだ（本文の場。`revealing` は横の寄せだけに使う）。
  var revealingRows: (from: RowPosition, to: RowPosition)?
  /// 見せる縦の範囲を、絵の差し込みの中の範囲で頼んだ（本文の場。`revealing` は横の寄せだけに使う）。
  var revealingZone: ZoneSpan?
  /// 2 つの位置の間か、絵の差し込みの中の範囲を見せる（キャレットを追う見せ方と違い、面の区画を宛先にして見せる）。
  var revealsRange: Bool { revealingRows != nil || revealingZone != nil }
  /// 見せ方の位置へなめらかに送る動き（nil ならその場で置く）。
  var glide: ScrollGlide?
  /// 見せ方の前に置くスクロールの位置（スクロールだけのキー・ドラッグの自動スクロール・位置を置く口）。
  var scrollTo = ScrollRequest()
  /// 取引を起こした打鍵の出来事の時刻（打鍵→画面の遅れを、本文と同じ書き込みで材料へ添える）。
  var keystroke: Double?
  /// 取引の中で差し込みの高さを変える前の縦の並び（変えなければ nil。面自身の編集でずらすのは含めない）。
  var anchor: RowLayout?
  /// 取引の中で触れた入力欄の場（本文の場はいつも確定する）。
  var touched: [EditingSite] = []
  /// 一番外側の `transact` が終わり、確定を待っている（→ `SurfaceTransactions`）。
  var held = false
  /// 取引の中で、対を揃え直す項目（相手を持っている間だけ数える）。
  var unpaired = Unpaired()
  /// この取引で、相手を失った（相手が閉じたか、相手の関係が外れた。確定で、項目の高さを段の数へ戻す）。
  var leftPartner = false
  /// この取引で、キャレットか見せる区間が畳んだ行に在ることを畳みの知らせの受け手へ知らせるかを決めた（→ `settleFoldEntry`）。
  var foldsSettled = false
  /// この取引で本文の場への利用者操作（押下・キーボード操作・IME 入力）が起きた。
  var bodyInteracted = false
  /// 取引の前の焦点と主。
  let focused: Bool
  let primary: Primary
}

/// 取引の中で頼まれた位置——軸ごとに後から頼んだものが勝ち、頼まれていない軸は確定のときの位置のまま（面が縦を置く口と、
/// 並びが横を置く口を同じ取引で呼んでも、呼んだ順に依らず互いに上書きしない）。縦は縦の並びの中の位置か読んでいた所でも頼め、確定の
/// ときの縦の並び（同じ取引の中で置き替えた見え方・差し込みを当てたもの）で位置にする。
struct ScrollRequest {
  enum Vertical {
    /// 縦の位置（pt）。
    case offset(Double)
    /// 縦の並びの中の位置を上端に置く。
    case row(RowPosition)
    /// 読んでいた所を上端に置く。
    case reading(ReadingPosition)
  }

  var x: Double?
  var y: Vertical?

  var isEmpty: Bool { x == nil && y == nil }
}

extension MetalTextSurface {
  /// 今の写し（本文の場の写し）。
  var currentContent: SurfaceContent? { bodySite.currentContent }

  /// 今の写しの行の数（写しが無ければ 1）。
  var currentLineCount: Int { bodySite.currentLineCount }

  /// 取引の中で `body` を行う。取引の中から呼ばれれば同じ取引に入り（位置・打鍵の時刻は後から頼んだものが勝つ）、そうで
  /// なければ取引を開き、終わりに 1 回だけ確定して出す前の状態に積む（確定は `SurfaceTransactions` が、まとめる相手の
  /// 面と一緒に行う——まとめる相手が居なければ、ここで確定する）。`body` の間に文書から届く知らせ（行の印・役割の変化）と
  /// 材料への書き込みは控えるだけにする。打鍵の中の IME の呼び出しは打鍵の取引に入り、描くのは打鍵の後の 1 状態だけ。
  /// 場の見せ方・測り直しは場の取引（`EditingSite.transact`）で頼む。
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

  /// 描く材料の欄を書く（取引の終わりの書き込みにまとめる）。
  func write(_ body: @escaping @Sendable (inout FrameMaterial) -> Void) {
    transact { transaction?.writes.append(body) }
  }

  /// 本文の場は主で、面に焦点がある。
  var bodyFocused: Bool { focused && primary == .body }

  /// 取引を開く（取引の前の状態を控える）。
  func openTransaction() {
    transaction = Transaction(focused: focused, primary: primary)
    bodySite.change = SiteChange(bodySite.editor)
  }

  /// 取引を、確定せずに捨てる（閉じた面）。
  func discardTransaction() {
    transaction = nil
    bodySite.change = nil
  }

  /// 確定を待っている取引を閉じて返す（無ければ nil）。場の差分は `settle` まで残す。
  func closeTransaction() -> Transaction? {
    guard let finished = transaction else { return nil }
    transaction = nil
    return finished
  }

  /// 閉じた取引を確定する——縦の並びの差し込みの高さか折り返し（`rewrapped` は、折り返しを置き直したときの、置き直す前の
  /// 並び）が変わっていれば、見えている先頭の行を保つずらし・範囲・見せ方の縦の位置・材料の書き込み（写し・行の印・
  /// 変わった行・縦の並び・カーソル・入力欄・打鍵の時刻・横の「見えるところまで」）を出す前の状態に積む。箱へは出す
  /// 1 か所（`flush`）が位置を先・材料を後の順で 1 回で書く。位置は確定の間の並びの見せ方 `shown` から決める。ポインタの下の
  /// 当たりを動かす変化（縦の並び・行の数・絵の差し込みの当たり・表示の構成）があれば、ポインタを引き直す印を付ける。面の外は
  /// 呼ばず、載せる側と入力の仕組みへ知らせること（→ `announce`）を返す。
  func settle(
    _ finished: Transaction, rewrapped: RowLayout?, partner: PartnerRows?, shown: StackShownCache
  ) -> Announcement? {
    guard let change = bodySite.change else { return nil }
    // 見せる区間は、置き直した後の縦の並びの段で求める。
    let span =
      finished.reveal == .none
      ? nil
      : finished.revealSite?.revealSpan(
        finished.revealing, upstream: finished.revealingUpstream, rows: finished.revealingRows,
        zone: finished.revealingZone)
    bodySite.change = nil
    editor.noteTransaction(
      from: change.cursors, edited: change.edited, restored: change.restoresCursors)
    let cursors = editor.state.cursors
    let composing = editor.isComposing || change.composing
    let text = change.content?.text ?? currentContent?.text
    if change.remeasure, let content = change.content { pending.remeasure = content.version }
    let lineCount = text?.lineCount ?? 1
    settleRows(
      finished, lineCount: lineCount, rewrapped: rewrapped, partner: partner, shown: shown)
    pending.limits = limits(lineCount: lineCount)
    let layout = PointerLayout(rows: rows.version, lineCount: lineCount, targets: pointerTargets)
    let reshaped = layout != pointerLayout
    pointerLayout = layout
    let p = position(after: finished, span: span, text: text, shown: shown)
    if span != nil, finished.revealsRange {
      stack?.reveal(at: p, from: self, glide: finished.glide)
    } else if let p {
      stack?.place(p, from: self)
    }
    if let content = change.content { pending.content = content }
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
      bodyInteracted: finished.bodyInteracted, reshaped: reshaped)
  }

  /// 本文の場の確定を材料へ書く 1 つの書き込み——取引の書き込み・写し・行の印・変わった行・打鍵の時刻・横の「見えるところ
  /// まで」（本文の場が頼んだ見せ方だけ）・カーソル（変われば点滅を表示からやり直す）。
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

  /// 入力欄の場の確定——触れた場（焦点か主が変わればすべての場）の ⌘U の履歴・描く材料と、文かカーソルが変われば横の
  /// 「キャレットが見えるところまで」の頼み（描画スレッドが行を組んで解く）。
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

  /// 入力欄の場の色（外観で解いたものを覚える）。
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

  /// 取引の中で変わった縦の並びを確定する——差し込みの高さか、行ごとの折り返し（`rewrapped` は、折り返しを置き直したときの、
  /// 置き直す前の並び）が変わっていれば（位置を頼んだ取引でなければ）見えている先頭の
  /// 所を同じ位置に保ち、変わった並びを材料への書き込みに積む。
  private func settleRows(
    _ finished: Transaction, lineCount: Int, rewrapped: RowLayout?, partner: PartnerRows?,
    shown: StackShownCache
  ) {
    if let before = finished.anchor ?? rewrapped, finished.scrollTo.y == nil {
      keepFirstVisibleLine(from: before, lineCount: lineCount, partner: partner, shown: shown)
      stack?.shiftDestination(from: self) { offset in
        rowShift(at: offset, from: before, lineCount: lineCount, partner: partner)
      }
    }
    guard rows.version != writtenRows else { return }
    writtenRows = rows.version
    let rows = rows
    pending.writes.append { $0.rows = rows }
  }

  /// 確定した取引を知らせる——選択（変わったとき）・見えている範囲（確定の間の並びの見せ方 `shown` から）・変換中なら文字の
  /// 座標・本文操作。ポインタの下の当たりを変えたなら、その場でポインタを引き直す（絵の持ち主は、描き直させた取引の中で
  /// ホバーの変化を受け取る）。
  func announce(_ announcement: Announcement, shown: StackShownCache) {
    if announcement.selectionChanged { delegate?.surfaceDidChangeSelection(self) }
    refreshViewport(in: shown)
    if announcement.composing { inputMethodCoordinatesDidChange() }
    if announcement.bodyInteracted { stack?.bodyDidInteract(on: self) }
    if announcement.reshaped, let place, let stack {
      place.refreshPointerNow(reusing: place.viewIfLoaded != nil ? shown.shown(of: stack) : nil)
    }
  }

  /// 変換の文字の座標が変わった（候補窓を追従させる）。変換中と変換の終わりだけ知らせる。選択の変化の知らせ
  /// （`textInputClientDidUpdateSelection`）は出さない——Writing Tools の印のための知らせで、受けた仕組みがその場で選択の
  /// 矩形を読み返し、長い行では打鍵のたびに main で行を組むことになる（Writing Tools は面で切ってある）。
  func inputMethodCoordinatesDidChange() {
    primarySite?.inputMethodCoordinatesDidChange()
  }
}

/// 相手の面の、取引の前と今の縦の並び（見えていた先頭の段の字が、相手の面の項目に在るときに引く）。
struct PartnerRows {
  let before: RowLayout
  let now: RowLayout
}

/// 確定した取引が、載せる側と入力の仕組みへ知らせること——選択が変わったか・変換中か・本文を操作したか・ポインタの下の
/// 当たりを変えたか。
struct Announcement {
  var selectionChanged: Bool
  var composing: Bool
  var bodyInteracted: Bool
  var reshaped: Bool
}

/// ポインタの下の当たりを決める面の形——縦の並びの版・行の数・絵の差し込みの当たりと表示の構成の版。前の確定から変われば、
/// 確定を知らせるときにポインタを引き直す。
struct PointerLayout: Equatable {
  let rows: Int
  let lineCount: Int
  let targets: Int
}

/// 絵の差し込み `zone` の中の縦の範囲（絵の座標、pt）。
struct ZoneSpan {
  let zone: ObjectIdentifier
  let top: CGFloat
  let bottom: CGFloat
}
