import Foundation

// MARK: - worktree・ブランチの列挙と worktree の作成

/// remote のブランチ 1 本を名指しで fetch した結果（`GitRepo.fetchRemoteBranch`）。
enum GitRemoteBranchFetch: Equatable {
  /// fetch できて、remote 追跡 ref が手元にある。
  case tracked
  /// fetch できたが、remote の fetch の設定がそのブランチを remote 追跡 ref に対応づけない（ref は
  /// 書かれていない）。
  case untracked
  case failed(GitFailure)
}

extension GitRepo {
  /// リンク worktree を含む全チェックアウト（`git worktree list`）。
  func worktrees(completion: @escaping ([GitWorktree]) -> Void) {
    runner.run(["worktree", "list"] + WorktreeParser.listOptions, cwd: root) { output in
      completion(output.isSuccess ? WorktreeParser.parse(output.stdoutText) : [])
    }
  }

  /// ローカルブランチ（新しい順）。
  func localBranches(completion: @escaping ([GitBranch]) -> Void) {
    runner.run(
      [
        "for-each-ref", "refs/heads", "--sort=-committerdate",
        "--format=\(BranchParser.localFormat)",
      ], cwd: root
    ) { output in
      completion(output.isSuccess ? BranchParser.parseLocal(output.stdoutText) : [])
    }
  }

  /// ローカルブランチを upstream の tip まで fast-forward する（fetch → 祖先判定 → ローカル ref の前進）。
  /// 成功なら nil、失敗なら落ちた段と理由。
  ///
  /// 祖先判定を挟むのは、「分岐している」を stderr の字面ではなく終了コードで知るため。どちらの fetch も FETCH_HEAD を
  /// 書かない（端末で FETCH_HEAD を使う手順を動かさない）。
  ///
  /// ローカル ref の書き込みを `update-ref` や `branch -f` でなく `fetch .` にするのは、**git 自身が書き込みの
  /// 瞬間に「非 fast-forward」と「どこかの worktree で checkout 中」を検査して拒む**から——祖先判定と
  /// 書き込みの間にローカルが動いても、また提示時に worktree が無かったブランチが裏のタブで checkout
  /// されていても、既存の作業ツリーを動かさない。remote も ref も `upstream` の事実から組む。完全 ref
  /// で名指しするのは同名タグとの取り違えを避けるため。
  func fastForwardBranch(
    name: String, upstream: GitUpstream, completion: @escaping (GitRefreshFailure?) -> Void
  ) {
    let local = "refs/heads/\(name)"
    runner.run(
      ["fetch", "--progress", "--no-write-fetch-head", upstream.remote, upstream.remoteRef],
      cwd: root
    ) { fetched in
      guard fetched.isSuccess else {
        completion(.fetch(GitRepo.failure(from: fetched)))
        return
      }
      let args = ["merge-base", "--is-ancestor", local, upstream.ref]
      self.runner.run(args, cwd: self.root) { ancestry in
        if ancestry.exited, ancestry.status == 1 {
          completion(.fastForward(nil))
          return
        }
        guard ancestry.isSuccess else {
          completion(.fastForward(GitRepo.failure(from: ancestry)))
          return
        }
        self.runner.run(
          ["fetch", "--no-write-fetch-head", ".", "\(upstream.ref):\(local)"], cwd: self.root
        ) { advanced in
          completion(advanced.isSuccess ? nil : .fastForward(GitRepo.failure(from: advanced)))
        }
      }
    }
  }

  /// リモート追跡ブランチ（新しい順・`origin/HEAD` ノイズは parser が除外）。
  func remoteBranches(completion: @escaping ([GitBranch]) -> Void) {
    runner.run(
      [
        "for-each-ref", "refs/remotes", "--sort=-committerdate",
        "--format=\(BranchParser.remoteFormat)",
      ], cwd: root
    ) { output in
      completion(output.isSuccess ? BranchParser.parseRemote(output.stdoutText) : [])
    }
  }

  /// origin から fetch し、削除された remote 追跡ブランチを prune する（`refs/remotes/origin/*` のみ更新。FETCH_HEAD は
  /// 書かない——端末で FETCH_HEAD を使う手順を動かさない）。認証の対話は `GitRunner` の環境が封じるので、ハングせず失敗に
  /// 落ちる。
  ///
  /// `--progress`: clone と同じ理由。非 tty の `git fetch` は転送中 1 バイトも書かないため、
  /// 明示しないと転送に時間のかかる健全な fetch が「無出力＝ハング」と読まれて打ち切られる。
  /// 戻り値は `Bool` なので進捗 stderr はそのまま捨てられる。
  func fetchPrune(completion: @escaping (Bool) -> Void) {
    let args = ["fetch", "--progress", "--prune", "--no-write-fetch-head", "origin"]
    runner.run(args, cwd: root) { output in
      completion(output.isSuccess)
    }
  }

