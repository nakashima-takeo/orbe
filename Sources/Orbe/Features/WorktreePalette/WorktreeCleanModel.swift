import Foundation

/// 掃除の状態と操作の意味。**キーの意味を名前付きメソッドで持ち**、View の `.onKeyPress` は
/// 1 行のアダプタにする（このコードベースの規約。テストはモデルを直接叩く）。
/// 画面ごとの分岐も View に置かず、各メソッドが `phase` を見て自分で処理する。
///
/// **状態はパレットの寿命で持つ。** 裏の分類は左レールのカテゴリに依らず結果が出るたびに `apply(rows:)` で届き、
/// 選べるかは行ごとの `isReady` が決める。唯一のスナップショットは実行（⌘↵）の `CleanDeleteRequest`。
@Observable final class WorktreeCleanModel {
  /// 群順（safe → caution → inUse）に並んだ最新の分類。
  private(set) var rows: [CleanRow] = []
  /// 分類の材料がまだ動いているか（provider の導出値のミラー。0 行のときスケルトンを出す唯一の入力）。
  var classificationPending = false
  /// `selectableRows` を数えた選択画面のカーソル。
  private(set) var cursor = 0
  /// `failedIndices` を数えた一部失敗画面のカーソル（選択画面とは巡回対象が違うので別に持つ）。
  private(set) var failureCursor = 0
  /// チェックした行 id（＝絶対パス）。
  private(set) var checked: Set<String> = []
  /// 行 id → ブランチの扱い（辞書に無い＝既定の `.keep`）。
  private(set) var branchChoice: [String: CleanBranchChoice] = [:]
  /// 実行中／完了した削除。nil なら選択画面。
  private(set) var run: CleanRun?
  /// 実行中の削除を止めるトークン（`beginRun` / `retryRequests` が作り直す）。
  private(set) var runToken: CleanRunToken?
  /// 一度でも確定した行の id。**自動チェックは確定の瞬間に 1 度だけ**——以後のチェックはユーザーの
  /// もので、裏の分類結果の反映がそれを上書きすることは無い。
  private var settled: Set<String> = []
  /// 単一行再試行の着地後に `failureCursor` を復元するアンカー（対象パスと開始時の `failedIndices` 位置）。
  private var retryFailureAnchor: (path: String, previous: Int)?

  /// カーソル巡回・選択の対象（使用中行と、まだ事実が揃っていない行は飛ばす）。
  var selectableRows: [CleanRow] { rows.filter { $0.group != .inUse && $0.isReady } }

  /// 画面。`run` が無ければ選択、終了して削除後の列挙が着地していれば一部失敗、それ以外は削除中。
  var phase: CleanPhase {
    guard let run else { return .selecting }
    return run.isSettled && run.hasLanded ? .failed : .deleting
  }

  /// 裏の分類結果を取り込む。画面は生きたまま、行ごとの `isReady` が選択可否を決める。
  /// 削除中・一部失敗の画面では何もしない（実行対象は `beginRun` が確定済みで、それだけを見る）。
  func apply(rows: [CleanRow]) {
    guard phase == .selecting else { return }
    let anchor = cursorRow?.id
    let previous = cursor
    self.rows = rows
    // 消えた worktree の選択・ブランチの扱いを残さない。
    let ids = Set(rows.map(\.id))
    checked.formIntersection(ids)
    branchChoice = branchChoice.filter { ids.contains($0.key) }
    settled.formIntersection(ids)
    // **確定した瞬間の行だけ**自動チェックする。既に確定済みの行は触らない
    // （ユーザーが外したチェックが、裏の分類結果の反映で復活しない）。
    for row in rows where row.isReady && !settled.contains(row.id) {
      settled.insert(row.id)
      if row.group == .safe { checked.insert(row.id) }
    }
    restoreCursor(anchor: anchor, previous: previous)
  }

