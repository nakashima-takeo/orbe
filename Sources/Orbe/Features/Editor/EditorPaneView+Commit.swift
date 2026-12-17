import AppKit
import OrbeEditorCore

/// コミット詳細キャッシュ・コミット一覧／個別差分・一覧から外れたコミットの閉じ判定（グラフ・PR）・未 push からの遷移。
extension EditorPaneView {
  /// Changes のグラフと PR のコミットタブで共通に使うコミット一覧の列。
  static func commitList(_ model: CommitTreeModel) -> RowList<CommitListSource> {
    RowList(
      source: CommitListSource(model: model), rowHeight: Theme.Layout.editorCommitListRowHeight)
  }

  func wireCommitDetails() {
    commitDetails.onEntryDidSettle = { [weak self] oid, _ in
      self?.commitDetailDidSettle(oid)
    }
  }

  /// セッションの `.changesCommit` / `.pullRequestCommit` スロット状態を両パネルの `commitTree` へ同期する。
  func syncCommitTrees() {
    guard let session = group?.editor else { return }
    let changesOid = session.commitOid(in: .changesCommit)
    scm.commitTree.setActive(
      changesOid, showingList: changesOid != nil && session.diff(in: .changesCommit) == nil)
    if let state = pullRequest.state, session.pullRequestState === state {
      let prOid = session.commitOid(in: .pullRequestCommit)
      pullRequest.commitTree.setActive(
        prOid, showingList: prOid != nil && session.diff(in: .pullRequestCommit) == nil)
    } else {
      pullRequest.commitTree.setActive(nil, showingList: false)
    }
  }

  /// コミット `oid` の概要と全ファイル一覧を本体に出す（画面は選ばない）。同じコミットの一覧を保持していれば
  /// スクロール位置と区画ごとの状態を保ったまま出し直し、無ければ `CommitOverviewZone` を添えて作る。
  @discardableResult
  func showCommitList(oid: String, origin: CommitOrigin) throws -> EditorDiffList? {
    guard let session = group?.editor else { return nil }
    let id = DiffListID.commit(oid: oid, origin: origin)
    let slot = origin.slot
    let files = commitFileKeys(oid: oid, origin: origin)
    let lead: (any EditorDiffLead)? =
      session.heldDiffList(in: slot)?.id == id
      ? nil : makeCommitOverviewZone(oid: oid, origin: origin, language: session.surfaces.language)
    return try session.showDiffList(id, files: files, lead: lead)
  }

  /// コミット `oid` の一覧を開き、出自の画面を選ぶ。左列からの操作は選択を維持し、⌘P 等列外からは `revealsRow: true` で左列を合わせる。
  /// 一覧をスロットに出してから詳細を読み込む（読み込みの確定が本体の整合を呼び戻しても、自動で出す一覧と競合しない）。
  func openCommitList(
    oid: String, origin: CommitOrigin, opening: ScmPanel.Opening, revealsRow: Bool = false
  ) {
    guard let group else { return }
    do {
      _ = try showCommitList(oid: oid, origin: origin)
    } catch {
      NSSound.beep()
      return
    }
    commitDetails.load(oid)
    if revealsRow {
      revealListRow(.commit(oid: oid, origin: origin))
    } else {
      diffAwaitingRow = nil
    }
    group.editor.selectScreen(origin.screen)
    focusBodyIfAsked(opening)
  }

  /// コミット `oid` の変更ファイル `file` を個別差分として開く（左列の子ファイル行操作）。
  func openCommitFile(
    oid: String, file: GitCommitDetail.File, origin: CommitOrigin, opening: ScmPanel.Opening
  ) {
    guard let group else { return }
    let detail = commitDetails.detail(oid: oid)
    let root = origin.screen == .pullRequest ? pullRequest.root : scm.root
    let key = EditorDiff.Key(
      root: root, path: file.path,
      kind: .commit(
        EditorDiff.CommitDiff(
          oid: oid, parent: detail?.firstParent, originalPath: file.originalPath, origin: origin)))
    do {
      try group.editor.openDiff(key, returnTo: .dynamic(keeping: .commit(oid: oid, origin: origin)))
    } catch {
      NSSound.beep()
      return
    }
    diffAwaitingRow = nil
    group.editor.selectScreen(origin.screen)
    focusBodyIfAsked(opening)
  }

