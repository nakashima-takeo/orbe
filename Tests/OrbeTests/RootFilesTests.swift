import OrbeTestSupport
import XCTest

@testable import Orbe

/// 根のサービス（実 git・実 FSEvents）: 管理下かの判定、status とバッジの追従、baseline（index 版）の追従、
/// 観測者の関心の和集合、一覧と新規作成、寿命。
///
/// 壊れると何が起きるか。symlink 経由の綴りで管理外と判定されると git バッジが一切出ない。status が古いままだと
/// 外で `git add` しても印が変わらない。baseline が追従しないとガターの差分が commit 後も残る。判定が済んだ知らせが
/// 届かないと、壊れた `.git` の根のソース管理パネルが「git 管理外」に替わらない。
@MainActor
final class RootFilesTests: OrbeTestCase {
  var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  /// 通知を記録する観測者。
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

    /// 監視の知らせの数（ファイルの変化・git の状態・入れ子の git dir の状態）。
    var watchNotifications: Int { changes.count + gitStateChanges + nestedGitStateChanges }

    /// `count` が数える知らせが、`BatchDebounce.maximumDelay * 2` のあいだ 1 つも来なくなるまで待ち、20 秒以内に静まったかを
    /// 返す。ある時刻までに起きた変化は、通常は FSEvents の遅れ（0.1 秒）とデバウンスの上限を足した時間の内に知らせとして
    /// 届くので、そのあいだ来なければ、その前の変化は出尽くしたとみなす（見張る長さのうち、その 2 つを越える分は、知らせの
    /// 原因になる status の読みと、配送の遅れ（fseventsd・main のキュー）に見込む余裕）。監視の遅れの時計を差し替える口が
    /// 無いので、実時間で見張る。
    func settles(counting count: @escaping (Recorder) -> Int) -> Bool {
      waitUntil(20) {
        let seen = count(self)
        return holds(for: BatchDebounce.maximumDelay * 2) { count(self) == seen }
      }
    }
  }

  // MARK: - 根の判定

  func testManagedRootIsRecognizedThroughSymlinkSpelling() throws {
    let files = RootFiles(root: repo.root)
    let recorder = Recorder()
    files.addObserver(recorder)
    pumpMain(until: { files.status != nil }, "status の初回取得")
    XCTAssertTrue(files.isResolved)
    XCTAssertNotNil(files.repo)
    XCTAssertEqual(recorder.statusChanges, 1)
    XCTAssertEqual(recorder.resolutions, 1)
    XCTAssertNil(files.status?.badge(of: "a.txt"), "clean")
  }

  func testUnmanagedRootHasNoGitState() throws {
    let plain = repo.dir.appendingPathComponent("plain", isDirectory: true)
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    // 根は「.git を持つ最初の祖先」なので、管理外を作るには repo の外に置く。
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

  /// `.git` はあるが git が別の toplevel を返す根（cwd が `.git` の中）は管理外。
  func testRootInsideTheGitDirectoryIsUnmanaged() throws {
    let inside = repo.root + "/.git"
    try FileManager.default.createDirectory(
      atPath: inside + "/.git", withIntermediateDirectories: true)
    let files = RootFiles(root: inside)
    pumpMain(until: { files.isResolved }, "管理下かの判定")
    XCTAssertNil(files.repo, "git の toplevel は repo 自身で、根と一致しない")
    XCTAssertNil(files.status)
  }

  /// `.git` はあるが git が失敗する根（壊れた `.git` ファイル）も管理外。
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
    XCTAssertNil(files.repo)
    XCTAssertNil(files.status)
    XCTAssertEqual(recorder.resolutions, 1)
  }

  /// 管理下かの判定の前に頼んだ取り直しの待ち手は、判定の後に始まる最初の取り直しが済んでから呼ばれ、管理外と分かれば
  /// そのとき呼ばれる。すぐ呼ぶと、開いたばかりの diff が status も版もまだ無い状態を「追いついた」と取り違える。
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

  /// 同じ周に来た関心の申告と待ち手付きの要求は、版の本文の取り直し 1 本にまとまり、待ち手はその 1 本で呼ばれる——diff を
  /// 開くと、文書の結線と diff が同じ周に関心を申告し、diff が待ち手付きで頼む。まとまらないと、申告で始まった 1 本の後に
  /// もう 1 本が走り、待ち手はその 2 本目を待つ。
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

  // MARK: - status と監視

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

  /// 「status が変わった」は取り直しの結果が前と違うときだけ出る。変化を起こしても status が同じなら鳴らない。
  /// 取り直しは根ごとに直列なので、後に起こした変化の通知が届いた時点で前の取り直しは終わっている。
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

  /// HEAD や upstream が動くと（作業ツリーが変わらなくても）「status が変わった」が届く。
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

  /// 根が git 管理下と分かる前（解決は非同期）に起きた変化も落とさない。
  func testChangesDuringRootResolutionAreNotLost() throws {
    let files = RootFiles(root: repo.root)
    let recorder = Recorder()
    files.addObserver(recorder)
    try repo.write("early.txt", "e\n")
    pumpMain(
      until: { recorder.changes.contains { $0.includes(repo.root + "/early.txt") } }, "解決前の変化")
    pumpMain(until: { files.status?.badge(of: "early.txt") == .untracked })
  }

  /// linked worktree の根で、本体側にある index が変われば拾う。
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

  /// サブモジュールの中のコミットと `reset --soft` を、監視だけで追う（行が「中身だけ」と「コミットが動いた」を行き来する）。
  /// git dir が `.git/modules` にある形でも、作業ツリーの中の `<sub>/.git` にある形でも同じ。中の動きは「入れ子の git dir
  /// が変わった」として届き、親の「git の状態が変わった」にはならない。止まった後、親の status の読みが自分を呼び戻さない。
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

  // MARK: - 一覧と新規作成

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

  // MARK: - 寿命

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
  /// 実体のパス `url` の index の版（根の外なら関心なし）を関心にして観測者を足す（テストの略記）。
  func addObserver(_ observer: RootFilesObserver, interest url: URL) {
    addObserver(observer, versions: Set(version(of: url, at: .index).map { [$0] } ?? []))
  }

  /// 実体のパス `url` の版 `revision`（根の外なら nil）。
  func version(of url: URL, at revision: Revision) -> Version? {
    relativePath(of: url).map { Version(path: $0, revision: revision) }
  }

  /// 実体のパス `url` の index の版の本文（取れていない・本文でなければ nil。文書の底と同じ導き方）。
  func baseline(for url: URL) -> String? {
    version(of: url, at: .index).flatMap { state(of: $0)?.text }
  }
}
