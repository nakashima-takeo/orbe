import SwiftUI

@testable import Orbe

/// 掃除の 3 画面（選択 / 削除中 / 一部失敗）の fixture。**本物の中身で撮る**——生の
/// `WorktreeCleanFacts` を分類の純粋関数へ通して行を導き、画面の遷移も本物のモデル操作で作る
/// （分類結果も進捗も手で置かない）。
@MainActor
extension DesignSceneFixtures {

  /// 掃除の画面 1（選択）。安全群が全チェック済みで、左レールの `掃除` を選んだ既定状態。
  static func worktreeCleanModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel()
    model.classification = cleanRows
    model.selectCategory(.clean)
    return model
  }

  /// 掃除の画面 1（選択）で左レールにフォーカスがある姿。
  static func worktreeCleanRailModel() -> WorktreePaletteModel {
    let model = worktreeCleanModel()
    model.focusRail()
    return model
  }

  /// 掃除の画面 1 の途中経過。**一部の行がまだ確定していない**（行頭が回転グリフ・選べない）姿で、
  /// 確定済みの安全行にだけチェックが灯っている。行ごとの準備完了という状態を画像で残す
  /// ——PR の取得は head 単位に着地するので、この「まだらな途中」が実機で必ず通る時点になる。
  static func worktreeCleanPendingModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel()
    // 確定させるのは 1 本目の安全行だけ。残りは PR 取得の未着地（`.pending`）のまま。
    model.classification = WorktreeCleanClassifier.classify(
      cleanFacts.map { $0.path.hasSuffix("dispatch-delete") ? $0 : $0.with(openPR: .pending) })
    model.selectCategory(.clean)
    return model
  }

  /// 選択 0 件（フッターの削除の予告が減光して押せない）。
  static func worktreeCleanEmptyModel() -> WorktreePaletteModel {
    let model = worktreeCleanModel()
    // 逆順に外すと、最後に触った行＝先頭にカーソルが残る（既定状態と同じ位置で撮る）。
    for row in model.clean.rows.reversed() where model.clean.isChecked(row) {
      model.clean.toggle(at: row.id)
    }
    return model
  }

  /// 確認行をチェックし、`⇧⇥` でブランチの扱いを `削除` にした姿（本物のモデル操作で作る）。行の
  /// 「ブランチも削除」・下部プレビューの `削除`・フッターのローカルブランチの件数が揃って出る。
  static func worktreeCleanBranchDeleteModel() -> WorktreePaletteModel {
    let model = worktreeCleanModel()
    guard let caution = model.clean.rows.first(where: { $0.group == .caution && $0.branch != nil })
    else { return model }
    model.clean.toggle(at: caution.id)
    model.cycleCleanBranch()
    return model
  }

  /// ピルが 3 枚競合する行（`rebase 進行中` × `merged → main` × `locked`）にカーソルを置いた姿。
  /// loss の 2 枚（`rebase 進行中` / `locked`）が行のピルに残り、**上限に載らなかった `merged → main` が
  /// 下部プレビューへ回っている**ことをギャラリーの画像で確かめられるようにする——溢れた語の置き場
  /// （`overflowNotes`）を損失の内訳（`lossNotes`）と兼ねると、
  /// 溢れた `merged → main` が下部プレビューから静かに消える。
  ///
  /// 行は**溢れの有無ではなく名前で選ぶ**。溢れが壊れた日にこのシーンが別の行へ逃げてしまうと、
  /// 画像の差分が「何かが減った」ではなく「別の画面」になって読めない。
  static func worktreeCleanOverflowModel() -> WorktreePaletteModel {
    let model = worktreeCleanModel()
    guard let locked = model.clean.rows.first(where: { $0.name == "session-restore" }) else {
      return model
    }
    model.clean.toggle(at: locked.id)
    return model
  }

  /// 掃除の画面 2（削除中）。✓ 2 件・スピナ 1 件・待機 1 件。件数は実行順の配列から導く。
  static func worktreeCleanDeletingModel() -> WorktreePaletteModel {
    let model = worktreeCleanRunModel()
    model.clean.markRunning(path: runPaths(model)[2])
    return model
  }

  /// 掃除の画面 3（一部失敗）。**成功行を消さない**まま、失敗行が赤帯・生ログ・対処を持つ。
  static func worktreeCleanFailureModel() -> WorktreePaletteModel {
    let model = worktreeCleanRunModel()
    let paths = runPaths(model)
    model.clean.markFinished(
      path: paths[2],
      outcome: .failed(
        CleanFailure(
          step: .worktree, log: "fatal: validation failed, cannot remove working tree")))
    model.clean.markFinished(path: paths[3], outcome: .succeeded(branch: "ship/…", pruned: false))
    model.settleCleanRun()
    return model
  }

  /// 掃除の画面 3（一部失敗・複数件）。非カーソル失敗行のボタン減光を確認する。
  static func worktreeCleanMultiFailureModel() -> WorktreePaletteModel {
    let model = worktreeCleanRunModel()
    let paths = runPaths(model)
    model.clean.markFinished(
      path: paths[2],
      outcome: .failed(
        CleanFailure(
          step: .worktree, log: "fatal: validation failed, cannot remove working tree")))
    model.clean.markFinished(
      path: paths[3],
      outcome: .failed(
        CleanFailure(
          step: .branch, log: "error: the branch 'ship/…' is not fully merged")))
    model.settleCleanRun()
    return model
  }

  /// 削除中・一部失敗が共有する「先頭 2 件が終わっている実行」。
  private static func worktreeCleanRunModel() -> WorktreePaletteModel {
    let model = worktreeCleanBranchDeleteModel()
    model.clean.beginRun(model.clean.requests())
    let paths = runPaths(model)
    model.clean.markFinished(
      path: paths[0], outcome: .succeeded(branch: "feat/dispatch-delete", pruned: false))
    model.clean.markFinished(path: paths[1], outcome: .succeeded(branch: nil, pruned: true))
    // 残りは削除中＝待機・一部失敗＝各画面が続けて置く（同じ実行の別の時点）。
    return model
  }

  private static func runPaths(_ model: WorktreePaletteModel) -> [String] {
    model.clean.run?.requests.map(\.path) ?? []
  }

  /// 掃除のシーンの worktree 群（代表 8 本）。3 軸それぞれの語彙が出るよう、
  /// 生の facts を分類の純粋関数へ通して導く（分類結果を手で置かない）。
  /// **語彙の網羅は `WorktreeCleanClassifierTests` が持つ**——8 本の行にピル 2 枚上限がかかるので、
  /// gallery は代表 8 本の行と下部プレビューの描画だけを見る。
  static var cleanRows: [CleanRow] { WorktreeCleanClassifier.classify(cleanFacts) }

  /// 掃除のシーンの worktree 群の素の事実。行はここから分類の純粋関数を通して導く。
  private static var cleanFacts: [WorktreeCleanFacts] {
    let home = NSHomeDirectory()
    func path(_ name: String) -> String { "\(home)/dev/storefront-worktrees/\(name)" }
    return [
      // 軸C: agent 作業中（使用中へ移る）
      WorktreeCleanFacts(
        path: path("agent-hooks"), branch: "feature/agent-hooks",
        upstream: "origin/feature/agent-hooks", track: .gone,
        openPR: .none, occupancy: .tab(cwd: path("agent-hooks"), agentState: "working")),
      // 軸B: PR merged（安全・ブランチも消える）
      WorktreeCleanFacts(
        path: path("dispatch-delete"), branch: "feat/dispatch-delete",
        upstream: "origin/feat/dispatch-delete",
        closedPR: WorktreeCleanPR(number: 142, isMerged: true, base: "main"), openPR: .none,
        status: cleanStatus,
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0),
      // 軸B: 独自コミット（`[gone]` に潰されずに損失を名乗る）
      WorktreeCleanFacts(
        path: path("wt-path-template"), branch: "ship/…", upstream: "origin/ship/…",
        track: .gone, closedPR: WorktreeCleanPR(number: 118, isMerged: false, base: "main"),
        openPR: .none, status: cleanStatus, containment: .unmerged(count: 6), operation: .none,
        submoduleCommits: 0, unreferencedCommits: 0),
      // 軸A: 未コミット＋untracked（溢れた分は下部プレビューの損失内訳へ）／軸B: open PR
      WorktreeCleanFacts(
        path: path("diff-panel"), branch: "fix/diff-panel", upstream: "origin/fix/diff-panel",
        openPR: .open(139), status: GitWorktreeStatusCounts(modified: 12, untracked: 3),
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0),
      // 軸A: rebase 進行中（status が clean でも安全群に入らない）／軸B: 未 push
      WorktreeCleanFacts(
        path: path("session-restore"), branch: "feat/session-restore", lockReason: "USB",
        openPR: .none, status: cleanStatus, containment: .patchEquivalent(target: "main"),
        operation: .inProgress(.rebase), submoduleCommits: 0, unreferencedCommits: 0),
      // 軸A: prunable（実体が無く、ブランチには触らない）
      WorktreeCleanFacts(
        path: path("render-batching"), branch: "perf/render-batching", isPrunable: true,
        upstream: "origin/perf/render-batching", track: .gone,
        openPR: .none, containment: .patchEquivalent(target: "main"), submoduleCommits: 0,
        unreferencedCommits: 0),
      // 軸B: PR merged（2 本目の安全行）
      WorktreeCleanFacts(
        path: path("tab-focus"), branch: "fix/tab-focus", upstream: "origin/fix/tab-focus",
        closedPR: WorktreeCleanPR(number: 131, isMerged: true, base: "main"), openPR: .none,
        status: cleanStatus,
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0),
      // 軸C: main worktree
      WorktreeCleanFacts(
        path: "\(home)/dev/storefront", branch: "main", isMain: true, openPR: .none),
    ]
  }

  private static let cleanStatus = GitWorktreeStatusCounts(modified: 0, untracked: 0)
}

extension WorktreeCleanFacts {
  /// PR 軸だけを差し替えた事実（準備完了の有無で見え方を比べるためのテスト支援）。
  func with(openPR: CleanOpenPR) -> WorktreeCleanFacts {
    WorktreeCleanFacts(
      path: path, branch: branch, head: head, isMain: isMain, isPrunable: isPrunable,
      lockReason: lockReason, upstream: upstream, track: track, closedPR: closedPR,
      openPR: openPR, status: status, containment: containment, operation: operation,
      submoduleCommits: submoduleCommits, unreferencedCommits: unreferencedCommits,
      occupancy: occupancy, isProbing: isProbing)
  }
}