  /// カーソルは**行 id で**引き継ぐ。index で持つと、行が確定して巡回対象へ増えた瞬間に
  /// 指す worktree が変わる。指していた行が消えたら近くの行へ移す。
  private func restoreCursor(anchor: String?, previous: Int) {
    let rows = selectableRows
    if let anchor, let index = rows.firstIndex(where: { $0.id == anchor }) {
      cursor = index
      return
    }
    cursor = rows.isEmpty ? 0 : min(previous, rows.count - 1)
  }

  // MARK: - 選択（2 軸）

  func isChecked(_ row: CleanRow) -> Bool { checked.contains(row.id) }

  /// この行のブランチの扱い（辞書に無ければ既定の `.keep`）。
  func branchChoice(of row: CleanRow) -> CleanBranchChoice { branchChoice[row.id] ?? .keep }

  /// ブランチの扱いを選べるか。チェックした確認行でブランチを持つ行だけ（detached には選ぶものが無い）——
  /// チェックしていない行に、実行の対象にならない扱いを持たせない。
  func canChooseBranch(_ row: CleanRow) -> Bool {
    row.group == .caution && row.branch != nil && isChecked(row)
  }

  /// 行のブランチも消すと決めて、行の上にその印を出すか（チェックした確認行で `削除` を選んだ行）。
  func showsBranchDeletion(_ row: CleanRow) -> Bool {
    canChooseBranch(row) && branchChoice(of: row) == .delete
  }

  /// カーソル行（範囲外なら nil）。
  var cursorRow: CleanRow? {
    let rows = selectableRows
    return rows.indices.contains(cursor) ? rows[cursor] : nil
  }

  /// 選択画面は選択可能行を、一部失敗画面は**失敗行だけ**を wrap 巡回する。削除中は動かさない。
  func move(_ direction: Int) {
    switch phase {
    case .selecting:
      let count = selectableRows.count
      guard count > 0 else { return }
      cursor = (cursor + direction + count) % count
    case .failed:
      let count = failedIndices.count
      guard count > 0 else { return }
      failureCursor = (failureCursor + direction + count) % count
    case .deleting:
      break
    }
  }

  /// カーソル行のチェックを反転する。
  func toggleAtCursor() {
    guard phase == .selecting, let row = cursorRow else { return }
    setChecked(!checked.contains(row.id), at: row.id)
  }

  /// 指定行のチェックを反転し、**カーソルもその行へ移す**
  /// （ハイライト＝カーソル＝次に space/⏎ が効く行、を崩さない）。
  func toggle(at rowID: String) {
    guard phase == .selecting, let index = selectableRows.firstIndex(where: { $0.id == rowID })
    else { return }
    cursor = index
    setChecked(!checked.contains(rowID), at: rowID)
  }

  /// カーソル行のブランチの扱いを決める（下部プレビューのクリック）。選べる行だけで効く。
  func chooseBranch(_ choice: CleanBranchChoice) {
    guard phase == .selecting, let row = cursorRow, canChooseBranch(row) else { return }
    branchChoice[row.id] = choice
  }

  /// カーソル行のブランチの扱いを `残す` ⇄ `削除` で切り替える（⇧⇥）。選べる行だけで効く。
  func cycleBranchChoice() {
    guard let row = cursorRow else { return }
    chooseBranch(branchChoice(of: row) == .keep ? .delete : .keep)
  }

  /// 実行の対象。**チェックボックスが立って見えている行と揃える**——`checked` は行が未確定へ戻っても
  /// 覚えたままにする（ユーザーの意図を裏の分類結果の反映で消さない）ので、その間の行は行頭が回転グリフになり、
  /// チェックが画面から見えず外す手立ても無い。数も依頼もここから導いて 1 箇所で決める。
  var checkedRows: [CleanRow] { selectableRows.filter { checked.contains($0.id) } }

  var selectedCount: Int { checkedRows.count }

  /// 実行対象のうちローカルブランチも消える件数（フッターの削除の予告の内訳。保存フィールドは持たない）。
  var branchDeleteCount: Int { checkedRows.filter { deletesBranch($0) }.count }

