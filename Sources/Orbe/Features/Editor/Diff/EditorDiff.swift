import Foundation
import OrbeEditorCore

/// diff 1 つ——根の下の 1 つのパスの、古い側と新しい側と、その行差分（すべての変更では HEAD・index・作業ツリーの 3 版）。
/// 両側の本文は種類ごとの出どころ（`EditorDiffSource`）が決める。diff が持つのは、種類に依らない見せ方・面・並び計画・
/// 初めての位置決めと、版の本文から作る読むだけの文書。
///
/// 見せ方（インライン / 並列）と見え方の付け外しは `present` / `dismiss` の 2 つの口だけで行う。見せていない間は版と
/// 文書の変化を追わず、見せたときに今の版で作り直す（打鍵中に隠れた diff が裏の仕事を起こさない）。面を本体へ置くのは、
/// diff を区画の中身にする差分の並び（`EditorDiffList`）。
@MainActor
final class EditorDiff {
  /// diff の上限——diff を出している間の行差分の上限。編集の数で切るので、大きなファイルの離れた変更も行ごとに取り、
  /// 裏の時間は 1MB 級でも 1 秒未満に収まる。
  static let hunkLimit = LineDiff.Limit.edits(10_000)

  let id: Key
  let source: any EditorDiffSource
  let surfaces: EditorSurfaces
  /// 古い側・中間（3 層差分で重なりがあるときだけ遅延生成する index 版）・新しい側が版の本文のときの文書と面。
  /// その版に無い側も空の本文の文書を持つ（面は空の行を 1 つ持つが、大きさは 0 行で、その行に番号を描かない）。
  private(set) var old: RevisionDocument?
  private(set) var middle: RevisionDocument?
  private(set) var newRevision: RevisionDocument?
  var newRevisionSurface: (any TextSurface)?
  /// 新しい側の版の面を並びから外したとき、外す前に先頭に見えていた所（外している間だけ在る）。
  private var hiddenTop: RowPosition?
  /// 並列の古い側の面（並列で見せている間だけ）。
  var oldSurface: (any TextSurface)?
  /// 解決済みの両側・3 層状態。2 層⇄3 層の遷移時に旧状態が残らないよう `setResolved` 1 箇所で排他管理する。
  private(set) var resolved: ResolvedState = .none
  /// 3 層 `index` の在否・片側不在時有効行上限（解決時に 1 回だけ算出して保持し、`index.utf8` の反復走査を避ける）。
  private(set) var layeredIndexSide: DiffStage.SideText = .absent
  /// 直近に `applyRows()` で面へ置いた並び計画（可視行・位置引き継ぎ・行の移動・追いつき判定が共有する）。
  var appliedPlan: RowPlan?
  /// 直近に `applyRows()` で面へ置いたステージ構成（`ValidLines` や `isSubmodule` 変化の検知に使う）。
  var appliedStageMode: DiffStage.Mode?
  var content: Content = .loading
  /// 面の焦点が変わった（古い側・新しい側の版の本文の面。作り直した文書にも結び直す）。
  var onFocusChange: ((Bool) -> Void)?
  /// 見せている見せ方（見せていなければ nil）。
  private(set) var presented: Mode?
  /// 中身・面・並びが変わった・初めての位置を決めた（見せている間だけ。差分の並びが区画の中身を置き直す）。
  var onPresentationChange: (() -> Void)?
  /// 並び計画（`appliedPlan`）が変わった軽量通知（進捗比の更新・行選択の解除に使う）。
  var onPlanChange: (() -> Void)?
  /// 一覧が所有する単一の変更行選択を問う口。
  var currentLineSelection: () -> DiffLineSelection? = { nil }
  /// 変更行の番号列で選択操作があった（一覧が選択状態を更新する）。
  var onNumberSelect: ((NumberSelectEvent, any TextSurface) -> Void)?
  /// 操作ガターのボタンが押された。
  var onStageAction: ((DiffStageAction) -> Void)?
  /// 直近の並びへ載せたガターボタン ID → 部分操作の対応列。
  var gutterActions: [DiffStageAction] = []
  /// 一覧の区画として見せる（個別の差分でない）。
  var isListed = false
  /// 並びの上端に見えていて、並びが位置を保つ基準の区画でもある（→ `SurfaceStack.anchorSection`）。
  var holdsTop: () -> Bool = { true }
  /// 今の古い側・中間・新しい側の本文の元と大きさ。
  private(set) var oldSource: String??
  var middleSource: String?
  private(set) var newSource: String??
  private(set) var oldSide = DiffRows.Side(nil)
  private(set) var newRevisionSide = DiffRows.Side(nil)
  /// 裏で計算中の 2 層版・3 層ステージ済み・3 層版の行差分と、計算済みの 3 層ステージ済み行差分キャッシュ。
  var revisionsComputing: RevisionSpec?
  var stagedComputing: SideTexts?
  var layeredRevisionsComputing: LayeredRevisions?
  var stagedHunksCache: (texts: SideTexts, hunks: [LineHunk])?
  /// 見せている側と並びが、出どころの今の材料に揃っていない。
  var pending = false
  /// 見せていない間に変わった。
  var stale = true
  /// 初めての位置決めの段階。
  var placement = Placement.catchingUp
  /// 初めて画面に出す前の色の上限待ちを済ませた（diff ごとに 1 回）。
  private(set) var hasBeenShown = false
  /// 見せるよう頼まれた行（初めての位置を決めた後に、行の並びを面へ載せたときに送る）。
  var lineReveal: (line: DiffLine, motion: ScrollMotion)?
  /// 見せる頼みが、表示できない・置けないために終わった（載せる側が、キーの行き先を揃え、なめらかな頼みなら代わりの所へ同じ送り方で送る）。
  var onRevealFail: ((ScrollMotion) -> Void)?
  /// 見せる頼みのスクロール先の面が確定した（載せる側が、キーの行き先と主をその面の本文へ揃える）。
  var onRevealSurface: ((any TextSurface) -> Void)?
  /// 面を置き換えた・外した（pane が本体を置き直す）。
  var surfacesChanged = false
  /// 並び計画またはステージ構成が変わった（取引確定後に `onPlanChange` を遅延発火する）。
  var planChanged = false
  /// 新しい側の版の面を作り直したとき、新しい面で先頭に置く所。
  var carried: Carried?
  /// PR の diff のコメントの層（ほかの種類の diff には無い）。
  let comments: PrCommentLayer?
  /// コメントの層が確認を頼んだ（見せている間、pane が面の中の確認の器で出す）。
  var onConfirm: ((EditorConfirmContent, @escaping () -> Void) -> Void)?
  /// 畳みの状態（畳みそのものは並びを置くたびに導く → `DiffFolds`）。
  var folding = Folding()
  /// 利用者が未変更行を開いた（差分の並びが、区画の状態として覚える）。
  var onFoldsOpen: ((Folding) -> Void)?

