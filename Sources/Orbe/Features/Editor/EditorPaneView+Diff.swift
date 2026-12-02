import AppKit
import OrbeEditorCore

/// diff の本体——インラインなら新しい側の面 1 枚、並列なら左右 2 面と境の線（1px。ドラッグで左右の幅を分け直す）、表示
/// できないなら理由の一文（空状態と同じ器）。見え方の付け外しは diff の `present` / `dismiss`。見せ方は本体の幅で決まる。
extension EditorPaneView {
  /// 本体が diff なら、その diff。
  var diff: EditorDiff? {
    if case .diff(let diff) = body { return diff }
    return nil
  }

  /// 本体の今の幅での見せ方。
  var fittingDiffMode: EditorDiff.Mode { EditorDiff.Mode(bodyWidth: bodyRect.width) }

  /// diff を本体に載せる——本体の幅で決まる見せ方で見せ、面を置き、知らせを結ぶ。
  func showDiff(_ diff: EditorDiff) {
    diffFocusesLeft = false
    diff.onPresentationChange = { [weak self, weak diff] in
      guard let self, let diff, self.diff === diff else { return }
      installDiffSurfaces(diff)
      placeBodySurfaces()
      refreshNotice()
      refreshHeader()
      needsLayout = true
    }
    diff.onConfirm = { [weak self, weak diff] content, action in
      guard let self, let diff, self.diff === diff else { return }
      confirm.show(content, confirm: action)
    }
    diff.present(fittingDiffMode)
    installDiffSurfaces(diff)
  }

  /// 見せている diff の見せ方を本体の幅に合わせる（配置の最初に呼ぶ）。面が見えていない間は見せ直さず、見えたときの配置で
  /// 合わせる。見せ直して面の view を入れ替え、面が確定した後（コメントの層が、入力欄を置いた面へ写した後）に、主の
  /// 入力欄が居る面を焦点の行き先にし（並列でなくなれば右へ戻す）、焦点が本体にあったなら、その行き先へ移す。
  func fitDiffMode() {
    let mode = fittingDiffMode
    guard let diff, isFaceVisible, let presented = diff.presented, presented != mode else { return }
    let hadFocus = focusIsInBody
    transactSurfaces {
      diff.present(mode)
      installDiffSurfaces(diff, restoringFocus: false)
    } then: { [weak self, weak diff] in
      guard let self, let diff, self.diff === diff else { return }
      let fieldOnLeft = diff.comments?.primaryFieldSurface.map { $0 === diff.oldSurface } == true
      diffFocusesLeft = mode == .side && fieldOnLeft
      if hadFocus, window?.firstResponder !== focusTarget {
        window?.makeFirstResponder(focusTarget)
      }
    }
  }

  /// diff を本体から外す——面を外し、知らせを解き、見せるのをやめる（文書の面の見え方は、次に見せる側が載せる）。
  func hideDiff(_ diff: EditorDiff) {
    diff.onPresentationChange = nil
    diff.onConfirm = nil
    diff.comments?.endReveal()
    observeDiff(diff, false)
    for view in diffViews { view.removeFromSuperview() }
    diffViews = []
    diffDivider.removeFromSuperview()
    diffDividerHandle.removeFromSuperview()
    diff.dismiss()
  }

  /// 見せている diff の面（左から）。
  func diffSurfaces(_ diff: EditorDiff) -> [any TextSurface] {
    guard let right = diff.newSurface else { return [] }
    guard let left = diff.oldSurface, diff.presented == .side else { return [right] }
    return [left, right]
  }

  /// diff の面を本体に置き直す（並列の古い側の面ができた・中身が見せられるようになった・表示できなくなった）。本体に
  /// 置いている面の view を覚えておき、今見せる面に無いものを外す——表示できなくなった diff は面を出さないので、理由の
  /// 一文を面が覆わない。焦点が本体にあったなら、`restoringFocus` のとき、今の行き先へ移す。
  func installDiffSurfaces(_ diff: EditorDiff, restoringFocus: Bool = true) {
    observeDiff(diff, true)
    bindEditedDocument()
    let surfaces = diffSurfaces(diff)
    let views = surfaces.map(\.view)
    let hadFocus = focusIsInBody
    for view in diffViews where !views.contains(where: { $0 === view }) {
      view.removeFromSuperview()
    }
    for surface in surfaces where surface.view.superview !== belowBar { install(surface) }
    diffViews = views
    if surfaces.count == 2 {
      if diffDivider.superview !== belowBar {
        belowBar.addSubview(diffDivider, positioned: .below, relativeTo: headerHost)
        belowBar.addSubview(diffDividerHandle, positioned: .above, relativeTo: headerHost)
      }
    } else {
      diffDivider.removeFromSuperview()
      diffDividerHandle.removeFromSuperview()
    }
    paintDiffDivider()
    if restoringFocus, hadFocus, window?.firstResponder !== focusTarget {
      window?.makeFirstResponder(focusTarget)
    }
  }

