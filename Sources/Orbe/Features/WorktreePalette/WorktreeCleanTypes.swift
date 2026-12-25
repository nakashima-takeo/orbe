import Foundation

/// 確認行のブランチの扱い。チェックした行の下部プレビューで選ぶ 2 値。
/// **「消すか」と「ブランチをどうするか」は直交した別の決定**なので 1 本の巡回にまとめない。
enum CleanBranchChoice: Equatable {
  case keep, delete
}

/// 削除 1 件の依頼。ブランチを消すかの**判断**は `WorktreeCleanModel.deletesBranch(_:)` だけが持ち、
/// 実行側は渡されたとおりに実行する（判断と実行を分ける）。
struct CleanDeleteRequest: Equatable {
  let path: String
  let branch: String?
  /// 分類した時点の HEAD の oid。ブランチ削除はこの先端のときだけ通す。
  let head: String
  var submoduleCommits: Int?
  var unreferencedCommits: Int?
  let deleteBranch: Bool
  /// worktree は前の試行で消えている（`.branch` で失敗した行の再試行）。**残りはブランチ削除だけ**なので、
  /// 実体の無いパスへ status を実行して「未コミットの変更がある」と誤った理由で失敗するのを防ぐ。
  var worktreeAlreadyRemoved = false
}

/// 削除 1 行の状態。**行頭のチェックがそのままこれになる**（待機はチェック済みボックスのまま減光）。
enum CleanRunState: Equatable {
  case pending
  /// 中断で実行されないまま終わった。**待機と違い二度と実行されない**——中断は不可逆なので、
  /// 「まだ実行するものが残っている」と読まれないよう待機とは別の終端状態で持つ。
  case skipped
  case running
  /// 削除できた。`branch` はブランチも消したときだけ名前を持ち、`pruned` は実体の無い登録の掃除。
  case done(branch: String?, pruned: Bool)
  case failed(CleanFailure)
}

/// 削除がどこで失敗したか。meta 列の短い理由を View が言語別に引くための意味キー。
enum CleanFailureStep: Equatable {
  /// 削除の直前に実行した status が clean でなく、削除を実行する前に中止した。
  case dirty
  /// 削除の直前に見た gitdir に停止中の git 操作が残っており、削除を実行する前に中止した。
  case operationInProgress
  case submoduleCommits(Int?)
  case unreferencedCommits(Int?)
  /// 削除の直前に見た worktree の中に占有があり、削除を実行する前に中止した。
  case inUse(WorktreeOccupancy)
  /// `git worktree remove` が拒否された。
  case worktree
  /// worktree は消えたが、ブランチ削除が拒否された（先端が動いた等）。
  case branch
}

/// 失敗 1 件。`log` は失敗行の 2 段目へ出す git の生 stderr（打ち切りならその文言、
/// 実行前に止めた `.dirty`・`.operationInProgress`・`.submoduleCommits`・`.unreferencedCommits`・`.inUse` では空）。
struct CleanFailure: Equatable {
  let step: CleanFailureStep
  let log: String
}

/// 実行中／完了した削除。**選んだ行だけ**が実行順に並ぶ。
/// 削除中と一部失敗は同じ行集合の別の時点なので、件数はすべてここからの filter で出す
/// （リテラルの件数も、保存したフェーズも持たない）。
struct CleanRun: Equatable {
  /// 実行順（＝選択画面の行順）。再試行で「worktree は消えている」が判れば依頼が更新される。
  var requests: [CleanDeleteRequest]
  /// `requests` と同 index の状態。
  var states: [CleanRunState]
  /// 削除後の git の列挙の再取得が着地した。着地するまでは、全件が終わっても削除中の画面に留める——削除の終わりは
  /// 列挙の着地で、その前に一部失敗の画面を出すと、全件成功でも失敗の件数と再試行の案内が出て、その間の再試行は
  /// 遅れて届く前回の終わりに打ち切られる。
  var hasLanded = false

  /// 終了した（実行すべきものが残っていない）。中断は待機を `.skipped` へ移すので、
  /// **実行の終了の判定はこの 1 本だけ**——「中断したか」を別に覚えて条件を分岐させない。
  var isSettled: Bool { !states.contains(.running) && !states.contains(.pending) }
}

/// clean の画面。**保存しない**——削除中と一部失敗は同じ行集合の別の時点なので、
/// 状態から導出する。
enum CleanPhase: Equatable {
  case selecting, deleting, failed
}

/// 中断の唯一の入力。`cancel()` 後は次の 1 件を実行しない（実行を始めた分は追いかけない）。
final class CleanRunToken {
  let waiting = GitRunner.Handle()
  var isCancelled: Bool { waiting.isCancelled }
  func cancel() { waiting.cancel() }
}