  /// 変更タブ下部の「未 push のコミット」押下——グラフタブでそのコミットの一覧を開いて読み込み、グラフの列でその行を展開して
  /// 選ぶ（→ `revealListRow`）。行があれば焦点を列へ渡す。行が無ければ列の選択を外して焦点を本体へ移す——グラフを読んでいる
  /// 最中なら、読み終えたグラフに行が現れたときに展開して選ぶ（焦点は動かさない）。
  func openUnpushedCommit(_ oid: String) {
    guard let group else { return }
    guard (try? showCommitList(oid: oid, origin: .changes)) != nil else {
      NSSound.beep()
      return
    }
    commitDetails.load(oid)
    group.editor.selectScreen(.changes)
    if revealListRow(.commit(oid: oid, origin: .changes), expands: true) {
      returnFocus(to: .list)
    } else {
      scm.commitTree.select(nil)
      layoutSubtreeIfNeeded()
      focusEditor()
    }
  }

  /// 本体に出ているコミットが一覧（Changes のグラフ・PR のコミット）から外れていれば、そのスロットを閉じるか決める。一覧が
  /// 履歴（PR はその範囲）を全部持っていれば消えたと分かるので閉じ、窓・上限で省いた分があれば押し出されただけかもしれない
  /// ので git に 1 度だけ問い、消えたと確定したときだけ閉じる（押し出されただけ・分からないなら閲覧を保つ）。グラフは未 push の
  /// 読みと別に届くので、未 push の読みにあるコミットは全部持つグラフに無くても git に問う（グラフの読みが古いだけかもしれない）。
  /// 問い直すのは、グラフか HEAD のコミットが替わったとき（窓の外での取り消し・amend はグラフを変えないことがある）。閉じたら true。
  func closeRemovedCommits(in session: EditorSession) -> Bool {
    closeRemovedPullRequestCommit(in: session) || closeRemovedGraphCommit(in: session)
  }

  private func closeRemovedGraphCommit(in session: EditorSession) -> Bool {
    guard let graph = scm.graph, let shownOid = session.commitOid(in: .changesCommit),
      !graph.commits.contains(where: { $0.oid == shownOid })
    else {
      graphCommitRemoval.clear()
      return false
    }
    if !graph.hasMore, !scm.unpushedCommits.contains(where: { $0.oid == shownOid }) {
      graphCommitRemoval.clear()
      session.closeDiff(in: .changesCommit)
      return true
    }
    let key = GraphCommitRemovalKey(graph: graph, head: scm.headPush?.commit, oid: shownOid)
    guard let token = graphCommitRemoval.begin(key) else { return false }
    scm.checkCommitInGraphScope(shownOid) { [weak self] inScope in
      guard let self, inScope == false, graphCommitRemoval.isCurrent(token),
        let session = group?.editor, session.commitOid(in: .changesCommit) == shownOid,
        let graph = scm.graph, !graph.commits.contains(where: { $0.oid == shownOid })
      else { return }
      graphCommitRemoval.clear()
      session.closeDiff(in: .changesCommit)
    }
    return false
  }

