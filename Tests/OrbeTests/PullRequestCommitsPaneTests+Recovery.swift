import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 共有 `CommitDetailStore`・タブ復帰の `showDiff` 直前同期・進行中 `.loading` の `bounds` 回復・`setRoot` の `lastReadyBounds` リセット。
extension PullRequestCommitsPaneTests {
  /// Changes のグラフと PR のコミットが同一 `CommitDetailStore` を共有し、Changes で読んだコミットを PR で再読込せず即利用でき、
  /// Changes 側での再読込結果が PR のツリーと復帰後の保持一覧へ反映される。
  func testChangesGraphAndPullRequestCommitsShareCommitDetailStore() throws {
    let shallow = try makeShallowCloneWithLocalCommit()
    gitHub.base = shallow.base
    gitHub.head = shallow.localOid
    gitHub.files = ["second.txt", "local.txt"]
    gitHub.commits = [
      .init(oid: shallow.localOid, headline: "local commit"),
      .init(oid: shallow.boundaryOid, headline: "boundary commit"),
    ]

    let hosted = host(root: shallow.path)
    let pane = hosted.pane
    XCTAssertTrue(pane.scm.commitTree.details === pane.pullRequest.commitTree.details)
    XCTAssertTrue(pane.pullRequest.commitTree.details === pane.commitDetails)

    // Changes グラフで localOid を先に読み込む。
    pane.switchScreen(.changes)
    pane.selectScmTab(.graph)
    pumpMain(
      until: {
        pane.commitDetails.detail(oid: shallow.localOid)?.files.map(\.path) == ["local.txt"]
      },
      "前提: Changes グラフで localOid が読み込まれる")
    let versionAfterChanges = pane.commitDetails.version

    // PR コミットタブへ移ると、同じ localOid を再読込（version 増加）せずに即利用する。
    pane.switchScreen(.pullRequest)
    pane.selectPullRequestTab(.commits)
    pumpMain(
      until: {
        hosted.panel.tab == .commits && pane.diffList?.files.map(\.path) == ["local.txt"]
          && hosted.panel.commitTree.layout.index[.file(oid: shallow.localOid, path: "local.txt")]
            != nil
      }, "PR コミットタブが共有キャッシュから即表示する")
    XCTAssertEqual(pane.commitDetails.version, versionAfterChanges, "共有キャッシュ再利用で再読込しない")

    // PR 側で浅い境界コミット boundaryOid を失敗させた後、unshallow して Changes 側から再読込する。
    let boundaryRow = try XCTUnwrap(
      hosted.panel.commitTree.layout.index[.commit(oid: shallow.boundaryOid)])
    hosted.panel.commitTree.click(boundaryRow, in: hosted.panel.commitTree.layout)
    pumpMain(
      until: { pane.commitDetails.entries[shallow.boundaryOid] == .failed(.shallowParentMissing) },
      "前提: PR 側で boundaryOid が失敗確定")
    let heldPrCommitList = try XCTUnwrap(pane.diffList)
    XCTAssertEqual(heldPrCommitList.files, [])

    XCTAssertTrue(
      GitRunner.shared.runSync(["fetch", "-q", "--unshallow"], cwd: shallow.path).isSuccess)
    pane.switchScreen(.changes)
    pane.scm.commitTree.expand(shallow.boundaryOid)
    pane.scm.refresh()
    pumpMain(
      until: {
        pane.commitDetails.detail(oid: shallow.boundaryOid)?.files.map(\.path) == ["second.txt"]
          && hosted.panel.commitTree.layout.index[
            .file(oid: shallow.boundaryOid, path: "second.txt")] != nil
      }, "Changes 側の再読込結果が共有キャッシュ経由で PR のツリーへ反映される")

    pane.switchScreen(.pullRequest)
    XCTAssertTrue(pane.diffList === heldPrCommitList)
    XCTAssertEqual(
      pane.diffList?.files.map(\.path), ["second.txt"], "PR へ戻った直前の同期で保持一覧のファイル列が更新される")
  }

