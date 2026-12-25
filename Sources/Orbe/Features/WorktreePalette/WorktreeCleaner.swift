import Foundation

/// 削除 1 件の結果。**per-row の失敗を型で持つ**（1 本の文字列へ集約すると、どの行がなぜ落ちたかを
/// 画面が描けない）。
enum CleanOutcome: Equatable {
  /// 削除できた。`branch` はブランチも消したときだけ名前を持ち、`pruned` は実体の無い登録の掃除。
  case succeeded(branch: String?, pruned: Bool)
  case failed(CleanFailure)
}

/// 削除の進捗。**対象はパスで名乗る**——再試行では失敗行だけを撃ち直すので、実行器の数える index は
/// 受け手の行の並びと一致しない。
enum CleanProgress: Equatable {
  case started(path: String)
  case finished(path: String, outcome: CleanOutcome)
}

/// 依頼された worktree（と、依頼が求めればローカルブランチ）を 1 件ずつ直列に削除する実行体。
/// **判断は持たない**——何を消すか・ブランチも消すかは `WorktreeCleanModel` が決め、ここは実行と
/// 1 件ごとの結果の報告だけを担う。値型なので、非同期の連鎖に閉じ込められたまま完了まで生き延びる。
struct WorktreeCleaner {
  let repo: GitRepo
  /// 打ち切り（stderr が空になる）の文言を現在言語で出すためのストア。
  let localization: LocalizationStore
  /// 列挙した時点で実体が無かった worktree のパス。削除の直前にも無いものだけ、status と停止中の git 操作の
  /// 再確認を省く。
  let prunablePaths: Set<String>
  /// このパスの中にある、今の占有（呼ぶたびに読み直す）。
  let occupancy: (String) -> WorktreeOccupancy?

  /// 1 件ずつ撃ち、**各件の頭で中断の札を見る**。撃った 1 件は完走させる（途中で殺すと管理ディレクトリが
  /// 半端に残る）ので、中断が止めるのはまだ撃っていない残りだけ。
  ///
  /// 削除の直前に status・停止中の git 操作・submodule のコミット・HEAD だけが指すコミット・占有をもう一度
  /// 確かめるのは、分類時の値が取得した時点のもので、その後の変化を含まないから。
  /// **確かめる述語は `WorktreeCleanClassifier.passesSafety` が見るもののうち、この 5 つ**——
  /// 「初期チェックに入る条件」と「撃つ直前に確かめる条件」を食い違わせない
  /// （status が空でも rebase 途中の worktree は消さない）。
  /// ブランチ側は「確定した時点の先端であるときだけ消す」を `repo.deleteBranch` の `expectedOid`
  /// compare-and-delete が受け持つ。
  /// git を触る順は `worktree remove` → ブランチ削除（逆順では checkout 済みのブランチを消せない）。
  func run(
    _ requests: [CleanDeleteRequest], token: CleanRunToken,
    progress: @escaping (CleanProgress) -> Void, completion: @escaping () -> Void
  ) {
    func step(_ index: Int) {
      guard index < requests.count, !token.isCancelled else {
        completion()
        return
      }
      let request = requests[index]
      delete(
        request, waiting: token.waiting, begin: { progress(.started(path: request.path)) },
        finish: { outcome in
          guard let outcome else { return completion() }
          progress(.finished(path: request.path, outcome: outcome))
          step(index + 1)
        })
    }
    step(0)
  }