  /// 境の線の色を今の外観で塗る（hairline .07）。
  func paintDiffDivider() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      diffDivider.layer?.backgroundColor =
        EditorStyle.hairline(Theme.Opacity.editorDiffDivider).cgColor
    }
  }

  /// diff の面の矩形——見出しの下（並列なら、1px の境を挟んで左右に、分け方で決まる幅。境の当たりは境の線を跨ぎ、境を
  /// 動かせない幅では隠す）。
  func layoutDiff(_ diff: EditorDiff) {
    let rect = belowHeaderRect
    let surfaces = diffSurfaces(diff)
    guard surfaces.count == 2 else {
      surfaces.first?.view.frame = rect
      return
    }
    let line = Theme.Stroke.hairline
    let widths = diffSplit.widths(in: rect.width)
    let edge = rect.minX + widths.left
    surfaces[0].view.frame = NSRect(
      x: rect.minX, y: rect.minY, width: widths.left, height: rect.height)
    diffDivider.frame = NSRect(x: edge, y: rect.minY, width: line, height: rect.height)
    surfaces[1].view.frame = NSRect(
      x: edge + line, y: rect.minY, width: widths.right, height: rect.height)
    let handle = Theme.Layout.editorDiffDividerHandle
    diffDividerHandle.frame = NSRect(
      x: edge + (line - handle) / 2, y: rect.minY, width: handle, height: rect.height)
    diffDividerHandle.isHidden = !widths.isMovable
  }

  /// 境の当たりを結ぶ——掴んだ起点は今の左の面の幅、ドラッグで分け直し、ダブルクリックで等分に戻す。
  func wireDiffDivider() {
    diffDividerHandle.shownWidth = { [weak self] in
      guard let self else { return 0 }
      return diffSplit.widths(in: belowHeaderRect.width).left
    }
    diffDividerHandle.onDrag = { [weak self] left in self?.moveDiffDivider(toLeft: left) }
    diffDividerHandle.onDoubleClick = { [weak self] in self?.evenDiffSides() }
  }

  /// ドラッグ中の左の面の幅。境が動いたときだけ分け方を書き換え、その場で置き直す（次の描画を待たない）。
  func moveDiffDivider(toLeft left: CGFloat) {
    guard diffSplit.moveDivider(toLeft: left, in: belowHeaderRect.width) else { return }
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  /// 左右の面を等分に戻し、その場で置き直す。
  func evenDiffSides() {
    guard diffSplit != .even else { return }
    diffSplit = .even
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  /// diff の面の焦点の知らせを結ぶ（新しい側の文書の知らせは、本体で編集する文書として `bindEditedDocument` が結ぶ）。
  private func observeDiff(_ diff: EditorDiff, _ on: Bool) {
    diff.onFocusChange = on ? { [weak self] _ in self?.focusDidChange() } : nil
  }

  /// 本体に文字だけを出す器（空・使えないときの表示・表示できない diff の一文・読み込み中の diff）と、PR の概要の host の
  /// 見え隠れと中身。
  func refreshNotice() {
    switch body {
    case .document, .overview: faceHost.isHidden = true
    case .diff(let diff): faceHost.isHidden = diff.content == .ready
    case .empty: faceHost.isHidden = false
    }
    let showsOverview = if case .overview = body { true } else { false }
    if overviewHost.isHidden == showsOverview { overviewHost.isHidden = !showsOverview }
    let content = faceContent
    if faceHost.rootView.content != content { faceHost.rootView = faceRoot(content) }
  }

  /// 器の root。空・使えないときの表示は今のソース管理パネルの状態を読む。
  func faceRoot(_ content: EditorFaceRoot.Content) -> EditorFaceRoot {
    EditorFaceRoot(localization: localization, content: content, scm: scm)
  }

  /// 器に出すもの。本体が空なら、その画面（Files か Changes）の空・使えないときの表示。
  var faceContent: EditorFaceRoot.Content {
    guard case .diff(let diff) = body else {
      return .empty(group?.editor.screen == .changes ? .changes : .files)
    }
    switch diff.content {
    case .ready, .loading: return .blank
    case .unavailable(.notText): return .notice(.editorDiffNotText)
    case .unavailable(.symlink): return .notice(.editorDiffSymlink)
    case .unavailable(.directory): return .notice(.editorDiffDirectory)
    case .unavailable(.unreadable): return .notice(.editorDiffUnreadable)
    case .unavailable(.conflicted): return .notice(.editorDiffConflicted)
    case .unavailable(.failed): return .notice(.editorDiffFailed)
    case .unavailable(.nowhere):
      switch diff.id.kind {
      case .workingTree: return .notice(.editorDiffNowhereInWorkingTree)
      case .staged: return .notice(.editorDiffNowhereStaged)
      case .pullRequest: return .notice(.editorDiffNowherePullRequest)
      }
    case .unavailable(.pullRequestCommitsMissing):
      return .notice(.editorDiffPullRequestCommitsMissing)
    case .unavailable(.pullRequestUnrelated):
      return .notice(.editorDiffPullRequestUnrelated)
    }
  }

  // MARK: - 本体の diff を整合させる

  /// diff `key` を、その種類の画面の diff として開き、左の列でその行を選択表示する（行がまだ一覧に無ければ、行ができたとき
  /// に）。画面は選ばない。テキスト面を作れなければ `EditorSurfaceError.noMetalDevice` で失敗する。
  func openDiff(_ key: EditorDiff.Key) throws {
    guard let group else { return }
    try group.editor.openDiff(key)
    revealRow(of: key)
  }

  /// diff `key` の行を左の列の一覧で選ぶ（畳んだ区分・フォルダは開く）。一覧にまだ無ければ、行ができたときに選ぶ。
  private func revealRow(of key: EditorDiff.Key) {
    let revealed =
      switch key.kind {
      case .workingTree, .staged: scm.reveal(scm.rowID(of: key))
      case .pullRequest(let state):
        pullRequest.state === state && pullRequest.reveal(file: key.path)
      }
    diffAwaitingRow = revealed ? nil : key
  }

  /// 一覧の行が揃ったら済ませる用事（本体の diff・一覧のための焦点の預かり）を、画面・面の可視性・一覧の行・worktree の
  /// 今の PR に合わせる 1 か所。きっかけは、セッションの変化（画面が替わった・diff が閉じた）・面の可視性の変化・一覧の行の
  /// 組み直し・一覧の状態の変化・worktree の今の PR の答えの変化。
  /// - 焦点を預かっていれば、一覧の状態に合わせて進める（→ `advanceListFocusHold`）。
  /// - PR の diff の PR が、worktree の今の PR（答えが出ているとき）と違えば閉じる（本体は新しい PR の概要になる）。
  /// - 開いた diff の行を待っていれば、行ができたときに選ぶ。
  /// - 面が見えていて、画面が Changes で diff が無く、一覧の行を今の status から作り終えていてファイルの行があれば、選んで
  ///   いる行（ファイルの行でなければ先頭のファイルの行）を開く。作り終えるまでは、前の行が見えていても開かない。画面は
  ///   選ばず、焦点も動かさない。開けなければ何もしない（次のきっかけまで試さない）。PR の画面は diff が無ければ概要を
  ///   出すので、開かない。
  func reconcileWithLists() {
    advanceListFocusHold()
    guard let group else { return }
    let session = group.editor
    if case .pullRequest(let state)? = session.pullRequestDiff?.id.kind, hasPullRequestAnswer,
      pullRequest.state !== state
    {
      session.closeDiff(on: .pullRequest)
      return
    }
    if let key = diffAwaitingRow {
      if session.diff(on: key.kind.screen)?.id == key {
        revealRow(of: key)
      } else {
        diffAwaitingRow = nil
      }
    }
    guard isFaceVisible, session.screen == .changes, session.changesDiff == nil,
      !scm.rowsArePending, let key = scm.rowToOpen.flatMap(scm.diffKey(of:))
    else { return }
    try? openDiff(key)
  }

  /// worktree の今の PR の答えが出ている（読んでいる最中でない）。
  private var hasPullRequestAnswer: Bool {
    if case .reading = pullRequest.pullRequest.answer { return false }
    return true
  }
}
