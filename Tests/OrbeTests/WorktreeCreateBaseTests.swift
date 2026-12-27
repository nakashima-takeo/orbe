import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WorktreeCreateBaseTests: OrbeTestCase {
  var dir: URL!
  var local: String!
  var origin: String!
  var palette: WorktreePaletteModel!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir
      .appendingPathComponent("orbe-wtbase-\(UUID().uuidString)")
    origin = dir.appendingPathComponent("origin.git").path
    local = dir.appendingPathComponent("local").path
    try Self.pair.copy(to: dir)
    for clone in [local!, dir.appendingPathComponent("other").path] {
      try GitFixtureTemplate.git(["remote", "set-url", "origin", origin], in: clone)
    }
  }

  func testNewBranchIsCutFromTheChosenBranchAfterTheFetch() throws {
    let provider = try startWithSlowFetch()
    let outcome = try prepareAfterTheFetch(
      provider, .newBranch(name: "issue/45", base: .ref("origin/feat")))
    guard case .created(let path, let base) = outcome else {
      return XCTFail("新しいブランチの作成として返る: \(outcome)")
    }
    XCTAssertEqual(head(of: path), originTip("feat"), "fetch 後の origin/feat が base")
    XCTAssertEqual(base, "origin/feat")
  }

  func testRemoteBranchWorktreeIsCutFromTheFetchedRemoteRef() throws {
    let provider = try startWithSlowFetch()
    let path = try createdPath(
      prepareAfterTheFetch(
        provider,
        .remoteBranch(
          GitRemoteBranchRef(remote: "origin", branch: "feat"), existingWorktree: nil)))
    XCTAssertEqual(head(of: path), originTip("feat"), "fetch 後の origin/feat が base")
  }

  func testLocalBranchWithoutUpstreamDoesNotWaitForTheFetch() throws {
    let provider = try startWithSlowFetch()
    let path = try resolve(provider, .localBranch(name: "mine"))
    XCTAssertNotEqual(
      localRemoteTip("main"), originTip("main"), "作成が返った時点で fetch はまだ着地していない")
    XCTAssertEqual(head(of: path), oid(["rev-parse", "mine"], cwd: local))
    releaseFetch()
  }

  func testCreationContinuesWhenTheFetchFails() throws {
    XCTAssertTrue(
      run(["remote", "set-url", "origin", dir.appendingPathComponent("gone.git").path], cwd: local)
        .isSuccess)
    let provider = try start()

    let created = try resolve(
      provider, .newBranch(name: "issue/44", base: .defaultBranch))
    XCTAssertEqual(head(of: created), localRemoteTip("main"), "新しいブランチ: 手元の origin/main から続行")
    let remote = try resolve(
      provider,
      .remoteBranch(GitRemoteBranchRef(remote: "origin", branch: "feat"), existingWorktree: nil))
    XCTAssertEqual(
      head(of: remote), localRemoteTip("feat"), "Remote branch: 手元の origin/feat から続行")
  }

  func testNewBranchHasNoUpstreamWhileRemoteRefBranchesTrackOrigin() throws {
    XCTAssertTrue(run(["config", "branch.autoSetupMerge", "always"], cwd: local).isSuccess)
    let provider = try start()
    _ = try resolve(provider, .newBranch(name: "issue/44", base: .defaultBranch))
    _ = try resolve(
      provider,
      .remoteBranch(GitRemoteBranchRef(remote: "origin", branch: "feat"), existingWorktree: nil))

    XCTAssertFalse(
      run(["config", "--get", "branch.issue/44.merge"], cwd: local).isSuccess,
      "新しいブランチに upstream は付かない")
    XCTAssertEqual(oid(["config", "--get", "branch.feat.remote"], cwd: local), "origin")
    XCTAssertEqual(oid(["config", "--get", "branch.feat.merge"], cwd: local), "refs/heads/feat")
  }

  func testNewBranchUsesTheDefaultBranchDiscoveredByTheFetch() throws {
    XCTAssertTrue(
      run(["symbolic-ref", "--delete", "refs/remotes/origin/HEAD"], cwd: local).isSuccess)
    let provider = try startWithSlowFetch()
    XCTAssertEqual(provider.facts.defaultBranchName, "main", "前提: 提示時の名前はフォールバック")
    let outcome = try prepareReleasingTheFetch(
      provider, .newBranch(name: "issue/44", base: .defaultBranch))
    guard case .created(let path, let base) = outcome else {
      throw CreationFailed(detail: String(describing: outcome))
    }
    XCTAssertEqual(
      oid(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], cwd: local), "origin/main",
      "前提: fetch が origin/HEAD を作り直している")
    XCTAssertEqual(head(of: path), originTip("main"), "fetch 後に解決した origin/main が base")
    XCTAssertEqual(base, "origin/main", "作成に使ったベースの名前を返す")
  }

  struct CreationFailed: Error {
    let detail: String
  }

  func start() throws -> WorktreePaletteDataProvider {
    palette = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: local, model: palette, localization: LocalizationStore(language: .ja),
      worktreeTemplate: "{parent}/wt-{slug}", openLists: .idle())
    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        palette.items.contains(where: \.isMain) && palette.items.contains(where: \.isLocalBranch)
      }, "前提: git レーンは着地している（本体の行と未 checkout のローカルブランチの行が組まれるまで）")
    return provider
  }

  func startWithSlowFetch() throws -> WorktreePaletteDataProvider {
    let wrapper = dir.appendingPathComponent("slow-upload-pack").path
    try FileManager.default.createDirectory(atPath: fetchGate, withIntermediateDirectories: true)
    try
      "#!/bin/sh\nwhile [ -d \"\(fetchGate)\" ]; do sleep 0.05; done\nexec git-upload-pack \"$@\"\n"
      .write(toFile: wrapper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper)
    XCTAssertTrue(run(["config", "remote.origin.uploadpack", wrapper], cwd: local).isSuccess)
    let provider = try start()
    XCTAssertNotEqual(localRemoteTip("main"), originTip("main"), "前提: まだ fetch が着地していない")
    return provider
  }

  private var fetchGate: String { dir.appendingPathComponent("fetch-gate").path }

  func releaseFetch() {
    try? FileManager.default.removeItem(atPath: fetchGate)
  }

  func resolve(_ provider: WorktreePaletteDataProvider, _ destination: WorktreeDestination)
    throws
    -> String
  {
    try createdPath(prepare(provider, destination))
  }

  func createdPath(_ outcome: WorktreeRepoFacts.PrepareOutcome) throws -> String {
    switch outcome {
    case .resolved(.ready(let path)), .created(let path, _): return path
    case let outcome: throw CreationFailed(detail: String(describing: outcome))
    }
  }

  func prepare(_ provider: WorktreePaletteDataProvider, _ destination: WorktreeDestination)
    throws
    -> WorktreeRepoFacts.PrepareOutcome
  {
    try returned(request(provider, destination))
  }

  func prepareAfterTheFetch(
    _ provider: WorktreePaletteDataProvider, _ destination: WorktreeDestination
  ) throws -> WorktreeRepoFacts.PrepareOutcome {
    let outcome = request(provider, destination)
    XCTAssertTrue(holds(for: 1) { outcome() == nil }, "fetch の着地の前に作成を返さない")
    releaseFetch()
    return try returned(outcome)
  }

  func prepareReleasingTheFetch(
    _ provider: WorktreePaletteDataProvider, _ destination: WorktreeDestination
  ) throws -> WorktreeRepoFacts.PrepareOutcome {
    let outcome = request(provider, destination)
    releaseFetch()
    return try returned(outcome)
  }

  private func request(
    _ provider: WorktreePaletteDataProvider, _ destination: WorktreeDestination
  ) -> () -> WorktreeRepoFacts.PrepareOutcome? {
    var outcome: WorktreeRepoFacts.PrepareOutcome?
    provider.facts.prepareDirectory(for: destination) { outcome = $0 }
    return { outcome }
  }

  private func returned(_ read: () -> WorktreeRepoFacts.PrepareOutcome?) throws
    -> WorktreeRepoFacts.PrepareOutcome
  {
    XCTAssertTrue(waitUntil(30) { read() != nil }, "解決が返らない")
    return try XCTUnwrap(read())
  }

  func head(of worktree: String) -> String {
    oid(["rev-parse", "HEAD"], cwd: worktree)
  }

  func originTip(_ branch: String) -> String {
    oid(["rev-parse", branch], cwd: origin)
  }

  private func localRemoteTip(_ branch: String) -> String {
    oid(["rev-parse", "origin/\(branch)"], cwd: local)
  }

  func oid(_ args: [String], cwd: String) -> String {
    run(args, cwd: cwd).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  @discardableResult
  func run(_ args: [String], cwd: String) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: cwd)
  }
}