  private func closeRemovedPullRequestCommit(in session: EditorSession) -> Bool {
    guard let state = pullRequest.state, let content = state.content,
      session.pullRequestState === state,
      let shownOid = session.commitOid(in: .pullRequestCommit),
      !content.commits.contains(where: { $0.oid == shownOid })
    else {
      pullRequestCommitRemoval.clear()
      return false
    }
    guard content.commitCount > content.commits.count else {
      pullRequestCommitRemoval.clear()
      session.closeDiff(in: .pullRequestCommit)
      return true
    }
    guard case .ready(_, let ends) = state.bounds, let repo = state.repo else {
      pullRequestCommitRemoval.clear()
      return false
    }
    let key = PullRequestCommitRemovalKey(
      state: ObjectIdentifier(state), ends: ends, oid: shownOid)
    guard let token = pullRequestCommitRemoval.begin(key) else { return false }
    repo.isCommitInRange(shownOid, after: ends.mergeBase, upTo: ends.head) { [weak self] inRange in
      guard let self, inRange == false, pullRequestCommitRemoval.isCurrent(token),
        let session = group?.editor, pullRequest.state === state,
        session.pullRequestState === state,
        session.commitOid(in: .pullRequestCommit) == shownOid,
        let content = state.content, !content.commits.contains(where: { $0.oid == shownOid })
      else { return }
      pullRequestCommitRemoval.clear()
      session.closeDiff(in: .pullRequestCommit)
    }
    return false
  }

  /// グラフを 1 回読み終えた——本体を整合させ（消えたコミットの一覧と個別はそこで閉じ、読み終えたグラフに待っている行が
  /// 無ければ待ちを捨てる）、今の項目を更新する。
  func graphDidRead() {
    reconcileWithLists()
    refreshCurrentItem()
  }

  /// コミット詳細が確定（`.loaded` / `.failed`）した——表示中の該当コミット一覧へファイル列と概要を反映し、今の項目を更新する。
  func commitDetailDidSettle(_ oid: String) {
    if let session = group?.editor {
      for slot in DiffSlot.allCases where slot.mode == .commits {
        if let held = session.heldDiffList(in: slot),
          case .commit(let heldOid, let origin) = held.id,
          heldOid == oid,
          session.diff(in: slot) == nil,
          diffList === held.list
        {
          held.list.setFiles(commitFileKeys(oid: oid, origin: origin))
          held.list.redrawLead()
        }
      }
      if case .commit(let commit)? = diff?.id.kind, commit.oid == oid {
        diffList?.refreshHeaders()
      }
    }
    reconcileWithLists()
    refreshCurrentItem()
  }

  /// コミット `oid` の変更ファイルから、差分の並びへ渡すキー列を組む（未取得・空は空列）。
  func commitFileKeys(oid: String, origin: CommitOrigin) -> [EditorDiff.Key] {
    guard let detail = commitDetails.detail(oid: oid) else { return [] }
    let root = origin.screen == .pullRequest ? pullRequest.root : scm.root
    return detail.files.map { file in
      EditorDiff.Key(
        root: root, path: file.path,
        kind: .commit(
          EditorDiff.CommitDiff(
            oid: oid, parent: detail.firstParent, originalPath: file.originalPath, origin: origin)))
    }
  }

  private func makeCommitOverviewZone(
    oid: String, origin: CommitOrigin, language: @escaping () -> Language
  ) -> CommitOverviewZone {
    let summary = commitSummary(oid: oid, origin: origin)
    let isUnpushed: () -> Bool =
      switch origin {
      case .changes: { [weak scm] in scm?.isCommitUnpushed(oid) ?? false }
      case .pullRequest: { false }
      }
    return CommitOverviewZone(
      summary: summary, store: commitDetails, isUnpushed: isUnpushed, language: language)
  }

  private func commitSummary(oid: String, origin: CommitOrigin) -> CommitSummary {
    let commits: [CommitSummary] =
      switch origin {
      case .changes: scm.commitTree.commits
      case .pullRequest: pullRequest.commitTree.commits
      }
    if let found = commits.first(where: { $0.oid == oid }) {
      return found
    }
    if origin == .changes, let unpushed = scm.unpushedCommitSummary(of: oid) {
      return unpushed
    }
    if let detail = commitDetails.detail(oid: oid) {
      return CommitSummary(
        oid: detail.oid, subject: detail.subject, author: detail.author,
        authoredAt: detail.authoredAt, isMerge: detail.isMerge,
        isUnpushed: origin == .changes && scm.isCommitUnpushed(oid))
    }
    return CommitSummary(
      oid: oid, subject: "", author: nil, authoredAt: nil, isMerge: false,
      isUnpushed: origin == .changes && scm.isCommitUnpushed(oid))
  }
}
