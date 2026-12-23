import Foundation
import OrbeEditorCore

/// 見せるよう頼まれたスレッド——ポップアップの未送信のコメントの行を押したとき、その行とスレッドと押したコメントを見せる頼み。
/// 頼みは、この層がそのスレッドの絵を置いて本文を組み終えた時点の見せ直しで終わり、その後に絵の高さが変わっても画面を
/// 動かさない。ほかに終わるのは、利用者が diff の面を操作した（スクロール・押下・右クリック・打鍵・メニューのコマンド）・次の
/// 頼みが来た・スレッドを置けないと決まった（これ以上読まない間を含む。→ `settleRevealRequest`）・この PR が worktree の今の
/// open の PR でなくなった・面が隠れた・diff を外した、とき。層は diff ごとなので、別の diff を開けば頼みも消える。
///
/// 頼みは送り方を持ち、見せる 2 回（置いたとき・本文を組み終えたとき）とも、その送り方で送る。強調する頼みは、初めて見せた
/// ときにスレッドを強調し、`Theme.Motion.editorPrThreadHighlight` 秒後、または面が隠れたときに強調を下ろす。スレッドを
/// 置けずに終わるときは、載せる側へ知らせる（→ `onRevealFail`）。
extension PrCommentLayer {
  /// 頼み——スレッド `thread` の、コメント `comment` を送り方 `motion` で見せる。`highlight` は、見せたときに
  /// これから強調する（強調したら false にする）。`typesetting` は、見せた後に本文を組み終えるのを待っている。
  struct RevealRequest: Equatable {
    let thread: String
    let comment: String
    let motion: ScrollMotion
    var highlight: Bool
    var typesetting = false
  }

  /// diff が見せる所——今の並びに載せたスレッドの絵とその面・付けた側と行（0 始まり。行を追う絵は、その回の置き場）・押した
  /// コメントの絵の中の縦の範囲（組んでいなければ nil）・送り方。
  struct RevealTarget {
    let zone: PrCommentZone
    let surface: any TextSurface
    let version: DiffRows.Version
    let line: Int
    let comment: Range<CGFloat>?
    let motion: ScrollMotion
  }

  /// スレッド `thread` の、コメント `comment` を送り方 `motion` で見せるよう頼む（`highlight` なら、見せたときに強調する）。
  /// 絵があれば開き、まだ無ければ、絵を作るときに開いた姿で作る。
  func requestReveal(
    thread: String, comment: String, motion: ScrollMotion = .instant, highlight: Bool = false
  ) {
    revealRequest = RevealRequest(
      thread: thread, comment: comment, motion: motion, highlight: highlight)
    threads[thread]?.isCollapsed = false
    if let placed, shownThreads[thread] == nil { settleRevealRequest(ends: placed.ends) }
    onRevealChange()
  }

  /// 頼まれたスレッドの絵を今の並びに載せていて、見せる時なら、その所を返し、頼みの段を進める——本文を組んでいる最中なら、
  /// 組み終えたときにもう一度だけ見せるのを待ち、そうでなければ頼みを終える（見せる前に進めるので、送った見えている範囲の
  /// 知らせの中で同じ頼みをもう一度送らない）。載せていない・面が分からない・組み終えるのを待っている間は nil。
  func takeRevealTarget() -> RevealTarget? {
    guard let request = revealRequest, !request.typesetting, isCurrentPullRequest,
      let shown = shownThreads[request.thread], let zone = shown.zone as? PrCommentZone,
      let surface = zone.surface
    else { return nil }
    if zone.isTypesetting {
      revealRequest?.typesetting = true
      revealRequest?.highlight = false
    } else {
      revealRequest = nil
    }
    if request.highlight { raiseHighlight(request.thread) }
    return RevealTarget(
      zone: zone, surface: surface, version: shown.version, line: shown.line,
      comment: zone.commentSpans[request.comment], motion: request.motion)
  }

  /// `zone` の本文を組み終えた。頼まれたスレッドの、組み終えるのを待っていた絵なら、もう一度見せさせる。
  func zoneDidTypeset(_ zone: PrCommentZone) {
    guard let request = revealRequest, request.typesetting, threads[request.thread] === zone else {
      return
    }
    revealRequest?.typesetting = false
    onRevealChange()
  }

  /// 利用者が diff の面を操作した。頼みを捨てる（強調は時間まで残す）。
  func userDidOperate() {
    revealRequest = nil
    placing?.failedReveal = nil
  }

  /// 頼みを捨て、強調を下ろす（面が隠れた）。
  func endReveal() {
    revealRequest = nil
    placing?.failedReveal = nil
    lowerHighlight()
  }

  /// スレッド `thread` を強調し、決まった時間の後に下ろす（強調していたほかのスレッドは下ろす）。
  private func raiseHighlight(_ thread: String) {
    lowerHighlight()
    highlighted = thread
    threads[thread]?.isHighlighted = true
    let timer = Timer(
      timeInterval: Theme.Motion.editorPrThreadHighlight, repeats: false
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.lowerHighlight() }
    }
    RunLoop.main.add(timer, forMode: .common)
    highlightTimer = timer
  }

  /// 強調を下ろす。
  private func lowerHighlight() {
    highlightTimer?.invalidate()
    highlightTimer = nil
    guard let thread = highlighted else { return }
    highlighted = nil
    threads[thread]?.isHighlighted = false
  }

  /// スレッドを置けずに、頼みを終える。`deferring` が真なら面が確定した後に載せる側へ知らせるため送り方だけを返す。
  @discardableResult
  private func failReveal(deferring: Bool = false) -> ScrollMotion? {
    let motion = revealRequest?.motion
    endReveal()
    guard let motion else { return nil }
    if deferring { return motion }
    onRevealFail(motion)
    return nil
  }

  /// 預かっている見せる頼みがあれば、置けずに終わったとして終える（差分を表示できない）。
  /// この PR が今の open の PR でなくなっていれば頼みと強調を静かに下ろし、両端の解決や版を揃える読みが進行中の間は
  /// 破棄せずに待つ。
  func failRevealIfPending() {
    guard isCurrentPullRequest else { return endReveal() }
    guard revealRequest != nil else { return }
    switch state.bounds {
    case .failed:
      failReveal()
    case .none, .fetching:
      if state.stoppedAligning { failReveal() }
    case .ready(_, let ends):
      if state.review?.headCommit != ends.head, !state.stoppedAligning { return }
      failReveal()
    }
  }

  /// diff が両端 `ends` を見せているときに、この PR が今の open の PR でなくなった・頼まれたスレッドが見せている先頭で読んだ
  /// スレッドから消えた・置けないと決まった（これ以上読まない間を含む）なら、頼みを捨てる（まだ分からない間は残す）。
  /// `deferringFail` が真なら失敗通知をその場で呼ばず、確定後に送る送り方を返す。
  @discardableResult
  func settleRevealRequest(ends: PullRequestState.DiffEnds, deferringFail: Bool = false)
    -> ScrollMotion?
  {
    guard isCurrentPullRequest else {
      endReveal()
      return nil
    }
    guard let request = revealRequest else { return nil }
    guard let thread = state.review?.threads.first(where: { $0.id == request.thread }) else {
      if state.review?.headCommit == ends.head || state.stoppedAligning {
        return failReveal(deferring: deferringFail)
      }
      return nil
    }
    if state.placement(of: thread, shown: ends) == .unplaceable {
      return failReveal(deferring: deferringFail)
    }
    return nil
  }
}
