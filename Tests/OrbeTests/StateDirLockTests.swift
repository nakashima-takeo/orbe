import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// state ディレクトリの専有が、版の違う Orbe からも見え、プロセスが消えれば外れること。専有を確かめられない場合を専有中と取り違えないこと。
///
/// 壊れると何が起きるか: 2 つ目の Orbe が起動を続け、1 つ目の workspace の構成を上書きして `orb`・MCP・hook の接続先を奪う。
/// または、Orbe の強制終了の後やロックを使えない環境で、Orbe が何も表示せずに終了し、起動できなくなる。
final class StateDirLockTests: OrbeTestCase {
  private var directory: URL { TestScratch.caseDir }
  private var lockFile: URL { directory.appendingPathComponent("instance.lock") }

  /// 版の違う Orbe が専有していれば、専有中であることと相手のプロセス番号が分かり、相手の記録は変わらない。
  func testDirectoryHeldByAnotherVersionIsReportedWithItsProcessID() throws {
    let otherPID: pid_t = 4242
    try "\(otherPID)\n".write(to: lockFile, atomically: true, encoding: .utf8)
    let other = try XCTUnwrap(lockAsAnotherVersion())
    defer { close(other) }

    guard case .held(let holder) = StateDirLock.acquire(in: directory) else {
      return XCTFail("版の違う Orbe の専有が見えない")
    }

    XCTAssertEqual(holder, otherPID)
    XCTAssertEqual(try recordedPID(), otherPID)
  }

  /// Orbe が専有したディレクトリは、版の違う Orbe からも専有中に見え、前の保持者ではなく専有した Orbe のプロセス番号が読める。
  func testHeldDirectoryIsVisibleToAnotherVersionWithTheCurrentProcessID() throws {
    let longerThanAnyPID = "1234567890"
    try "\(longerThanAnyPID)\n".write(to: lockFile, atomically: true, encoding: .utf8)

    try withExtendedLifetime(try acquire()) {
      // 番号を先に読む。専有したプロセス自身がロックファイルを開いて閉じても専有が外れないことを、併せて確かめるため。
      XCTAssertEqual(try recordedPID(), getpid())
      XCTAssertNil(lockAsAnotherVersion(), "版の違う Orbe が重ねて専有できる")
    }
  }

  /// 専有していた Orbe が消えれば、その子プロセスが残っていても、次の Orbe が専有できる。
  func testDirectoryIsFreeOnceTheHolderIsGoneEvenIfItsChildRemains() throws {
    let child = try withExtendedLifetime(try acquire()) { try spawnChild() }
    defer {
      kill(child, SIGKILL)
      waitpid(child, nil, 0)
    }

    XCTAssertNoThrow(try acquire())
  }

  /// ロックファイルを作れないときも、ファイルシステムがロックに対応しないときも、専有中とは区別される。
  func testDirectoryThatCannotBeLockedIsNotReportedAsHeld() {
    let missing = directory.appendingPathComponent("missing", isDirectory: true)
    guard case .unavailable = StateDirLock.acquire(in: missing) else {
      return XCTFail("ロックファイルを作れないことが分からない")
    }

    // ロックに対応しないファイルシステムの代わりに、`flock` を受け付けない FIFO をロックファイルの場所に置く。
    XCTAssertEqual(mkfifo(lockFile.path, 0o600), 0)
    guard case .unavailable = StateDirLock.acquire(in: directory) else {
      return XCTFail("ロックに対応しないことが分からない")
    }
  }

  // MARK: - 駆動

  private struct NotAcquired: Error {
    let result: StateDirLock.Acquisition
  }

  private func acquire() throws -> StateDirLock {
    let result = StateDirLock.acquire(in: directory)
    guard case .acquired(let lock) = result else { throw NotAcquired(result: result) }
    return lock
  }

  /// 版の違う Orbe として専有を試みる。版をまたぐ契約（ファイル名と `flock`）だけに依る。専有できたら、専有を持つ fd を返す。
  private func lockAsAnotherVersion() -> Int32? {
    let fd = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      close(fd)
      return nil
    }
    return fd
  }

  private func recordedPID() throws -> pid_t? {
    pid_t(
      try String(contentsOf: lockFile, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// 親の fd を引き継ぐ子プロセスを起動する。`Process` は fd を引き継がせないので使わない。
  private func spawnChild() throws -> pid_t {
    var pid: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("60"), nil]
    defer { argv.forEach { free($0) } }
    let status = posix_spawn(&pid, "/bin/sleep", nil, nil, argv, environ)
    guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
    return pid
  }
}