  init(
    id: Key, source: any EditorDiffSource, surfaces: EditorSurfaces,
    comments: PrCommentLayer? = nil
  ) {
    self.id = id
    self.source = source
    self.surfaces = surfaces
    self.comments = comments
    source.onChange = { [weak self] change in
      switch change {
      case .material: self?.sourcesDidChange()
      case .document(let previous): self?.documentDidSwitch(from: previous)
      }
    }
    comments?.onRowsChange = { [weak self] in self?.applyRows(then: $0) }
    comments?.onRevealChange = { [weak self] in self?.revealRequested() }
    comments?.onRevealFail = { [weak self] motion in self?.onRevealFail?(motion) }
    comments?.onConfirm = { [weak self] content, action in self?.onConfirm?(content, action) }
  }

  /// 種類の出どころで開く。作業ツリー・すべての変更の diff は `documents` から新しい側の文書を引く。
  convenience init(id: Key, documents: Documents, surfaces: EditorSurfaces) throws {
    switch id.kind {
    case .workingTree:
      try self.init(
        id: id, source: EditorDiffWorkingTree(id: id, documents: documents), surfaces: surfaces)
    case .staged: self.init(id: id, source: EditorDiffStaged(id: id), surfaces: surfaces)
    case .allChanges:
      try self.init(
        id: id, source: EditorDiffAllChanges(id: id, documents: documents), surfaces: surfaces)
    case .pullRequest(let state):
      let source = EditorDiffPullRequest(id: id, state: state)
      self.init(
        id: id, source: source, surfaces: surfaces,
        comments: PrCommentLayer(pullRequest: source, language: surfaces.language))
    case .commit(let commit):
      self.init(id: id, source: EditorDiffCommit(id: id, commit: commit), surfaces: surfaces)
    }
  }

  // MARK: - 側

  /// 新しい側の文書（出どころが新しい側に文書を使っていなければ nil）。
  var document: EditorDocument? { source.document }

  /// 新しい側の面（作業ツリーなら文書の面、ほかは diff が持つ面。中身が見せられなければ nil）。
  var newSurface: (any TextSurface)? {
    guard content == .ready else { return nil }
    return document?.surface ?? newRevisionSurface
  }

  /// 適用済みの解決結果がサブモジュール由来（`Subproject commit` 仮想テキスト）か。
  var isSubmodule: Bool { resolved.isSubmodule }

