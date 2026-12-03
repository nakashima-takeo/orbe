import AppKit
import OrbeEditorCore

/// 差分の本体——差分の並び（`EditorDiffList`）の面の並びを本体の矩形いっぱいに置く。区画の見出し・中身・境の線は並びが描き、
/// pane は見せ方（本体の幅で決まる）と左の面の幅を置き、見出しの押下と境のドラッグを受ける。見え方の付け外しは並びの
/// `present` / `dismiss`。
extension EditorPaneView {
  /// 本体が差分の並びなら、その並び。
  var diffList: EditorDiffList? {
    if case .diff(let list) = body { return list }
    return nil
  }

  /// 本体が個別の差分なら、その差分。
  var diff: EditorDiff? { diffList?.single }

  /// 本体の今の幅での見せ方。
  var fittingDiffMode: EditorDiff.Mode { EditorDiff.Mode(bodyWidth: bodyRect.width) }

  /// 本体の今の幅での、並列の左の面の幅。
  private var diffLeftWidth: CGFloat { diffSplit.widths(in: bodyRect.width).left }

  /// 差分の並びを本体に載せる——通知を結び、面の並びの view を本体に置き、本体の幅で決まる見せ方で見せる。
  func showDiff(_ list: EditorDiffList) {
    list.surfaceHost = self
    list.onChange = { [weak self, weak list] in
      guard let self, let list, diffList === list else { return }
      diffListDidChange()
    }
    list.onFocusChange = { [weak self] in self?.focusDidChange() }
    list.onConfirm = { [weak self, weak list] content, action in
      guard let self, let list, diffList === list else { return }
      confirm.show(content, confirm: action)
    }
    list.onHeaderPress = { [weak self] key, control in self?.headerDidPress(key, control) }
    list.onDividerDrag = { [weak self] left in self?.moveDiffDivider(toLeft: left) }
    list.onDividerReset = { [weak self] in self?.evenDiffSides() }
    list.headerFacts = { [weak self] key, diff in self?.headerFacts(key, diff) }
    installBody(list.stack.view)
    list.present(fittingDiffMode, leftWidth: diffLeftWidth)
    list.refreshHeaders()
  }

  /// 見せている差分の並びの見せ方を本体の幅に合わせる（配置の最初に呼ぶ）。面が見えていない間は見せ直さず、見えたときの
  /// 配置で合わせる。
  func fitDiffMode() {
    let mode = fittingDiffMode
    guard let diffList, isFaceVisible, let presented = diffList.presented, presented != mode else {
      return
    }
    diffList.present(mode, leftWidth: diffLeftWidth)
  }

  /// 差分の並びを本体から外す——通知を解き、行とスレッドを見せる要求を取り消し、面の並びの view を外し、見せるのをやめる（文書の面の見え方は、
  /// 次に見せる側が載せる）。
  func hideDiff(_ list: EditorDiffList) {
    list.onChange = nil
    list.onFocusChange = nil
    list.onConfirm = nil
    list.onHeaderPress = nil
    list.onDividerDrag = nil
    list.onDividerReset = nil
    list.headerFacts = nil
    list.endReveal()
    list.stack.view.removeFromSuperview()
    list.dismiss()
  }

  /// 差分の並びの区画の中身・面・キーの行き先が変わった——本体で編集する文書を結び直し、配置を頼む。
  private func diffListDidChange() {
    bindEditedDocument()
    diffList?.refreshHeaders()
    refreshCurrentItem()
    needsLayout = true
  }

  /// 面の並びを本体の矩形に置き、左の面の幅を本体の幅での分け方にする。
  func layoutDiff(_ list: EditorDiffList) {
    list.stack.view.frame = bodyRect
    list.setLeftWidth(diffLeftWidth)
  }

  /// ドラッグ中の左の面の幅。境が動いたときだけ分け方を書き換え、その場で置き直す（次の描画を待たない）。
  func moveDiffDivider(toLeft left: CGFloat) {
    guard diffSplit.moveDivider(toLeft: left, in: bodyRect.width) else { return }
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

  /// 本体が空のときの器と、PR の概要の host の見え隠れと中身。
  func refreshFace() {
    let isEmpty = if case .empty = body { true } else { false }
    if faceHost.isHidden == isEmpty { faceHost.isHidden = !isEmpty }
    let showsOverview = if case .overview = body { true } else { false }
    if overviewHost.isHidden == showsOverview { overviewHost.isHidden = !showsOverview }
    let screen = emptyScreen
    if faceHost.rootView.screen != screen { faceHost.rootView = faceRoot() }
  }

  /// 空の器の root。空・使えないときの表示は今のソース管理パネルの状態を読む。
  func faceRoot() -> EditorFaceRoot {
    EditorFaceRoot(localization: localization, screen: emptyScreen, scm: scm)
  }

  /// 空の器に出す画面（Files か Changes）。
  private var emptyScreen: EditorEmptyView.Screen {
    group?.editor.screen == .changes ? .changes : .files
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
    if case .pullRequest(let state)? = session.diffList(on: .pullRequest)?.files.first?.kind,
      hasPullRequestAnswer,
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
    guard isFaceVisible, session.screen == .changes, session.diffList(on: .changes) == nil,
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
