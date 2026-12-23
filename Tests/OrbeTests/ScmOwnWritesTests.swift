import CryptoKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `ScmOwnWrites` の部分操作（単一パス統一）と連続コミット整合、`SourceControl` の操作の列と重なる操作の拒否のテスト。
///
/// 壊れると何が起きるか。リネームや実行権限変更が残るファイルの部分解除直後のコミットで `.contentMismatch` になる、
/// 意図しない自動 `add -A` で無関係ファイルまでコミットされる、部分破棄でゴミ箱へ移したファイルが `stagingFirst` に残る、
/// 同じ worktree でネット操作が重なる、push と並んで amend・取り消しが走り、push したコミットを書き換える。
@MainActor
final class ScmOwnWritesTests: OrbeTestCase {
  private func scratchControl() -> SourceControl {
    SourceControl.shared(
      for: GitWorktreeRoot.normalizedPath(evenIfMissing: TestScratch.caseDir.path))
  }

  /// ステージ済みリネーム（`R.` / `RM`）や実行権限変更（`100755`）が残存する状態で `partialUnstage(path)` を記録したとき、
  /// `originalPath` の `staged` 版を保ちつつ `path` のみ `unknown` へ移し、残存差分がある場合も HEAD と一致して
  /// `differing` から消滅した場合（`staged` 空の単一パス含む）も `matches` が通り、`stagingFirst` は空になる。
  func testPartialUnstagePreservesOriginalPathAndAllowsRemainingOrClearedDiff() throws {
    let statusText =
      [
        "# branch.oid 1111111111111111111111111111111111111111",
        "# branch.head main",
        "2 RM N... 100644 100755 100755 aaaa bbbb R100 new.sh",
        "old.sh",
        "1 .M N... 100644 100644 100644 cccc cccc other.txt",
      ].joined(separator: "\0") + "\0"
    let status = GitStatus.parse(Data(statusText.utf8))
    let changes = ScmChanges.build(status)
    let control = scratchControl()
    let op = try XCTUnwrap(control.enqueue(.unstage, .unstage))
    defer { control.finish(op, .cancelled) }

    var writes = ScmOwnWrites()
    writes.record(.partialUnstage("new.sh"), op)

    let content = writes.content(changes)
    XCTAssertEqual(content.staged["old.sh"], .absent, "リネーム元パスの staged 版を壊さない")
    XCTAssertNil(content.staged["new.sh"], "対象パスは staged から外れて unknown へ移る")
    XCTAssertEqual(content.unknown, ["new.sh"])
    XCTAssertTrue(content.stagingFirst.isEmpty, "hasStaged 維持により意図しない自動 add -A を起こさない")
    XCTAssertTrue(
      content.matches(["old.sh": .absent, "new.sh": .entry(mode: "100755", object: "aaaa")]))
    XCTAssertTrue(content.matches(["old.sh": .absent]), "path が HEAD と一致して消えても matches が通る")

    // 失敗で終わったら元の staged 版を維持して unknown へ入れない（外部変更の素通りを防ぐ）。
    writes.firstStepDidFinish(op, .failed, status: status, seesStatus: false)
    let afterFail = writes.content(changes)
    XCTAssertEqual(afterFail.staged["old.sh"], .absent)
    XCTAssertEqual(afterFail.staged["new.sh"], .entry(mode: "100755", object: "bbbb"))
    XCTAssertTrue(afterFail.unknown.isEmpty)
    XCTAssertTrue(afterFail.stagingFirst.isEmpty)
    XCTAssertFalse(
      afterFail.matches(["old.sh": .absent, "new.sh": .entry(mode: "100755", object: "eeee")]),
      "外部で別版へ書き換わった index は matches で拒否される")
    XCTAssertTrue(writes.hasFailedPartialIndexWrite)
    writes.statusDidArrive()
    writes.rowsDidApply(builtFrom: writes.statusNumber)
    XCTAssertFalse(writes.hasFailedPartialIndexWrite, "最新 status が行へ反映されれば解除")

    // staged が 1 件のみのファイルでも unknown 単独で hasStaged を保ち、differing 空でも matches が通る
    let singleText =
      [
        "# branch.oid 1111111111111111111111111111111111111111",
        "# branch.head main",
        "1 M. N... 100644 100644 100644 aaaa bbbb a.txt",
        "1 .M N... 100644 100644 100644 cccc cccc b.txt",
      ].joined(separator: "\0") + "\0"
    var singleWrites = ScmOwnWrites()
    singleWrites.record(.partialUnstage("a.txt"), op)
    let singleStatus = GitStatus.parse(Data(singleText.utf8))
    let singleContent = singleWrites.content(ScmChanges.build(singleStatus))
    XCTAssertTrue(singleContent.staged.isEmpty)
    XCTAssertTrue(singleContent.stagingFirst.isEmpty)
    XCTAssertTrue(singleContent.matches([:]))
  }