  /// 2 層版の行差分（2 層版でなければ空）。
  var revisionHunks: [LineHunk] {
    if case .revisions(_, let hunks, _, _) = resolved { return hunks }
    return []
  }

  /// 2 層版で見せている両側の本文（PR コメント層が対象の両端を照合するために使う）。
  var shownRevisionTexts: SideTexts? {
    if case .revisions(let texts, _, _, _) = resolved { return texts }
    return nil
  }

  /// 新しい側の文書が `previous` から替わった（出どころが知らせる）。
  func documentDidSwitch(from previous: EditorDocument?) {
    let hadPlan = appliedPlan != nil
    dropOldSurface()
    surfacesChanged = true
    content = .loading
    setResolved(.none)
    if presented != nil, let previous { release(previous) }
    appliedPlan = nil
    appliedStageMode = nil
    gutterActions = []
    if hadPlan { planChanged = true }
    guard presented != nil, let document else { return }
    follow(document)
  }

  /// 解決状態を切り替え、中間文書（`middle`）・`index` 有効行上限・3 層ステージ済みハンクキャッシュの寿命を揃える。
  func setResolved(_ next: ResolvedState, indexSide: DiffStage.SideText? = nil) {
    let previousIndex = resolved.layeredIndex
    resolved = next
    if appliedPlan != nil, !utf8Equal(previousIndex, next.layeredIndex) {
      planChanged = true
    }
    if let index = next.layeredIndex {
      if !utf8Equal(previousIndex, index) {
        layeredIndexSide = indexSide ?? DiffStage.SideText(index)
      }
      if !utf8Equal(middleSource, index) { dropMiddle() }
    } else {
      layeredIndexSide = .absent
      dropMiddle()
      stagedHunksCache = nil
    }
  }

  // MARK: - 見せる

  /// 見せ方 `mode` で見せる——古い側・新しい側の本文と並びを今の版に合わせ、面に diff の見え方を載せる。
  func present(_ mode: Mode) {
    surfaces.transact {
      let switching = presented != nil && presented != mode
      if switching { dropOldSurface() }
      presented = mode
      if let document { follow(document) }
      if stale { refresh() } else { applyRows() }
    }
  }

  private func follow(_ document: EditorDocument) {
    document.onHunksChange = { [weak self] in self?.hunksDidChange($0) }
    document.onEdit = { [weak self] in self?.documentTextDidChange() }
    document.onViewportChange = { [weak self] in self?.viewportDidChange() }
    document.hunkLimit = Self.hunkLimit
  }

  /// 初めての位置を決めた画面を出す直前の、色の上限待ち（diff ごとに 1 回）。
  func prepareToShow(until deadline: DispatchTime) {
    guard content == .ready, placement == .placed, !hasBeenShown else { return }
    hasBeenShown = true
    viewportDidChange()
    old?.prepareToShow(until: deadline)
    middle?.prepareToShow(until: deadline)
    newRevision?.prepareToShow(until: deadline)
    document?.prepareToShow(until: deadline)
  }

  /// 見せるのをやめる——古い側の面を閉じ、走っている裏計算の受け取りを止め、文書のハンクを追うのをやめる。
  func dismiss() {
    guard presented != nil else { return }
    presented = nil
    stale = true
    planChanged = false
    revisionsComputing = nil
    stagedComputing = nil
    layeredRevisionsComputing = nil
    dropOldSurface()
    if let document { release(document) }
  }

  private func release(_ document: EditorDocument) {
    document.onHunksChange = nil
    document.onEdit = nil
    document.onViewportChange = nil
    document.hunkLimit = LineDiff.gutter
  }

  func dropOldSurface() {
    oldSurface?.close()
    old?.detach()
    guard oldSurface != nil else { return }
    oldSurface = nil
    surfacesChanged = true
  }

  func settleSurfaces() {
    guard surfacesChanged else { return }
    surfacesChanged = false
    onPresentationChange?()
  }

  /// 保留していた並び計画変化通知を、面確定・`settleSurfaces()` 完了後に発火する。
  func settlePlanChange() {
    guard planChanged, presented != nil else { return }
    planChanged = false
    onPlanChange?()
  }

  /// 底を持たない文書 diff（丸ごと置換・`DU`）、行選択保持中の同ハンク書き換え、および両側実在の空ファイル⇄非空 1 行遷移での
  /// ステージ構成変化を本文変化で再構築する。
  private func documentTextDidChange() {
    guard presented != nil else { return }
    let hasSelection = currentLineSelection()?.key == id
    let clearsSelection = hasSelection && !planChanged
    let stageModeChanged = appliedPlan.map { appliedStageMode != stageMode(for: $0) } ?? false
    guard needsTextEditRefresh || clearsSelection || stageModeChanged else { return }
    if clearsSelection { planChanged = true }
    if needsTextEditRefresh {
      sourcesDidChange()
    } else {
      surfaces.transact {
        self.applyRows()
      } then: { [weak self] in
        self?.settlePlanChange()
      }
    }
  }