  /// 裏タブ滞在中に更新された PR 概要一覧（ファイル追加・確認済み）と PR コミット一覧（失敗回復）は、
  /// 隠れている間は同期を遅延し、タブ復帰時の `showDiff` 直前同期で最新化される。
  func testTabReturnSyncsBackgroundUpdatedOverviewAndCommitListsBeforePresent() throws {
    let shallow = try makeShallowCloneWithLocalCommit()
    gitHub.base = shallow.base
    gitHub.head = shallow.localOid
    gitHub.files = ["second.txt"]
    gitHub.commits = [.init(oid: shallow.boundaryOid, headline: "boundary commit")]

    let hosted = host(root: shallow.path)
    let pane = hosted.pane
    let state = try XCTUnwrap(hosted.panel.state)
    pumpMain(until: { pane.diffList?.files.map(\.path) == ["second.txt"] }, "前提: PR 概要一覧が出る")
    let overviewList = try XCTUnwrap(pane.diffList)

    // コミットタブへ移り、失敗状態の保持コミット一覧を作っておく。
    pane.selectPullRequestTab(.commits)
    pumpMain(
      until: {
        hosted.panel.tab == .commits
          && pane.commitDetails.entries[shallow.boundaryOid] == .failed(.shallowParentMissing)
      }, "前提: コミットタブで boundaryOid が失敗確定")
    let commitList = try XCTUnwrap(pane.diffList)
    XCTAssertEqual(commitList.files, [])

    // コミットタブ滞在中に PR のファイル追加と確認済み変更を起こす。
    gitHub.files = ["second.txt", "local.txt"]
    state.reload()
    pumpMain(until: { state.content?.files.count == 2 }, "裏で PR ファイルが 2 件へ増える")
    state.setViewed(true, paths: ["second.txt"])
    XCTAssertEqual(overviewList.files.map(\.path), ["second.txt"], "裏の PR 概要一覧は復帰まで同期しない")

    // 変更ファイルタブへ戻ると、showDiff 直前同期でファイル列と確認済み折りたたみが最新化される。
    pane.selectPullRequestTab(.files)
    XCTAssertTrue(pane.diffList === overviewList)
    XCTAssertEqual(overviewList.files.map(\.path), ["local.txt", "second.txt"])
    let secondKey = try XCTUnwrap(overviewList.files.first { $0.path == "second.txt" })
    XCTAssertTrue(overviewList.isCollapsed(secondKey), "確認済みファイルが畳まれる")

    // 変更ファイルタブ滞在中に unshallow + refresh で裏の失敗コミットを回復させる。
    XCTAssertTrue(
      GitRunner.shared.runSync(["fetch", "-q", "--unshallow"], cwd: shallow.path).isSuccess)
    hosted.panel.refresh()
    pumpMain(
      until: {
        pane.commitDetails.detail(oid: shallow.boundaryOid)?.files.map(\.path) == ["second.txt"]
      }, "裏の失敗コミット詳細が回復する")
    XCTAssertEqual(commitList.files, [], "裏のコミット一覧は復帰まで同期しない")

    pane.selectPullRequestTab(.commits)
    XCTAssertTrue(pane.diffList === commitList)
    XCTAssertEqual(commitList.files.map(\.path), ["second.txt"], "タブ復帰直前の同期でファイル列が揃う")
  }

  /// `bounds` が新たな `(state, ends)` で `.ready` へ遷移したとき、進行中（`.loading`）の PR コミットも新世代で自動再起動し、
  /// 遅れて到着する旧世代の失敗応答は破棄されて `.loaded` を壊さない。
  func testBoundsReadyRestartsInFlightLoadingCommit() throws {
    let gate = try makeGatedPartialPullRequestClone()
    addTeardownBlock { gate.release() }
    gitHub.base = gate.base
    gitHub.head = gate.base
    gitHub.files = ["feat.txt"]
    gitHub.commits = [.init(oid: gate.commitOid, headline: "gated commit")]

    let hosted = host(root: gate.root)
    let pane = hosted.pane
    let state = try XCTUnwrap(hosted.panel.state)
    pumpMain(until: { state.diffEnds != nil }, "前提: 初期 bounds が (base, base) で ready")

    // コミットタブを開いて第 1 世代を .loading のまま upload-pack ゲートで止める。
    pane.selectPullRequestTab(.commits)
    pumpMain(
      until: {
        pane.commitDetails.entries[gate.commitOid] == .loading
          && FileManager.default.fileExists(atPath: gate.started)
      }, "前提: 第 1 世代が .loading で待機に入る")
    let firstPid = try XCTUnwrap(
      pid_t(
        String(contentsOfFile: gate.started, encoding: .utf8)
          .trimmingCharacters(in: .whitespacesAndNewlines)))

    // 本物の upload-pack を有効化し、head 更新による新 (state, ends) の .ready 遷移で新世代を再起動させる。
    FileManager.default.createFile(atPath: gate.useReal, contents: Data())
    gitHub.head = gate.commitOid
    state.reload()
    pumpMain(
      until: {
        pane.commitDetails.detail(oid: gate.commitOid)?.files.map(\.path) == ["feat.txt"]
          && pane.diffList?.files.map(\.path) == ["feat.txt"]
      }, "新 bounds .ready 遷移で進行中 .loading が再起動して成功する")

    // 止めていた第 1 世代を失敗終了させても、旧世代の応答は破棄され .loaded キャッシュが壊れない。
    gate.release()
    pumpMain(until: { kill(firstPid, 0) != 0 }, "第 1 世代プロセスが終了する")
    nextTurn()
    XCTAssertEqual(pane.commitDetails.detail(oid: gate.commitOid)?.files.map(\.path), ["feat.txt"])
  }

