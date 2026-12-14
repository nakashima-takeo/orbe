import AppKit
import OrbeEditorCore

/// 選択バナー出現・消失時の同一取引スクロール補正状態。
struct DiffSelectionScrollState {
  enum Pending {
    case appear(list: ObjectIdentifier, clickedY: CGFloat?)
    case disappear(list: ObjectIdentifier)
  }

  /// 出現時に適用した `(一覧識別, 補正量 pt)`。
  var applied: (list: ObjectIdentifier, amount: CGFloat)?
  /// 次の `layoutDiff`（`transactSurfaces` 内）で `stack.view.frame` 更新直後に適用する保留補正。
  var pending: Pending?
}

/// 差分の本体——差分の並び（`EditorDiffList`）の面の並びを本体の矩形いっぱいに置く。区画の見出し・中身・境の線は並びが描き、
/// pane は見せ方（本体の幅で決まる）と左右の面の幅を置き、見出しの押下と境のドラッグを受ける。見え方の付け外しは並びの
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

  /// 本体の今の幅での、並列の左右の面の幅（並びの境幅を差し引く）。
  func diffWidths(for list: EditorDiffList) -> DiffSideSplit.Widths {
    diffSplit.widths(in: bodyRect.width, dividerWidth: list.layout.divider.width)
  }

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
    list.onStageAction = { [weak self, weak list] key, action in
      guard let self, let list, diffList === list else { return }
      stageActionDidOccur(key, action, in: list)
    }
    list.onLineSelectionChange = { [weak self, weak list] previous, next, clickedY in
      guard let self, let list, diffList === list else { return }
      diffLineSelectionDidChange(in: list, from: previous, to: next, clickedY: clickedY)
    }
    list.onDividerDrag = { [weak self] left in self?.moveDiffDivider(toLeft: left) }
    list.onDividerReset = { [weak self] in self?.evenDiffSides() }
    list.headerFacts = { [weak self] key, diff, shape in self?.headerFacts(key, diff, shape) }
    if let held = group?.editor.heldDiffList(on: .pullRequest), held.list === list,
      case .pullRequestOverview(let state) = held.id
    {
      syncPullRequestOverviewList(list, of: state)
    }
    syncSelectionBanner(for: list)
    installBody(list.stack.view)
    list.present(fittingDiffMode, widths: diffWidths(for: list))
    list.refreshHeaders()
  }

  /// 見せている差分の並びの見せ方を本体の幅に合わせる（配置の最初に呼ぶ）。面が見えていない間は見せ直さず、見えたときの
  /// 配置で合わせる。
  func fitDiffMode() {
    let mode = fittingDiffMode
    guard let diffList, isFaceVisible, let presented = diffList.presented, presented != mode else {
      return
    }
    diffList.present(mode, widths: diffWidths(for: diffList))
  }

  /// 差分の並びを本体から外す——通知を解き、行とスレッドを見せる要求を取り消し、面の並びの view を外し、見せるのをやめる（文書の面の見え方は、
  /// 次に見せる側が載せる）。
  func hideDiff(_ list: EditorDiffList) {
    list.onChange = nil
    list.onFocusChange = nil
    list.onConfirm = nil
    list.onHeaderPress = nil
    list.onStageAction = nil
    list.onLineSelectionChange = nil
    list.onDividerDrag = nil
    list.onDividerReset = nil
    list.headerFacts = nil
    selectionScroll = DiffSelectionScrollState()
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

  /// 面の並びを本体の矩形（バナー表示時は上端を押し下げた矩形）に置き、保留中のスクロール補正を同一取引内で適用する。
  func layoutDiff(_ list: EditorDiffList) {
    let banner = selectionBannerHeight
    selectionBannerHost.isHidden = banner <= 0
    selectionBannerHost.frame = NSRect(
      x: bodyRect.minX, y: bodyRect.minY, width: bodyRect.width, height: banner)
    let previousScrollY = list.stack.verticalPosition
    list.stack.view.frame = diffStackRect
    applyPendingSelectionScroll(for: list, previousScrollY: previousScrollY)
    list.setWidths(diffWidths(for: list))
  }

  /// 行選択バナーの SwiftUI ルート。
  func selectionBannerRoot() -> DiffSelectionBanner {
    DiffSelectionBanner(
      state: selectionBanner, localization: localization, fontResolver: fontResolver,
      onAction: { [weak self] operation in self?.diffList?.performSelectedAction(operation) },
      onClear: { [weak self] in self?.diffList?.clearLineSelection() })
  }

  /// 操作ガターまたは選択バナーからの部分操作——期待値構築とガードを行い、破棄は常に面内確認を挟んで実行する。
  private func stageActionDidOccur(
    _ key: EditorDiff.Key, _ action: DiffStageAction, in list: EditorDiffList
  ) {
    let kind = action.operation.scmKind
    guard let diff = list.diff(of: key) else {
      scm.control.reportFailure(kind, cause: .git(.contentMismatch))
      return
    }
    switch diff.preparePartial(action) {
    case .notReady:
      scm.control.reportFailure(kind, cause: .git(.contentMismatch))
    case .rejected(let cause):
      scm.control.reportFailure(kind, cause: cause)
    case .ready(.stage(let request)):
      scm.stagePartial(request)
    case .ready(.unstage(let request)):
      scm.unstagePartial(request)
    case .ready(.discard(let request, let trashesFile)):
      let content = ScmDiscardGate.partialConfirmation(
        path: key.path, lineCount: action.lineCount, trashesFile: trashesFile,
        language: localization.language)
      confirm.show(content) { [weak self] in
        self?.scm.discardPartial(request, trashesFile: trashesFile)
      }
    }
  }

  private func syncSelectionBanner(for list: EditorDiffList) {
    guard let selection = list.lineSelection else { return }
    selectionBanner.bucket = selection.bucket
    selectionBanner.count = selection.count
  }

  /// 同一 `EditorDiffList` での行選択変化——バナー内容を更新し、空⇄非空遷移時だけスクロール補正を保留して同期反映する。
  /// `EditorDocument.receive()` 内の `onPlanChange` からも呼ばれるため、pane 全体の `layoutSubtreeIfNeeded()`
  /// （末尾で `prepareBodyIfVisible()` を呼ぶ）は通さず、バナー・面の並びの枠と補正・`dock` の帯高さだけを確定させる。
  private func diffLineSelectionDidChange(
    in list: EditorDiffList, from previous: DiffLineSelection?, to next: DiffLineSelection?,
    clickedY: CGFloat?
  ) {
    syncSelectionBanner(for: list)
    let id = ObjectIdentifier(list)
    if previous == nil, next != nil {
      selectionScroll.pending = .appear(list: id, clickedY: clickedY)
    } else if previous != nil, next == nil {
      selectionScroll.pending = .disappear(list: id)
    } else {
      return
    }
    transactSurfaces { layoutDiff(list) }
    layoutDock()
  }

  /// 保留中のバナー出現・消失スクロール補正を `stack.view.frame` 更新直後の同一取引内で適用する。
  private func applyPendingSelectionScroll(for list: EditorDiffList, previousScrollY: CGFloat) {
    guard let pending = selectionScroll.pending else { return }
    selectionScroll.pending = nil
    let id = ObjectIdentifier(list)
    switch pending {
    case .appear(let target, let clickedY):
      guard target == id else {
        selectionScroll.applied = nil
        return
      }
      let amount: CGFloat
      if previousScrollY > 0 {
        let header = list.hasStickyHeaderAtTop ? Theme.Layout.editorDiffHeader : 0
        amount =
          clickedY.map { min(Theme.Layout.editorDiffSelectionBanner, max(0, $0 - header)) }
          ?? Theme.Layout.editorDiffSelectionBanner
      } else {
        amount = 0
      }
      selectionScroll.applied = (list: id, amount: amount)
      if amount > 0 { list.stack.adjustScroll(by: amount) }
    case .disappear(let target):
      let remembered = selectionScroll.applied
      selectionScroll.applied = nil
      guard target == id, let remembered, remembered.list == id, remembered.amount > 0 else {
        return
      }
      list.stack.adjustScroll(by: -remembered.amount)
    }
  }

  /// ドラッグ中の左の面の幅。境が動いたときだけ分け方を書き換え、その場で置き直す（次の描画を待たない）。
  func moveDiffDivider(toLeft left: CGFloat) {
    let dividerWidth = diffList?.layout.divider.width ?? Theme.Stroke.hairline
    guard diffSplit.moveDivider(toLeft: left, in: bodyRect.width, dividerWidth: dividerWidth) else {
      return
    }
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

  /// 本体が空のときの器と、PR の案内の host の見え隠れと中身。
  func refreshFace() {
    let isEmpty = if case .empty = body { true } else { false }
    if faceHost.isHidden == isEmpty { faceHost.isHidden = !isEmpty }
    let showsNotice = if case .pullRequestNotice = body { true } else { false }
    if pullRequestNoticeHost.isHidden == showsNotice {
      pullRequestNoticeHost.isHidden = !showsNotice
    }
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

  /// diff `key` を、その種類の画面の個別として開き、左の列でその行を選んで見える所へ送る（行がまだ一覧に無ければ、行が
  /// できたときに。Changes で行の無いファイルなら、選択を外す）。保持している一覧は、そのファイルの戻り先ならキャッシュとして
  /// 残す（戻り先は固定しない）。画面は選ばない。テキスト面を作れなければ `EditorSurfaceError.noMetalDevice` で失敗する。
  func openDiff(_ key: EditorDiff.Key) throws {
    try openDiff(key, returnTo: .dynamic(keeping: returnList(of: key)))
  }

  /// diff `key` を個別として開き、戻り先の扱い（固定か動的キャッシュか）を `target` に合わせる。
  func openDiff(_ key: EditorDiff.Key, returnTo target: EditorSession.DiffReturn) throws {
    guard let group else { return }
    try group.editor.openDiff(key, returnTo: target)
    revealRow(of: key)
    if diffAwaitingRow != nil, !key.kind.isPullRequest {
      scm.select(nil)
    }
  }

  /// 個別 `key` の戻り先の一覧（PR はその PR の概要の一覧、Changes はソース管理の規則）。
  func returnList(of key: EditorDiff.Key) -> DiffListID? {
    if case .pullRequest(let state) = key.kind { return .pullRequestOverview(state) }
    return ScmBodyRules.returnList(of: key, in: scm.changes)
  }

  /// 一覧 `id` を本体に出す（画面は選ばない）。出せない一覧（変更の総件数が 0 件のとき）なら差分の表示を閉じる。先頭の帯は、
  /// 区分の一覧で同じ識別の一覧を保持していなければ作る。面の並びを作れなければ `EditorSurfaceError.noMetalDevice` で失敗する。
  func showScmList(_ id: DiffListID) throws {
    guard let group else { return }
    let session = group.editor
    guard ScmBodyRules.canShow(id, in: scm.changes) else {
      session.closeDiff(on: id.screen)
      return
    }
    let lead: ScmListLead? =
      switch id {
      case .allChanges, .pullRequestOverview: nil
      case .section(let section) where session.heldDiffList(on: id.screen)?.id != id:
        ScmListLead(
          section: section, changes: { [weak self] in self?.scm.changes ?? .empty },
          language: { [weak self] in self?.localization.language ?? .systemDefault },
          perform: { [weak self] control in self?.scm.performBulk(control) },
          showAll: { [weak self] in self?.openScmList(.allChanges, .browse) })
      case .section: nil
      }
    _ = try session.showDiffList(
      id, files: ScmBodyRules.files(of: id, root: scm.root, in: scm.changes), lead: lead)
  }

  /// diff `key` の行を左の列の一覧で選び、見える所へ送る。一覧にまだ無ければ、行ができたときに選ぶ。
  private func revealRow(of key: EditorDiff.Key) {
    let revealed =
      switch key.kind {
      case .workingTree, .staged: scm.rowID(of: key).map { scm.reveal($0) } ?? false
      case .allChanges: false
      case .pullRequest(let state):
        pullRequest.state === state && pullRequest.reveal(file: key.path)
      }
    diffAwaitingRow = revealed ? nil : .diff(key)
  }

  /// 一覧 `id` の行を左の列で選び、見える所へ送る。まだ行の組ができていなければ、できたときに選ぶ。
  func revealListRow(_ id: DiffListID) {
    let revealed: Bool
    switch id {
    case .allChanges, .section:
      revealed = ScmBodyRules.row(of: id).map { scm.reveal($0) } ?? false
    case .pullRequestOverview(let state):
      if pullRequest.state === state, !pullRequest.layout.items.isEmpty {
        pullRequest.select(.overview)
        revealed = true
      } else {
        revealed = false
      }
    }
    diffAwaitingRow = revealed ? nil : .list(id)
  }

  /// 一覧の行が揃ったら済ませる用事（本体の diff・一覧のための焦点の預かり）を、画面・面の可視性・一覧の行・worktree の
  /// 今の PR に合わせる 1 か所。きっかけは、セッションの変化（画面が替わった・diff が閉じた）・面の可視性の変化・一覧の行の
  /// 組み直し・一覧の状態の変化・worktree の今の PR の答えの変化。
  /// - 焦点を預かっていれば、一覧の状態に合わせて進める（→ `advanceListFocusHold`）。
  /// - PR の保持している一覧や個別の PR が、worktree の今の PR（答えが出ているとき）と違えば閉じる（中身が読めていれば
  ///   続けて新しい PR の概要の一覧を出し直す）。
  /// - 開いた diff や一覧の行を待っていれば、行ができたときに選ぶ。
  /// - 面が見えていて、画面が Changes で差分の表示が無く、区分の中身が今の status に追いついていれば、既定の一覧を出し、その
  ///   見出しを選ぶ。画面が PR で差分の表示が無く、PR の中身が読めていれば、概要の一覧を出す。画面は選ばず、焦点も動かさない。
  func reconcileWithLists() {
    advanceListFocusHold()
    guard let group else { return }
    let session = group.editor
    let shownPullRequest: PullRequestState? =
      if case .pullRequestOverview(let state)? = session.heldDiffList(on: .pullRequest)?.id {
        state
      } else if case .pullRequest(let state)? = session.diff(on: .pullRequest)?.id.kind {
        state
      } else {
        nil
      }
    if let state = shownPullRequest, hasPullRequestAnswer, pullRequest.state !== state {
      session.closeDiff(on: .pullRequest)
      return
    }
    if let awaiting = diffAwaitingRow {
      switch awaiting {
      case .diff(let key):
        if session.diff(on: key.kind.screen)?.id == key {
          revealRow(of: key)
        } else {
          diffAwaitingRow = nil
        }
      case .list(let id):
        if session.diff(on: id.screen) == nil, session.heldDiffList(on: id.screen)?.id == id {
          revealListRow(id)
        } else {
          diffAwaitingRow = nil
        }
      }
    }
    if isFaceVisible, session.screen == .changes, session.diffList(on: .changes) == nil,
      !scm.changesArePending, let id = ScmBodyRules.defaultList(scm.changes),
      (try? showScmList(id)) != nil
    {
      revealListRow(id)
    }
    if isFaceVisible, session.screen == .pullRequest, session.diffList(on: .pullRequest) == nil,
      let state = pullRequest.state, state.content != nil,
      (try? showPullRequestOverviewList(of: state)) != nil
    {
      revealListRow(.pullRequestOverview(state))
    }
  }

  /// worktree の今の PR の答えが出ている（読んでいる最中でない）。
  private var hasPullRequestAnswer: Bool {
    if case .reading = pullRequest.pullRequest.answer { return false }
    return true
  }
}
