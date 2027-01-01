import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RootFilesTests: OrbeTestCase {
  var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  final class Recorder: RootFilesObserver {
    var changes: [RootFiles.Change] = []
    var statusChanges = 0
    var versionChanges: [RootFiles.Version] = []
    var gitStateChanges = 0
    var nestedGitStateChanges = 0
    var resolutions = 0
    var onVersionChange: (() -> Void)?
    func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {
      changes.append(change)
    }
    func rootFilesStatusDidChange(_ files: RootFiles) { statusChanges += 1 }
    func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {
      versionChanges.append(version)
      onVersionChange?()
    }
    func rootFilesGitStateDidChange(_ files: RootFiles, remoteRefsChanged: Bool) {
      gitStateChanges += 1
    }
    func rootFilesNestedGitStateDidChange(_ files: RootFiles) { nestedGitStateChanges += 1 }
    func rootFilesDidResolve(_ files: RootFiles) { resolutions += 1 }

    var watchNotifications: Int { changes.count + gitStateChanges + nestedGitStateChanges }

    func settles(counting count: @escaping (Recorder) -> Int) -> Bool {
      waitUntil(20) {
        let seen = count(self)
        return holds(for: BatchDebounce.maximumDelay * 2) { count(self) == seen }
      }
    }
  }

  func testUnmanagedRootHasNoGitState() throws {
    let plain = repo.dir.appendingPathComponent("plain", isDirectory: true)
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    let outside = TestScratch.caseDir.appendingPathComponent(
      "orbe-plain-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let root = GitWorktreeRoot.normalizedPath(outside.path)
    let files = RootFiles(root: root)
    let recorder = Recorder()
    files.addObserver(recorder, interest: outside.appendingPathComponent("x.txt"))

    try files.createFile(at: outside.appendingPathComponent("x.txt"))
    pumpMain(until: { !recorder.changes.isEmpty }, "管理外でも監視は働く")
    XCTAssertNil(files.repo)
    XCTAssertNil(files.status)
    XCTAssertEqual(recorder.statusChanges, 0)
    XCTAssertEqual(try files.entries(of: outside).map(\.name), ["x.txt"])
  }

  func testRootInsideTheGitDirectoryIsUnmanaged() throws {
    let inside = repo.root + "/.git"
    try FileManager.default.createDirectory(
      atPath: inside + "/.git", withIntermediateDirectories: true)
    let files = RootFiles(root: inside)
    pumpMain(until: { files.isResolved }, "管理下かの判定")
    XCTAssertEqual(
      files.opening?.isOutside, true, "git の toplevel は repo 自身で、根と一致しない")
    XCTAssertNil(files.status)
  }

  func testRootWithABrokenGitFileIsUnmanaged() throws {
    let broken = TestScratch.caseDir.appendingPathComponent(
      "orbe-broken-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
    try "gitdir: /nonexistent/orbe/.git\n".write(
      to: broken.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    let root = GitWorktreeRoot.normalizedPath(broken.path)
    XCTAssertEqual(GitWorktreeRoot.root(of: root), root, "前提: 根の規則はこの `.git` を根と見る")
    let files = RootFiles(root: root)
    let recorder = Recorder()
    files.addObserver(recorder)
    pumpMain(until: { files.isResolved }, "管理下かの判定")
    XCTAssertEqual(files.opening?.isOutside, true)
    XCTAssertNil(files.status)
    XCTAssertEqual(recorder.resolutions, 1)
  }

  func testWaitersRequestedBeforeTheRootIsResolvedWaitForItsFirstRefresh() throws {
    let files = RootFiles(root: repo.root)
    let recorder = Recorder()
    let version = RootFiles.Version(path: "a.txt", revision: .index)
    files.addObserver(recorder, versions: [version])
    XCTAssertFalse(files.isResolved, "前提: 判定の前")
    var status: GitStatus??
    var state: RootFiles.VersionState??
    files.requestStatusRefresh { status = .some(files.status) }
    files.requestVersionRefresh { state = .some(files.state(of: version)) }
    pumpMain(until: { status != nil && state != nil }, "待ち手が呼ばれる")
    XCTAssertNotNil(status ?? nil, "status を読んだ後")
    XCTAssertNotNil(state ?? nil, "版を読んだ後")

    let broken = TestScratch.caseDir.appendingPathComponent(
      "orbe-broken-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
    try "gitdir: /nonexistent/orbe/.git\n".write(
      to: broken.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    let unmanaged = RootFiles(root: GitWorktreeRoot.normalizedPath(broken.path))
    var calls = 0
    unmanaged.requestStatusRefresh { calls += 1 }
    unmanaged.requestVersionRefresh { calls += 1 }
    XCTAssertEqual(calls, 0, "判定の前には呼ばない")
    pumpMain(until: { unmanaged.isResolved }, "管理下かの判定")
    XCTAssertEqual(calls, 2, "管理外と分かったときに呼ぶ")
  }

  func testOnlyAFailedOpeningIsOpenedAgain() throws {
    let git = FixtureGit(directory: repo.dir)
    try git.makeUnreadable()
    let files = RootFiles(root: repo.root)
    let recorder = Recorder()
    files.addObserver(recorder)
    var calls = 0
    files.requestStatusRefresh { calls += 1 }
    pumpMain(until: { files.isResolved }, "調べ終わらない")
    guard case .failed = files.opening else { return XCTFail("失敗にならない") }
    XCTAssertEqual(calls, 1, "失敗でも待ち手を呼ぶ")
    XCTAssertEqual(recorder.resolutions, 1)

    try git.makeReadable()
    files.reopenIfFailed()
    XCTAssertFalse(files.isResolved, "調べ直している間は結果が無い")
    pumpMain(until: { files.status != nil }, "開き直した後の status")
    XCTAssertEqual(recorder.resolutions, 2)
    files.reopenIfFailed()
    XCTAssertNotNil(files.repo, "開けた後は開き直さない")
  }

  func testRequestsInTheSameTurnShareOneVersionRefresh() throws {
    let files = RootFiles(root: repo.root)
    pumpMain(until: { files.status != nil }, "前提: 管理下と判定した")
    let version = RootFiles.Version(path: "a.txt", revision: .index)
    let link = Recorder()
    let diff = Recorder()
    var settled = false
    var settledByTheDelivery: Bool?
    link.onVersionChange = {
      DispatchQueue.main.async { settledByTheDelivery = settledByTheDelivery ?? settled }
    }
    files.addObserver(link, versions: [version])
    files.addObserver(diff, versions: [version])
    files.requestVersionRefresh { settled = true }
    pumpMain(until: { settledByTheDelivery != nil }, "版が届く")
    XCTAssertEqual(settledByTheDelivery, true, "版を届けた取り直しで待ち手を呼ぶ（2 本目を待たない）")
  }

  func testStatusFollowsExternalWritesAndGitOperations() throws {
    let files = RootFiles(root: repo.root)
    let recorder = Recorder()
    files.addObserver(recorder)
    pumpMain(until: { files.status != nil })

    try repo.write("a.txt", "changed\n")
    pumpMain(until: { files.status?.badge(of: "a.txt") == .modified }, "外部の書き込みで M")
    XCTAssertTrue(
      recorder.changes.contains { $0.includes(repo.root + "/a.txt") }, "ファイルの変化はパス集合で届く")

    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "c"]).isSuccess)
    pumpMain(until: { files.status?.badge(of: "a.txt") == nil }, "commit で clean")
    let gitDir = repo.root + "/.git"
    XCTAssertTrue(
      recorder.changes.allSatisfy { change in
        guard case .paths(let changed) = change else { return true }
        return changed.paths.allSatisfy { $0 != gitDir && !$0.hasPrefix(gitDir + "/") }
      }, "根の監視は .git の中をパス集合に載せない: \(recorder.changes)")

    try repo.write("dir/inner.txt", "i\n")
    pumpMain(until: { files.status?.badge(of: "dir/inner.txt") == .untracked }, "未追跡ディレクトリの中は U")
  }

  func testStatusNotificationFiresOnlyWhenTheResultDiffers() throws {
    let files = RootFiles(root: repo.root)
    let recorder = Recorder()
    files.addObserver(recorder)
    pumpMain(until: { files.status != nil })
    try repo.write("a.txt", "changed\n")
    pumpMain(until: { files.status?.badge(of: "a.txt") == .modified })
    XCTAssertEqual(recorder.statusChanges, 2)

    let seen = recorder.changes.count
    try repo.write("a.txt", "changed again\n")
    pumpMain(
      until: { recorder.changes.dropFirst(seen).contains { $0.includes(repo.root + "/a.txt") } },
      "変化は届く")
    try repo.write("b.txt", "new\n")
    pumpMain(until: { files.status?.badge(of: "b.txt") == .untracked })
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    pumpMain(until: { files.status?.badge(of: "b.txt") == .added })
    XCTAssertEqual(recorder.statusChanges, 4, "M のままの書き直しでは鳴らない（M → U → A の 3 回だけ）")
  }

  func testMovingHeadOrUpstreamChangesTheStatus() throws {
    repo.addOrigin()
    let files = RootFiles(root: repo.root)
    let recorder = Recorder()
    files.addObserver(recorder)
    pumpMain(until: { files.status != nil })
    let seen = recorder.statusChanges

    XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", "moved"]).isSuccess)
    pumpMain(until: { files.status?.branch?.commit == self.repo.head() }, "HEAD の移動")
    XCTAssertEqual(files.status?.branch?.upstream?.divergence?.ahead, 1)
    XCTAssertGreaterThan(recorder.statusChanges, seen)
    let moved = recorder.statusChanges
    XCTAssertTrue(repo.git(["push", "-q"]).isSuccess)
    pumpMain(until: { files.status?.branch?.upstream?.divergence?.ahead == 0 }, "upstream の移動")
    XCTAssertGreaterThan(recorder.statusChanges, moved)
  }

  func testChangesDuringRootResolutionAreNotLost() throws {
    let files = RootFiles(root: repo.root)
    let recorder = Recorder()
    files.addObserver(recorder)
    try repo.write("early.txt", "e\n")
    pumpMain(
      until: { recorder.changes.contains { $0.includes(repo.root + "/early.txt") } }, "解決前の変化")
    pumpMain(until: { files.status?.badge(of: "early.txt") == .untracked })
  }

  func testLinkedWorktreeObservesItsIndexInTheMainRepository() throws {
    let linkedRoot = repo.addWorktree("wt", branch: "feat/wt")
    let files = RootFiles(root: linkedRoot)
    let recorder = Recorder()
    files.addObserver(recorder, interest: URL(fileURLWithPath: linkedRoot + "/a.txt"))
    pumpMain(until: { files.baseline(for: URL(fileURLWithPath: linkedRoot + "/a.txt")) == "one\n" })

    try repo.write("a.txt", "two\n", in: linkedRoot)
    XCTAssertTrue(repo.git(["add", "a.txt"], in: linkedRoot).isSuccess)
    pumpMain(
      until: { files.baseline(for: URL(fileURLWithPath: linkedRoot + "/a.txt")) == "two\n" },
      "本体側の index の変化")
    XCTAssertEqual(recorder.versionChanges.count, 2)
  }

  func testASubmoduleCommitIsFollowedInBothGitDirLayouts() throws {
    try repo.addSubmodule("sub")
    try repo.addSubmodule("near", gitDirInWorkingTree: true)
    let files = RootFiles(root: repo.root)
    let recorder = Recorder()
    files.addObserver(recorder)
    pumpMain(until: { files.status != nil })

    for path in ["sub", "near"] {
      try repo.write(path + "/t.txt", "edited\n")
      pumpMain(
        until: { files.status?.entries[path]?.unstagedSubmodule == .content }, "\(path): 中身だけ")
      let gitStateChanges = recorder.gitStateChanges
      let nestedGitStateChanges = recorder.nestedGitStateChanges
      XCTAssertTrue(repo.git(["-C", path, "commit", "-qam", "inside"]).isSuccess)
      pumpMain(
        until: { files.status?.entries[path]?.unstagedSubmodule == .commit(dirty: false) },
        "\(path): コミットが動いた")
      XCTAssertGreaterThan(
        recorder.nestedGitStateChanges, nestedGitStateChanges, "\(path): 入れ子の git dir が変わった")
      XCTAssertEqual(recorder.gitStateChanges, gitStateChanges, "親の git の状態は変わっていない")
      XCTAssertTrue(repo.git(["-C", path, "reset", "-q", "--soft", "HEAD~1"]).isSuccess)
      pumpMain(
        until: { files.status?.entries[path]?.unstagedSubmodule == .content }, "\(path): 戻る")
    }

    XCTAssertTrue(
      recorder.settles(counting: \.nestedGitStateChanges), "親の status の読みは入れ子の git dir を書かない")
  }

  func testEntriesAndCreation() throws {
    let files = RootFiles(root: repo.root)
    let dir = URL(fileURLWithPath: repo.root)
    try repo.write(".hidden", "h\n")
    try files.createDirectory(at: dir.appendingPathComponent("Sub"))
    try files.createFile(at: dir.appendingPathComponent("b.txt"))
    try repo.write("f10.txt", "")
    try repo.write("F2.txt", "")
    try FileManager.default.createSymbolicLink(
      at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("Sub"))

    let broken = dir.appendingPathComponent("broken")
    try FileManager.default.createSymbolicLink(
      at: broken, withDestinationURL: dir.appendingPathComponent("nowhere"))

    let entries = try files.entries(of: dir)
    XCTAssertEqual(
      entries.map(\.name),
      [".hidden", "a.txt", "b.txt", "broken", "F2.txt", "f10.txt", "link", "Sub"],
      "名前順（大小無視・数は数として比べる）・.git は出ない")
    XCTAssertEqual(
      entries.map(\.isDirectory), [false, false, false, false, false, false, false, true],
      "symlink は辿らない")
    XCTAssertEqual(
      entries.map(\.url.path), entries.map { dir.appendingPathComponent($0.name).path })
    XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("b.txt")), Data(), "空ファイル")

    XCTAssertThrowsError(try files.createFile(at: broken), "壊れた symlink は「在る」（リンク先へ書かない）") {
      XCTAssertEqual($0 as? RootFiles.Error, .alreadyExists(broken))
    }
    XCTAssertThrowsError(try files.createDirectory(at: broken)) {
      XCTAssertEqual($0 as? RootFiles.Error, .alreadyExists(broken))
    }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: dir.appendingPathComponent("nowhere").path))

    XCTAssertThrowsError(try files.createFile(at: dir.appendingPathComponent("b.txt"))) {
      XCTAssertEqual($0 as? RootFiles.Error, .alreadyExists(dir.appendingPathComponent("b.txt")))
    }
    XCTAssertThrowsError(try files.createDirectory(at: dir.appendingPathComponent("Sub")))
    XCTAssertThrowsError(
      try files.createFile(at: dir.appendingPathComponent("no/such/x.txt")), "中間ディレクトリは作らない")
  }

  func testSharedInstanceLivesWhileHeld() throws {
    var held: RootFiles? = RootFiles.shared(for: repo.root)
    weak let observed = held
    XCTAssertTrue(RootFiles.shared(for: repo.root) === held, "生きていれば同じもの")
    held = nil
    XCTAssertNil(observed, "離せば消える（監視も止まる）")
    let again = RootFiles.shared(for: repo.root)
    XCTAssertTrue(RootFiles.shared(for: repo.root) === again, "解放後は登録簿に載り直す")
  }
}

extension RootFiles {
  func addObserver(_ observer: RootFilesObserver, interest url: URL) {
    addObserver(observer, versions: Set(version(of: url, at: .index).map { [$0] } ?? []))
  }

  func version(of url: URL, at revision: Revision) -> Version? {
    relativePath(of: url).map { Version(path: $0, revision: revision) }
  }

  func baseline(for url: URL) -> String? {
    version(of: url, at: .index).flatMap { state(of: $0)?.text }
  }
}
