import AppKit
import OrbeEditorCore

/// 差分の並びの区画の差分 1 つの用意と手放し。
extension EditorDiffList {
  /// 用意したい区画——近くの区画と、キーの行き先の区画と、見せる頼みの宛先の区画（畳んだ区画と、作れなかった区画を除く）。
  var wanted: [EditorDiff.Key] {
    var keys = stack.nearbySections.compactMap { $0.base as? EditorDiff.Key }
    for key in [keySection, revealing].compactMap({ $0 }) where !keys.contains(key) {
      keys.append(key)
    }
    return keys.filter { !isCollapsed($0) && !failed.contains($0) }
  }

  /// 用意している区画を、用意したい区画に合わせる——外れた区画を手放し、見えている区画は初めて見せるときに今の runloop の周で用意し、
  /// 残りは近い順に main の runloop の 1 周に 1 区画ずつ用意する。個別の唯一の区画は手放さない。
  func update() {
    guard shape == .files else { return }
    if let revealing, prepared[revealing]?.lineReveal == nil,
      stack.visibleSections.contains(AnyHashable(revealing))
    {
      self.revealing = nil
    }
    let wanted = Set(wanted)
    var released: [EditorDiff] = []
    for (key, diff) in prepared where !wanted.contains(key) {
      prepared[key] = nil
      released.append(diff)
    }
    if !released.isEmpty {
      needsCommit = true
      DispatchQueue.main.async { [weak self] in
        for diff in released { self?.detach(diff) }
      }
    }
    guard presented != nil else { return }
    if firstShow == nil {
      for id in stack.visibleSections {
        guard let key = id.base as? EditorDiff.Key, wanted.contains(key), prepared[key] == nil
        else { continue }
        prepare(key)
      }
    }
    schedulePreparing()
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

  /// 差分 1 つ `diff` を区画 `key` の中身にする——区画の軽い状態を渡し、知らせを結び、見ていれば見させ、見せていれば見せる。
  func attach(_ diff: EditorDiff, _ key: EditorDiff.Key) {
    diff.isListed = shape == .files
    diff.isAtTop = { [weak self] in self?.stack.visibleSections.first == AnyHashable(key) }
    if let state = states[key] { diff.folding = state.folding }
    diff.onFoldsOpen = { [weak self] folding in
      self?.states[key, default: SectionState()].folding = folding
    }
    diff.onPresentationChange = { [weak self] in self?.diffDidChange() }
    diff.onFocusChange = { [weak self] _ in self?.onFocusChange?() }
    diff.onConfirm = { [weak self] content, action in self?.onConfirm?(content, action) }
    prepared[key] = diff
    needsCommit = true
    if watching { diff.beginWatching() }
    if let mode = presented { diff.present(mode) }
  }

  /// 手放した差分 1 つ `diff` の後始末——見せるのをやめさせ、知らせを解き、セッションへ知らせる（区画の中身から外した後に呼ぶ）。
  func detach(_ diff: EditorDiff) {
    diff.dismiss()
    if watching { diff.endWatching() }
    diff.onPresentationChange = nil
    diff.onFocusChange = nil
    diff.onConfirm = nil
    diff.onFoldsOpen = nil
    onRelease?(diff)
  }

  /// 区画の差分 1 つの中身・面・並びが変わった・初めての位置を決めた。
  func diffDidChange() {
    perform { needsCommit = true }
  }
}