  /// `partialStage(path)` は単一パスだけ `staged` から外して `unknown` へ移し、`originalPath` と `committable` には触れない。
  func testPartialStageRecordsSinglePathWithoutTouchingCommittableOrOriginalPath() throws {
    let statusText =
      [
        "# branch.oid 1111111111111111111111111111111111111111",
        "# branch.head main",
        "2 RM N... 100644 100644 100644 aaaa bbbb R100 new.txt",
        "old.txt",
        "1 .M N... 100644 100644 100644 cccc cccc other.txt",
      ].joined(separator: "\0") + "\0"
    let changes = ScmChanges.build(GitStatus.parse(Data(statusText.utf8)))
    let control = scratchControl()
    let stageOp = try XCTUnwrap(control.enqueue(.stage, .stage))
    let commitOp = try XCTUnwrap(control.enqueue(.commit, .commit))
    defer {
      control.finish(stageOp, .cancelled)
      control.finish(commitOp, .cancelled)
    }

    var writes = ScmOwnWrites()
    writes.record(.partialStage("new.txt"), stageOp)
    let afterStage = writes.content(changes)
    XCTAssertEqual(afterStage.staged["old.txt"], .absent, "originalPath の staged 版を壊さない")
    XCTAssertNil(afterStage.staged["new.txt"], "対象パスの既存 staged 版を外して unknown へ移す")
    XCTAssertEqual(afterStage.unknown, ["new.txt"])
    XCTAssertTrue(afterStage.stagingFirst.isEmpty)

    // 部分ステージ分をコミットした後も未ステージ残存分（committable）は失われず、次のコミット対象に残る
    writes.record(.commit(stagingFirst: []), commitOp)
    let afterCommit = writes.content(changes)
    XCTAssertEqual(
      Set(afterCommit.stagingFirst.map(\.path)), ["new.txt", "other.txt"],
      "partialStage は committable[path] を消さないため、部分コミット後も未ステージ残存分が対象に残る")

    // 部分ステージ失敗時は unknown へ入れず元の staged 照合を維持し、最新 status 反映まで hasFailedPartialIndexWrite が立つ。
    var failedStageWrites = ScmOwnWrites()
    let failOp = try XCTUnwrap(control.enqueue(.stage, .stage))
    defer { control.finish(failOp, .cancelled) }
    failedStageWrites.record(.partialStage("new.txt"), failOp)
    XCTAssertFalse(failedStageWrites.hasFailedPartialIndexWrite)
    failedStageWrites.firstStepDidFinish(failOp, .failed, status: nil, seesStatus: false)
    XCTAssertTrue(failedStageWrites.hasFailedPartialIndexWrite)
    let afterFailStage = failedStageWrites.content(changes)
    XCTAssertEqual(afterFailStage.staged["new.txt"], .entry(mode: "100644", object: "bbbb"))
    XCTAssertTrue(afterFailStage.unknown.isEmpty)
    failedStageWrites.statusDidArrive()
    failedStageWrites.rowsDidApply(builtFrom: failedStageWrites.statusNumber)
    XCTAssertFalse(failedStageWrites.hasFailedPartialIndexWrite, "最新 status が行へ反映されれば解除")
  }