  private var needsTextEditRefresh: Bool {
    switch resolved {
    case .documentReplacing: true
    case .layeredDocument(_, let index, _, let unstagedReplaces, _):
      index == nil || unstagedReplaces
    default: false
    }
  }

  // MARK: - 出どころと側

  func sourcesDidChange() {
    stale = true
    guard presented != nil else { return }
    refresh()
  }

  /// 古い側を本文 `text`（その版に無ければ nil——空の本文の文書で、大きさは 0 行）にする。変われば作り直す。
  func setOld(_ text: String?) {
    guard !utf8Equal(oldSource, .some(text)) else { return }
    oldSource = .some(text)
    appliedPlan = nil
    appliedStageMode = nil
    dropOldSurface()
    let revision = RevisionDocument(text: text ?? "", name: id.url, registry: surfaces.registry)
    revision.onRolesChange = { [weak self] ranges in
      guard let self else { return }
      (document?.surface ?? newRevisionSurface)?.rowSourceRolesDidChange(ranges)
    }
    revision.onViewportChange = { [weak self] in self?.viewportDidChange() }
    revision.onFocusChange = { [weak self] focused in self?.onFocusChange?(focused) }
    revision.onUserInput = { [weak self] in self?.userDidInput() }
    old = revision
    oldSide = DiffRows.Side(text == nil ? nil : revision.text)
  }

  /// 重なりがあるときだけ呼ぶ、中間（`index` 版）の遅延生成。`index` 本文が変わるまで使い回す。
  func ensureMiddle() -> RevisionDocument? {
    guard let indexText = resolved.layeredIndex else { return nil }
    if let middle, utf8Equal(middleSource, indexText) { return middle }
    let revision = RevisionDocument(text: indexText, name: id.url, registry: surfaces.registry)
    revision.onRolesChange = { [weak self] ranges in
      guard let self else { return }
      oldSurface?.rowSourceRolesDidChange(ranges)
      (document?.surface ?? newRevisionSurface)?.rowSourceRolesDidChange(ranges)
    }
    middle = revision
    middleSource = indexText
    return revision
  }

  func dropMiddle() {
    middle = nil
    middleSource = nil
  }

  func surfacesWillMove(keeping mounted: [any TextSurface]) {
    guard let surface = newRevisionSurface else { return }
    if mounted.contains(where: { $0 === surface }) {
      hiddenTop = nil
    } else if hiddenTop == nil {
      hiddenTop = surface.viewport.top
    }
  }

  /// 新しい側を版の本文 `text` にする。作り直す前に今の `appliedPlan` から錨を退避し、作り直し後に `appliedPlan` を空にする。
  func setNewRevision(_ text: String?, keepsOld: Bool) {
    guard !utf8Equal(newSource, .some(text)) else { return }
    newSource = .some(text)
    if let previous = newRevisionSurface {
      let top = hiddenTop ?? previous.viewport.top
      if placement == .placed {
        carried = keepsOld ? carriedAnchor(at: top, on: previous) : .position(top)
      }
      dropOldSurface()
      surfacesChanged = true
    }
    appliedPlan = nil
    appliedStageMode = nil
    let revision = RevisionDocument(text: text ?? "", name: id.url, registry: surfaces.registry)
    newRevision?.detach()
    revision.onViewportChange = { [weak self] in self?.viewportDidChange() }
    revision.onFocusChange = { [weak self] focused in self?.onFocusChange?(focused) }
    revision.onUserInput = { [weak self] in self?.userDidInput() }
    newRevision = revision
    newRevisionSide = DiffRows.Side(text == nil ? nil : revision.text)
    newRevisionSurface = surfaces.make()
    hiddenTop = nil
    if let surface = newRevisionSurface { revision.attach(surface) }
  }

  private func carriedAnchor(at top: RowPosition, on surface: any TextSurface) -> Carried {
    guard let plan = appliedPlan else { return .position(top) }
    let row = surface.lineRow(of: top)
    switch plan {
    case .twoWay(let hunks, _):
      return .anchor(DiffRows.anchor(at: row, hunks, side: presented == .side))
    case .layered(let segments, _):
      return .anchor(DiffRows.layeredAnchor(at: row, segments, side: presented == .side))
    }
  }
}
