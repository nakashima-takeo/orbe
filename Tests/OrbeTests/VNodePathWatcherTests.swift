import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `VNodePathWatcher` の `kqueue`（`EVFILT_VNODE` + `O_EVTONLY`）単一パス監視と祖先からの段階昇格を守る。
///
/// 壊れると何が起きるか。開きっぱなしの `claude` JSONL への追記や原子的置換による改名、
/// 新規会話で後から作られるタイトルファイルが検知されず、タブ名がターン終了まで／永久に更新されない。
final class VNodePathWatcherTests: OrbeTestCase {
  private let queue = DispatchQueue(label: "dev.orbe.tests.vnode-path-watcher")
  private var watchers: [VNodePathWatcher] = []

  override func tearDown() {
    let active = watchers
    watchers.removeAll()
    queue.sync {
      for watcher in active { watcher.cancel() }
    }
    super.tearDown()
  }

  private func startWatcher(path: String, onChange: @escaping () -> Void) -> VNodePathWatcher {
    let watcher = VNodePathWatcher(targetPath: path, queue: queue, onChange: onChange)
    watchers.append(watcher)
    queue.sync { watcher.start() }
    return watcher
  }

  /// 持続 fd への `close()` 前の追記を検知し、`cancel()` 後の書き込みでは通知しない。
  func testDetectsAppendOnOpenDescriptorAndStopsAfterCancel() throws {
    let file = TestScratch.caseDir.appendingPathComponent("open.jsonl")
    try Data("init\n".utf8).write(to: file)

    var targetCount = 0
    var sentinelCount = 0
    let target = startWatcher(path: file.path) { targetCount += 1 }
    _ = startWatcher(path: file.path) { sentinelCount += 1 }

    let fd = open(file.path, O_WRONLY | O_APPEND)
    XCTAssertGreaterThanOrEqual(fd, 0)
    defer { close(fd) }

    _ = "first\n".withCString { Darwin.write(fd, $0, 6) }
    pumpMain(
      until: { self.queue.sync { targetCount >= 1 && sentinelCount >= 1 } },
      "close() 前の持続 fd write で通知が届く（対の肯定確認）")

    let countBeforeCancel = queue.sync { targetCount }
    let sentinelBefore = queue.sync { sentinelCount }
    queue.sync { target.cancel() }

    _ = "second\n".withCString { Darwin.write(fd, $0, 7) }
    pumpMain(
      until: { self.queue.sync { sentinelCount > sentinelBefore } },
      "sentinel で 2 回目の write 通知配送完了を確定")
    XCTAssertEqual(queue.sync { targetCount }, countBeforeCancel, "cancel() 後は通知しない")
  }

  /// 原子的置換（`rename` 上書き）後も新 inode を追従し、削除後の再作成でも通知を再開する。
  func testFollowsAtomicReplacementAndDeleteThenRecreate() throws {
    let file = TestScratch.caseDir.appendingPathComponent("note.pbtxt")
    let tmp = TestScratch.caseDir.appendingPathComponent("note.pbtxt.tmp")
    try Data("v1".utf8).write(to: file)

    var count = 0
    _ = startWatcher(path: file.path) { count += 1 }

    // 原子的置換: rename 上書きで通知され、新 inode への追記も続けて検知する。
    try Data("v2".utf8).write(to: tmp)
    XCTAssertEqual(rename(tmp.path, file.path), 0)
    pumpMain(until: { self.queue.sync { count >= 1 } }, "原子的置換の通知")

    let afterReplace = queue.sync { count }
    let replacedFd = open(file.path, O_WRONLY | O_APPEND)
    XCTAssertGreaterThanOrEqual(replacedFd, 0)
    _ = "!".withCString { Darwin.write(replacedFd, $0, 1) }
    close(replacedFd)
    pumpMain(until: { self.queue.sync { count > afterReplace } }, "置換後の新 inode 追記を検知")

    // 削除→祖先監視へ降格→再作成→再追記。
    let beforeDelete = queue.sync { count }
    try FileManager.default.removeItem(at: file)
    pumpMain(until: { self.queue.sync { count > beforeDelete } }, "ファイル削除の通知")

    let beforeRecreate = queue.sync { count }
    try Data("v3".utf8).write(to: file)
    pumpMain(until: { self.queue.sync { count > beforeRecreate } }, "再作成の通知")

    let beforeFinalWrite = queue.sync { count }
    let finalFd = open(file.path, O_WRONLY | O_APPEND)
    XCTAssertGreaterThanOrEqual(finalFd, 0)
    _ = "?".withCString { Darwin.write(finalFd, $0, 1) }
    close(finalFd)
    pumpMain(until: { self.queue.sync { count > beforeFinalWrite } }, "再作成後の追記を検知")
  }

