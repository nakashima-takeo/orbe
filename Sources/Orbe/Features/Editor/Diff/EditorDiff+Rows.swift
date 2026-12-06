import Foundation
import OrbeEditorCore

/// 並び——見せている見せ方の見え方を面に載せる。
extension EditorDiff {
  /// 見せている見せ方の見え方を面に載せる（並列なら古い側の面を用意して結ぶ）。畳みは、そのときの行差分と開いた区間から
  /// 導き直す（行の数を変える編集の後も、編集の知らせの中で導き直すので、畳みが変更行に掛からない）。
  /// 文書のハンクの値が変わるたびに呼ばれ（編集でハンクをずらしたときは、その編集の知らせの中で）、同じ並びを押し直しても
  /// 面は何もしない。見え方を載せる・結ぶ・コメントの層が絵の差し込みを置いた面へ写す、は面への 1 つの取引にまとめ、面が
  /// 確定した後に、コメントの層が入力欄の主の行き先を決め、並びから位置を決めて置く（初めての位置決め・位置の引き継ぎ・
  /// スレッドを見せる頼み・見えている削除行）。`settled` は、その後に行う仕事（見え方を載せなかったときは行わない）。
  func applyRows(then settled: (() -> Void)? = nil) {
    guard let mode = presented, content == .ready, let surface = newSurface, let old,
      let (hunks, newSide) = currentRows
    else { return }
    let notes = comments?.notes(shown: revisionHunksSides?.texts) ?? DiffRows.Notes()
    let folds = foldRows(hunks, newSide: newSide, notes: notes)
    var left: (any TextSurface)?
    surfaces.transact {
      switch mode {
      case .inline:
        var rows = DiffRows.inline(hunks, new: newSide, notes: notes, folds: folds)
        rows.sources = [old]
        rows.leadingMarkTarget = comments
        rows.foldTarget = self
        look(
          comments == nil ? DiffStyle.inline : DiffStyle.pullRequestInline, rows,
          band: DiffFoldBand.labeled(surfaces.language()), absent: newSide.isAbsent
        ).apply(to: surface)
      case .side:
        var rows = DiffRows.side(hunks, old: oldSide, new: newSide, notes: notes, folds: folds)
        rows.left.leadingMarkTarget = comments
        rows.right.leadingMarkTarget = comments
        rows.left.foldTarget = self
        rows.right.foldTarget = self
        let presentation = comments == nil ? DiffStyle.side : DiffStyle.pullRequestSide
        left = oldSurface ?? makeOldSurface()
        if let left {
          look(
            presentation, rows.left, band: DiffFoldBand.labeled(surfaces.language()),
            absent: oldSide.isAbsent
          ).apply(to: left)
        }
        look(presentation, rows.right, band: DiffFoldBand.plain, absent: newSide.isAbsent)
          .apply(to: surface)
        if let left, oldSurface == nil {
          oldSurface = left
          surfacesChanged = true
        }
      }
      comments?.place(old: left, new: surface)
    } then: { [weak self] in
      guard let self else { return }
      comments?.settlePlacing()
      if presented == mode, newSurface === surface {
        placeFirstView(on: surface)
        revealRequested()
        sendVisibleRemovedLines(on: surface)
      }
      settled?()
    }
  }

  /// 見せている面の見えている範囲が変わった（インラインでは古い側の見えている削除行を先に色付けする）。
  func viewportDidChange() {
    guard presented != nil, let surface = newSurface else { return }
    if placement != .placed || carried != nil { placeFirstView(on: surface) }
    revealRequested()
    sendVisibleRemovedLines(on: surface)
  }

  /// 新しい側の文書のハンクが変わった（作り直す）か、値は変わらずに追いついた（並びは変わらないので、初めての位置決め
  /// だけを進める——Files で開いていた文書の差分を開いたとき、ハンクの値は同じまま追いつく）。
  func hunksDidChange(_ change: EditorDocument.HunksChange) {
    switch change {
    case .changed:
      sourcesDidChange()
    case .caughtUp:
      guard presented != nil, !stale, let surface = newSurface,
        placement != .placed || carried != nil
      else { return }
      placeFirstView(on: surface)
    }
  }

