import AppKit
import OrbeEditorCore

/// 差分の並びの区画の差分 1 つの用意と手放し。
extension EditorDiffList {
  /// 用意したい区画——近くの区画と、キーの行き先の区画と、見せる頼みの宛先の区画と、行選択中の区画（畳んだ区画と、作れなかった区画を除く）。
  var wanted: [EditorDiff.Key] {
    var keys = stack.nearbySections.compactMap { $0.base as? EditorDiff.Key }
    for key in [keySection, revealing, lineSelection?.key].compactMap({ $0 })
    where !keys.contains(key) {
      keys.append(key)
    }
    return keys.filter { !isCollapsed($0) && !failed.contains($0) }
  }

  /// 用意している区画を、用意したい区画に合わせる——外れた区画を手放し、まだ用意していない区画は近い順に main の runloop の
  /// 1 周に 1 区画ずつ用意する（初めて見せるときに見えている区画は `prepareToShow` がその場で用意する）。個別の唯一の区画は
  /// 手放さない。
  func update() {
    guard shape == .files else { return }
    if let revealing, let diff = prepared[revealing], !diff.hasPendingReveal,
      stack.visibleSections.contains(AnyHashable(revealing))
    {
      self.revealing = nil
    }
    let wanted = Set(wanted)
    for (key, diff) in prepared where !wanted.contains(key) {
      prepared[key] = nil
      progressCache[key] = nil
      unsettled.insert(key)
      pendingDetach.append(diff)
    }
    schedulePreparing()
  }

  /// 区画 `key` の差分 1 つを手放して作り直す（新しい側の文書を捨てたとき）。個別で作り直せなければ false。
  func remake(_ key: EditorDiff.Key) -> Bool {
    guard let diff = prepared[key] else { return true }
    var clearedSelection = false
    var succeeded = true
    surfaces.transact {
      if lineSelection?.key == key {
        lineSelection = nil
        clearedSelection = true
      }
      progressCache[key] = nil
      perform {
        prepared[key] = nil
        unsettled.insert(key)
        pendingDetach.append(diff)
      }
      if shape == .single {
        if let next = try? makeDiff(key) {
          perform { attach(next, key) }
        } else {
          succeeded = false
        }
      } else {
        perform { update() }
      }
      if clearedSelection {
        onLineSelectionChange?(.cleared(compensateScroll: false))
      }
    }
    return succeeded
  }

  /// 手放しを保留している差分を同期で後始末する（区画の置き直し直後・トランザクション確定前と `close()` で呼ぶ）。
  func drainPendingDetach() {
    while !pendingDetach.isEmpty {
      let released = pendingDetach
      pendingDetach = []
      for diff in released { detach(diff) }
    }
  }

  /// 見えている区画がみな用意済みになるまで、見えている区画を今用意し、見えていた区画を返す（用意した区画が見積もりの高さより
  /// 低ければ、その下の区画が見えてくる）。畳んだ区画と、作れなかった区画は用意しない。
  func prepareVisibleSections() -> Set<EditorDiff.Key> {
    var shown: Set<EditorDiff.Key> = []
    while true {
      let visible = stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
      shown.formUnion(visible)
      let missing = visible.filter {
        prepared[$0] == nil && !isCollapsed($0) && !failed.contains($0)
      }
      guard !missing.isEmpty else { return shown }
      perform {
        for key in missing { prepare(key) }
      }
    }
  }

  /// 用意したい区画のうち、まだ用意していないもので、いちばん近いもの——見えている区画を上から、無ければ見えている範囲から近い順。
  var nextToPrepare: EditorDiff.Key? {
    let candidates = wanted.filter { prepared[$0] == nil }
    guard !candidates.isEmpty else { return nil }
    let visible = stack.visibleSections.compactMap {
      ($0.base as? EditorDiff.Key).flatMap { index[$0] }
    }
    guard let first = visible.first, let last = visible.last else { return candidates.first }
    return candidates.min { a, b in
      distance(index[a] ?? 0, first, last) < distance(index[b] ?? 0, first, last)
    }
  }