  /// `remote` のブランチ `branch` を 1 本だけ fetch する。取得元の ref だけを指定し、書き先は remote の fetch の
  /// 設定（`remote.<名前>.fetch` の refspec）に任せる——remote 追跡 ref（`refs/remotes/<remote>/<branch>`）が
  /// 更新されるのは、設定がそのブランチを対応づけるときだけ。設定が対応づけない追跡 ref を利用者のリポジトリに
  /// 書かない（書いた ref は `fetch --prune` でも消えず、その ref を追跡する新しいブランチも `--track` で作れない）。
  /// fetch が成功したのに追跡 ref が無ければ、remote にブランチは在るので、追跡 ref が無い理由は設定だけ
  /// （`.untracked`）。タグは取らず、FETCH_HEAD も書かない（`fetchPrune` と同じく、端末で FETCH_HEAD を使う手順を
  /// 動かさない）。認証の対話は `GitRunner` の環境が封じる。`environment` は共通の環境に足す変数。
  func fetchRemoteBranch(
    remote: String, branch: String, environment: [String: String] = [:],
    handle: GitRunner.Handle = .init(), completion: @escaping (GitRemoteBranchFetch) -> Void
  ) {
    let args = [
      "fetch", "--progress", "--no-tags", "--no-write-fetch-head", remote, "refs/heads/\(branch)",
    ]
    runner.run(args, cwd: root, environment: environment, handle: handle) { output in
      guard output.isSuccess else { return completion(.failed(GitRepo.failure(from: output))) }
      let tracking = "refs/remotes/\(remote)/\(branch)"
      self.runner.run(["rev-parse", "--verify", "--quiet", tracking], cwd: self.root) { verified in
        // 追跡 ref の有無を確かめられなかった（終了コード 1 以外）なら `.tracked` と答え、続く worktree 作成の
        // 成否は git に任せる。
        let missing = verified.ending == .completed && verified.status == 1
        completion(missing ? .untracked : .tracked)
      }
    }
  }

