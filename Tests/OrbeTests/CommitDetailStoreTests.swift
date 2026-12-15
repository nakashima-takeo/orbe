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

    XCTAssertFalse(files.isResolved, "前提: RootFiles はまだ解決前")
    store.load(oid)
    XCTAssertEqual(store.entries[oid], .loading)
    pumpMain(until: { store.detail(oid: oid) != nil }, "RootFiles 解決後に詳細が確定する")
    XCTAssertEqual(store.detail(oid: oid)?.subject, "init")
  }

  /// `RootFiles` が未解決待ちから非同期に管理外（`repo == nil`）として解決したときも、`.loading` のまま残らず `.failed(.failed)` で確定する。
  func testLoadBeforeRootFilesResolvesFailsWhenGitOpenReturnsNil() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("broken-git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // `.git` ファイルだけ置いて非同期の `GitRepo.open` を走らせ、無効な gitdir として nil で解決させる。
    try Data("gitdir: /nonexistent/orbe-test-gitdir\n".utf8).write(
      to: dir.appendingPathComponent(".git"))
    let root = GitWorktreeRoot.normalizedPath(dir.path)
    let files = RootFiles(root: root)
    let store = CommitDetailStore(root: root, files: files)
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

  /// 待機中は `RootFiles` を握らず、`isLive = false` で解決待ちの `RootFiles` も即手放し、`isLive = true` で再開できる。
  func testDoesNotRetainRootFilesWhenIdleAndReleasesWaitingFilesWhenNotLive() throws {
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
    pumpMain(until: { idleService == nil }, "待機中の CommitDetailStore は RootFiles を保持しない")

    weak var waitingService: RootFiles?
    autoreleasepool {
      store.isLive = true
      store.load(oid)
      waitingService = RootFiles.shared(for: repo.root)
      XCTAssertNotNil(waitingService, "前提: 未解決待ちの間は CommitDetailStore が RootFiles を保持する")
      XCTAssertEqual(store.entries[oid], .loading)
      store.isLive = false
    }
    pumpMain(until: { waitingService == nil }, "isLive = false で解決待ちの RootFiles を手放す")

    store.isLive = true
    pumpMain(until: { store.detail(oid: oid) != nil }, "isLive = true で未解決の読み込みを再開して完了する")
    weak var afterLoadService: RootFiles?
    autoreleasepool {
      let strong = RootFiles.shared(for: repo.root)
      afterLoadService = strong
      XCTAssertNotNil(afterLoadService)
    }
    pumpMain(until: { afterLoadService == nil }, "読み込み完了後も RootFiles を保持し続けない")
  }

  /// 進行中 `.loading` への `reloadIncomplete` は新世代で再起動し、後から到着する古い世代の失敗応答は
  /// 世代番号で破棄されて `.loaded` キャッシュを壊さない。
  func testReloadIncompleteRestartsInFlightLoadingAndDropsStaleGenerationResponse() throws {
    let gate = try makeGatedPartialClone()
    let files = RootFiles(root: gate.root)
    pumpMain(until: { files.isResolved && files.repo != nil }, "partial clone RootFiles 解決")

    let store = CommitDetailStore(root: gate.root, files: files)
    let probeStore = CommitDetailStore(root: gate.root, files: files)
    addTeardownBlock { @MainActor in
      gate.releaseAll()
      store.invalidate()
      probeStore.invalidate()
    }

    var settled: [CommitDetailStore.Entry] = []
    store.onEntryDidSettle = { _, entry in settled.append(entry) }

    // 第 1 世代の読み込みを開始して upload-pack 待機で止める。
    store.load(gate.oid)
    XCTAssertEqual(store.entries[gate.oid], .loading)
    pumpMain(until: { FileManager.default.fileExists(atPath: gate.started1) }, "第 1 世代が待機に入る")
    let firstDiffTreePid = try XCTUnwrap(
      pid_t(
        String(contentsOfFile: gate.started1, encoding: .utf8)
          .trimmingCharacters(in: .whitespacesAndNewlines)))

    // 対照ストアも同じく待機させ、第 1 世代解放後に別経路の失敗応答が main へ届く時点を作る。
    probeStore.load(gate.oid)
    pumpMain(until: { FileManager.default.fileExists(atPath: gate.started2) }, "対照ストアが待機に入る")

    // 第 1 世代が進行中のまま本物の upload-pack を有効化し、reloadIncomplete で第 2 世代を先に成功させる。
    FileManager.default.createFile(atPath: gate.useReal, contents: Data())
    store.reloadIncomplete([gate.oid])
    pumpMain(
      until: { store.detail(oid: gate.oid) != nil },
      "進行中 .loading に対する reloadIncomplete が新世代を起動して成功する")
    XCTAssertEqual(store.detail(oid: gate.oid)?.files.map(\.path), ["a.txt"])
    XCTAssertEqual(settled.count, 1)

    // 第 1 世代を失敗終了させてプロセス終了を待ち、続いて対照ストアも解放して main 配送を通す。
    FileManager.default.createFile(atPath: gate.sentinel1, contents: Data())
    pumpMain(until: { kill(firstDiffTreePid, 0) != 0 }, "第 1 世代の diff-tree プロセスが終了する")
    FileManager.default.createFile(atPath: gate.sentinel2, contents: Data())
    pumpMain(
      until: { probeStore.entries[gate.oid] == .failed(.failed) },
      "対: 世代が進んでいない対照ストアでは同じ失敗応答が .failed(.failed) を確定させる")
    nextTurn()

    XCTAssertEqual(
      store.detail(oid: gate.oid)?.files.map(\.path), ["a.txt"],
      "遅れて到着した第 1 世代の失敗応答は世代番号で破棄され .loaded を壊さない")
    XCTAssertEqual(settled.count, 1, "古い世代の応答で onEntryDidSettle が再発火しない")
  }

  private struct GatedPartialClone {
    let root: String
    let oid: String
    let wrapper: String
    let useReal: String
    let started1: String
    let started2: String
    let sentinel1: String
    let sentinel2: String

    func releaseAll() {
      FileManager.default.createFile(atPath: sentinel1, contents: Data())
      FileManager.default.createFile(atPath: sentinel2, contents: Data())
    }
  }

  private func makeGatedPartialClone() throws -> GatedPartialClone {
    let workDir = TestScratch.caseDir.appendingPathComponent("gen-store-\(UUID().uuidString)")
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
    let oid = GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: seedDir.path)
      .stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(
      GitRunner.shared.runSync(["remote", "add", "origin", bareDir.path], cwd: seedDir.path)
        .isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(["push", "-q", "origin", "main"], cwd: seedDir.path).isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        [
          "clone", "-q", "--no-checkout", "--filter=blob:none", "file://" + bareDir.path,
          cloneDir.path,
        ],
        cwd: workDir.path
      ).isSuccess)

    let gate = try writeUploadPackGateScript(
      in: workDir, cloneRoot: GitWorktreeRoot.normalizedPath(cloneDir.path), oid: oid)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["config", "remote.origin.uploadpack", gate.wrapper], cwd: cloneDir.path
      ).isSuccess)
    return gate
  }

  private func writeUploadPackGateScript(
    in workDir: URL, cloneRoot: String, oid: String
  ) throws -> GatedPartialClone {
    let useReal = workDir.appendingPathComponent("use-real").path
    let slot1Lock = workDir.appendingPathComponent("slot1-lock").path
    let started1 = workDir.appendingPathComponent("started-1").path
    let started2 = workDir.appendingPathComponent("started-2").path
    let sentinel1 = workDir.appendingPathComponent("sentinel-1").path
    let sentinel2 = workDir.appendingPathComponent("sentinel-2").path
    let wrapper = workDir.appendingPathComponent("uploadpack.sh").path
    let script = """
      #!/bin/sh
      [ -n "$ORBE_UPLOADPACK_PRIME" ] && exit 0
      if [ -f "\(useReal)" ]; then
        exec /usr/bin/git upload-pack "$@"
      fi
      grandparent=$(ps -o ppid= -p "$PPID" | tr -d ' ')
      if mkdir "\(slot1Lock)" 2>/dev/null; then
        started="\(started1)"; sentinel="\(sentinel1)"
      else
        started="\(started2)"; sentinel="\(sentinel2)"
      fi
      printf '%s\\n' "$grandparent" > "${started}.tmp" && mv "${started}.tmp" "$started"
      end=$(( $(date +%s) + 60 ))
      while [ ! -f "$sentinel" ] && [ -d "\(workDir.path)" ] && [ "$(date +%s)" -lt "$end" ]; do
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
    return GatedPartialClone(
      root: cloneRoot, oid: oid, wrapper: wrapper, useReal: useReal,
      started1: started1, started2: started2, sentinel1: sentinel1, sentinel2: sentinel2)
  }
}
