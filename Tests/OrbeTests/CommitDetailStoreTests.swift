import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class CommitDetailStoreTests: OrbeTestCase {
  private func sampleDetail(oid: String, subject: String = "sample") -> GitCommitDetail {
    GitCommitDetail(
      oid: oid, subject: subject, body: "", author: "t", authoredAt: nil, parents: [],
      files: [
        GitCommitDetail.File(
          path: "a.txt", originalPath: nil, status: .added,
          counts: GitLineCounts(added: 1, deleted: 0), isBinary: false)
      ], totalAdded: 1, totalDeleted: 0)
  }

  func testLoadCachesDetailAndRespectsForce() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()
    let files = repo.files()
    let store = CommitDetailStore(root: repo.root, files: files)
    store.isLive = true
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

    store.load(oid)
    XCTAssertEqual(store.version, firstVersion)
    XCTAssertEqual(settled.count, 1)

    store.load(oid, force: true)
    XCTAssertEqual(store.entries[oid], .loading)
    pumpMain(until: { settled.count == 2 }, "強制再読込が確定する")
    XCTAssertNotNil(store.detail(oid: oid))
  }

  func testLoadBeforeRootFilesResolvesFailsWhenGitOpenReturnsNil() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("broken-git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("gitdir: /nonexistent/orbe-test-gitdir\n".utf8).write(
      to: dir.appendingPathComponent(".git"))
    let root = GitWorktreeRoot.normalizedPath(dir.path)
    let files = RootFiles(root: root)
    let store = CommitDetailStore(root: root, files: files)
    store.isLive = true
    addTeardownBlock { @MainActor in store.invalidate() }

    var settled: [(String, CommitDetailStore.Entry)] = []
    store.onEntryDidSettle = { settled.append(($0, $1)) }

    XCTAssertFalse(files.isResolved, "前提: .git が存在するため非同期解決待ち")
    store.load("deadbeef")
    XCTAssertEqual(store.entries["deadbeef"], .loading)
    pumpMain(
      until: { files.isResolved && store.entries["deadbeef"] == .failed(.failed) },
      "非同期解決で repo == nil になると .failed(.failed) で確定する")
    XCTAssertEqual(settled.count, 1)
  }

  func testNonGitDirectoryFailsImmediately() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("plain-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let root = GitWorktreeRoot.normalizedPath(dir.path)
    let files = RootFiles(root: root)
    let store = CommitDetailStore(root: root, files: files)
    store.isLive = true
    addTeardownBlock { @MainActor in store.invalidate() }

    store.load("1234567")
    XCTAssertEqual(store.entries["1234567"], .failed(.failed))
  }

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
    store.isLive = true
    addTeardownBlock { @MainActor in store.invalidate() }

    store.load(headOid)
    pumpMain(
      until: { store.entries[headOid] == .failed(.shallowParentMissing) },
      "浅い境界で shallowParentMissing になる")

    XCTAssertTrue(
      GitRunner.shared.runSync(["fetch", "-q", "--unshallow"], cwd: shallowDir.path).isSuccess)
    let unregistered = String(repeating: "0", count: 40)
    store.reloadIncomplete([headOid, headOid, unregistered])
    XCTAssertNil(store.entries[unregistered], "未登録 OID は対象外")
    XCTAssertEqual(store.entries[headOid], .loading)
    pumpMain(until: { store.detail(oid: headOid) != nil }, "unshallow 後の再読込で成功する")
    let loadedVersion = store.version

    store.reloadIncomplete([headOid])
    XCTAssertEqual(store.version, loadedVersion)
  }

  func testDoesNotRetainRootFilesWhenIdleOrNotLiveAndReleasesSynchronously() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()
    let store = CommitDetailStore(root: repo.root)
    addTeardownBlock { @MainActor in store.invalidate() }

    weak var idleService: RootFiles?
    autoreleasepool {
      let strong = RootFiles.shared(for: repo.root)
      idleService = strong
      XCTAssertNotNil(idleService)
    }
    XCTAssertNil(idleService, "待機中の CommitDetailStore は RootFiles を保持しない")

    weak var notLiveService: RootFiles?
    autoreleasepool {
      store.load(oid)
      XCTAssertEqual(store.entries[oid], .loading)
      XCTAssertNil(store.detail(oid: oid))
      let strong = RootFiles.shared(for: repo.root)
      notLiveService = strong
      XCTAssertNotNil(notLiveService)
    }
    XCTAssertNil(notLiveService, "isLive == false の load は RootFiles を保持・観測しない")

    weak var waitingService: RootFiles?
    autoreleasepool {
      store.isLive = true
      waitingService = RootFiles.shared(for: repo.root)
      XCTAssertNotNil(waitingService, "前提: 未解決待ちの間は CommitDetailStore が RootFiles を保持する")
      XCTAssertEqual(store.entries[oid], .loading)
      store.isLive = false
    }
    XCTAssertNil(waitingService, "isLive = false で解決待ちの RootFiles を同期的に即手放す")
    XCTAssertEqual(store.entries[oid], .loading)
    XCTAssertNil(store.detail(oid: oid))

    store.isLive = true
    pumpMain(until: { store.detail(oid: oid) != nil }, "isLive = true で未解決の読み込みを再開して完了する")
    weak var afterLoadService: RootFiles?
    autoreleasepool {
      let strong = RootFiles.shared(for: repo.root)
      afterLoadService = strong
      XCTAssertNotNil(afterLoadService)
    }
    XCTAssertNil(afterLoadService, "読み込み完了後も RootFiles を保持し続けない")
  }

  func testDeterministicHandleCancellationGenerationGuardAndDeduplication() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()
    let files = repo.files()

    struct Call {
      let oid: String
      let handle: GitRunner.Handle
      let completion: (Result<GitCommitDetail, GitCommitDetailFailure>) -> Void
    }
    var calls: [Call] = []
    let store = CommitDetailStore(root: repo.root, files: files) { _, oid, handle, completion in
      calls.append(Call(oid: oid, handle: handle, completion: completion))
    }
    store.isLive = true
    addTeardownBlock { @MainActor in store.invalidate() }

    var settled: [(String, CommitDetailStore.Entry)] = []
    store.onEntryDidSettle = { settled.append(($0, $1)) }

    store.load(oid)
    XCTAssertEqual(calls.count, 1)
    let versionAfterFirst = store.version
    store.load(oid)
    XCTAssertEqual(calls.count, 1, ".loading 中の force: false は再起動しない")
    XCTAssertEqual(store.version, versionAfterFirst)

    let unregistered = String(repeating: "0", count: 40)
    let versionBeforeReload = store.version
    store.reloadIncomplete([oid, oid, unregistered])
    XCTAssertNil(store.entries[unregistered])
    XCTAssertEqual(calls.count, 2, "重複 OID は 1 回だけ起動する")
    XCTAssertEqual(store.version, versionBeforeReload + 1)
    XCTAssertTrue(calls[0].handle.isCancelled, "再起動時に第 1 世代ハンドルがキャンセルされる")
    XCTAssertFalse(calls[1].handle.isCancelled)

    let expected = sampleDetail(oid: oid, subject: "second generation")
    calls[1].completion(.success(expected))
    XCTAssertEqual(store.detail(oid: oid), expected)
    XCTAssertEqual(settled.count, 1)
    let loadedVersion = store.version

    calls[0].completion(.failure(.failed))
    XCTAssertEqual(store.detail(oid: oid), expected, "遅延到着した旧世代応答は .loaded を上書きしない")
    XCTAssertEqual(store.version, loadedVersion)
    XCTAssertEqual(settled.count, 1, "旧世代応答で onEntryDidSettle は再発火しない")

    let oid2 = String(repeating: "2", count: 40)
    store.load(oid2)
    XCTAssertEqual(calls.count, 3)
    calls[2].completion(.failure(.commitMissing))
    XCTAssertEqual(store.entries[oid2], .failed(.commitMissing))
    store.load(oid2)
    XCTAssertEqual(calls.count, 4, ".failed 後の load(force: false) は再試行する")
    XCTAssertEqual(store.entries[oid2], .loading)
    calls[3].completion(.success(sampleDetail(oid: oid2, subject: "retried")))
    XCTAssertEqual(store.detail(oid: oid2)?.subject, "retried")
  }

  func testInvalidateReleasesWaitingFilesCancelsInFlightAndDropsLateResponses() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()

    let waitingStore = CommitDetailStore(root: repo.root)
    weak var waitingService: RootFiles?
    autoreleasepool {
      waitingStore.isLive = true
      waitingStore.load(oid)
      waitingService = RootFiles.shared(for: repo.root)
      XCTAssertNotNil(waitingService, "前提: 未解決待機中は RootFiles を保持")
      waitingStore.invalidate()
    }
    XCTAssertNil(waitingService, "invalidate() は未解決待機中の RootFiles を同期解放する")

    let files = repo.files()
    var activeHandle: GitRunner.Handle?
    var pendingCompletion: ((Result<GitCommitDetail, GitCommitDetailFailure>) -> Void)?
    let store = CommitDetailStore(root: repo.root, files: files) { _, _, handle, completion in
      activeHandle = handle
      pendingCompletion = completion
    }
    store.isLive = true

    var settledCount = 0
    store.onEntryDidSettle = { _, _ in settledCount += 1 }
    store.load(oid)
    let versionBeforeInvalidate = store.version
    XCTAssertEqual(activeHandle?.isCancelled, false)

    store.invalidate()
    XCTAssertEqual(activeHandle?.isCancelled, true, "invalidate() は進行中ハンドルをキャンセルする")

    pendingCompletion?(.success(sampleDetail(oid: oid)))
    XCTAssertEqual(store.entries[oid], .loading, "invalidate() 後の遅延応答は反映されない")
    XCTAssertEqual(store.version, versionBeforeInvalidate)
    XCTAssertEqual(settledCount, 0)

    let another = String(repeating: "a", count: 40)
    store.load(another)
    XCTAssertNil(store.entries[another], "invalidate() 後の load は無視される")
    XCTAssertEqual(settledCount, 0)
  }
}
