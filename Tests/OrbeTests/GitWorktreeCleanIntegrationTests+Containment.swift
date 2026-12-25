import XCTest

@testable import Orbe

extension GitWorktreeCleanIntegrationTests {

  func testSquashMergedBranchIsDetectedAsMerged() throws {
    try makeSquashMergedBranch()

    XCTAssertFalse(
      git(["branch", "--merged", "main"]).stdoutText.contains("feat/squash"),
      "前提: 到達性では取り込み済みに見えない")
    XCTAssertEqual(
      git(["rev-list", "--count", "main..feat/squash"]).stdoutText
        .trimmingCharacters(in: .whitespacesAndNewlines), "2",
      "前提: main から見て 2 コミット未取り込みに見える")
    XCTAssertEqual(
      git(["cherry", "main", "feat/squash"]).stdoutText.split(separator: "\n")
        .filter { $0.hasPrefix("+") }.count, 2,
      "前提: 素の cherry は畳んだ patch-id を照合できず 2 本とも未取り込みと誤判定する")

    XCTAssertEqual(
      try containment("feat/squash"), .patchEquivalent(target: "main"),
      "2 段構えなら取り込み済みと判定できる")
  }

  func testAncestorBranchIsMerged() throws {
    let initial = git(["rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    try makeSquashMergedBranch()
    XCTAssertTrue(git(["branch", "feat/ancestor", initial]).isSuccess)

    XCTAssertEqual(try containment("feat/ancestor"), .patchEquivalent(target: "main"))
  }

  func testGitFlowMergeIntoDevelopIsReachableWithoutClaimingMerged() throws {
    XCTAssertTrue(git(["branch", "develop"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "-b", "feat/flow", "develop"]).isSuccess)
    try write("f.txt", "1")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "f1"]).isSuccess)
    try write("f.txt", "12")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "f2"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "develop"]).isSuccess)
    XCTAssertTrue(git(["merge", "-q", "--no-ff", "-m", "merge feat/flow", "feat/flow"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "main"]).isSuccess)
    try addOrigin(pushing: ["main", "develop"])

    XCTAssertEqual(
      git(["cherry", "main", "feat/flow"]).stdoutText.split(separator: "\n")
        .filter { $0.hasPrefix("+") }.count, 2,
      "前提: 既定ブランチとの cherry では 2 コミット未取り込みに見える（従来の誤表示の形）")

    XCTAssertEqual(
      try containment("feat/flow"), .reachable(mergedInto: nil),
      "統合先がどこであれ、全コミットが remote-tracking ref から到達可能なら安全")
  }

  func testUnmergedCountIsTheMinOfUnreachableAndPatchDistance() throws {
    XCTAssertTrue(git(["checkout", "-q", "-b", "develop"]).isSuccess)
    for i in 1...3 {
      try write("d.txt", String(repeating: "d", count: i))
      XCTAssertTrue(git(["add", "-A"]).isSuccess)
      XCTAssertTrue(git(["commit", "-qm", "d\(i)"]).isSuccess)
    }
    try addOrigin(pushing: ["main", "develop"])
    XCTAssertTrue(git(["checkout", "-q", "-b", "feat/min", "develop"]).isSuccess)
    for i in 1...2 {
      try write("u.txt", String(repeating: "u", count: i))
      XCTAssertTrue(git(["add", "-A"]).isSuccess)
      XCTAssertTrue(git(["commit", "-qm", "u\(i)"]).isSuccess)
    }
    XCTAssertTrue(git(["checkout", "-q", "main"]).isSuccess)

    XCTAssertEqual(
      git(["cherry", "main", "feat/min"]).stdoutText.split(separator: "\n")
        .filter { $0.hasPrefix("+") }.count, 5,
      "前提: 既定ブランチとの cherry は develop の先行 3 件まで数えて 5 と出る")

    XCTAssertEqual(
      try containment("feat/min"), .unmerged(count: 2), "remote に無い 2 コミットだけを名乗る")
  }

  func testReachabilityTrustsOriginOnlyAndIgnoresOtherRemotes() throws {
    XCTAssertTrue(git(["checkout", "-q", "-b", "feat/fork"]).isSuccess)
    for i in 1...2 {
      try write("k.txt", String(repeating: "k", count: i))
      XCTAssertTrue(git(["add", "-A"]).isSuccess)
      XCTAssertTrue(git(["commit", "-qm", "k\(i)"]).isSuccess)
    }
    XCTAssertTrue(git(["checkout", "-q", "main"]).isSuccess)
    try addOrigin(pushing: ["main"])
    try addRemote(named: "fork", pushing: ["feat/fork"])

    XCTAssertEqual(
      git(["rev-list", "--count", "feat/fork", "--not", "--remotes", "--"]).stdoutText
        .trimmingCharacters(in: .whitespacesAndNewlines), "0",
      "前提: 全 remote を信じると到達可能に見える（stale ref を安全の根拠にしてしまう形）")

    XCTAssertEqual(
      try containment("feat/fork"), .unmerged(count: 2),
      "origin に無いコミットは、他 remote に在っても安全と読まない")
  }

  func testBranchShadowedByASameNameTagIsJudgedByItsOwnRef() throws {
    let initial = git(["rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    try write("m.txt", "1")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "m1"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "-b", "feat/stray", "main"]).isSuccess)
    try write("s.txt", "s")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "s1"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "main"]).isSuccess)
    XCTAssertTrue(git(["tag", "v1.0", "feat/stray"]).isSuccess)
    try addOrigin(pushing: ["main"])
    let wt = dir.appendingPathComponent("wt-v1").path
    XCTAssertTrue(git(["worktree", "add", "-q", "-b", "v1.0", wt, initial]).isSuccess)

    XCTAssertEqual(
      git(["rev-parse", "--verify", "v1.0"]).stdoutText.trimmingCharacters(
        in: .whitespacesAndNewlines),
      git(["rev-parse", "--verify", "feat/stray"]).stdoutText.trimmingCharacters(
        in: .whitespacesAndNewlines),
      "前提: 短縮名 v1.0 はブランチではなくタグ（未マージコミット）に解決される")
    XCTAssertEqual(
      try containment("v1.0"), .unmerged(count: 1),
      "前提: 短縮名で判定すると、タグの指す未マージコミットの顔になる（曖昧さの実証）")

    XCTAssertEqual(
      try containment("refs/heads/v1.0"), .reachable(mergedInto: "main"),
      "完全 ref ならブランチ自身が判定される")
    XCTAssertEqual(
      try proberContainment(ofWorktreeNamed: "wt-v1"), .reachable(mergedInto: "main"),
      "プローブ経由（本番経路）でも同名タグに奪われない")
  }

  func testReachableLabelNamesTheFirstTargetContainingTheTip() throws {
    XCTAssertTrue(git(["branch", "develop"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "-b", "feat/r", "develop"]).isSuccess)
    try write("r.txt", "1")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "r1"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "develop"]).isSuccess)
    XCTAssertTrue(git(["merge", "-q", "--no-ff", "-m", "merge feat/r", "feat/r"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "main"]).isSuccess)
    try addOrigin(pushing: ["main", "develop"])

    XCTAssertEqual(
      try containment("feat/r", targets: ["main", "origin/develop"]),
      .reachable(mergedInto: "origin/develop"), "tip を含む最初の比較先を名乗る")
  }

  func testNonexistentTargetIsSkippedAndTotalFailureYieldsNil() throws {
    XCTAssertTrue(git(["checkout", "-q", "-b", "feat/x", "main"]).isSuccess)
    try write("x.txt", "1")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "x1"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "main"]).isSuccess)
    try addOrigin(pushing: ["main"])

    XCTAssertEqual(
      try containment("feat/x", targets: ["main", "origin/nope"]), .unmerged(count: 1),
      "実在しない target を混ぜても既定側で判定が継続する")
    XCTAssertNil(
      try containment("feat/x", targets: ["origin/nope"]),
      "全 cherry 失敗なら count を正直に言えないので nil")
  }

  func testMergedPRBaseFlowsFromGhHintToProbeToRow() throws {
    try makeGitFlowSquashMergedBranch()
    let wt = dir.appendingPathComponent("wt-gf").path
    XCTAssertTrue(git(["worktree", "add", "-q", wt, "feat/gf"]).isSuccess)
    let pr = GitHubBranchPR(
      number: 7, headRefName: "feat/gf", state: "MERGED", baseRefName: "develop",
      headRepository: GitHubRepoName(nameWithOwner: "o/r"))

    var worktrees: [GitWorktree] = []
    let listed = expectation(description: "worktrees")
    repo.worktrees {
      worktrees = $0
      listed.fulfill()
    }
    wait(for: [listed], timeout: 20)
    let path = try XCTUnwrap(worktrees.first { $0.branch == "feat/gf" }?.path)

    let extra = WorktreeCleanClassifier.extraContainmentTargets(
      worktrees: worktrees, branchPullRequests: ["feat/gf": [pr]],
      remoteBranchNames: ["origin/main", "origin/develop"], defaultBranch: "origin/main")
    XCTAssertEqual(extra[path], ["origin/develop"], "gh ヒントが比較先 1 本になる")

    var probes: [String: WorktreeCleanPostPruneProbe] = [:]
    let probed = expectation(description: "probe")
    WorktreeCleanProber(repo: repo, defaultBranch: "main", extraContainmentTargets: extra)
      .probe(worktrees: worktrees, occupancies: []) {
        probes = $0
        probed.fulfill()
      }
    var status: GitWorktreeStatusCounts?
    let statusLanded = expectation(description: "status")
    repo.worktreeStatusCounts(at: path) {
      status = $0
      statusLanded.fulfill()
    }
    wait(for: [probed, statusLanded], timeout: 20)
    let probe = try XCTUnwrap(probes[path])
    XCTAssertEqual(probe.containment, .patchEquivalent(target: "origin/develop"))

    let rows = WorktreeCleanClassifier.rows(
      WorktreeCleanClassifier.Input(
        worktrees: worktrees, branchPRStates: ["feat/gf": .loaded([pr])],
        probes: [path: WorktreeCleanProbe(status: status, probe)]))
    let row = try XCTUnwrap(rows.first { $0.branch == "feat/gf" })
    XCTAssertEqual(row.group, .safe, "squash × 非既定ブランチ統合の行が安全群に入る")
    XCTAssertTrue(row.chips.contains(.mergedPR(7, base: "develop")), "merged PR チップが可視の根拠")
    XCTAssertFalse(
      row.vocabulary.contains(.mergedInto("develop")), "PR の base と同じマージ先の証明ピルは出ない")
  }

  private func makeGitFlowSquashMergedBranch() throws {
    XCTAssertTrue(git(["branch", "develop"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "-b", "feat/gf", "develop"]).isSuccess)
    try write("g.txt", "1")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "g1"]).isSuccess)
    try write("g.txt", "12")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "g2"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "develop"]).isSuccess)
    XCTAssertTrue(git(["merge", "--squash", "feat/gf"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "squash feat/gf"]).isSuccess)
    XCTAssertTrue(git(["checkout", "-q", "main"]).isSuccess)
    try addOrigin(pushing: ["main", "develop"])
  }

  private func proberContainment(ofWorktreeNamed name: String) throws -> GitBranchContainment? {
    var probes: [String: WorktreeCleanPostPruneProbe] = [:]
    let done = expectation(description: "probe")
    repo.worktrees { worktrees in
      WorktreeCleanProber(repo: self.repo, defaultBranch: "main")
        .probe(worktrees: worktrees, occupancies: []) {
          probes = $0
          done.fulfill()
        }
    }
    wait(for: [done], timeout: 20)
    return probes.first { ($0.key as NSString).lastPathComponent == name }?.value.containment
  }

  func testBranchNamedAfterATrackedPathStillResolves() throws {
    let initial = git(["rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    try FileManager.default.createDirectory(
      at: dir.appendingPathComponent("docs"), withIntermediateDirectories: true)
    try write("docs/guide.md", "g")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "docs"]).isSuccess)
    XCTAssertTrue(git(["branch", "docs", initial]).isSuccess)
    try addOrigin(pushing: ["main"])

    XCTAssertEqual(
      git(["rev-list", "--count", "docs", "--not", "--remotes=origin"]).isSuccess, false,
      "前提: 終端しないと rev と path の両方に読めて git が解決を拒む")

    XCTAssertEqual(
      try containment("docs"), .reachable(mergedInto: "main"),
      "パスと同名でも到達性を判定できる")
  }
}