  var canExecute: Bool { selectedCount > 0 && phase == .selecting }

  /// この行でローカルブランチも消すか。
  /// safe 行は**実体がありブランチを持つ行だけ**が無条件に消す——safe 群は「消してもコミットが世界に残る」
  /// （`refs/remotes/origin/*` からの到達性、または比較先への patch 等価）を必ず通っており、
  /// 消して失うものが無いことが確認済みだから。実体の無い prunable 行は消えるのが
  /// 登録だけなのでブランチに触らない。確認行は下部プレビューで選んだ 2 値がそのまま決める。
  func deletesBranch(_ row: CleanRow) -> Bool {
    switch row.group {
    case .safe: return row.deletesBranchImplicitly
    case .caution: return branchChoice(of: row) == .delete
    case .inUse: return false
    }
  }

  /// 実行の依頼一覧（実行対象の行だけ・群順のまま）。
  func requests() -> [CleanDeleteRequest] {
    checkedRows.map {
      CleanDeleteRequest(
        path: $0.id, branch: $0.branch, head: $0.head, submoduleCommits: $0.submoduleCommits,
        unreferencedCommits: $0.unreferencedCommits, deleteBranch: deletesBranch($0))
    }
  }

  // MARK: - 実行（削除中・一部失敗）

  /// 選択画面 → 削除中。全行が待機で並び、中断のトークンを新しく作る。
  @discardableResult
  func beginRun(_ requests: [CleanDeleteRequest]) -> CleanRunToken {
    let token = CleanRunToken()
    run = CleanRun(requests: requests, states: Array(repeating: .pending, count: requests.count))
    runToken = token
    failureCursor = 0
    retryFailureAnchor = nil
    return token
  }

  func markRunning(path: String) { setState(.running, at: path) }

  func markFinished(path: String, outcome: CleanOutcome) {
    switch outcome {
    case .succeeded(let branch, let pruned):
      setState(.done(branch: branch, pruned: pruned), at: path)
    case .failed(let failure): setState(.failed(failure), at: path)
    }
  }

  /// 中断する。**実行中の 1 件は完走し、以降を実行しない**——途中で強制終了すると管理ディレクトリが半端に残り、
  /// 「消えかけの worktree」という新しい状態が生まれる。中断の価値はまだ実行していない残りを止めること。
  ///
  /// 実行されないと決まった待機はその場で `.skipped` へ移す。中断は不可逆なので、
  /// 「まだ実行するものが残っている」と読める状態を残さない。
  func cancelRun() {
    guard phase == .deleting, var run else { return }
    runToken?.cancel()
    for index in run.states.indices where run.states[index] == .pending {
      run.states[index] = .skipped
    }
    self.run = run
  }

  /// 削除後の git の列挙の再取得が着地した（失敗があったときの終端。一部失敗の画面へ進む）。
  func markLanded() {
    guard var run, !run.hasLanded else { return }
    run.hasLanded = true
    self.run = run
    if let anchor = retryFailureAnchor {
      retryFailureAnchor = nil
      restoreFailureCursor(in: run, anchor: anchor.path, previous: anchor.previous)
    } else {
      failureCursor = 0
    }
  }

  /// 削除を終えて選択画面へ戻す（失敗が 1 件も無かったときの終端。分類の適用は直後の組み直しが行う）。
  func endRun() {
    run = nil
    runToken = nil
    retryFailureAnchor = nil
  }