  /// 1 件を撃つ。関門 → `worktree remove` → ブランチ削除の順で、途中で落ちたらそこで結果を返す。関門は、作成と削除の
  /// 順番（`GitWorktreeQueue`）が来てから通す。
  private func delete(
    _ request: CleanDeleteRequest, waiting: GitRunner.Handle, begin: @escaping () -> Void,
    finish: @escaping (CleanOutcome?) -> Void
  ) {
    // 前の試行で worktree が消えた行の再試行は、残りのブランチ削除だけを撃つ。実体の無いパスへ
    // status を撃てば必ず失敗し、「未コミットの変更がある」という事実と逆の理由が出る。
    guard !request.worktreeAlreadyRemoved else {
      begin()
      return deleteBranch(request, pruned: hasLostWorktree(request), finish: finish)
    }
    var pruned = false
    repo.removeWorktree(
      path: request.path, waiting: waiting,
      unless: { verdict in
        begin()
        check(request) { failure in
          pruned = hasLostWorktree(request)
          verdict(failure)
        }
      },
      completion: { removal in
        switch removal {
        case .removed: deleteBranch(request, pruned: pruned, finish: finish)
        case .cancelled: finish(nil)
        case .refused(let failure): finish(.failed(failure))
        case .failed(let failure): finish(.failed(cleanFailure(.worktree, failure)))
        }
      })
  }

  /// 列挙した時点で実体が無く、今も無い。列挙の後に実体が戻ることがある（外付けディスクの再接続・同じパスへの作り直し）。
  /// git が実体なしと判定するのと同じ `.git` の有無で見る。
  private func hasLostWorktree(_ request: CleanDeleteRequest) -> Bool {
    prunablePaths.contains(request.path) && !GitRepo.worktreeIsPresent(at: request.path)
  }

  /// 削除の関門。止める理由が無ければ nil で答える。止めた行は git を撃っていないので、生ログを持たない。
  private func check(
    _ request: CleanDeleteRequest, verdict: @escaping (CleanFailure?) -> Void
  ) {
    let isLost = hasLostWorktree(request)
    func checkOccupancy() -> CleanFailure? {
      occupancy(request.path).map { CleanFailure(step: .inUse($0), log: "") }
    }
    func checkCommits() {
      repo.unpushedSubmoduleCommitCount(at: request.path) { count in
        guard let count, count <= request.submoduleCommits ?? 0 else {
          return verdict(CleanFailure(step: .submoduleCommits(count), log: ""))
        }
        repo.unreferencedCommitCount(at: request.path) { count in
          guard let count, count <= request.unreferencedCommits ?? 0 else {
            return verdict(CleanFailure(step: .unreferencedCommits(count), log: ""))
          }
          // status の結果を待つ間にもタブは開くので、占有は `worktree remove` と同じメインスレッドの処理の中で見る。
          if let failure = checkOccupancy() { return verdict(failure) }
          guard hasLostWorktree(request) == isLost else { return check(request, verdict: verdict) }
          verdict(nil)
        }
      }
    }
    // status の実行中に保存された変更は、status にも後の占有の確認にも出ないので、status の前にも占有を見る。
    if let failure = checkOccupancy() { return verdict(failure) }
    guard !isLost else { return checkCommits() }
    repo.worktreeIsClean(at: request.path) { isClean in
      guard isClean else { return verdict(CleanFailure(step: .dirty, log: "")) }
      guard GitWorktreeOperationProbe.detect(worktreeAt: request.path) == .none else {
        return verdict(CleanFailure(step: .operationInProgress, log: ""))
      }
      checkCommits()
    }
  }

  private func deleteBranch(
    _ request: CleanDeleteRequest, pruned: Bool, finish: @escaping (CleanOutcome) -> Void
  ) {
    guard let branch = request.branch, request.deleteBranch else {
      return finish(.succeeded(branch: nil, pruned: pruned))
    }
    repo.deleteBranch(name: branch, expectedOid: request.head) { failure in
      if let failure { return finish(.failed(cleanFailure(.branch, failure))) }
      finish(.succeeded(branch: branch, pruned: pruned))
    }
  }

  /// 打ち切りでは stderr が空になりうる。サブラインが空欄で開かないよう文言を代わりに載せる。
  private func cleanFailure(
    _ step: CleanFailureStep, _ failure: GitWorktreeCleanFailure
  ) -> CleanFailure {
    let log =
      failure.timedOut && failure.log.isEmpty ? localization.string(.gitTimedOut) : failure.log
    return CleanFailure(step: step, log: log)
  }
}
