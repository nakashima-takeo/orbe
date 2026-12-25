import AppKit
import OrbeEditorCore

extension EditorDiffList {
  var wanted: [EditorDiff.Key] {
    var keys = stack.nearbySections.compactMap { $0.base as? EditorDiff.Key }
    for key in [keySection, revealing, lineSelection?.key].compactMap({ $0 })
    where !keys.contains(key) {
      keys.append(key)
    }
    return keys.filter { !isCollapsed($0) && !failed.contains($0) }
  }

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

  func drainPendingDetach() {
    while !pendingDetach.isEmpty {
      let released = pendingDetach
      pendingDetach = []
      for diff in released { detach(diff) }
    }
  }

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

  func prepareNext() {
    preparingScheduled = false
    guard presented != nil, let key = nextToPrepare else { return }
    perform { prepare(key) }
    schedulePreparing()
  }

  func prepare(_ key: EditorDiff.Key) {
    guard prepared[key] == nil else { return }
    guard let diff = try? makeDiff(key) else {
      failed.insert(key)
      return
    }
    attach(diff, key)
  }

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

  func resumePendingRevealIfPresent() {
    guard let pending = pendingReveal, index[pending.key] != nil else { return }
    pendingReveal = nil
    reveal(pending.target, in: pending.key, motion: pending.motion)
  }

  func endReveal() {
    revealing = nil
    pendingReveal = nil
    for diff in prepared.values {
      diff.lineReveal = nil
      diff.comments?.endReveal()
    }
  }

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

  private func commentWrites(of key: EditorDiff.Key) -> PrCommentWrites {
    if let writes = commentWrites[key] { return writes }
    let writes = PrCommentWrites()
    writes.onBand = { [weak self] in self?.commentBandDidArrive(in: key) }
    commentWrites[key] = writes
    return writes
  }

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

  func diffDidChange() {
    perform { needsCommit = true }
  }
}
