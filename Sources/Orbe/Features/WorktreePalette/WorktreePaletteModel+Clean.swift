import Foundation

/// 掃除の 3 画面で意味の変わるキーのディスパッチ。**画面ごとの分岐は View に置かない**——キーの意味は名前付き
/// メソッドが持ち、各メソッドが `clean.phase` とペインを見て自分でディスパッチする。行に作用する操作は、一覧を操作している
/// 間だけ効く。
extension WorktreePaletteModel {

  /// 左レールの掃除の件数（安全群の件数）。分類の完了前は nil。
  var cleanCandidateCount: Int? { classification.map(WorktreeCleanClassifier.candidateCount) }

  /// 掃除の ⌘↵ の唯一のエントリポイント（キーとフッターの実行が共に通る）。0 件・実行中・左レールの間は無反応。
  func executeClean() {
    guard activePane == .list, clean.canExecute else { return }
    let requests = clean.requests()
    onCleanExecute(requests, clean.beginRun(requests))
  }

  /// 掃除の space と ↵。選択画面ではチェックの切替、一部失敗画面では失敗分の再試行、削除中は無反応。
  func confirmClean() {
    guard activePane == .list else { return }
    switch clean.phase {
    case .selecting:
      clean.toggleAtCursor()
    case .deleting:
      break
    case .failed:
      let requests = clean.retryRequests()
      guard !requests.isEmpty, let token = clean.runToken else { return }
      onCleanExecute(requests, token)
    }
  }

  /// 掃除の ⇧⇥。カーソル行のブランチの扱いを `残す` ⇄ `削除` で切り替える。
  func cycleCleanBranch() {
    guard activePane == .list else { return }
    clean.cycleBranchChoice()
  }

  /// 掃除の esc。削除中は残りを止め、それ以外はパレットを閉じる。
  func exitOrCancelClean() {
    switch clean.phase {
    case .deleting: clean.cancelRun()
    case .selecting, .failed: onDismiss()
    }
  }

  /// 掃除の `o`。一部失敗画面のカーソルが指す失敗行の worktree をタブで開く
  /// （worktree がもう無い行には開く先が無い）。
  func openCleanFailure() {
    guard clean.phase == .failed, let path = clean.openableFailurePath else { return }
    onOpenWorktree(path)
  }

  /// 削除後の git の列挙の再取得が完了した（中断も同じ終端を通る）。**失敗が 1 件も無ければ選択画面へ戻り、
  /// 掃除に留まる**——直後の一覧の組み直しで削除後の分類が掃除のモデルへ渡り、消えた行のチェックはその反映で外れる。失敗があれば
  /// 一部失敗画面に留まり、成功した行を消さないまま、再試行と、タブで開く操作を案内する。
  func settleCleanRun() {
    guard clean.failedCount == 0 else { return clean.markLanded() }
    clean.endRun()
  }
}
