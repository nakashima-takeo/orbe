import Foundation

/// Changes の画面を出している間の読み——グラフ・未 push のコミット・HEAD の push 済み・remote・ステージ済みの行数。
extension ScmPanel {
  // MARK: - グラフと HEAD

  /// グラフと未 push のコミットと HEAD の push 済みを読み直す（パネルを出している間だけ）。`remoteRefsMayHaveMoved` なら、HEAD の push 済みは読み
  /// 終わるまで分からないとし、remote も読み直す（パネルを出した・再読込・remote 追跡 ref の変化・自分のネット操作の終わり）。
  /// git 管理下と分かっていなければ（判定の前・管理外）、HEAD の push 済みを分からないにして返る（判定の後に管理下と分かれば、読みは
  /// 判定が済んだ知らせで始まる）。
  func readGraphAndHead(remoteRefsMayHaveMoved: Bool) {
    guard isShown else { return }
    guard liveFiles?.repo != nil else {
      headPush = nil
      return
    }
    readGraph()
    readUnpushed()
    readHead(remoteRefsMayHaveMoved: remoteRefsMayHaveMoved)
    if remoteRefsMayHaveMoved { readRemotes() }
  }

  /// グラフをいつも先頭から今の件数で読む（続きを継ぎ足さない——読みの間に HEAD が動くと重複・欠落する）。読めなければ
  /// 前の結果を保つ。1 回読み終えるたびに、読み直しを続けるかを `isReadingGraph` に写してから知らせる（知らせを受けた側は、
  /// 読み終えたグラフに行が無いことをそこで確かめる）。
  private func readGraph() {
    guard isShown, let repo = liveFiles?.repo else {
      isReadingGraph = false
      return
    }
    if graphJob.isRunning {
      graphJob.again = true
      return
    }
    graphJob.isRunning = true
    isReadingGraph = true
    repo.commitGraph(limit: graphLimit) { [weak self] graph in
      guard let self else { return }
      graphJob.isRunning = false
      let again = graphJob.again
      graphJob.again = false
      isReadingGraph = again
      if let graph, graph != self.graph {
        self.graph = graph
        updateGraphRows()
      }
      onGraphDidRead()
      if again { readGraph() }
    }
  }

  /// 未 push のコミット（HEAD から届き、どの remote 追跡 ref からも届かないコミット）を新しい側から `unpushedLimit` 件読む。
  /// グラフの窓は upstream が先に進んでいると上位を upstream が占めるので、グラフの結果から拾わない。読みは 1 本ずつで、
  /// 走っている間の要求は「終わったらもう 1 回」に畳む。読めなければ前の結果を保つ。
  private func readUnpushed() {
    guard isShown, let repo = liveFiles?.repo else { return }
    if unpushedJob.isRunning {
      unpushedJob.again = true
      return
    }
    unpushedJob.isRunning = true
    repo.unpushedCommits(limit: unpushedLimit) { [weak self] read in
      guard let self else { return }
      unpushedJob.isRunning = false
      if let read, read != unpushed { unpushed = read }
      if unpushedJob.again {
        unpushedJob.again = false
        readUnpushed()
      }
    }
  }

  /// HEAD のコミットと push 済みか（どれかの remote 追跡ブランチから届くか）を組で読む（グラフの口を通らない）。グラフの
  /// 50 件に HEAD が入る保証は無い（upstream が先に進んでいると上位を upstream が占める）ので、グラフの結果から拾わない。
  /// 読んだ HEAD のコミットが前と違えば知らせる（窓の外での取り消し・amend はグラフを変えないことがある）。
  ///
  /// 分からないとした後は、その後に始めた読みが終わるまで分からないまま（走っている読みはきっかけより前を読んでいるかも
  /// しれないので、終わったらもう 1 回読む）。
  private func readHead(remoteRefsMayHaveMoved: Bool) {
    guard isShown, let repo = liveFiles?.repo else { return }
    if remoteRefsMayHaveMoved { headPushIsStale = true }
    if headJob.isRunning {
      headJob.again = true
      return
    }
    headJob.isRunning = true
    repo.headPush { [weak self] read in
      guard let self else { return }
      headJob.isRunning = false
      let moved = read?.commit != headPush?.commit
      headPush = read
      if headJob.again {
        headJob.again = false
        readHead(remoteRefsMayHaveMoved: false)
      } else {
        headPushIsStale = false
      }
      if moved { onHeadDidMove() }
    }
  }