  /// インラインなら、新しい側の面 `surface` に見えている削除行（古い側の行）を古い側の文書へ渡し、その色を先に作らせる。
  /// 並びを置くたびにも渡す——隠れている間や見せている間に作り直した古い側の文書は、見えている範囲をまだ受けていない。
  func sendVisibleRemovedLines(on surface: any TextSurface) {
    guard presented == .inline, let old, let hunks = currentRows?.hunks else { return }
    let viewport = surface.viewport
    old.setVisible(
      lines: DiffRows.oldLines(
        from: surface.lineRow(of: viewport.top), runs: viewport.lines,
        count: Int(viewport.visibleLines.rounded(.up)), hunks))
  }

  /// 行差分 `hunks`（新しい側の大きさ `newSide`）の畳み。注記の絵が付いた行（PR のスレッドと書いている欄）は畳まない。
  /// 古い側の本文が替わっていれば、畳みの状態を捨ててから導く。
  private func foldRows(_ hunks: [LineHunk], newSide: DiffRows.Side, notes: DiffRows.Notes)
    -> [DiffFolds.Fold]
  {
    var kept = (old: IndexSet(), new: IndexSet())
    for zone in notes.zones {
      switch zone.version {
      case .old: kept.old.insert(zone.line)
      case .new: kept.new.insert(zone.line)
      }
    }
    if folding.old != oldSource { folding = Folding(old: oldSource) }
    folding.placed = DiffFolds.folds(
      hunks, old: oldSide, new: newSide, opened: folding.opened, kept: kept)
    return folding.placed
  }

  /// 古い側の行の区間 `lines` を開いた区間に足し、並びを置き直す。
  func openFolds(_ lines: [Range<Int>]) {
    for range in lines { folding.opened.insert(integersIn: range) }
    onFoldsOpen?(folding)
    applyRows()
  }

  /// 面に初めて見せる位置へ送る——位置を決めた後に作り直した面なら前の面で先頭に見えていた所、まだなら、開いた時点に
  /// 追いついた並びで 1 回だけ最初の変更区間（無ければ送らない）。どちらも見えている高さと、並列なら左右の対の高さで
  /// 決まる位置なので、見せている面のどれかがまだ大きさを持たないなら送らず、大きさが決まって見えている範囲が変わった
  /// とき（`viewportDidChange`）に送る。一覧の区画は最初の変更区間へ送らず、追いついた時点で位置を決めたことにする（先頭から
  /// 出す）。初めての位置を決めたら差分の並びへ知らせる——中身も面も変わらず位置だけが決まったときも、pane に配置を頼ませ、
  /// その配置で色を待たせる。
  func placeFirstView(on surface: any TextSurface) {
    switch placement {
    case .placed:
      guard surfacesAreSized else { return }
      carryTop(to: surface)
    case .catchingUp, .sizing:
      guard placement == .sizing || isCaughtUp else { return }
      placement = .sizing
      guard isListed || surfacesAreSized else { return }
      placement = .placed
      if !isListed { revealFirstChange(on: surface) }
      onPresentationChange?()
    }
  }

  /// 見せている面（並列なら左右とも）が大きさを持っている。
  private var surfacesAreSized: Bool {
    guard newSurface?.viewport.visibleLines ?? 0 > 0 else { return false }
    return presented != .side || oldSurface?.viewport.visibleLines ?? 0 > 0
  }

  /// 並びが開いた時点に追いついている。条件は 3 つ——中身を見せられて並びがある、出どころが待つと答えておらず裏の行差分も
  /// 待っていない、出どころが追いついたと言っている。
  var isCaughtUp: Bool {
    content == .ready && currentRows != nil && !pending && source.isCaughtUp
  }

  /// 作り直した新しい側の面で、前の面で先頭に見えていた所を先頭に置く（一覧の区画は、区画が見えている先頭に掛かっている
  /// ときだけ。掛かっていなければ、面の並びが上の区画の高さの変化を吸収する）。
  private func carryTop(to surface: any TextSurface) {
    guard let carried, let hunks = currentRows?.hunks else { return }
    self.carried = nil
    guard !isListed || isAtTop() else { return }
    switch carried {
    case .anchor(let anchor):
      surface.scroll(
        to: surface.position(
          ofLineRow: DiffRows.lineRow(of: anchor, hunks, side: presented == .side)))
    case .position(let position):
      surface.scroll(to: position)
    }
  }