  /// `setRoot` で `lastReadyBounds` がリセットされ、別ルートを経由して同一 PR・同一両端へ戻った新 `commitDetails` でも
  /// 未完了コミットの自動再読込が 1 回だけ再発火する（2 回目の同一両端通知では重複発火しない）。
  func testSetRootResetsLastReadyBoundsSoSamePullRequestReloadsIncomplete() throws {
    let repoA = try TempGitRepo()
    let baseA = repoA.head()
    XCTAssertTrue(repoA.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let c1 = try commitFile(repoA, path: "a.txt", content: "1\n", message: "c1")
    let missingOid = String(repeating: "e", count: 40)
    let repoB = try TempGitRepo()
    let rootA = GitWorktreeRoot.root(of: repoA.root)
    let rootB = GitWorktreeRoot.root(of: repoB.root)
    let silentSource = PullRequestSource(
      branchPullRequests: { _, _, _ in }, branchExists: { _, _ in }, content: { _, _ in },
      setViewed: { _, _, _, _ in }, review: { _, _ in }, writeReview: { _, _, _, _, _ in },
      reply: { _, _, _, _, _ in }, results: { _, _ in })
    _ = BranchPullRequest.shared(for: rootB, source: silentSource)

    gitHub.base = baseA
    gitHub.head = c1
    gitHub.files = ["a.txt"]
    gitHub.commits = [
      .init(oid: c1, headline: "c1"),
      .init(oid: missingOid, headline: "missing"),
    ]

    let hosted = host(root: rootA)
    let pane = hosted.pane
    let state = try XCTUnwrap(hosted.panel.state)
    pumpMain(until: { state.diffEnds != nil }, "前提: rootA で bounds ready が記録される")
    // rootA 復帰時の beginWatching による同期 startReading() を抑止し、明示通知で再発火を観察する。
    state.beginWatching()
    addTeardownBlock { MainActor.assumeIsolated { state.endWatching() } }

    pane.setRoot(rootB)
    pane.setRoot(rootA)
    XCTAssertTrue(hosted.panel.state === state, "前提: 同一 PullRequestState へ戻る")

    pane.selectPullRequestTab(.commits)
    hosted.panel.commitTree.expand(missingOid)
    pumpMain(
      until: { pane.commitDetails.entries[missingOid] == .failed(.commitMissing) },
      "前提: 新しい commitDetails で missingOid が失敗確定")

    let versionBeforeFirst = pane.commitDetails.version
    state.setViewed(true, paths: ["a.txt"])
    XCTAssertGreaterThan(
      pane.commitDetails.version, versionBeforeFirst,
      "setRoot で lastReadyBounds がリセットされているため同一 (state, ends) でも 1 回再発火する")

    pumpMain(
      until: { pane.commitDetails.entries[missingOid] == .failed(.commitMissing) },
      "再読込が再び失敗で確定する")
    let versionBeforeSecond = pane.commitDetails.version
    state.setViewed(false, paths: ["a.txt"])
    nextTurn()
    XCTAssertEqual(
      pane.commitDetails.version, versionBeforeSecond, "記録済みとなった同一 (state, ends) では重複再発火しない")
  }

  // MARK: - 補助

  private struct ShallowRepo {
    let path: String
    let base: String
    let boundaryOid: String
    let localOid: String
  }

  private func makeShallowCloneWithLocalCommit() throws -> ShallowRepo {
    let origin = try TempGitRepo()
    let bare = origin.addOrigin()
    _ = try commitFile(origin, path: "second.txt", content: "s1\ns2\n", message: "second")
    XCTAssertTrue(origin.git(["push", "-q", "origin", "main"]).isSuccess)
    let boundaryOid = origin.head()

    let shallowDir = TestScratch.caseDir.appendingPathComponent(
      "pr-shallow-\(UUID().uuidString)")
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["clone", "-q", "--depth=1", "file://" + bare, shallowDir.path], cwd: origin.dir.path
      ).isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(["switch", "-q", "-c", "feat"], cwd: shallowDir.path).isSuccess)
    try Data("local\n".utf8).write(to: shallowDir.appendingPathComponent("local.txt"))
    XCTAssertTrue(
      GitRunner.shared.runSync(["add", "local.txt"], cwd: shallowDir.path).isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(["commit", "-qm", "local commit"], cwd: shallowDir.path).isSuccess)
    let localOid = GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: shallowDir.path)
      .stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    return ShallowRepo(
      path: shallowDir.path, base: boundaryOid, boundaryOid: boundaryOid, localOid: localOid)
  }

  private struct GatedPartialRepo {
    let root: String
    let base: String
    let commitOid: String
    let useReal: String
    let started: String
    let sentinel: String

    func release() {
      FileManager.default.createFile(atPath: sentinel, contents: Data())
    }
  }

  private func makeGatedPartialPullRequestClone() throws -> GatedPartialRepo {
    let workDir = TestScratch.caseDir.appendingPathComponent("pr-gated-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    let bareDir = workDir.appendingPathComponent("bare.git")
    let seedDir = workDir.appendingPathComponent("seed")
    let cloneDir = workDir.appendingPathComponent("clone")

    XCTAssertTrue(
      GitRunner.shared.runSync(["init", "-q", "--bare", bareDir.path], cwd: workDir.path).isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["config", "uploadpack.allowFilter", "true"], cwd: bareDir.path
      ).isSuccess)
    try TempGitRepo.place(at: seedDir)
    let base = GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: seedDir.path)
      .stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(
      GitRunner.shared.runSync(["switch", "-q", "-c", "feat"], cwd: seedDir.path).isSuccess)
    try Data("feat\n".utf8).write(to: seedDir.appendingPathComponent("feat.txt"))
    XCTAssertTrue(GitRunner.shared.runSync(["add", "feat.txt"], cwd: seedDir.path).isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(["commit", "-qm", "gated commit"], cwd: seedDir.path).isSuccess)
    let commitOid = GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: seedDir.path)
      .stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(
      GitRunner.shared.runSync(["remote", "add", "origin", bareDir.path], cwd: seedDir.path)
        .isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(["push", "-q", "origin", "feat"], cwd: seedDir.path).isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        [
          "clone", "-q", "--no-checkout", "--branch", "feat", "--filter=blob:none",
          "file://" + bareDir.path, cloneDir.path,
        ], cwd: workDir.path
      ).isSuccess)

    let gate = try writeUploadPackGate(
      in: workDir, cloneRoot: GitWorktreeRoot.normalizedPath(cloneDir.path),
      base: base, commitOid: commitOid)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["config", "remote.origin.uploadpack", gate.wrapper], cwd: cloneDir.path
      ).isSuccess)
    return gate.repo
  }

  private func writeUploadPackGate(
    in workDir: URL, cloneRoot: String, base: String, commitOid: String
  ) throws -> (repo: GatedPartialRepo, wrapper: String) {
    let useReal = workDir.appendingPathComponent("use-real").path
    let started = workDir.appendingPathComponent("started").path
    let sentinel = workDir.appendingPathComponent("sentinel").path
    let wrapper = workDir.appendingPathComponent("uploadpack.sh").path
    let script = """
      #!/bin/sh
      [ -n "$ORBE_UPLOADPACK_PRIME" ] && exit 0
      if [ -f "\(useReal)" ]; then
        exec /usr/bin/git upload-pack "$@"
      fi
      grandparent=$(ps -o ppid= -p "$PPID" | tr -d ' ')
      printf '%s\\n' "$grandparent" > "\(started).tmp" && mv "\(started).tmp" "\(started)"
      end=$(( $(date +%s) + 60 ))
      while [ ! -f "\(sentinel)" ] && [ -d "\(workDir.path)" ] && [ "$(date +%s)" -lt "$end" ]; do
        sleep 0.05
      done
      exit 1
      """
    try script.write(toFile: wrapper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper)
    let prime = Process()
    prime.executableURL = URL(fileURLWithPath: wrapper)
    prime.environment = ["ORBE_UPLOADPACK_PRIME": "1"]
    try prime.run()
    prime.waitUntilExit()
    XCTAssertEqual(prime.terminationStatus, 0)
    return (
      GatedPartialRepo(
        root: cloneRoot, base: base, commitOid: commitOid, useReal: useReal, started: started,
        sentinel: sentinel),
      wrapper
    )
  }
}