  /// `partialDiscard(path, trashesFile:)` は `trashesFile == true` かつ成功（または実行中）時のみ `committable[path]` を除去し、
  /// 失敗時は残す。`trashesFile == false` では成功・失敗とも `committable` と `unknown` のどちらにも触れない。
  func testPartialDiscardUpdatesCommittableOnlyWhenTrashingAndSucceeded() throws {
    let statusText =
      [
        "# branch.oid 1111111111111111111111111111111111111111",
        "# branch.head main",
        "? trash.txt",
        "1 .M N... 100644 100644 100644 aaaa aaaa keep.txt",
      ].joined(separator: "\0") + "\0"
    let status = GitStatus.parse(Data(statusText.utf8))
    let changes = ScmChanges.build(status)
    let control = scratchControl()
    let op1 = try XCTUnwrap(control.enqueue(.discard, .discard))
    let op2 = try XCTUnwrap(control.enqueue(.discard, .discard))
    let op3 = try XCTUnwrap(control.enqueue(.discard, .discard))
    defer {
      control.finish(op1, .cancelled)
      control.finish(op2, .cancelled)
      control.finish(op3, .cancelled)
    }

    // 1. trashesFile == true: 実行中・成功時は committable から除かれ、unknown へは入らない
    var trashWrites = ScmOwnWrites()
    trashWrites.record(.partialDiscard("trash.txt", trashesFile: true), op1)
    let whileRunning = trashWrites.content(changes)
    XCTAssertTrue(whileRunning.unknown.isEmpty)
    XCTAssertEqual(Set(whileRunning.stagingFirst.map(\.path)), ["keep.txt"])

    trashWrites.firstStepDidFinish(op1, .passed, status: status, seesStatus: false)
    let afterPassed = trashWrites.content(changes)
    XCTAssertTrue(afterPassed.unknown.isEmpty)
    XCTAssertEqual(Set(afterPassed.stagingFirst.map(\.path)), ["keep.txt"])

    // 2. trashesFile == true でも失敗時は committable に残る
    var failedTrashWrites = ScmOwnWrites()
    failedTrashWrites.record(.partialDiscard("trash.txt", trashesFile: true), op2)
    failedTrashWrites.firstStepDidFinish(op2, .failed, status: status, seesStatus: false)
    let afterFailed = failedTrashWrites.content(changes)
    XCTAssertTrue(afterFailed.unknown.isEmpty)
    XCTAssertEqual(Set(afterFailed.stagingFirst.map(\.path)), ["trash.txt", "keep.txt"])

    // 3. trashesFile == false: 実行中・成功・失敗のいずれも committable と unknown に触れない
    var rewriteWrites = ScmOwnWrites()
    rewriteWrites.record(.partialDiscard("keep.txt", trashesFile: false), op3)
    XCTAssertEqual(
      Set(rewriteWrites.content(changes).stagingFirst.map(\.path)), ["trash.txt", "keep.txt"])
    XCTAssertTrue(rewriteWrites.content(changes).unknown.isEmpty)

    rewriteWrites.firstStepDidFinish(op3, .passed, status: status, seesStatus: false)
    XCTAssertEqual(
      Set(rewriteWrites.content(changes).stagingFirst.map(\.path)), ["trash.txt", "keep.txt"])
    XCTAssertTrue(rewriteWrites.content(changes).unknown.isEmpty)

    // 失敗時も不変
    var rewriteFailWrites = ScmOwnWrites()
    let op4 = try XCTUnwrap(control.enqueue(.discard, .discard))
    defer { control.finish(op4, .cancelled) }
    rewriteFailWrites.record(.partialDiscard("keep.txt", trashesFile: false), op4)
    rewriteFailWrites.firstStepDidFinish(op4, .failed, status: status, seesStatus: false)
    XCTAssertEqual(
      Set(rewriteFailWrites.content(changes).stagingFirst.map(\.path)), ["trash.txt", "keep.txt"])
    XCTAssertTrue(rewriteFailWrites.content(changes).unknown.isEmpty)
  }

  /// 操作の列にある操作と重なる操作は、始めずに拒否して失敗の文で知らせる——ボタンの可否に頼らない（メニューを開いている間に
  /// 別の窓で始まった場合などに、すり抜ける）。ネット操作（コミットしてプッシュは、コミットの段の間も）が列にある間はネット操作と
  /// amend・取り消しを、HEAD の書き換えが列にある間はプッシュと公開を拒否する。書き換えの後に順番どおり走る同期は拒否しない。
  func testOperationsThatOverlapAQueuedOneAreRefused() throws {
    let control = scratchControl()
    let refused = { (kind: SourceControl.Kind, cause: SourceControl.FailureCause) in
      SourceControl.Failure(kind: kind, cause: cause)
    }
    let network = try XCTUnwrap(control.enqueue(.commitAndPush, .commit))
    control.fetch()
    XCTAssertEqual(control.failure, refused(.fetch, .networkBusy))
    control.amend(.staged())
    XCTAssertEqual(control.failure, refused(.amend, .rewriteDuringNetwork))
    control.undoLastCommit(.movedByOwnWrite)
    XCTAssertEqual(control.failure, refused(.undo, .rewriteDuringNetwork))
    XCTAssertEqual(control.operations.map(\.kind), [.commitAndPush])
    control.finish(network, .cancelled)

    let rewrite = try XCTUnwrap(control.enqueue(.amend, .amend))
    control.push()
    XCTAssertEqual(control.failure, refused(.push, .pushDuringRewrite))
    control.publish()
    XCTAssertEqual(control.failure, refused(.publish, .pushDuringRewrite))
    control.sync()
    XCTAssertNil(control.failure, "同期は拒否しない")
    XCTAssertEqual(control.operations.map(\.kind), [.amend, .sync])
    control.finish(rewrite, .cancelled)
    pumpMain(until: { control.operations.isEmpty }, "同期は git 管理外の根なので git を起動せずに終わる")
  }