  func distance(_ position: Int, _ first: Int, _ last: Int) -> Int {
    position < first ? first - position : position > last ? position - last : 0
  }

  func schedulePreparing() {
    guard !preparingScheduled, presented != nil, nextToPrepare != nil else { return }
    preparingScheduled = true
    DispatchQueue.main.async { [weak self] in self?.prepareNext() }
  }

  /// 近い区画を 1 つ用意し、残っていれば runloop の次の 1 周に予約する。
  func prepareNext() {
    preparingScheduled = false
    guard presented != nil, let key = nextToPrepare else { return }
    perform { prepare(key) }
    schedulePreparing()
  }

  /// 区画 `key` の差分 1 つを作って用意する（作れなければ、その区画は空きのまま）。
  func prepare(_ key: EditorDiff.Key) {
    guard prepared[key] == nil else { return }
    guard let diff = try? makeDiff(key) else {
      failed.insert(key)
      return
    }
    attach(diff, key)
  }

  /// 区画 `key` の行またはスレッドを見せる——畳みを解き、区画を範囲の外でも用意し、その差分 1 つが行の並びを面へ載せた後に、
  /// 行またはスレッドを見える位置へ送り方 `motion` で送る。一瞬なら先に区画の頭を上端へ送る。なめらかなら区画の頭へは送らず、
  /// 見せられないと決まったときだけ、区画の頭へ同じ送り方で送る。一覧で `key` がまだ列に無いときは保留として覚え、列に
  /// 入った時点で送る。頼みは 1 つだけ覚え、利用者が操作したら捨てる。
  func reveal(_ target: RevealTarget, in key: EditorDiff.Key, motion: ScrollMotion = .instant) {
    guard index[key] != nil else {
      guard shape == .files else { return }
      endReveal()
      stack.focusBody(of: stack.keySurface)
      pendingReveal = PendingReveal(key: key, target: target, motion: motion)
      return
    }
    endReveal()
    stack.focusBody(of: stack.keySurface)
    let wasCollapsed = isCollapsed(key)
    perform {
      if wasCollapsed {
        setCollapsedState(false, of: key)
        unsettled.insert(key)
      }
      revealing = key
      if presented != nil, prepared[key] == nil { prepare(key) }
      if shape == .files, motion == .instant { stack.scroll(toSection: AnyHashable(key)) }
    }
    if wasCollapsed { refreshHeader(key) }
    guard let diff = prepared[key] else { return revealDidFail(in: key, motion: motion) }
    switch target {
    case .line(let line): diff.requestReveal(line, motion: motion)
    case .thread(let thread, let comment, let highlight):
      guard let comments = diff.comments else { return revealDidFail(in: key, motion: motion) }
      comments.requestReveal(
        thread: thread, comment: comment, motion: motion, highlight: highlight)
    }
  }

  /// 保留中の見せる頼みの宛先が列に入っていれば、通常の見せる頼みとして実行する。
  func resumePendingRevealIfPresent() {
    guard let pending = pendingReveal, index[pending.key] != nil else { return }
    pendingReveal = nil
    reveal(pending.target, in: pending.key, motion: pending.motion)
  }

  /// 見せる頼みを捨てる（面が隠れた・新しい見せる頼みへ切り替えた・保留が無効と確定した）。
  func endReveal() {
    revealing = nil
    pendingReveal = nil
    for diff in prepared.values {
      diff.lineReveal = nil
      diff.comments?.endReveal()
    }
  }

