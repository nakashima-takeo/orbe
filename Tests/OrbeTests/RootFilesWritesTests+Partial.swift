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

  func testPartialWritesSerializeFIFOAndRespectCancel() throws {
    let fixture = try GitHangFixture()
    let clean = try fixture.installScript("hang-clean.sh", body: fixture.waitingBody + "\ncat")
    defer { fixture.release() }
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
    var order: [String] = []
    let first = WriteOutcome(files)
    let runningWrite = files.stagePartial(xReq) {
      order.append("first")
      first.receive($0)
    }
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: 1 件目の部分ステージが clean filter で止まっている")

    let cancelled = WriteOutcome(files)
    let queuedToCancel = files.stagePartial(bReq) {
      order.append("cancelled")
      cancelled.receive($0)
    }
    let third = WriteOutcome(files)
    _ = files.stagePartial(bReq) {
      order.append("third")
      third.receive($0)
    }

    queuedToCancel.cancel()
    pumpMain(until: { cancelled.finished }, "順番待ちキャンセル")
    XCTAssertEqual(cancelled.failure, .cancelled)
    XCTAssertFalse(first.finished)
    XCTAssertFalse(third.finished)

    runningWrite.cancel()
    pumpMain(until: { first.finished && third.finished }, timeout: 20, "1 件目中断と 3 件目完了")
    XCTAssertEqual(first.failure, .cancelled)
    XCTAssertNil(third.failure)
    XCTAssertEqual(third.statusAtCompletion?.entries["b.txt"]?.staged, .modified)
    XCTAssertFalse(FileManager.default.fileExists(atPath: root + "/.git/index.lock"))
    XCTAssertEqual(order.first, "cancelled")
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
  }
}