  /// 今の古い側と新しい側の本文に対して正しいと分かっている並びと、新しい側の大きさ。並びを面へ置く所と、今の面の上で
  /// 並びから位置を求める所は、どれもここを通る（作り直す前の面の錨は、前の並びから求める——`setNewRevision`）——今の
  /// 両側の並びと分からなければ nil を返し、どの順で側が替わっても、合わない並びを面へ置かない。新しい側が版の本文なら、
  /// 並びを作った両側が今の両側のまま（`revisionHunksSides` が付いている）のときだけ返す。新しい側の文書は外の書き換えで
  /// いつでも変わる。そのため、文書の今の本文と、今の本文へずらしてある文書のハンクを直に使う。ただし、ハンクが比べた
  /// 底が今の古い側の本文でなければ（古い側を入れ替える前）、並びは返さない——面に残っている並びは面自身の編集に付いて
  /// 動くので、返さなくても今の本文と食い違わない。
  var currentRows: (hunks: [LineHunk], newSide: DiffRows.Side)? {
    guard let document else {
      return revisionHunksSides == nil ? nil : (revisionHunks, newRevisionSide)
    }
    let side = DiffRows.Side(document.text)
    guard let oldSource else { return nil }
    // 丸ごとの置き換え（git が削除と追加に割るのと同じ形。古い側が無ければ全部の行の追加）。
    if oldReplacesWhole { return ([LineHunk(old: 0..<oldSide.lines, new: 0..<side.lines)], side) }
    guard document.hunksBase == oldSource else { return nil }
    return (document.hunks, side)
  }

  /// 新しい側が文書で、古い側が文書の底ではない（古い側がその版に無い、または出どころが `.documentReplacing` と答えた）。
  /// この場合、文書は底を持たず、ハンクもハンクの知らせも無いので、並びは両側の行の数だけで決まる——文書の本文が変われば
  /// diff が自分で並びを置き直す。
  var oldReplacesWhole: Bool { oldSource == .some(nil) || !oldIsBase }

  /// 見え方——見せ方の構成に、面の畳みの帯 `band` を添えたもの。版が無い側（`absent`）の面は、エディターの都合で持つ空の行に
  /// 番号を描かない（存在しない行を番号付きで出さない）。
  private func look(
    _ presentation: SurfacePresentation, _ rows: SurfaceRows, band: FoldBand, absent: Bool
  ) -> SurfaceLook {
    var presentation = presentation
    presentation.numbersOwnLines = !absent
    presentation.foldBand = band
    return SurfaceLook(presentation: presentation, rows: rows)
  }

  private func makeOldSurface() -> (any TextSurface)? {
    guard let old, let surface = surfaces.make() else { return nil }
    old.attach(surface)
    return surface
  }

  /// 初めて並びを置いたときに、最初の変更区間が見える位置へ送る。見せる範囲は、区間の上の文脈の行の最後の段の上端
  /// （区間が先頭の行から始まるなら、その前の差し込みの頭）から、区間の新しい側の終わりの行の上端（区間の削除行・詰め物を
  /// 含む。末尾の区間なら並びの終わり）まで。範囲が見えている高さに収まれば範囲の先頭の段を中央に、収まらなければ範囲の
  /// 先頭を上端に置く。
  private func revealFirstChange(on surface: any TextSurface) {
    guard let first = currentRows?.hunks.first else { return }
    let lines = first.newLines
    surface.reveal(
      from: lines.lowerBound > 0 ? .lastSegment(of: lines.lowerBound - 1) : .head(of: 0),
      to: RowPosition(line: lines.upperBound), policy: .center)
  }
}

extension EditorDiff: SurfaceFoldTarget {
  /// キャレットが畳みに入った——その畳みを開く（置き直しは、面が確定している取引に入る）。
  func surface(_ surface: any TextSurface, didEnterFolds folds: IndexSet) {
    openFolds(folds.compactMap { $0 < folding.placed.count ? folding.placed[$0].old : nil })
  }

  /// 畳みの帯が押された——その畳みを開く。
  func surface(_ surface: any TextSurface, didPressFold fold: Int) {
    guard fold < folding.placed.count else { return }
    openFolds([folding.placed[fold].old])
  }
}
