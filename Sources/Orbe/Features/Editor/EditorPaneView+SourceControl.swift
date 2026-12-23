import AppKit
import OrbeEditorCore

/// ソース管理パネルの結線——行から一覧と個別を開く・行の右クリックのメニュー・区分の中身の差し替えに本体を追わせる・破棄の
/// 確認・左列のタブの切り替え・列（変更の列・グラフの列）の ⌘↑（コミットのポップアップを開く）。
extension EditorPaneView {
  static func scmList(_ scm: ScmPanel) -> RowList<ScmListSource> {
    RowList(source: ScmListSource(panel: scm), rowHeight: Theme.Layout.editorRow)
  }

  func wireSourceControl() {
    scm.onOpenRow = { [weak self] id, opening in self?.openScmRow(id, opening) }
    scm.onChangesDidApply = { [weak self] previous, emptied in
      self?.changesDidApply(previous: previous, emptied: emptied)
    }
    scm.onDiscard = { [weak self] files in self?.confirmDiscard(files) }
    scm.menu = { [weak self] id in self?.changesRowMenu(id) }
    scm.onListStateChange = { [weak self] in self?.reconcileWithLists() }
    scm.onSelectTab = { [weak self] tab in self?.selectScmTab(tab) }
    scm.onGraphDidRead = { [weak self] in self?.graphDidRead() }
    scm.onHeadDidMove = { [weak self] in self?.reconcileWithLists() }
    scm.onSelectUnpushedCommit = { [weak self] oid in self?.openUnpushedCommit(oid) }
    scm.commitTree.onOpenCommit = { [weak self] oid, opening in
      self?.openCommitList(oid: oid, origin: .changes, opening: opening)
    }
    scm.commitTree.onOpenFile = { [weak self] oid, file, opening in
      self?.openCommitFile(oid: oid, file: file, origin: .changes, opening: opening)
    }
    scm.commitTree.menu = { [weak self] commit in self?.commitMenu(commit, origin: .changes) }
    scm.commitTree.onShowMore = { [weak self] in self?.scm.showMoreCommits() }
    scm.autoFetchEnabled = { [weak self] in self?.settings()[SettingKeys.scmAutoFetch] ?? false }
    commitPopup.language = { [weak self] in self?.localization.language ?? .systemDefault }
    commitPopup.menuDidClose = { [weak self] dismissal in self?.containerDidClose(dismissal) }
  }

  /// 左列のタブ（「変更」↔「グラフ」）を切り替える要求をセッションへ書く。
  func selectScmTab(_ tab: ScmPanel.Tab) {
    guard let session = group?.editor else { return }
    session.selectDiffMode(tab == .graph ? .commits : .primary, on: .changes)
  }

  /// ソース管理の件数と行の組が差し替わった。件数が 1 以上から 0 になったら変更タブスロットだけを閉じ（グラフタブのコミットは維持）、
  /// 区分の中身を作り直していれば本体を追わせ、本体の差分を整合させ、開いている変更ファイルの一覧の中身を作り直す。
  private func changesDidApply(previous: ScmChanges?, emptied: Bool) {
    if emptied { group?.editor.closeDiff(in: .changes) }
    if let previous { followChanges(from: previous) }
    reconcileWithLists()
    refreshCurrentItem()
  }

  /// 区分の中身が `previous` から作り直された。変更タブで本体に出ている一覧には、その区分のファイルの集合が変わったときだけ
  /// ファイルの並びを渡し（見せていない一覧には渡さず、出すときに合わせる）、先頭の帯を描き直させる。個別のファイルが区分を
  /// 移っていれば、移った先の同じファイルの個別を開き（裏スロットの追従では表示モードを変えず、保持している一覧は残す）、
  /// 左の列でその行を選ぶ（列は動かさない——続けて押す働きの錨を外さない）。
  private func followChanges(from previous: ScmChanges) {
    guard let session = group?.editor else { return }
    let changes = scm.changes
    if let held = session.heldDiffList(in: .changes) {
      if previous.fileSetKey(for: held.id) != changes.fileSetKey(for: held.id) {
        if diffList === held.list {
          held.list.setFiles(ScmBodyRules.files(of: held.id, root: scm.root, in: changes))
        } else {
          changesListPendingSync = held.list
        }
      }
      held.list.redrawLead()
    }
    let target: EditorSession.DiffReturn =
      session.pinnedReturnList(in: .changes).map(EditorSession.DiffReturn.fixed)
      ?? .dynamic(keeping: session.heldDiffList(in: .changes)?.id)
    guard let key = session.diff(in: .changes)?.id,
      let next = ScmBodyRules.follow(key, from: previous, to: changes),
      (try? session.openDiff(next, returnTo: target, activatesMode: false)) != nil
    else { return }
    if let row = ScmBodyRules.row(of: next, in: changes) { scm.select(row, reveals: false) }
  }

