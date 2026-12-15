import AppKit
import OrbeEditorCore

/// コミット詳細キャッシュ・コミット一覧／個別差分・グラフ更新整合・未 push からの遷移。
extension EditorPaneView {
  func wireCommitDetails() {
    commitDetails.onEntryDidSettle = { [weak self] oid, _ in
      self?.commitDetailDidSettle(oid)
    }
  }

  /// セッションの `.changesCommit` スロット状態を左列の `commitTree` のアクティブ表示へ同期する。
  func syncCommitTreeActive() {
    guard let session = group?.editor else { return }
    let oid = session.commitOid(in: .changesCommit)
    let showingList = oid != nil && session.diff(in: .changesCommit) == nil
    scm.commitTree.setActive(oid, showingList: showingList)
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
  func openCommitList(
    oid: String, origin: CommitOrigin, opening: ScmPanel.Opening, revealsRow: Bool = false
  ) {
    guard let group else { return }
    commitDetails.load(oid)
    do {
      _ = try showCommitList(oid: oid, origin: origin)
    } catch {
      NSSound.beep()
      return
    }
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

  /// 変更タブ下部の「未 push のコミット」押下——対象を展開・読み込みしてグラフタブで開き、左列の該当行へ焦点を渡す。
  func openUnpushedCommit(_ oid: String) {
    commitDetails.load(oid)
    scm.commitTree.expand(oid)
    guard (try? showCommitList(oid: oid, origin: .changes)) != nil else {
      NSSound.beep()
      return
    }
    _ = scm.commitTree.reveal(.commit(oid: oid))
    returnFocus(to: .list)
  }

  /// グラフ更新後に、消えたコミットの `.changesCommit` スロットを閉じて整合させる。
  func graphDidApply() {
    if let session = group?.editor, let graph = scm.graph,
      let shownOid = session.commitOid(in: .changesCommit),
      !graph.commits.contains(where: { $0.oid == shownOid })
    {
      session.closeDiff(in: .changesCommit)
    }
    reconcileWithLists()
    refreshCurrentItem()
  }

  /// コミット詳細が確定（`.loaded` / `.failed`）した——表示中の該当コミット一覧へファイル列と概要を反映し、今の項目を更新する。
  func commitDetailDidSettle(_ oid: String) {
    if let session = group?.editor {
      for slot in [DiffSlot.changesCommit, .pullRequestCommit] {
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

  /// `showDiff(_:)` の `present` 直前で、保持済み一覧を最新のファイル列と先頭絵へ同期する。
  func syncHeldDiffListBeforePresent(_ list: EditorDiffList) {
    guard let session = group?.editor else { return }
    if let held = session.heldDiffList(in: .changes), held.list === list {
      list.setFiles(ScmBodyRules.files(of: held.id, root: scm.root, in: scm.changes))
      list.redrawLead()
    } else if let held = session.heldDiffList(in: .changesCommit), held.list === list,
      case .commit(let oid, let origin) = held.id
    {
      if commitDetails.detail(oid: oid) != nil {
        list.setFiles(commitFileKeys(oid: oid, origin: origin))
      }
      list.redrawLead()
    } else if let held = session.heldDiffList(in: .pullRequest), held.list === list,
      case .pullRequestOverview(let state) = held.id
    {
      syncPullRequestOverviewList(list, of: state)
    } else if let held = session.heldDiffList(in: .pullRequestCommit), held.list === list,
      case .commit(let oid, let origin) = held.id
    {
      if commitDetails.detail(oid: oid) != nil {
        list.setFiles(commitFileKeys(oid: oid, origin: origin))
      }
      list.redrawLead()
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
    if case .changes = origin, let found = scm.commitTree.commits.first(where: { $0.oid == oid }) {
      return found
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
