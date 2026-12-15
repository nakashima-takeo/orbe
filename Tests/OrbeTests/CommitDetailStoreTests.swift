import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コミット詳細の共有キャッシュ（`CommitDetailStore`）——初回読み込みとキャッシュ再利用、`RootFiles` 未解決待ちからの
/// 自動再開、管理外ディレクトリでの失敗、`reloadIncomplete` による失敗・読み込み中のみの再起動、`invalidate` 後始末。
@MainActor
final class CommitDetailStoreTests: OrbeTestCase {
  /// 実 git リポジトリのコミットを読み込んでキャッシュし、`force: false` の再呼び出しでは再読み込みしない。
  func testLoadCachesDetailAndRespectsForce() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()
    let files = repo.files()
    let store = CommitDetailStore(root: repo.root, files: files)
    addTeardownBlock { @MainActor in store.invalidate() }

    var settled: [(String, CommitDetailStore.Entry)] = []
    store.onEntryDidSettle = { settled.append(($0, $1)) }

    store.load(oid)
    XCTAssertEqual(store.entries[oid], .loading)
    pumpMain(until: { store.detail(oid: oid) != nil }, "コミット詳細が読み込まれる")
    let firstVersion = store.version
    XCTAssertTrue(store.hasFiles(oid: oid))
    XCTAssertEqual(store.file(oid: oid, path: "a.txt")?.status, .added)
    XCTAssertEqual(settled.count, 1)

    // キャッシュ済みなので force: false では何もしない。
    store.load(oid)
    XCTAssertEqual(store.version, firstVersion)
    XCTAssertEqual(settled.count, 1)

    // force: true で強制再読込できる。
    store.load(oid, force: true)
    XCTAssertEqual(store.entries[oid], .loading)
    pumpMain(until: { settled.count == 2 }, "強制再読込が確定する")
    XCTAssertNotNil(store.detail(oid: oid))
  }

  /// `RootFiles` の git 判定完了前に `load` しても、`rootFilesDidResolve` で自動的に読み込みが始まる。
  func testLoadBeforeRootFilesResolvesResumesOnResolve() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()
    let files = RootFiles(root: repo.root)
    let store = CommitDetailStore(root: repo.root, files: files)
    addTeardownBlock { @MainActor in store.invalidate() }

    store.load(oid)
    XCTAssertEqual(store.entries[oid], .loading)
    pumpMain(until: { store.detail(oid: oid) != nil }, "RootFiles 解決後に詳細が確定する")
    XCTAssertEqual(store.detail(oid: oid)?.subject, "init")
  }

  /// git 管理外フォルダでは `.failed(.failed)` になる。
  func testNonGitDirectoryFailsImmediately() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("plain-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let root = GitWorktreeRoot.normalizedPath(dir.path)
    let files = RootFiles(root: root)
    let store = CommitDetailStore(root: root, files: files)
    addTeardownBlock { @MainActor in store.invalidate() }

    store.load("1234567")
    XCTAssertEqual(store.entries["1234567"], .failed(.failed))
  }

  /// `reloadIncomplete` は `.failed` と `.loading` だけを再起動し、`.loaded` と未登録には触れない。
  /// 浅いクローンで失敗したコミットも unshallow 後に `reloadIncomplete` で回復する。
  func testReloadIncompleteRetriesOnlyIncompleteEntriesAndRecoversAfterUnshallow() throws {
    let repo = try TempGitRepo()
    let bare = repo.addOrigin()
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "second"]).isSuccess)
    XCTAssertTrue(repo.git(["push", "-q", "origin", "main"]).isSuccess)
    let headOid = repo.head()

    let shallowDir = TestScratch.caseDir.appendingPathComponent(
      "shallow-store-\(UUID().uuidString)")
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["clone", "-q", "--depth=1", "file://" + bare, shallowDir.path], cwd: repo.dir.path
      ).isSuccess)
    let shallowRoot = GitWorktreeRoot.normalizedPath(shallowDir.path)
    let files = RootFiles(root: shallowRoot)
    pumpMain(until: { files.isResolved && files.repo != nil }, "shallow RootFiles 解決")
    let store = CommitDetailStore(root: shallowRoot, files: files)
    addTeardownBlock { @MainActor in store.invalidate() }

    store.load(headOid)
    pumpMain(
      until: { store.entries[headOid] == .failed(.shallowParentMissing) },
      "浅い境界で shallowParentMissing になる")

    // unshallow 後に reloadIncomplete で回復する。未登録 OID は読み込まれない。
    XCTAssertTrue(
      GitRunner.shared.runSync(["fetch", "-q", "--unshallow"], cwd: shallowDir.path).isSuccess)
    let unregistered = String(repeating: "0", count: 40)
    store.reloadIncomplete([headOid, headOid, unregistered])
    XCTAssertNil(store.entries[unregistered], "未登録 OID は対象外")
    XCTAssertEqual(store.entries[headOid], .loading)
    pumpMain(until: { store.detail(oid: headOid) != nil }, "unshallow 後の再読込で成功する")
    let loadedVersion = store.version

    // .loaded になった OID は reloadIncomplete で再読込されない。
    store.reloadIncomplete([headOid])
    XCTAssertEqual(store.version, loadedVersion)
  }

  /// `invalidate` 後は `load` が無視され、通知も届かない。
  func testInvalidateStopsFutureLoadsAndCallbacks() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()
    let files = repo.files()
    let store = CommitDetailStore(root: repo.root, files: files)
    var settledCount = 0
    store.onEntryDidSettle = { _, _ in settledCount += 1 }

    store.invalidate()
    store.load(oid)
    XCTAssertNil(store.entries[oid])
    XCTAssertEqual(settledCount, 0)
  }
}
