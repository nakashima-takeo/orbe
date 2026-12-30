import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreeCreateBaseTests {
  private func addUpstream(url: String? = nil) {
    XCTAssertTrue(run(["remote", "add", "upstream", url ?? origin], cwd: local).isSuccess)
  }

  private func advance(_ branch: String) -> String {
    let next = oid(
      [
        "-c", "user.name=t", "-c", "user.email=t@example.com", "commit-tree",
        "\(branch)^{tree}", "-p", branch, "-m", "next",
      ], cwd: origin)
    XCTAssertTrue(run(["update-ref", "refs/heads/\(branch)", next], cwd: origin).isSuccess)
    return next
  }

  func testABranchOfAnotherRemoteIsFetchedRightBeforeCreatingFromIt() throws {
    addUpstream()
    let provider = try start()
    XCTAssertFalse(
      run(["rev-parse", "--verify", "-q", "refs/remotes/upstream/feat"], cwd: local).isSuccess,
      "前提: まだ fetch していない")

    let remote = try resolve(
      provider,
      .remoteBranch(GitRemoteBranchRef(remote: "upstream", branch: "feat"), existingWorktree: nil))
    XCTAssertEqual(head(of: remote), originTip("feat"), "リモートブランチから作る")
    let next = advance("feat")
    let created = try resolve(provider, .newBranch(name: "issue/50", base: .ref("upstream/feat")))
    XCTAssertEqual(head(of: created), next, "origin 以外の remote のブランチをベースに新しいブランチを作る")
  }

  func testAnOccupiedDestinationPreventsFetchingAnotherRemote() throws {
    addUpstream()
    let provider = try start()
    XCTAssertTrue(waitUntil(20) { provider.facts.remoteFetchLanded })
    let parent = (provider.facts.worktreeBase as NSString).deletingLastPathComponent
    let path = parent + "/wt-feat"
    XCTAssertTrue(run(["worktree", "add", "-q", "--detach", path, "main"], cwd: local).isSuccess)
    XCTAssertFalse(exists("refs/remotes/upstream/feat"))

    let outcome = try prepare(
      provider,
      .remoteBranch(GitRemoteBranchRef(remote: "upstream", branch: "feat"), existingWorktree: nil))

    guard case .resolved(.failed(let message)) = outcome else {
      return XCTFail("作成先の衝突を検出できませんでした")
    }
    XCTAssertEqual(
      message, GitFailure.worktreePathOccupied(path: path, branch: nil).text(provider.localization))
    XCTAssertFalse(exists("refs/remotes/upstream/feat"))
    XCTAssertFalse(exists("refs/heads/feat"))
  }

  func testAStaleRefOfAnotherRemoteIsRefreshedBeforeCreating() throws {
    addUpstream()
    XCTAssertTrue(run(["fetch", "-q", "upstream"], cwd: local).isSuccess)
    let tip = advance("feat")
    XCTAssertNotEqual(oid(["rev-parse", "upstream/feat"], cwd: local), tip, "前提: 手元の ref は古い")
    let provider = try start()

    let path = try resolve(
      provider,
      .remoteBranch(GitRemoteBranchRef(remote: "upstream", branch: "feat"), existingWorktree: nil))

    XCTAssertEqual(head(of: path), tip, "その remote の今の先頭から作る")
  }

  func testCreationFromAnotherRemoteContinuesWithTheLocalRefWhenItsFetchFails() throws {
    addUpstream(url: dir.appendingPathComponent("gone.git").path)
    let known = oid(["rev-parse", "origin/feat"], cwd: local)
    XCTAssertTrue(run(["update-ref", "refs/remotes/upstream/feat", known], cwd: local).isSuccess)
    let provider = try start()

    let path = try resolve(
      provider,
      .remoteBranch(GitRemoteBranchRef(remote: "upstream", branch: "feat"), existingWorktree: nil))

    XCTAssertEqual(head(of: path), known, "手元の upstream/feat から続行")
  }

  func testCreationFromAnotherRemoteWithoutALocalRefFailsWithTheFetchReason() throws {
    addUpstream(url: dir.appendingPathComponent("gone.git").path)
    let provider = try start()

    let outcome = try prepare(
      provider,
      .remoteBranch(GitRemoteBranchRef(remote: "upstream", branch: "feat"), existingWorktree: nil))

    guard case .resolved(.failed(let message)) = outcome else {
      return XCTFail("作れない: \(outcome)")
    }
    XCTAssertTrue(message.contains("gone.git"), "fetch の失敗の理由: \(message)")
  }

  func testABranchOutsideTheFetchSettingsOfItsRemoteFailsWithoutLeavingARef() throws {
    XCTAssertTrue(run(["remote", "add", "-t", "main", "upstream", origin], cwd: local).isSuccess)
    let provider = try start()

    let outcome = try prepare(
      provider,
      .remoteBranch(GitRemoteBranchRef(remote: "upstream", branch: "feat"), existingWorktree: nil))

    guard case .resolved(.failed(let message)) = outcome else {
      return XCTFail("作れない: \(outcome)")
    }
    XCTAssertEqual(
      message,
      LocalizationStore(language: .ja).format(
        .worktreePaletteErrFetchExcludesBranch, "upstream", "feat"))
    for ref in ["refs/remotes/upstream/feat", "refs/heads/feat"] {
      XCTAssertFalse(exists(ref), "\(ref) を残さない")
    }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: dir.appendingPathComponent("wt-feat").path))
  }

  func testALocalBranchNamedLikeARemoteBranchIsUsedAsItIs() throws {
    addUpstream()
    XCTAssertTrue(run(["fetch", "-q", "upstream"], cwd: local).isSuccess)
    let fetched = oid(["rev-parse", "refs/remotes/upstream/feat"], cwd: local)
    _ = advance("feat")
    XCTAssertTrue(run(["branch", "upstream/feat", "stale"], cwd: local).isSuccess)
    let provider = try start()

    let created = try resolve(provider, .newBranch(name: "issue/60", base: .ref("upstream/feat")))

    XCTAssertEqual(head(of: created), oid(["rev-parse", "stale"], cwd: local), "ローカルブランチから作る")
    XCTAssertTrue(exists("refs/heads/issue/60"), "指定した名前のブランチを作る")
    XCTAssertEqual(
      oid(["rev-parse", "refs/remotes/upstream/feat"], cwd: local), fetched,
      "remote のブランチを fetch しない")
  }

  func testNewBranchUsesRemoteTrackingBranchOverSameNamedTag() throws {
    XCTAssertTrue(run(["remote", "add", "team/fork", origin], cwd: local).isSuccess)
    XCTAssertTrue(run(["tag", "team/fork/feat", "main"], cwd: local).isSuccess)
    let provider = try start()

    let path = try resolve(provider, .newBranch(name: "topic", base: .ref("team/fork/feat")))

    XCTAssertEqual(head(of: path), originTip("feat"))
    XCTAssertNotEqual(head(of: path), oid(["rev-parse", "refs/tags/team/fork/feat"], cwd: local))
  }

  func testDefaultBranchUsesOriginOverSameNamedLocalBranch() throws {
    XCTAssertTrue(run(["branch", "origin/main", "stale"], cwd: local).isSuccess)
    let provider = try start()
    let localTip = oid(["rev-parse", "refs/heads/origin/main"], cwd: local)
    XCTAssertNotEqual(localTip, originTip("main"))

    let path = try resolve(provider, .newBranch(name: "default-base", base: .defaultBranch))
    XCTAssertEqual(head(of: path), originTip("main"))

    let explicit = try resolve(
      provider, .newBranch(name: "explicit-base", base: .ref("origin/main")))
    XCTAssertEqual(head(of: explicit), localTip)
  }

  func testDefaultBranchUsesOriginWhenBranchPrefixMatchesAnotherRemote() throws {
    XCTAssertTrue(run(["config", "remote.origin/team.url", origin], cwd: local).isSuccess)
    XCTAssertTrue(
      run(
        ["config", "remote.origin/team.fetch", "+refs/heads/*:refs/remotes/origin/team/*"],
        cwd: local
      ).isSuccess)
    XCTAssertTrue(run(["update-ref", "refs/heads/team/main", "feat"], cwd: origin).isSuccess)
    XCTAssertTrue(
      run(["update-ref", "refs/remotes/origin/team/main", "main"], cwd: local).isSuccess)
    XCTAssertTrue(
      run(
        ["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/team/main"], cwd: local
      )
      .isSuccess)
    let provider = try start()

    let path = try resolve(provider, .newBranch(name: "default-base", base: .defaultBranch))
    XCTAssertEqual(head(of: path), originTip("team/main"))

    let explicit = try resolve(
      provider, .newBranch(name: "explicit-base", base: .ref("origin/team/main")))
    XCTAssertEqual(head(of: explicit), originTip("main"))
  }

  func testARemoteBranchIsOpenedEvenWithALocalBranchOfTheSameName() throws {
    addUpstream()
    XCTAssertTrue(run(["branch", "upstream/feat", "main"], cwd: local).isSuccess)
    let provider = try start()

    let path = try resolve(
      provider,
      .remoteBranch(GitRemoteBranchRef(remote: "upstream", branch: "feat"), existingWorktree: nil))

    XCTAssertEqual(head(of: path), originTip("feat"), "remote のブランチから作る")
    XCTAssertEqual(oid(["config", "--get", "branch.feat.remote"], cwd: local), "upstream")
    XCTAssertEqual(oid(["config", "--get", "branch.feat.merge"], cwd: local), "refs/heads/feat")
  }

  func testOtherRemoteBranchWithCombiningMarksAroundSlashIsFetchedBeforeCreating() throws {
    addUpstream()
    XCTAssertTrue(run(["remote", "add", "upstream\u{0600}", origin], cwd: local).isSuccess)
    for branch in ["\u{0301}feat", "\u{0301}topic/sub", "other"] {
      XCTAssertTrue(run(["update-ref", "refs/heads/\(branch)", "feat"], cwd: origin).isSuccess)
    }
    let provider = try start()
    for ref in [
      "refs/remotes/upstream/\u{0301}feat",
      "refs/remotes/upstream/\u{0301}topic/sub",
      "refs/remotes/upstream\u{0600}/other",
    ] {
      XCTAssertFalse(exists(ref), "前提: まだ fetch していない (\(ref))")
    }

    let extend = try resolve(
      provider,
      .remoteBranch(
        GitRemoteBranchRef(remote: "upstream", branch: "\u{0301}feat"), existingWorktree: nil))
    XCTAssertEqual(head(of: extend), originTip("\u{0301}feat"))

    let nested = try resolve(
      provider,
      .remoteBranch(
        GitRemoteBranchRef(remote: "upstream", branch: "\u{0301}topic/sub"), existingWorktree: nil))
    XCTAssertEqual(head(of: nested), originTip("\u{0301}topic/sub"))

    let prepend = try resolve(
      provider,
      .remoteBranch(
        GitRemoteBranchRef(remote: "upstream\u{0600}", branch: "other"), existingWorktree: nil))
    XCTAssertEqual(head(of: prepend), originTip("other"))

    let next = advance("\u{0301}feat")
    let created = try resolve(
      provider, .newBranch(name: "issue/combining", base: .ref("upstream/\u{0301}feat")))
    XCTAssertEqual(head(of: created), next)
  }

  func testSlashedRemoteBranchAndHEADSuffixAreFetchedAndTrackedUnderLocalName() throws {
    XCTAssertTrue(run(["remote", "add", "team/upstream", origin], cwd: local).isSuccess)
    XCTAssertTrue(run(["update-ref", "refs/heads/release/HEAD", "feat"], cwd: origin).isSuccess)
    let provider = try start()
    XCTAssertFalse(exists("refs/remotes/team/upstream/feat"), "前提: まだ fetch していない")
    XCTAssertFalse(exists("refs/remotes/team/upstream/release/HEAD"), "前提: まだ fetch していない")

    let featPath = try resolve(
      provider,
      .remoteBranch(
        GitRemoteBranchRef(remote: "team/upstream", branch: "feat"), existingWorktree: nil))
    XCTAssertEqual(head(of: featPath), originTip("feat"))
    XCTAssertEqual(
      (featPath as NSString).lastPathComponent, "wt-feat", "remote 名の一部がローカルブランチ名に混ざらない")
    XCTAssertEqual(oid(["config", "--get", "branch.feat.remote"], cwd: local), "team/upstream")
    XCTAssertEqual(oid(["config", "--get", "branch.feat.merge"], cwd: local), "refs/heads/feat")
    XCTAssertFalse(exists("refs/heads/upstream/feat"))

    let headBranchPath = try resolve(
      provider,
      .remoteBranch(
        GitRemoteBranchRef(remote: "team/upstream", branch: "release/HEAD"), existingWorktree: nil))
    XCTAssertEqual(head(of: headBranchPath), originTip("release/HEAD"))
    XCTAssertEqual(
      oid(["config", "--get", "branch.release/HEAD.remote"], cwd: local), "team/upstream")
    XCTAssertEqual(
      oid(["config", "--get", "branch.release/HEAD.merge"], cwd: local), "refs/heads/release/HEAD")

    let next = advance("feat")
    let fromRef = try resolve(
      provider, .newBranch(name: "issue/70", base: .ref("team/upstream/feat")))
    XCTAssertEqual(head(of: fromRef), next, "未列挙だった `/` 入り remote のブランチも直前に fetch する")

    XCTAssertTrue(run(["fetch", "-q", "origin"], cwd: local).isSuccess)
    XCTAssertTrue(
      run(
        ["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/release/HEAD"],
        cwd: local
      ).isSuccess)
    let headDefaultProvider = try start()
    XCTAssertEqual(headDefaultProvider.facts.defaultBranchName, "origin/release/HEAD")
    let defaultOutcome = try prepare(
      headDefaultProvider, .newBranch(name: "issue/71", base: .defaultBranch))
    guard case .created(let defaultPath, let defaultBase) = defaultOutcome else {
      return XCTFail("既定ブランチからの作成として返る: \(defaultOutcome)")
    }
    XCTAssertEqual(defaultBase, "origin/release/HEAD")
    XCTAssertEqual(head(of: defaultPath), originTip("release/HEAD"))
  }

  func testListedSlashedRemoteBaseIsFetchedEvenWhenAnotherRemoteHasNoURL() throws {
    XCTAssertTrue(run(["remote", "add", "team/upstream", origin], cwd: local).isSuccess)
    XCTAssertTrue(run(["fetch", "-q", "team/upstream"], cwd: local).isSuccess)
    let next = advance("feat")
    let config = dir.appendingPathComponent("global").path
    try "[remote \"broken\"]\n\tprune = true\n".write(
      toFile: config, atomically: true, encoding: .utf8)
    TestEnvironment.set(["GIT_CONFIG_GLOBAL": config])
    let provider = try start()
    XCTAssertEqual(provider.facts.remoteListing, .unreadable, "前提: URL 辞書は読めない")

    let created = try resolve(
      provider, .newBranch(name: "issue/72", base: .ref("team/upstream/feat")))

    XCTAssertEqual(head(of: created), next)
  }

  private func exists(_ ref: String) -> Bool {
    run(["rev-parse", "--verify", "-q", ref], cwd: local).isSuccess
  }
}
