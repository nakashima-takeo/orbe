import AppKit
import OrbeEditorCore

/// 差分のファイルの見出し——差分の並びが区画ごとに描く絵（→ `DiffHeaderZone`）。pane は見出しの値を導く材料（左の列の
/// 一覧が持つファイルの事実と行数）を並びへ渡し、押されたときの操作と、見出しと同じ口のキー（v・c）を受ける。
extension EditorPaneView {
  /// 上のバーの今の項目に反映する、本体の個別の差分の値（本体が個別の差分でなければ nil）。
  var headerSubject: DiffFileHeader.Subject? {
    diff.map(DiffFileHeader.Subject.init)
  }

  /// 区画 `key` の見出しの事実と行数と、一覧と個別を行き来する部品（区画の差分 `diff` を用意していなければ `diff` に nil を
  /// 渡し、見出しは文書の未保存などの印を出さない）。表示できない差分には行数を出さない。個別は戻りボタン（「一覧」または
  /// 「概要」）を、一覧はパスのリンクを出す。
  func headerFacts(
    _ key: EditorDiff.Key, _ diff: EditorDiff?, _ shape: EditorDiffList.Shape
  ) -> DiffHeaderFacts {
    let subject =
      diff.map(DiffFileHeader.Subject.init)
      ?? DiffFileHeader.Subject(key: key, usesDocument: false, mark: .none)
    let unavailable = if case .unavailable? = diff?.content { true } else { false }
    let navigation: DiffHeaderNavigation =
      switch shape {
      case .single:
        switch key.kind {
        case .workingTree, .staged, .allChanges: .back(.list)
        case .pullRequest: .back(.overview)
        case .commit(let commit): .back(.commit(commit.shortSha))
        }
      case .files: .path
      }
    let unresolved =
      if case .pullRequest(let state) = key.kind {
        state.placements.unresolvedCounts[key.path] ?? 0
      } else {
        0
      }
    return DiffHeaderFacts(
      header: subject.header(scm: scm, commitDetails: commitDetails),
      lineCounts: unavailable ? nil : subject.lineCounts(scm: scm, commitDetails: commitDetails),
      navigation: navigation, unresolvedCount: unresolved,
      stageState: stageState(for: key, diff: diff))
  }

  /// Changes 見出し右端のステージ状態（PR・コミット・競合・変更なしは nil）。
  func stageState(for key: EditorDiff.Key, diff: EditorDiff?) -> DiffHeaderStageState? {
    guard key.kind.usesStageGutter else { return nil }
    let stagedFile = scm.changes.file(in: .staged, path: key.path)
    let unstagedFile = scm.changes.file(in: .changes, path: key.path)
    if unstagedFile?.isConflicted == true { return nil }
    switch key.kind {
    case .staged:
      return stagedFile != nil ? .staged : nil
    case .workingTree:
      return unstagedFile.map { .unstaged(canStage: $0.canStage, canDiscard: $0.canDiscard) }
    case .allChanges:
      switch (stagedFile, unstagedFile) {
      case (.some, nil):
        return .staged
      case (.some, let unstaged?):
        return .partial(diff?.stageProgress, canStage: unstaged.canStage)
      case (nil, let unstaged?):
        return .unstaged(canStage: unstaged.canStage, canDiscard: unstaged.canDiscard)
      case (nil, nil):
        return nil
      }
    case .pullRequest, .commit:
      return nil
    }
  }

  /// 区画 `key` の見出しの、並びの外へ渡す部品が押された。「一覧」は、一覧の見出しパスから入った個別ならその固定の戻り先を、
  /// 一覧以外から開いた個別なら押した時点の戻り先の一覧を出して、左の列でその見出しを選ぶ（保持している一覧と一致すれば
  /// 位置・状態を再利用し、戻り先が無ければ差分の表示を閉じる）。パスはそのファイルの個別を開く（出していた一覧を固定の戻り先と
  /// して保つ）。出せなければ beep する。
  func headerDidPress(_ key: EditorDiff.Key, _ control: DiffHeaderControl) {
    switch control {
    case .check, .viewed: toggleViewed(key)
    case .openFile: open(key.url, as: .pinned)
    case .back: backToList(from: key)
    case .path:
      switch key.kind {
      case .pullRequest, .commit:
        if (try? openDiff(key)) == nil { NSSound.beep() }
      case .workingTree, .staged, .allChanges:
        let single = ScmBodyRules.singleKey(of: key, in: scm.changes)
        let target: EditorSession.DiffReturn =
          shownScmList.map(EditorSession.DiffReturn.fixed)
          ?? .dynamic(keeping: returnList(of: single))
        if (try? openDiff(single, returnTo: target)) == nil { NSSound.beep() }
      }
    case .stageFile:
      if let file = scm.changes.file(in: .changes, path: key.path), !file.isConflicted,
        file.canStage
      {
        scm.stage([file.row])
      }
    case .unstageFile:
      if let file = scm.changes.file(in: .staged, path: key.path) {
        scm.unstage([file.row])
      }
    case .discardFile:
      if let file = scm.changes.file(in: .changes, path: key.path), file.canDiscard {
        confirmDiscard([file])
      }
    case .toggle: break
    }
  }

  private func backToList(from key: EditorDiff.Key) {
    guard let session = group?.editor else { return }
    let slot = key.kind.slot
    guard let id = session.pinnedReturnList(in: slot) ?? returnList(of: key) else {
      return session.closeDiff(in: slot)
    }
    switch id {
    case .allChanges, .section:
      guard (try? showScmList(id)) != nil else { return NSSound.beep() }
      revealListRow(id)
    case .pullRequestOverview(let state):
      guard (try? showPullRequestOverviewList(of: state)) != nil else { return NSSound.beep() }
      revealListRow(id)
    case .commit(let oid, let origin):
      guard (try? showCommitList(oid: oid, origin: origin)) != nil else { return NSSound.beep() }
      revealListRow(id)
    }
  }

