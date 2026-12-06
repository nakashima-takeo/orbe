import Foundation

/// 変更の列の選択・キー・押下（検索結果の列と同じ型。→ `ScmListSource`）。
extension ScmPanel {
  /// 変更の列の状態。入力は status とタブ。git 管理外か、グラフのタブを出している（列が左の列に出ていない）なら無い
  /// （`.none`）。git 管理下かの判定の前と、区分の中身が今の status にまだ追いついていない間（`changesArePending`）は、前の行が
  /// 見えていてもこれから来る（`.coming`）。追いついていれば、区分の見出しがいつも在るので、ある（`.rows`）。
  var listState: EditorListState {
    if isManaged == false || tab == .graph { return .none }
    if isManaged == nil || changesArePending { return .coming }
    return layout.items.isEmpty ? .none : .rows
  }

  /// 列の状態を観測し、`reported` から変わったら知らせる。状態を決める値（判定・タブ・行の組・区分の中身を作っているか
  /// 〔`changesAreStale`・`buildJob`〕）はどれも観測するので、どの道で変わってもここが知らせる。
  func observeListState(_ reported: EditorListState) {
    withObservationTracking {
      _ = listState
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        let state = self.listState
        if state != reported { self.onListStateChange() }
        self.observeListState(state)
      }
    }
  }

  /// 行の開き方。
  struct Opening: Equatable {
    let focusesText: Bool

    /// シングルクリック・キーで行へ動いた: 開き、焦点は列のまま。
    static let browse = Opening(focusesText: false)
    /// ダブルクリック・Enter: 開いて本文へ。
    static let commit = Opening(focusesText: true)
  }

  /// 選んだ行を開く（区分の見出しはその区分の一覧、ファイルの行はそのファイルの個別。選択なしは開かない）。
  func openSelection(_ opening: Opening) {
    navigation.drop()
    guard let selection else { return }
    onOpenRow(selection, opening)
  }

  /// 行 `id` の diff（見出しは nil）。「ステージ済み」はステージ済み diff、「変更」は作業ツリー diff。
  func diffKey(of id: ScmRowID) -> EditorDiff.Key? {
    guard let path = id.path else { return nil }
    return EditorDiff.Key(root: root, path: path, kind: id.section.diffKind)
  }

  /// diff `key` の行（作業ツリー diff は「変更」、ステージ済み diff は「ステージ済み」の、そのパスの行。ほかは nil）。
  func rowID(of key: EditorDiff.Key) -> ScmRowID? {
    switch key.kind {
    case .workingTree: ScmRowID(section: .changes, path: key.path)
    case .staged: ScmRowID(section: .staged, path: key.path)
    case .allChanges, .pullRequest: nil
    }
  }

  /// diff `key` の行のファイル（絞り込みで隠れていても引ける。行が無ければ nil）。
  func file(of key: EditorDiff.Key) -> ScmChanges.File? {
    switch key.kind {
    case .workingTree: changes.file(in: .changes, path: key.path)
    case .staged: changes.file(in: .staged, path: key.path)
    case .allChanges:
      changes.file(in: .changes, path: key.path) ?? changes.file(in: .staged, path: key.path)
    case .pullRequest: nil
    }
  }

  /// diff `key` の追加と削除の行数（根のサービスが、開いている Changes の diff について数えた値。まだ数えていなければ nil）。
  func lineCounts(of key: EditorDiff.Key) -> GitLineCounts? {
    let kind: RootFiles.CountedDiffKind
    switch key.kind {
    case .workingTree: kind = .workingTree
    case .staged: kind = .staged
    case .allChanges: kind = .allChanges
    case .pullRequest: return nil
    }
    return liveFiles?.lineCounts[RootFiles.CountedDiff(path: key.path, kind: kind)]
  }

  /// 行 `id` が区分の中身に在れば選ぶ（区分の見出しは、区分の中身が今の status に追いついていれば在る。絞り込みで隠れていても
  /// 選ぶ——選択表示だけが出ない）。status がまだ届かない間と、区分の中身に無いファイルは選ばない。選んだら true。
  func reveal(_ id: ScmRowID, reveals: Bool = true) -> Bool {
    let exists =
      if let path = id.path {
        changes.file(in: id.section, path: path) != nil
      } else {
        !changesArePending
      }
    guard exists else { return false }
    select(id, reveals: reveals)
    return true
  }

  /// ↑↓: 区分の見出しとファイルの行を順に渡る（注記の行は飛ばす）。未選択なら先頭。動けば、その行を開く（間引く）。
  func moveSelection(by delta: Int, isRepeat: Bool, in layout: ScmLayout) {
    let rows = layout.items.indices
    guard !rows.isEmpty else { return }
    let before = selection
    var row: Int? = rows.first
    if let selection, let current = layout.index[selection] {
      row = current + delta
      while let next = row, rows.contains(next), layout.id(at: next) == nil { row = next + delta }
      if let next = row, !rows.contains(next) { row = nil }
    }
    if let row, let id = layout.id(at: row) { select(id) }
    if selection != before { navigation.didNavigate(isRepeat: isRepeat) }
  }

  /// ←: ファイルの行なら、その区分の見出しへ動いて一覧を開く（間引く）。見出しでは何もしない。
  func moveLeft(isRepeat: Bool) {
    guard let selection, selection.path != nil else { return }
    select(ScmRowID(section: selection.section, path: nil))
    navigation.didNavigate(isRepeat: isRepeat)
  }

  /// →: 区分の見出しなら、その区分の最初のファイルの行へ動いて個別を開く（間引く）。
  func moveRight(isRepeat: Bool, in layout: ScmLayout) {
    guard let selection, selection.path == nil,
      let range = layout.fileRanges[selection.section], !range.isEmpty,
      let first = layout.id(at: range.lowerBound)
    else { return }
    select(first)
    navigation.didNavigate(isRepeat: isRepeat)
  }

  /// Enter: 選んでいる行を開いて本文へ。
  func activateSelection() {
    openSelection(.commit)
  }

  // MARK: - 押下

  func click(_ row: Int, in layout: ScmLayout) {
    guard let id = layout.id(at: row) else { return }
    select(id)
    openSelection(.browse)
  }

  func doubleClick(_ row: Int, in layout: ScmLayout) {
    guard let id = layout.id(at: row) else { return }
    select(id)
    openSelection(.commit)
  }

  /// 区分の一括操作（左の列の区分の見出しと、区分の一覧の先頭の帯が同じ入口を使う）。入るファイルが無ければ何もしない。破棄は
  /// 確認を経る。
  func performBulk(_ control: ScmControl) {
    switch control {
    case .unstageAll where !changes.staged.isEmpty: unstage(changes.staged.map(\.row))
    case .stageAll where !changes.committable.isEmpty: stage(changes.committable.map(\.row))
    case .discardAll where !changes.discardable.isEmpty: onDiscard(changes.discardable)
    default: break
    }
  }

  /// 行の中の部品を押した（押せない姿の部品は列が渡さない）。ステージ・解除・確認を出さない破棄（ゴミ箱へ移すだけのもの）
  /// は、押した行と後継の行（同じ区分の次の行。無ければ前の行。区分の最後の 1 件なら後継なし）を錨として返す——同じ位置で
  /// 続けて押すと、次の行が次々に処理され、区分が尽きた後にポインタの下へ来たものは働かない。確認を経る破棄と
  /// 見出しの一括操作は返さない。
  @discardableResult
  func press(_ row: Int, _ control: ScmControl, in layout: ScmLayout) -> RowListAnchor<ScmRowID>? {
    guard row < layout.items.count else { return nil }
    switch layout.items[row] {
    case .header: performBulk(control)
    case .file(let section, let file):
      switch control {
      case .stage:
        stage([file.row])
        return layout.anchor(pressing: row, in: section)
      case .unstage:
        unstage([file.row])
        return layout.anchor(pressing: row, in: section)
      case .discard:
        onDiscard([file])
        return ScmDiscardGate.needsConfirmation([file])
          ? nil : layout.anchor(pressing: row, in: section)
      default: break
      }
    case .note: break
    }
    return nil
  }
}

/// 行の中の部品（行の view が位置から答え、パネルが意味へ写す）。
enum ScmControl: Int {
  case discard, stage, unstage
  case discardAll, stageAll, unstageAll
}