  /// 既定ブランチ。解決不能なら `main` へフォールバック。
  func defaultBranch(completion: @escaping (String) -> Void) {
    runner.run(
      ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], cwd: root
    ) { output in
      let name = output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
      completion(output.isSuccess && !name.isEmpty ? name : "main")
    }
  }

  /// origin が GitHub の remote か（gh 不在でも判定できる cheap チェック。規則は台帳と同じ
  /// `GitHubRepoName.isGitHub(remoteURL:)`）。
  func originIsGitHub(completion: @escaping (Bool) -> Void) {
    runner.run(["remote", "get-url", "origin"], cwd: root) { output in
      completion(output.isSuccess && GitHubRepoName.isGitHub(remoteURL: output.stdoutText))
    }
  }

  /// remote 名 → fetch の URL（`insteadOf` 展開後）。`nil` = 読めなかった（1 本でも URL を読めなければ
  /// 全体を読めなかったとする——欠けた一覧を「その remote は無い」と読ませない）。
  ///
  /// 名前は `git remote`（引数なしは名前だけを 1 行ずつ出す）、URL は remote ごとの
  /// `git remote get-url`（fetch の最初の URL。`insteadOf` を展開する）で読む。`git remote -v` は人が
  /// 読む表示で、行末に装飾が付く（部分クローンではフィルタ名 `[blob:none]` が足される）ので、行の
  /// 形では読まない。remote は通常 1〜3 本で、プロセスが本数ぶん増えても数 ms で済む。
  func remotes(completion: @escaping ([String: String]?) -> Void) {
    remoteNames { names in
      guard let names else { return completion(nil) }
      var urls: [String: String] = [:]
      var unreadable = false
      let group = DispatchGroup()
      for name in names {
        group.enter()
        self.runner.run(["remote", "get-url", "--", name], cwd: self.root) { output in
          let url = output.stdoutText.trimmingCharacters(in: .newlines)
          if output.isSuccess, !url.isEmpty { urls[name] = url } else { unreadable = true }
          group.leave()
        }
      }
      group.notify(queue: .main) { completion(unreadable ? nil : urls) }
    }
  }

  func remoteNames(completion: @escaping ([String]?) -> Void) {
    runner.run(["remote"], cwd: root) { output in
      completion(
        output.isSuccess ? output.stdoutText.split(separator: "\n").map(String.init) : nil)
    }
  }

  /// 設定 `remote.pushDefault`（push 先を持たないブランチを git が push する remote）。未設定・読めなければ nil。
  func pushDefaultRemote(completion: @escaping (String?) -> Void) {
    runner.run(["config", "--get", "remote.pushDefault"], cwd: root) { output in
      let name = output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
      completion(output.isSuccess && !name.isEmpty ? name : nil)
    }
  }

  /// URL からリポジトリを clone する。clone 前はリポジトリが無いため（`root` を持てず）static で持つ。
  /// `git clone --progress -- <url> <dest>`（cwd は dest の親）。成功なら nil、失敗なら理由。
  /// URL は正規化せず素通し（git が https / ssh / scp-like を native 解釈。`GitRunner` の環境の封じで
  /// 資格情報の対話はハングせず stderr へ落ちる）。`--` は本ファイル他所と同じくオプション
  /// 終端の明示で、`-` 始まりの URL がフラグとして解釈される事故を塞ぐ。
  ///
  /// `--progress`: GUI から起動した git は stderr が tty でないため既定で進捗を出さない。進捗が
  /// 出ないと「無出力＝ハング」と読まれて正常な大規模 clone が打ち切られるので、明示的に出させる。
  static func clone(
    url: String, dest: String, runner: GitRunner = .shared,
    completion: @escaping (GitFailure?) -> Void
  ) {
    let parent = (dest as NSString).deletingLastPathComponent
    let args = ["clone", "--progress", "--", url, dest]
    runner.run(args, cwd: parent) { output in
      guard !output.isSuccess else {
        completion(nil)
        return
      }
      completion(failure(from: output))
    }
  }

  /// name が新しいブランチの名前としてそのまま使えるか（`git check-ref-format --branch`）。成功し、かつ
  /// 出力が入力と完全に一致するときだけ有効とする。規則を手元へ写さず git に問うのは、写すと git の版の
  /// 違いでずれるため。出力まで見るのは、リポジトリの中では `@{-N}` などの展開形が別のブランチ名へ
  /// 展開されて成功するから——終了コードだけで有効とすると、表示した名前と別名のブランチを作る。
  /// リポジトリの外でも答える（展開形は展開できずに失敗する）。
  static func checkBranchName(
    _ name: String, cwd: String, runner: GitRunner = .shared,
    completion: @escaping (Bool) -> Void
  ) {
    runner.run(["check-ref-format", "--branch", name], cwd: cwd) {
      completion($0.isSuccess && $0.stdoutText.trimmingCharacters(in: .newlines) == name)
    }
  }

  /// 順番（`GitWorktreeQueue`）が来てから worktree を追加する（現在の作業ツリーは一切変更しない・隔離された新規ディレクトリを
  /// 作る）。`mainWorktree` の中に作ったときは、続けて共有 exclude へ除外を入れる。除外の成否は作成に影響しない。
  /// `git worktree add [-b <newBranch> --track|--no-track] <path> <base>`。成功なら nil、失敗なら理由。
  /// 新規ブランチを切るときは追跡を**常に明示する**——省くとユーザーの `branch.autoSetupMerge` 次第で
  /// upstream が付いたり付かなかったりし、呼び手が期待する契約が環境で揺れる。
  ///
  /// 触るのは新規ディレクトリ・`$GIT_COMMON_DIR/worktrees/<名前>`・`-b` 指定時の `refs/heads/<新ブランチ>`・
  /// `--track` 指定時の `.git/config`（`branch.<新ブランチ>.remote/merge`）で、呼び出し元チェックアウトの作業ツリーにも
  /// 既存 ref にも触らない。config は `config.lock` で守られ、git はこれを再試行しない——同じリポジトリで config を書く
  /// 操作（upstream を付ける push）と重なると片方が理由つきで失敗し、`-b` 指定なら作成済みのブランチが残る。
  func addWorktree(
    path: String, base: String, newBranch: GitNewBranch?, mainWorktree: String,
    handle: GitRunner.Handle = .init(), completion: @escaping (GitFailure?) -> Void
  ) {
    createWorktree(
      at: path, mainWorktree: mainWorktree, handle: handle, completion: completion
    ) { done in
      self.runWorktreeAdd(path: path, base: base, newBranch: newBranch, handle: handle) {
        // post-checkout hook は worktree が出来上がった**後**に走る。hook が返らず打ち切った場合、
        // worktree 自体は完成している。失敗として返すと、実在する worktree を指したまま再実行が
        // `fatal: a branch named 'x' already exists` で詰む——直した数より多く壊す。実体があるなら成功。
        if case .hookTimedOut = $0 { done(nil) } else { done($0) }
      }
    }
  }

  /// 順番が来たら `create` で worktree を作り、作れたら、共有 exclude に除外を入れる。
  func createWorktree(
    at path: String, mainWorktree: String, handle: GitRunner.Handle,
    completion: @escaping (GitFailure?) -> Void,
    by create: @escaping (_ done: @escaping (GitFailure?) -> Void) -> Void
  ) {
    GitWorktreeQueue.enter(commonDir, handle: handle) { leave in
      // 除外の対象は作成の**前**に決める——作成後は親が実在してしまい、その親を容れ物として Orbe が
      // 作ったのか、ユーザーの既存ディレクトリなのかを判別できなくなる。
      let exclusion = GitWorktreeExclude.entry(
        worktreePath: path, worktreeRoot: mainWorktree,
        parentIsNew: !FileManager.default.fileExists(
          atPath: (path as NSString).deletingLastPathComponent))
      create { failure in
        guard failure == nil else {
          leave()
          return completion(failure)
        }
        // 書くのは作成できたときだけ（失敗した作成の除外を残さない）。この時点では対象が実在するので
        // `check-ignore` の「既にユーザーが塞いでいるか」判定も正しく効く。
        self.applyWorktreeExclude(exclusion, worktreeRoot: mainWorktree) {
          leave()
          completion(nil)
        }
      }
    }
  }

  func runWorktreeAdd(
    path: String, base: String, newBranch: GitNewBranch?, handle: GitRunner.Handle,
    completion: @escaping (GitFailure?) -> Void
  ) {
    var args = ["worktree", "add"]
    if let newBranch {
      args += ["-b", newBranch.name, newBranch.tracksBase ? "--track" : "--no-track"]
    }
    args += [path, base]
    let wasIntact = GitWorktreeCondition(ofWorktreeAt: path) == .intact
    runner.run(args, cwd: root, handle: handle) { output in
      guard !output.isSuccess else {
        completion(nil)
        return
      }
      // 実体の有無が「checkout 完走」を意味するのは **git が終了した後**だけ。git は `.git` を
      // checkout の前に書き、打ち切られると作りかけを自分で消す。猶予内に終了を観測できなかった場合の
      // `.git` は「まだ checkout 中」か「今まさに消している最中」でありうるので、読み替えてはいけない。
      if output.timedOut, output.exited, GitRepo.worktreeIsPresent(at: path) {
        return completion(.hookTimedOut("post-checkout"))
      }
      // 作れなかった worktree は git が自分で消すので、出来上がっているなら、失敗したのは最後に走る hook。
      if output.ending == .completed, !wasIntact,
        GitWorktreeCondition(ofWorktreeAt: path) == .intact
      {
        return completion(
          .hook(
            "post-checkout", status: output.status,
            output: GitRepo.hookOutput(ofWorktreeAdd: output.stderrText)))
      }
      completion(GitRepo.failure(from: output))
    }
  }

  private static func hookOutput(ofWorktreeAdd stderr: String) -> String {
    let own = ["Preparing worktree (", "Updating files:", "Filtering content:"]
    let lines = stderr.split(whereSeparator: \.isNewline)
      .filter { line in !own.contains(where: line.hasPrefix) }
    return lines.isEmpty ? "" : essentialFailureReason(lines.joined(separator: "\n"))
  }

  /// リンク worktree の実体（`<path>/.git` はリンク先を書いたファイル）。
  private static func worktreeIsPresent(at path: String) -> Bool {
    FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git"))
  }

  /// 失敗した実行を理由へ写す。打ち切りは git が何も言い残していないので、stderr でなく `.timedOut`。
  static func failure(from output: GitRunner.Output) -> GitFailure {
    output.timedOut ? .timedOut : .reason(failureReason(of: output))
  }

  /// 失敗した実行の実質的な理由。stderr に何も無ければ stdout から取る（`nothing to commit` は stdout に出る）。
  static func failureReason(of output: GitRunner.Output) -> String {
    let stderr = output.stderrText
    guard stderr.allSatisfy(\.isWhitespace) else { return essentialFailureReason(stderr) }
    return essentialFailureReason(output.stdoutText)
  }

  /// git の出力（stderr、それが空なら stdout）から実質的な失敗理由を取り出す。成功・失敗どちらでも出る進捗風の行
  /// （`Cloning into 'repo'...`・`--progress` の `Receiving objects: 42%`）を落とし、
  /// `fatal:`／`error:` 行（複数あれば全て・改行結合）を返す。無ければ最終非空行、それも無ければ全文。
  /// **`\r` でも行を割る**——`--progress` の進捗は `\r` 区切りで流れるので、`\n` だけで割ると進捗と
  /// `fatal:` が 1 行に融合して巨大な失敗理由になる。git stderr の癖はこの git ラッパー層に閉じる
  /// （`BranchParser` 等と同じく、git の出力を読む規則としてここに置く）。
  static func essentialFailureReason(_ text: String) -> String {
    let lines =
      text
      .split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" })
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    let reasons = lines.filter { $0.contains("fatal:") || $0.contains("error:") }
    if !reasons.isEmpty { return reasons.joined(separator: "\n") }
    return lines.last ?? text
  }
}
