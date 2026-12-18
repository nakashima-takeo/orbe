import OrbeTestSupport
import XCTest

@testable import Orbe

/// フッター帯左の作業場所（フォルダ名・ブランチ名・ツールチップのフルパス）の表示規則と、契機でだけ読み直す
/// キャッシュを守る。
///
/// 壊れると何が起きるか。worktree のサブディレクトリで作業中なのにルート名しか出ず場所を見誤る。ホーム直下が空や
/// 長いパスで出る。`git checkout` 後も古いブランチが出続ける。逆にフッター帯の再描画（高頻度のコンテキスト使用量
/// 更新）のたびに `.git` を読みに行く。
@MainActor
final class HarnessWorkingLocationTests: OrbeTestCase {
  private var dir: URL!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir.appendingPathComponent("orbe-location-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  private func canonical(_ rel: String) -> String {
    GitWorktreeRoot.normalizedPath(dir.appendingPathComponent(rel).path)
  }

  /// ルート・git の外は末尾ディレクトリ名、ルート配下は `<ルート名>/<相対パス>`、ホーム直下は `~`。
  /// フルパスはホームを `~` へ短縮する。
  func testFolderNameRules() {
    let home = "/Users/demo"
    func make(_ cwd: String, root: String?, branch: String? = nil) -> HarnessWorkingLocation {
      HarnessWorkingLocation.make(cwd: cwd, worktreeRoot: root, branch: branch, home: home)
    }
    let atRoot = make("/Users/demo/github/orbe", root: "/Users/demo/github/orbe", branch: "main")
    XCTAssertEqual(atRoot.folderName, "orbe")
    XCTAssertEqual(atRoot.fullPath, "~/github/orbe")
    XCTAssertEqual(atRoot.branch, "main")

    let nested = make("/Users/demo/github/orbe/Sources/Orbe", root: "/Users/demo/github/orbe")
    XCTAssertEqual(nested.folderName, "orbe/Sources/Orbe")
    XCTAssertEqual(nested.fullPath, "~/github/orbe/Sources/Orbe")

    XCTAssertEqual(make("/Users/demo/notes", root: nil).folderName, "notes", "git の外は末尾名")
    XCTAssertEqual(make("/Users/demo", root: nil).folderName, "~")
    XCTAssertEqual(make("/Users/demo", root: nil).fullPath, "~")
    XCTAssertEqual(
      make("/Users/demox/a", root: nil).fullPath, "/Users/demox/a", "ホームと接頭辞が同じだけの別パスは短縮しない")
    XCTAssertEqual(
      make("/Users/demo/github/orbe-wt", root: "/Users/demo/github/orbe").folderName, "orbe-wt",
      "ルートと接頭辞が同じだけの兄弟はルート配下と見なさない")
  }

  /// 実ファイルシステムで、サブディレクトリの cwd からルートとブランチを読み、checkout 後は新しいブランチを返す。
  func testResolveReadsWorktreeRootAndFollowsCheckout() throws {
    let repo = canonical("repo")
    try FileManager.default.createDirectory(
      atPath: repo + "/Sources", withIntermediateDirectories: true)
    let git = { (args: [String]) in
      XCTAssertTrue(
        GitRunner.shared.runSync(args, cwd: repo).isSuccess, args.joined(separator: " "))
    }
    git(["init", "-q", "-b", "main"])

    let first = try XCTUnwrap(
      HarnessWorkingLocation.resolve(cwd: repo + "/Sources", home: "/nonexistent"))
    XCTAssertEqual(first.folderName, "repo/Sources")
    XCTAssertEqual(first.branch, "main")

    git(["symbolic-ref", "HEAD", "refs/heads/feature/footer"])
    XCTAssertEqual(
      HarnessWorkingLocation.resolve(cwd: repo, home: "/nonexistent")?.branch, "feature/footer")

    try FileManager.default.createDirectory(
      atPath: canonical("plain"), withIntermediateDirectories: true)
    let plain = try XCTUnwrap(HarnessWorkingLocation.resolve(cwd: canonical("plain")))
    XCTAssertEqual(plain.folderName, "plain")
    XCTAssertNil(plain.branch, "git の外はブランチなし")
    XCTAssertNil(HarnessWorkingLocation.resolve(cwd: ""), "cwd 不明は作業場所なし")
  }

  /// Usage の接続口はストリームが契機で読み直した値を返すだけで、`readState` では読み直さない。
  func testUsageTargetReadsCachedLocationUntilRefresh() {
    let initial = DesignSceneFixtures.harnessWorkingLocation()
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe",
      workingLocation: initial)
    let target = stream.usageTarget
    XCTAssertEqual(target.readState().location, initial)

    let switched = DesignSceneFixtures.harnessWorkingLocation(long: true)
    stream.previewSource?.workingLocation = switched
    XCTAssertEqual(target.readState().location, initial, "契機が来るまでは読み直さない")

    stream.refreshWorkingLocation()
    XCTAssertEqual(target.readState().location, switched)
    XCTAssertEqual(switched.folderName, "harness-redesign-u6b")
    XCTAssertEqual(switched.branch, "epic/harness-redesign-u6b-unified-model-and-usage-ui")
  }
}
