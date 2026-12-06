import CryptoKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 根のサービス経由の部分ステージ・解除・破棄（実 git）——直列キュー（FIFO）・止める手・
/// 完了時点での最新 status・版スナップショット連携・管理外ルートの拒否。
extension RootFilesWritesTests {
  func testPartialStageUnstageAndDiscardFlowThroughRootFiles() throws {
    try repo.write("p.txt", "1\n2\n3\n4\n5\n")
    XCTAssertTrue(repo.git(["add", "p.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "p"]).isSuccess)
    try repo.write("p.txt", "1\nTWO\n3\n4\nFIVE\n")

    let files = repo.files()
    let recorder = RootFilesTests.Recorder()
    let indexVer = RootFiles.Version(path: "p.txt", revision: .index)
    let headVer = RootFiles.Version(path: "p.txt", revision: .head)
    files.addObserver(recorder, versions: [indexVer, headVer])
    pumpMain(
      until: {
        files.versionSnapshot(of: indexVer) != nil && files.versionSnapshot(of: headVer) != nil
      }, "版スナップショットの初回取得")

    guard case .text(_, let indexOid) = files.versionSnapshot(of: indexVer),
      case .text(_, let headOid) = files.versionSnapshot(of: headVer)
    else { return XCTFail("版スナップショットは .text を期待") }
    let digest = Data(SHA256.hash(data: try Data(contentsOf: repo.url("p.txt"))))

    // 部分ステージ: 完了時点で status は MM（ステージ済み＋未ステージ）へ追いついている。
    let staged = finish(files) {
      files.stagePartial(
        GitPartialStage(
          path: "p.txt", expectedIndex: .blob(oid: indexOid),
          expectedWorktree: .digest(digest), selection: .init(oldLines: [1], newLines: [1])),
        completion: $0)
    }
    XCTAssertNil(staged.failure)
    XCTAssertEqual(
      staged.statusAtCompletion?.entries["p.txt"],
      GitStatus.Entry(staged: .modified, unstaged: .modified))

    // 版の取り直しを待って、部分破棄（2 つ目のハンク）→ 完了時点で status は M. になる。
    pumpMain(
      until: {
        if case .text("1\nTWO\n3\n4\n5\n", _) = files.versionSnapshot(of: indexVer) { return true }
        return false
      }, "index 版の追従")
    guard case .text(_, let stagedOid) = files.versionSnapshot(of: indexVer) else {
      return XCTFail("更新後の index 版を期待")
    }
    let discarded = finish(files) {
      files.discardPartial(
        GitPartialDiscard(
          path: "p.txt", expectedIndex: .blob(oid: stagedOid),
          expectedWorktree: .digest(digest), selection: .init(oldLines: [4], newLines: [4])),
        completion: $0)
    }
    XCTAssertNil(discarded.failure)
    XCTAssertEqual(
      discarded.statusAtCompletion?.entries["p.txt"],
      GitStatus.Entry(staged: .modified, unstaged: nil))

    // 部分解除 → 完了時点で status は .M になる。
    let unstaged = finish(files) {
      files.unstagePartial(
        GitPartialUnstage(
          path: "p.txt", originalPath: nil, expectedHead: .blob(oid: headOid),
          expectedIndex: .blob(oid: stagedOid), selection: .init(oldLines: [1], newLines: [1])),
        completion: $0)
    }
    XCTAssertNil(unstaged.failure)
    XCTAssertEqual(
      unstaged.statusAtCompletion?.entries["p.txt"],
      GitStatus.Entry(staged: nil, unstaged: .modified))
  }

  /// 複数書き込みが投げた順に直列化（FIFO）され、順番待ちのキャンセルは前段を待たずに返り、
  /// 実行中のキャンセルも `index.lock` を残さず後続へ進む。
  func testPartialWritesSerializeFIFOAndRespectQueuedAndRunningCancel() throws {
    let slow = try makeSlowPartialFixture()
    defer { slow.fixture.release() }
    let files = slow.files

    var events: [String] = []
    let first = WriteOutcome(files)
    let firstWrite = files.stagePartial(slow.xReq) {
      events.append("first-done")
      first.receive($0)
    }
    firstWrite.whenStarted { events.append("first-start") }
    XCTAssertTrue(slow.fixture.pumpUntilHung(), "前提: 1 件目が clean filter で止まっている")

    let cancelled = WriteOutcome(files)
    let queuedToCancel = files.stagePartial(slow.bReq) {
      events.append("cancelled-done")
      cancelled.receive($0)
    }
    let second = WriteOutcome(files)
    let secondWrite = files.stagePartial(slow.bReq) {
      events.append("second-done")
      second.receive($0)
    }
    secondWrite.whenStarted { events.append("second-start") }

    // 順番待ちをキャンセルすると 1 件目の完了を待たず即座に .cancelled で返り、2 件目はまだ開始しない。
    queuedToCancel.cancel()
    pumpMain(until: { cancelled.finished }, "順番待ちキャンセル")
    XCTAssertEqual(cancelled.failure, .cancelled)
    XCTAssertFalse(first.finished)
    XCTAssertFalse(events.contains("second-start"), "1 件目の実行中は 2 件目が開始しない")

    // 1 件目を完走させると、1 件目の後で 2 件目が FIFO 順で開始・完了する。
    slow.fixture.release()
    pumpMain(until: { first.finished && second.finished }, timeout: 20, "1・2 件目の FIFO 完了")
    XCTAssertNil(first.failure)
    XCTAssertNil(second.failure)
    XCTAssertEqual(second.statusAtCompletion?.entries["x.slow"]?.staged, .added)
    XCTAssertEqual(second.statusAtCompletion?.entries["b.txt"]?.staged, .modified)
    XCTAssertEqual(
      events.filter { $0 == "first-start" || $0 == "second-start" },
      ["first-start", "second-start"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: files.root + "/.git/index.lock"))
  }

  /// 実行中の部分ステージを止めると `.cancelled` で返り、後続の書き込みが `index.lock` に阻まれず完了する。
  func testCancellingRunningPartialWriteUnblocksQueuedWriteWithoutIndexLock() throws {
    let slow = try makeSlowPartialFixture()
    defer { slow.fixture.release() }

    let first = WriteOutcome(slow.files)
    let runningWrite = slow.files.stagePartial(slow.xReq, completion: first.receive)
    XCTAssertTrue(slow.fixture.pumpUntilHung(), "前提: 実行中書き込みが clean filter で止まっている")

    let next = WriteOutcome(slow.files)
    _ = slow.files.stagePartial(slow.bReq, completion: next.receive)

    runningWrite.cancel()
    pumpMain(until: { first.finished && next.finished }, timeout: 20, "実行中キャンセルと後続完了")
    XCTAssertEqual(first.failure, .cancelled)
    XCTAssertNil(next.failure)
    XCTAssertEqual(next.statusAtCompletion?.entries["b.txt"]?.staged, .modified)
    XCTAssertFalse(FileManager.default.fileExists(atPath: slow.files.root + "/.git/index.lock"))
  }

  func testPartialWritesRefuseUnmanagedRoot() throws {
    let outside = TestScratch.caseDir.appendingPathComponent("plain-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let unmanaged = RootFiles(root: GitWorktreeRoot.normalizedPath(outside.path))
    pumpMain(until: { unmanaged.isResolved })
    XCTAssertEqual(
      finish(unmanaged) {
        unmanaged.stagePartial(
          GitPartialStage(
            path: "a.txt", expectedIndex: .absent, expectedWorktree: .absent, selection: .init()),
          completion: $0)
      }.failure,
      .notManaged)
    XCTAssertEqual(
      finish(unmanaged) {
        unmanaged.unstagePartial(
          GitPartialUnstage(
            path: "a.txt", originalPath: nil, expectedHead: .absent, expectedIndex: .absent,
            selection: .init()),
          completion: $0)
      }.failure,
      .notManaged)
    XCTAssertEqual(
      finish(unmanaged) {
        unmanaged.discardPartial(
          GitPartialDiscard(
            path: "a.txt", expectedIndex: .absent, expectedWorktree: .absent, selection: .init()),
          completion: $0)
      }.failure,
      .notManaged)
  }

  private struct SlowPartialFixture {
    let fixture: GitHangFixture
    let files: RootFiles
    let xReq: GitPartialStage
    let bReq: GitPartialStage
  }

  private func makeSlowPartialFixture() throws -> SlowPartialFixture {
    let fixture = try GitHangFixture()
    let clean = try fixture.installScript("hang-clean.sh", body: fixture.waitingBody + "\ncat")
    let root = GitWorktreeRoot.normalizedPath(fixture.root)
    try Data("*.slow filter=slow\n".utf8).write(
      to: URL(fileURLWithPath: root + "/.gitattributes"))
    try Data("1\n2\n".utf8).write(to: URL(fileURLWithPath: root + "/b.txt"))
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(fixture.git(["commit", "-qm", "init"]).isSuccess)
    XCTAssertTrue(fixture.git(["config", "filter.slow.clean", clean]).isSuccess)

    // 未追跡の x.slow は `git status` が clean フィルタを踏まず、`stagePartial` の `hash-object` だけが踏む。
    let bOid = fixture.git(["rev-parse", ":b.txt"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let xBytes = Data("X\ny\n".utf8)
    let bBytes = Data("ONE\n2\n".utf8)
    try xBytes.write(to: URL(fileURLWithPath: root + "/x.slow"))
    try bBytes.write(to: URL(fileURLWithPath: root + "/b.txt"))
    let xReq = GitPartialStage(
      path: "x.slow", expectedIndex: .absent,
      expectedWorktree: .digest(Data(SHA256.hash(data: xBytes))),
      selection: .init(newLines: [0]))
    let bReq = GitPartialStage(
      path: "b.txt", expectedIndex: .blob(oid: bOid),
      expectedWorktree: .digest(Data(SHA256.hash(data: bBytes))),
      selection: .init(oldLines: [0], newLines: [0]))
    let files = RootFiles(root: root)
    pumpMain(until: { files.status != nil }, "status 初回取得")
    return SlowPartialFixture(fixture: fixture, files: files, xReq: xReq, bReq: bReq)
  }
}