  /// 失敗行だけの再実行の依頼を返す（`path` 指定時はその 1 行だけ）。成功行は `.done` のまま残し、
  /// 失敗行もここでは待機へ戻さない（再試行の中断時に未実行行の失敗理由と生ログを保つ）。
  /// ブランチ削除だけが落ちた行は `worktreeAlreadyRemoved` を立て、中断トークンも作り直す。
  func retryRequests(path: String? = nil) -> [CleanDeleteRequest] {
    guard phase == .failed, var run else { return [] }
    var out: [CleanDeleteRequest] = []
    for index in run.states.indices {
      if let path, run.requests[index].path != path { continue }
      guard case .failed(let failure) = run.states[index] else { continue }
      if failure.step == .branch { run.requests[index].worktreeAlreadyRemoved = true }
      out.append(run.requests[index])
    }
    guard !out.isEmpty else { return [] }
    if let path {
      let previous = failedIndices.firstIndex(where: { run.requests[$0].path == path }) ?? 0
      retryFailureAnchor = (path: path, previous: previous)
    } else {
      retryFailureAnchor = nil
    }
    run.hasLanded = false
    self.run = run
    runToken = CleanRunToken()
    failureCursor = 0
    return out
  }

  /// 一部失敗画面のカーソルを指定パスの失敗行へ移す。該当する失敗行があれば true。
  @discardableResult
  func selectFailure(path: String) -> Bool {
    guard phase == .failed, let run,
      let index = failedIndices.firstIndex(where: { run.requests[$0].path == path })
    else { return false }
    failureCursor = index
    return true
  }

  var totalCount: Int { run?.requests.count ?? 0 }

  var doneCount: Int {
    run?.states.filter {
      if case .done = $0 { return true }
      return false
    }.count ?? 0
  }

  var failedCount: Int { failedIndices.count }

  /// 決着した件数（削除中の進捗ピルの分子）。**失敗も進んだうちに数える**——分母が総数なので、
  /// 成功だけを数えると ✓/✕ の付いた行数と食い違い、進捗が止まったように読める。
  var settledCount: Int { doneCount + failedCount }

  /// 可視域へ追従させる行 id。**画面ごとに追う対象が違う**ので、分岐は View でなくここが持つ
  /// （選択＝カーソル行 / 削除中＝実行中の行 / 一部失敗＝`o` の対象）。
  var scrollTargetID: String? {
    switch phase {
    case .selecting: return cursorRow?.id
    case .deleting:
      guard let run, let index = run.states.firstIndex(of: .running) else { return nil }
      return run.requests[index].path
    case .failed: return failureTargetPath
    }
  }

  /// 失敗行の index（`run.requests` を数えた並び順）。
  var failedIndices: [Int] {
    guard let run else { return [] }
    return run.states.indices.filter {
      if case .failed = run.states[$0] { return true }
      return false
    }
  }

  /// 一部失敗画面のカーソルが指す失敗行（強調表示と `o` の対象）。
  var failureTargetPath: String? {
    let indices = failedIndices
    guard indices.indices.contains(failureCursor), let run else { return nil }
    return run.requests[indices[failureCursor]].path
  }

  /// タブで開ける失敗行（`o` キーの対象）。**ブランチ削除だけが落ちた行は worktree がもう無い**ので、
  /// 開く先が存在しない（案内も出さない）。
  var openableFailurePath: String? {
    guard let path = failureTargetPath, let run,
      let index = run.requests.firstIndex(where: { $0.path == path }),
      case .failed(let failure) = run.states[index], failure.step != .branch
    else { return nil }
    return path
  }

  // MARK: - 内部

  private func restoreFailureCursor(in run: CleanRun, anchor: String, previous: Int) {
    let indices = failedIndices
    if let index = indices.firstIndex(where: { run.requests[$0].path == anchor }) {
      failureCursor = index
      return
    }
    failureCursor = indices.isEmpty ? 0 : min(previous, indices.count - 1)
  }

  private func setChecked(_ isOn: Bool, at rowID: String) {
    if isOn {
      checked.insert(rowID)
    } else {
      checked.remove(rowID)
    }
  }

  /// index ではなくパスで書く。再試行では失敗行だけを再実行するので、実行器が数える index と
  /// `run.requests` の index は一致しない——**行 id（絶対パス）だけが両者をつなぐ唯一の鍵**。
  private func setState(_ state: CleanRunState, at path: String) {
    guard var run, let index = run.requests.firstIndex(where: { $0.path == path }) else { return }
    run.states[index] = state
    self.run = run
  }
}