  /// 面の workspace の実効設定が変わった（裏の fetch を欲しがるか決め直す）。
  func settingsDidChange() {
    scm.decideAutoFetch()
  }

  /// ソース管理パネルが見えている（左の列が開いていて、ソース管理のパネルを出している）。
  var showsSourceControl: Bool { sidebar.isOpen && shell.panel == .sourceControl }

  /// 焦点がソース管理パネルの列（変更の列またはグラフのコミット列。列のために面が預かっている焦点を含む）か絞り込みの欄にあるか。
  var focusIsInSourceControl: Bool {
    showsSourceControl
      && (scm.isFilterFocused
        || focusIsInSidebar && (scm.isListFocused || heldListFocus == .changes))
  }

  /// 行を開く——「すべての変更」と区分の見出しはその一覧、ファイルの行はその個別（保持している一覧は、そのファイルの戻り先なら
  /// 残す）。Changes の画面を選ぶ。開けなければ beep し、画面を選ばない。左の列の選択は、列が自分で動かしたまま。本文へ焦点を移す
  /// 開き方でなければ焦点に触らない（列に残る。遅れて走るキーの開きが、その間に人が移した焦点を奪わない）。
  func openScmRow(_ id: ScmRowID, _ opening: ScmPanel.Opening) {
    guard let group else { return }
    do {
      switch id {
      case .allChanges:
        try showScmList(.allChanges)
      case .section(let section):
        try showScmList(.section(section))
      case .file(let section, let path):
        let key = EditorDiff.Key(root: scm.root, path: path, kind: section.diffKind)
        try group.editor.openDiff(key, returnTo: .dynamic(keeping: returnList(of: key)))
      }
    } catch {
      NSSound.beep()
      return
    }
    diffAwaitingRow = nil
    group.editor.selectScreen(.changes)
    focusBodyIfAsked(opening)
  }

  /// diff `key` を開き、左の列でその行を選んで見える所へ送り、その種類の画面（作業ツリー・ステージ済みは Changes、PR は PR）を
  /// 選ぶ（列の外から開く入口）。開けなければ beep し、画面を選ばない。
  func openScmDiff(_ key: EditorDiff.Key, _ opening: ScmPanel.Opening) {
    guard let group else { return }
    do {
      try openDiff(key)
    } catch {
      NSSound.beep()
      return
    }
    group.editor.selectScreen(key.kind.screen)
    focusBodyIfAsked(opening)
  }

  /// 一覧 `id` を本体に出し、左の列でその区分の見出しを選んで見える所へ送り、Changes の画面を選ぶ（列の外から開く入口）。
  /// 出せなければ beep し、画面を選ばない。
  func openScmList(_ id: DiffListID, _ opening: ScmPanel.Opening) {
    guard let group else { return }
    do {
      try showScmList(id)
    } catch {
      NSSound.beep()
      return
    }
    revealListRow(id)
    group.editor.selectScreen(id.screen)
    focusBodyIfAsked(opening)
  }

  /// 本体に出ている一覧の識別（本体が個別か、一覧を出していなければ nil）。
  var shownDiffList: DiffListID? {
    guard let session = group?.editor, session.diff(on: session.screen) == nil else { return nil }
    return session.heldDiffList(on: session.screen)?.id
  }

  /// 本体に出ている Changes 変更タブの一覧の識別（本体が個別か、変更タブの一覧を出していなければ nil）。
  var shownScmList: DiffListID? {
    shownDiffList.flatMap { $0.slot == .changes ? $0 : nil }
  }

  /// 本文へ焦点を移す開き方なら、配置を済ませて本文へ焦点を移す。
  func focusBodyIfAsked(_ opening: ScmPanel.Opening) {
    guard opening.focusesText else { return }
    layoutSubtreeIfNeeded()
    focusEditor()
  }

  /// 破棄。戻すパスを含めば面の中の確認を出し、「破棄」で、確認した中身（見えていた行と行き先）をそのまま渡す（確定までに
  /// status が変わっても、根のサービスが呼んだ時点の index で選び直し、見えていた行き先と違えば断る）。ゴミ箱へ移すものだけなら
  /// そのまま。
  func confirmDiscard(_ files: [ScmChanges.File]) {
    let scm = self.scm
    let content = ScmDiscardGate.content(files)
    guard ScmDiscardGate.needsConfirmation(files) else {
      scm.discard(content)
      return
    }
    confirm.show(ScmDiscardGate.confirmation(files, language: localization.language)) {
      scm.discard(content)
    }
  }

  /// 列（変更の列・グラフの列）の ⌘↑——どの行を選んでいても、何も選んでいなくても、コミットのポップアップを開く（開いていれば
  /// 何もしない）。絞り込みの欄では扱わない。扱ったら true。
  func handleSourceControlKey(_ event: NSEvent) -> Bool {
    guard focusIsInSourceControl, scm.isListFocused else { return false }
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard flags == [.command], event.specialKey == .upArrow else { return false }
    commitPopup.open()
    return true
  }
}