  /// 2 階層以上下の未存在ファイルは祖先から段階昇格し、兄弟ファイル・中間ディレクトリ作成だけでは
  /// 通知せず、対象ファイル出現時に通知して以後の追記も追従する。
  func testEscalatesThroughMissingAncestorsWithoutNotifyingUntilTargetAppears() throws {
    let base = TestScratch.caseDir.appendingPathComponent("watch-base", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let level1 = base.appendingPathComponent("level1", isDirectory: true)
    let level2 = level1.appendingPathComponent("level2", isDirectory: true)
    let targetFile = level2.appendingPathComponent("session.pbtxt")

    var targetCount = 0
    var baseWrites = 0
    _ = startWatcher(path: targetFile.path) { targetCount += 1 }
    _ = startWatcher(path: base.path) { baseWrites += 1 }

    // 無関係な兄弟ファイル作成では通知しない。
    try Data("noise".utf8).write(to: base.appendingPathComponent("sibling.txt"))
    pumpMain(until: { self.queue.sync { baseWrites >= 1 } }, "兄弟ファイル作成の親 write 配送")
    XCTAssertEqual(queue.sync { targetCount }, 0, "兄弟ファイル作成では通知しない")

    // 1 段目・2 段目ディレクトリ作成だけでは通知しない。
    let beforeLevel1 = queue.sync { baseWrites }
    try FileManager.default.createDirectory(at: level1, withIntermediateDirectories: false)
    pumpMain(until: { self.queue.sync { baseWrites > beforeLevel1 } }, "level1 作成の親 write 配送")
    XCTAssertEqual(queue.sync { targetCount }, 0, "中間ディレクトリ level1 のみでは通知しない")

    var level1Writes = 0
    _ = startWatcher(path: level1.path) { level1Writes += 1 }
    try FileManager.default.createDirectory(at: level2, withIntermediateDirectories: false)
    pumpMain(until: { self.queue.sync { level1Writes >= 1 } }, "level2 作成の write 配送")
    XCTAssertEqual(queue.sync { targetCount }, 0, "中間ディレクトリ level2 のみでは通知しない")

    // 対象ファイル出現で初めて通知され、以後の追記も追従する。
    try Data("title: \"ready\"\n".utf8).write(to: targetFile)
    pumpMain(until: { self.queue.sync { targetCount >= 1 } }, "対象ファイル出現で通知")

    let afterAppear = queue.sync { targetCount }
    let fd = open(targetFile.path, O_WRONLY | O_APPEND)
    XCTAssertGreaterThanOrEqual(fd, 0)
    _ = "# tail\n".withCString { Darwin.write(fd, $0, 7) }
    close(fd)
    pumpMain(until: { self.queue.sync { targetCount > afterAppear } }, "昇格後のファイル追記を検知")
  }

  /// ファイル監視・祖先ディレクトリ監視とも `FD_CLOEXEC` 付きで fd を開き、子プロセスへ継承させない。
  func testWatchDescriptorsSetCloseOnExecForFileAndAncestor() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("cloexec-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("existing.pbtxt")
    try Data("v1".utf8).write(to: file)
    let missing = dir.appendingPathComponent("missing/target.pbtxt")

    _ = startWatcher(path: file.path) {}
    _ = startWatcher(path: missing.path) {}

    let fileFds = try openDescriptorsMatching(path: file.path)
    let ancestorFds = try openDescriptorsMatching(path: dir.path)
    XCTAssertFalse(fileFds.isEmpty, "ファイル監視 fd が開かれている")
    XCTAssertFalse(ancestorFds.isEmpty, "祖先ディレクトリ監視 fd が開かれている")
    for fd in fileFds + ancestorFds {
      let flags = fcntl(fd, F_GETFD)
      XCTAssertGreaterThanOrEqual(flags, 0)
      XCTAssertNotEqual(flags & FD_CLOEXEC, 0, "監視 fd(\(fd)) に FD_CLOEXEC が付いていない")
    }
  }

  private func openDescriptorsMatching(path: String) throws -> [Int32] {
    var target = stat()
    XCTAssertEqual(stat(path, &target), 0)
    let probe = open(path, O_RDONLY | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(probe, 0)
    close(probe)
    let upper = max(probe + 64, 512)
    var matched: [Int32] = []
    for fd in Int32(0)..<upper {
      var st = stat()
      if fstat(fd, &st) == 0, st.st_dev == target.st_dev, st.st_ino == target.st_ino {
        matched.append(fd)
      }
    }
    return matched
  }
}