  /// 区画 `key` の見せる頼みを、見せられずに終えた。区画の差分が面を持っていればその面の本文へキーの行き先と主を揃える。
  /// 面が無ければ（表示不可区画・準備失敗）今のキーの行き先を外し、なめらかな送り途中は行き先を無しに保ち、着地時（中断時は
  /// 止まった位置）に見えている先頭の面を持てる区画へ移す（無ければ行き先無し）。なめらかな頼みなら、区画の頭へ同じ送り方で
  /// 送る（一瞬の頼みは、頼んだときに区画の頭へ送ってある）。
  func revealDidFail(in key: EditorDiff.Key, motion: ScrollMotion) {
    if revealing == key { revealing = nil }
    guard revealing == nil else { return }
    let surface = prepared[key].flatMap { $0.newSurface ?? $0.oldSurface }
    if let surface {
      stack.focusBody(of: surface)
    } else {
      clearKeySection()
      stack.focusBody(of: nil)
    }
    if shape == .files, motion != .instant {
      stack.scroll(toSection: AnyHashable(key), motion: motion)
    }
    if surface == nil {
      settleKey()
      onChange?()
    }
  }

  /// 差分 1 つ `diff` を区画 `key` の中身にする——区画の軽い状態を渡し、知らせを結び、見ていれば見させ、見せていれば見せる。
  func attach(_ diff: EditorDiff, _ key: EditorDiff.Key) {
    diff.isListed = shape == .files
    diff.holdsTop = { [weak self] in
      guard let stack = self?.stack else { return false }
      return stack.visibleSections.first == AnyHashable(key)
        && stack.anchorSection == AnyHashable(key)
    }
    if let folding = foldings[key] { diff.folding = folding }
    diff.onFoldsOpen = { [weak self] folding in self?.foldings[key] = folding }
    diff.onPresentationChange = { [weak self] in self?.diffDidChange() }
    diff.onPlanChange = { [weak self] in self?.diffPlanDidChange(key) }
    diff.currentLineSelection = { [weak self] in self?.lineSelection }
    diff.onNumberSelect = { [weak self] event, surface in
      self?.numberSelectDidOccur(event, key: key, surface: surface)
    }
    diff.onStageAction = { [weak self] action in
      self?.onStageAction?(key, action)
    }
    diff.onFocusChange = { [weak self] _ in self?.onFocusChange?() }
    diff.onConfirm = { [weak self] content, action in self?.onConfirm?(content, action) }
    diff.onRevealFail = { [weak self] motion in
      self?.revealDidFail(in: key, motion: motion)
    }
    diff.onRevealSurface = { [weak self] surface in
      self?.stack.focusBody(of: surface)
    }
    if let comments = diff.comments {
      comments.stack = stack
      comments.writes = commentWrites(of: key)
      comments.onCommentMenu = { [weak self] target in self?.onCommentMenu?(target) }
    }
    prepared[key] = diff
    if watching { diff.beginWatching() }
    if let mode = presented { diff.present(mode) }
  }

  /// 区画 `key` のコメントの書き込みの見せ方（無ければ作る）。帯が届いたとき区画を畳んでいれば開く。
  private func commentWrites(of key: EditorDiff.Key) -> PrCommentWrites {
    if let writes = commentWrites[key] { return writes }
    let writes = PrCommentWrites()
    writes.onBand = { [weak self] in self?.commentBandDidArrive(in: key) }
    commentWrites[key] = writes
    return writes
  }

  /// 手放した差分 1 つ `diff` の後始末——見せるのをやめさせ、知らせを解き、セッションへ知らせる（区画の中身から外した後に呼ぶ）。
  func detach(_ diff: EditorDiff) {
    diff.dismiss()
    if watching { diff.endWatching() }
    diff.onPresentationChange = nil
    diff.onPlanChange = nil
    diff.currentLineSelection = { nil }
    diff.onNumberSelect = nil
    diff.onStageAction = nil
    diff.onFocusChange = nil
    diff.onConfirm = nil
    diff.onFoldsOpen = nil
    diff.onRevealFail = nil
    diff.onRevealSurface = nil
    diff.comments?.stack = nil
    diff.comments?.onCommentMenu = nil
    onRelease?(diff)
  }

  /// 区画の差分 1 つの中身・面・並びが変わった・初めての位置を決めた。
  func diffDidChange() {
    perform { needsCommit = true }
  }
}
