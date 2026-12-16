import Foundation

/// コミット一覧パネルの UI 状態（複数展開・選択・焦点・キー操作・クリック規則）を担う共有モデル。
/// Changes のグラフタブと PR のコミットタブで共通に使う。
@MainActor @Observable
final class CommitTreeModel {
  /// 本体で現在表示しているコミットとその粒度（一覧か個別か）。
  enum ActiveDisplay: Equatable {
    case list(oid: String)
    case single(oid: String)

    var oid: String {
      switch self {
      case .list(let oid), .single(let oid): oid
      }
    }
  }

  @ObservationIgnored let details: CommitDetailStore
  @ObservationIgnored let navigation = RowNavigationThrottle()

  private(set) var commits: [CommitSummary] = []
  private(set) var leadingNote: CommitListLayout.LeadingNote?
  private(set) var hasMore = false
  private(set) var expanded: Set<String> = []
  private(set) var selection: CommitRowID?
  private(set) var activeDisplay: ActiveDisplay?
  private(set) var layout: CommitListLayout = .empty
  private(set) var rowsVersion = 0
  private(set) var revealVersion = 0
  private(set) var isFocused = false
  private(set) var wantsFocus = false

  typealias FileOpener = (String, GitCommitDetail.File, ScmPanel.Opening) -> Void

  @ObservationIgnored var onOpenCommit: (String, ScmPanel.Opening) -> Void = { _, _ in }
  @ObservationIgnored var onOpenFile: FileOpener = { _, _, _ in }
  @ObservationIgnored var onShowMore: () -> Void = {}
  @ObservationIgnored var onFocusChange: (Bool) -> Void = { _ in }

  init(details: CommitDetailStore) {
    self.details = details
    navigation.open = { [weak self] in self?.openSelection(.browse) }
    observeDetails()
  }

  var activeOid: String? { activeDisplay?.oid }

  var hasSelectableRows: Bool { !commits.isEmpty }

  /// 展開中の OID と `activeOid` の重複排除和集合。
  var trackedOids: [String] {
    var result: [String] = []
    var seen: Set<String> = []
    for commit in commits where expanded.contains(commit.oid) && seen.insert(commit.oid).inserted {
      result.append(commit.oid)
    }
    for oid in expanded where seen.insert(oid).inserted {
      result.append(oid)
    }
    if let activeOid, seen.insert(activeOid).inserted {
      result.append(activeOid)
    }
    return result
  }

  /// コミット一覧を差し替える。一覧から消えた OID は展開・選択・表示中状態から除く。
  func setCommits(
    _ commits: [CommitSummary], leadingNote: CommitListLayout.LeadingNote? = nil, hasMore: Bool
  ) {
    self.commits = commits
    self.leadingNote = leadingNote
    self.hasMore = hasMore
    let validOids = Set(commits.map(\.oid))
    expanded = expanded.intersection(validOids)
    if let selection {
      let oid =
        switch selection {
        case .commit(let oid): oid
        case .file(let oid, _): oid
        }
      if !validOids.contains(oid) { self.selection = nil }
    }
    if let activeDisplay, !validOids.contains(activeDisplay.oid) {
      self.activeDisplay = nil
    }
    rebuildLayout()
  }

  /// データと間引きだけを初期化する（焦点状態には触れない）。
  func reset() {
    navigation.drop()
    commits = []
    leadingNote = nil
    hasMore = false
    expanded = []
    selection = nil
    activeDisplay = nil
    rebuildLayout()
  }

  /// 本体で現在表示しているコミットと粒度を同期する。
  func setActive(_ oid: String?, showingList: Bool) {
    let next: ActiveDisplay? = oid.map { showingList ? .list(oid: $0) : .single(oid: $0) }
    guard next != activeDisplay else { return }
    activeDisplay = next
    rebuildLayout()
  }

  /// コミット `oid` を展開して詳細読み込みを始める（他コミットの展開は維持する）。
  func expand(_ oid: String) {
    guard commits.contains(where: { $0.oid == oid }) else { return }
    let inserted = expanded.insert(oid).inserted
    details.load(oid)
    if inserted { rebuildLayout() }
  }

  /// コミット `oid` の子行を畳む。子ファイルを選択していた場合は親コミットへ移す。
  func collapse(_ oid: String) {
    guard expanded.remove(oid) != nil else { return }
    if case .file(oid, _)? = selection { selection = .commit(oid: oid) }
    rebuildLayout()
  }

  func select(_ id: CommitRowID?, reveals: Bool = true) {
    guard selection != id else {
      if reveals, id != nil { revealVersion &+= 1 }
      return
    }
    selection = id
    if reveals, id != nil { revealVersion &+= 1 }
  }

  /// 行 `id` が一覧に存在すれば選ぶ。`.file` で親コミットが閉じていれば展開する。
  @discardableResult
  func reveal(_ id: CommitRowID, reveals: Bool = true) -> Bool {
    switch id {
    case .commit(let oid):
      guard commits.contains(where: { $0.oid == oid }) else { return false }
      select(id, reveals: reveals)
      return true
    case .file(let oid, let path):
      guard commits.contains(where: { $0.oid == oid }), details.file(oid: oid, path: path) != nil
      else { return false }
      if expanded.insert(oid).inserted { rebuildLayout() }
      select(id, reveals: reveals)
      return true
    }
  }