  /// remote の名前と URL を読む（1 本ずつ）。読めなければ前の値を保つ。
  private func readRemotes() {
    guard isShown, let repo = liveFiles?.repo else { return }
    if remotesJob.isRunning {
      remotesJob.again = true
      return
    }
    remotesJob.isRunning = true
    repo.remotes { [weak self] read in
      guard let self else { return }
      remotesJob.isRunning = false
      if let read { remotes = read }
      if remotesJob.again {
        remotesJob.again = false
        readRemotes()
      }
    }
  }

  /// GitHub の remote（`origin` が先、ほかは名前順）。
  var gitHubRemotes: [(name: String, repo: GitHubRepoName)] {
    remotes.compactMap { name, url in
      GitHubRepoName(remoteURL: url).map { (name: name, repo: $0) }
    }
    .sorted { a, b in
      (a.name == "origin") != (b.name == "origin") ? a.name == "origin" : a.name < b.name
    }
  }

  /// push 済みのコミット `oid` のページがある GitHub のリポジトリ（無い・読めなければ nil）。remote が 2 つ以上なら、この
  /// コミットに届く追跡ブランチを持つ最初の GitHub の remote。
  func gitHubRepository(of oid: String, completion: @escaping (GitHubRepoName?) -> Void) {
    let candidates = gitHubRemotes
    guard remotes.count > 1 else { return completion(candidates.first?.repo) }
    guard let repo = liveFiles?.repo else { return completion(nil) }
    repo.remoteTrackingRefs(containing: oid) { refs in
      let remote = candidates.first { candidate in
        refs?.contains { $0.hasPrefix("refs/remotes/\(candidate.name)/") } == true
      }
      completion(remote?.repo)
    }
  }

  /// グラフの列（`commitTree`）のコミット一覧を今のグラフから差し替える。
  private func updateGraphRows() {
    let summaries = (graph?.commits ?? []).map(CommitSummary.init)
    commitTree.setCommits(summaries, hasMore: graph?.hasMore ?? false)
  }

  /// 「さらに表示」: 件数を増やして頭から読み直す。
  func showMoreCommits() {
    graphLimit += Self.graphPage
    readGraph()
  }

  /// 再読込: status・グラフ・未 push のコミット・HEAD の push 済み・remote と、追跡中の未完了コミット詳細を読み直す。
  func refresh() {
    liveFiles?.requestStatusRefresh()
    readGraphAndHead(remoteRefsMayHaveMoved: true)
    commitTree.reloadIncomplete()
  }

  // MARK: - ステージ済みの行数

  /// 行の組を差し替えた。ステージ済みが空なら行数を捨て、持っている行数の鍵と違えば読む。
  func stagedDidChange() {
    guard let key = changes.stagedKey else {
      stagedLines = nil
      return
    }
    if key != stagedLines?.key { readStagedLines() }
  }

  /// ステージ済みの行数を読む（1 本ずつ。読みの最中に来た要求は、読み終わったときの鍵の比較で拾う）。読み終わったら、
  /// 読み始めた時点の鍵と組で持ち、その間に行の組の鍵が変わっていれば読み直す。読めなければ前の行数を残す——読みの間も
  /// 前の数を出すのと同じく、ステージのたびにボタンの幅が跳ねないように。
  private func readStagedLines() {
    guard isShown, !isReadingStagedLines, let repo = liveFiles?.repo,
      let key = changes.stagedKey
    else { return }
    isReadingStagedLines = true
    repo.stagedLineCounts { [weak self] counts in
      guard let self else { return }
      isReadingStagedLines = false
      if let counts { stagedLines = (key, counts) }
      if changes.stagedKey != key { stagedDidChange() }
    }
  }
}