  /// PR の差分のファイル `key` の確認済みを付け外しする（差分が持つ PR ごとの状態へ書く）。
  func toggleViewed(_ key: EditorDiff.Key) {
    guard case .pullRequest(let state) = key.kind else { return }
    state.setViewed(!state.isViewed(key.path), paths: [key.path])
  }

  /// PR の画面のキー v: 本体が PR の個別の差分のとき、そのファイルの確認済みを付け外しする（見出しの「確認済みにする」と同じ
  /// 口）。修飾の無い字のキーは key equivalent として pane に届かず、first responder の keyDown へ直行する（読むだけの面は
  /// 黙って捨てる）ので、ここで拾う。働くのは、本体が PR の個別の差分で、見出しに確認済みの部品が出ていて、焦点が次のどれかに
  /// あるとき（どれも字を打てない場所）: 差分の面の並び / pane 自身（一覧のために焦点を預かっている間を除く）/ PR のパネルの
  /// 列。焦点が列にあり、列で選んでいるファイルが本体のファイルと違えば、その diff を待たずに開いてから付け外しし、開けなければ
  /// ビープ音を鳴らして拒否する。押し続けて届く繰り返しは、付け外しせずに捨てる。扱ったら true。
  func handleViewedKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard flags.isEmpty, event.charactersIgnoringModifiers == "v",
      group?.editor.screen == .pullRequest, let diff = self.diff,
      headerFacts(diff.id, diff, .single).header.viewed != nil, let place = viewedKeyPlace()
    else { return false }
    guard !event.isARepeat else { return true }
    if place == .body { diffList?.stack.userDidInput() }
    if place == .list, !alignBodyWithListSelection() {
      NSSound.beep()
      return true
    }
    if let diff = self.diff { toggleViewed(diff.id) }
    return true
  }

  /// PR の画面のキー c: キーの行き先の差分の面の本文の、主のカーソルの行（選択があれば、その最初の行から最後の行まで。選択が
  /// 行頭で終わっていれば、その行は含めない）に新しいコメントの欄を開く（行の頭の印を押したのと同じ口）。働くのは、本体に PR
  /// の差分が出ていて、焦点が差分の面の並びにあり、キーの行き先が区画の本文（字を打つ場ではない所）のとき。欄を開けなければ（コメントできない行・1 つの
  /// まとまりに収まらない選択・コメントできる行をまだ求めていない間）、ビープ音を鳴らして拒否する。押し続けて届くキーリピートは捨てる——欄を開いた
  /// 後のキーリピートは、欄へ移った焦点の打鍵として届くので、キーを離すまで監視が捨てる（→ `keyRepeatIsSwallowed`）。扱ったら true。
  func handleCommentKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard flags.isEmpty, event.charactersIgnoringModifiers == "c",
      group?.editor.screen == .pullRequest, let diffList, let diff = diffList.keyDiff,
      let comments = diff.comments, !focusTakesTyping,
      window?.firstResponder === diffList.stack.responder,
      diffList.stack.isBodyPrimary,
      let surface = diffList.stack.keySurface,
      surface === diff.newSurface || surface === diff.oldSurface
    else { return false }
    guard !event.isARepeat else { return true }
    diffList.stack.userDidInput()
    guard let range = commentRange(diff, on: surface), comments.openDraft(range) else {
      NSSound.beep()
      return true
    }
    swallowedRepeat = "c"
    return true
  }

  /// 差分 `diff` の面 `surface` の本文の、主のカーソルの選択の行の範囲（並列の左の面なら古い側、ほかは新しい側の行）。
  private func commentRange(_ diff: EditorDiff, on surface: any TextSurface) -> DiffLineRange? {
    let version: DiffRows.Version = surface === diff.oldSurface ? .old : .new
    guard
      let text = version == .old ? diff.old?.text : diff.document?.text ?? diff.newRevision?.text
    else { return nil }
    let selection = surface.selectedRange
    let first = text.row(containing: selection.location)
    var last = text.row(containing: NSMaxRange(selection))
    if selection.length > 0, last > first, text.lineStart(last) == NSMaxRange(selection) {
      last -= 1
    }
    return DiffLineRange(
      start: DiffLine(version: version, line: first), end: DiffLine(version: version, line: last))
  }

  /// キー v を受ける焦点の場所。
  private enum ViewedKeyPlace {
    case body
    case list
  }

  /// 焦点がキー v を受ける場所にあるか（字を打つ場——入力の文脈を持つ view——は外す）。面自身の焦点は、一覧のために
  /// 預かっている間は左の列の焦点なので、受けない。
  private func viewedKeyPlace() -> ViewedKeyPlace? {
    guard !focusTakesTyping, let responder = window?.firstResponder as? NSView else { return nil }
    if responder === self, !focusIsInSidebar { return .body }
    if responder === diffList?.stack.responder { return .body }
    if responder.isDescendant(of: pullRequestList) { return .list }
    return nil
  }

  /// PR のパネルの列で選んでいる行がファイルで、本体のファイルと違えば、その diff を待たずに開く。本体が列の選択に揃った
  /// （選んでいるのがファイルでなければ、そのまま）なら true。
  private func alignBodyWithListSelection() -> Bool {
    guard case .file(let path)? = pullRequest.selection, diff?.id.path != path else { return true }
    pullRequest.openSelection(.browse)
    return diff?.id.path == path
  }
}