  func reloadIncomplete() {
    details.reloadIncomplete(trackedOids)
  }

  // MARK: - 焦点と非表示

  func requestFocus() {
    wantsFocus = true
  }

  func cancelFocusRequest() {
    if wantsFocus { wantsFocus = false }
  }

  func focusRequestDidApply() {
    wantsFocus = false
  }

  func focusDidChange(_ focused: Bool) {
    guard isFocused != focused else { return }
    isFocused = focused
    if !focused { navigation.drop() }
    onFocusChange(focused)
  }

  func panelDidHide() {
    navigation.drop()
    if isFocused {
      isFocused = false
      onFocusChange(false)
    }
    cancelFocusRequest()
  }

  // MARK: - クリック・キー操作

  func click(_ row: Int, in layout: CommitListLayout) {
    guard layout.items.indices.contains(row) else { return }
    navigation.drop()
    switch layout.items[row] {
    case .commit(let summary, _, _, _, _):
      let oid = summary.oid
      if activeDisplay == .list(oid: oid), expanded.contains(oid) {
        expanded.remove(oid)
        select(.commit(oid: oid), reveals: false)
        rebuildLayout()
      } else {
        expanded.insert(oid)
        details.load(oid)
        select(.commit(oid: oid), reveals: false)
        rebuildLayout()
        onOpenCommit(oid, .browse)
      }
    case .file(let oid, let file, _):
      select(.file(oid: oid, path: file.path), reveals: false)
      onOpenFile(oid, file, .browse)
    case .leadingNote, .childNote:
      break
    case .more:
      onShowMore()
    }
  }

  func doubleClick(_ row: Int, in layout: CommitListLayout) {
    guard layout.items.indices.contains(row), case .file(let oid, let file, _) = layout.items[row]
    else { return }
    navigation.drop()
    select(.file(oid: oid, path: file.path), reveals: false)
    onOpenFile(oid, file, .commit)
  }

  /// ↑↓: 見える選択可能行を移動して間引きの後に本体を開く（未展開コミットを自動展開しない）。
  func moveSelection(by delta: Int, isRepeat: Bool, in layout: CommitListLayout) {
    let rows = layout.items.indices
    guard !rows.isEmpty else { return }
    let before = selection
    var row: Int? = rows.first { layout.id(at: $0) != nil }
    if let selection, let current = layout.index[selection] {
      row = current + delta
      while let next = row, rows.contains(next), layout.id(at: next) == nil { row = next + delta }
      if let next = row, !rows.contains(next) { row = nil }
    }
    if let row, let id = layout.id(at: row) { select(id) }
    if selection != before { navigation.didNavigate(isRepeat: isRepeat) }
  }

  /// →: 未展開コミットなら展開＋読み込み（選択はコミット行のまま）。展開済みで子ファイルがあれば最初の子へ移動。
  func moveRight(isRepeat: Bool, in layout: CommitListLayout) {
    guard case .commit(let oid)? = selection else { return }
    if !expanded.contains(oid) {
      expand(oid)
      return
    }
    guard let current = layout.index[.commit(oid: oid)],
      layout.items.indices.contains(current + 1),
      case .file(oid, let file, _) = layout.items[current + 1]
    else { return }
    select(.file(oid: oid, path: file.path))
    navigation.didNavigate(isRepeat: isRepeat)
  }

  /// ←: 展開済みコミットなら畳む。子ファイルなら親コミットへ移動して一覧を開く。
  func moveLeft(isRepeat: Bool) {
    switch selection {
    case .commit(let oid)?:
      collapse(oid)
    case .file(let oid, _)?:
      select(.commit(oid: oid))
      navigation.didNavigate(isRepeat: isRepeat)
    case nil:
      break
    }
  }

  /// Enter: 選択中のコミット一覧または子ファイル個別を開いて本文へ焦点を移す。
  func activateSelection() {
    openSelection(.commit)
  }

  /// Esc: 選択を解除する（キーリピートは無視）。
  func escape(isRepeat: Bool) {
    guard !isRepeat else { return }
    navigation.drop()
    select(nil, reveals: false)
  }

  func openSelection(_ opening: ScmPanel.Opening) {
    navigation.drop()
    switch selection {
    case .commit(let oid)?:
      details.load(oid)
      onOpenCommit(oid, opening)
    case .file(let oid, let path)?:
      guard let file = details.file(oid: oid, path: path) else { return }
      onOpenFile(oid, file, opening)
    case nil:
      break
    }
  }

  // MARK: - 内部

  func rebuildLayout() {
    let next = CommitListLayout.build(
      commits: commits, leadingNote: leadingNote, hasMore: hasMore, expanded: expanded,
      details: details.entries, activeOid: activeOid)
    guard next != layout else { return }
    layout = next
    rowsVersion &+= 1
  }

  private func observeDetails() {
    let seen = details.version
    withObservationTracking {
      _ = details.version
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        if self.details.version != seen, !self.expanded.isEmpty {
          self.rebuildLayout()
        }
        self.observeDetails()
      }
    }
  }
}