  /// 実 git で `RM`（リネーム＋実行権限変更）の本文変更を部分解除した直後に連続コミットしても、
  /// `contentMismatch` や意図しない自動 `add -A` が起きずリネームと実行権限変更だけがコミットされる。
  func testRealGitPartialUnstageOnRenamedExecutableThenImmediateCommit() throws {
    let repo = try TempGitRepo()
    try repo.write("script.sh", "line1\nline2\nline3\n")
    XCTAssertTrue(repo.git(["add", "script.sh"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "init script"]).isSuccess)
    XCTAssertTrue(repo.git(["mv", "script.sh", "run.sh"]).isSuccess)
    try repo.write("run.sh", "line1\nCHANGED\nline3\n")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: repo.url("run.sh").path)
    XCTAssertTrue(repo.git(["add", "run.sh"]).isSuccess)
    try repo.write("unrelated.txt", "keep unstaged\n")

    let panel = ScmPanel(root: repo.root)
    panel.isLive = true
    panel.isShown = true
    defer {
      panel.isShown = false
      panel.isLive = false
    }
    pumpMain(
      until: { panel.changes.staged.map(\.path) == ["run.sh"] && panel.changes.changes.count == 1 },
      "RM と未追跡ファイルが揃う")

    let headOid = repo.git(["rev-parse", "HEAD:script.sh"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let indexOid = repo.git(["rev-parse", ":run.sh"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

    // 本文変更（1 行目）だけを部分解除し、直後にコミットする（リネームと 100755 は index に残る）
    panel.unstagePartial(
      GitPartialUnstage(
        path: "run.sh", originalPath: "script.sh", expectedHead: .blob(oid: headOid),
        expectedIndex: .blob(oid: indexOid), selection: .init(oldLines: [1], newLines: [1])))
    panel.control.message = "rename and chmod only"
    panel.commitSnapshot().commit()
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "部分解除と連続コミット")

    XCTAssertNil(panel.control.failure, "連続コミットが contentMismatch で落ちない")
    XCTAssertEqual(
      repo.git(["show", "HEAD:run.sh"]).stdoutText, "line1\nline2\nline3\n",
      "本文変更は解除されリネーム元の中身でコミットされる")
    XCTAssertEqual(
      repo.git(["ls-tree", "HEAD", "run.sh"]).stdoutText.prefix(6), "100755",
      "実行権限 100755 の変更はコミットに含まれる")
    XCTAssertTrue(
      repo.git(["status", "--porcelain"]).stdoutText.contains("?? unrelated.txt"),
      "意図しない自動 add -A で無関係ファイルがコミットされない")
  }

  /// 実 git で未追跡ファイルの全行部分破棄（ゴミ箱行き）直後に連続コミットしても、`committable` から正しく抜けて
  /// 残りの変更ファイルだけがコミットされる。
  func testRealGitPartialDiscardTrashThenImmediateCommit() throws {
    let repo = try TempGitRepo()
    try repo.write("keep.txt", "k1\n")
    XCTAssertTrue(repo.git(["add", "keep.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "init"]).isSuccess)
    try repo.write("keep.txt", "K2\n")
    let trashData = Data("temp\n".utf8)
    try trashData.write(to: repo.url("trash.txt"))

    let panel = ScmPanel(root: repo.root)
    panel.isLive = true
    panel.isShown = true
    defer {
      panel.isShown = false
      panel.isLive = false
    }
    pumpMain(
      until: { Set(panel.changes.changes.map(\.path)) == ["keep.txt", "trash.txt"] },
      "2 ファイルの変更検知")

    let digest = Data(SHA256.hash(data: trashData))
    panel.discardPartial(
      GitPartialDiscard(
        path: "trash.txt", expectedIndex: .absent, expectedWorktree: .digest(digest),
        selection: .init(newLines: [0])),
      trashesFile: true)
    panel.control.message = "commit keep only"
    panel.commitSnapshot().commit()
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "ゴミ箱破棄と連続コミット")

    XCTAssertNil(panel.control.failure, "ゴミ箱移動後の連続コミットが contentMismatch で落ちない")
    XCTAssertEqual(repo.git(["show", "HEAD:keep.txt"]).stdoutText, "K2\n")
    XCTAssertFalse(repo.git(["ls-tree", "HEAD", "trash.txt"]).stdoutText.contains("trash.txt"))
  }
}
