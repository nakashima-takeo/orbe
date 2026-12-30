import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbePaths

final class StateDirLockTests: XCTestCase {
  private var directory: URL { TestScratch.caseDir }
  private var lockFile: URL { directory.appendingPathComponent("instance.lock") }

  func testDirectoryHeldByAnotherVersionIsReportedWithItsProcessID() throws {
    let otherPID: pid_t = 4242
    try "\(otherPID)\n".write(to: lockFile, atomically: true, encoding: .utf8)
    let other = try XCTUnwrap(lockAsAnotherVersion())
    defer { close(other) }

    guard case .held(let holder) = StateDirLock.acquire(.instance, in: directory) else {
      return XCTFail("版の違う Orbe の専有が見えない")
    }

    XCTAssertEqual(holder, otherPID)
    XCTAssertEqual(try recordedPID(), otherPID)
  }

  func testHeldDirectoryIsVisibleToAnotherVersionWithTheCurrentProcessID() throws {
    let longerThanAnyPID = "1234567890"
    try "\(longerThanAnyPID)\n".write(to: lockFile, atomically: true, encoding: .utf8)

    try withExtendedLifetime(try acquire()) {
      XCTAssertEqual(try recordedPID(), getpid())
      XCTAssertNil(lockAsAnotherVersion(), "版の違う Orbe が重ねて専有できる")
    }
  }

  func testDirectoryIsFreeOnceTheHolderIsGoneEvenIfItsChildRemains() throws {
    let child = try withExtendedLifetime(try acquire()) { try spawnChild() }
    defer {
      kill(child, SIGKILL)
      waitpid(child, nil, 0)
    }

    XCTAssertNoThrow(try acquire())
  }

  func testDirectoryThatCannotBeLockedIsNotReportedAsHeld() {
    let missing = directory.appendingPathComponent("missing", isDirectory: true)
    guard case .unavailable = StateDirLock.acquire(.instance, in: missing) else {
      return XCTFail("ロックファイルを作れないことが分からない")
    }

    XCTAssertEqual(mkfifo(lockFile.path, 0o600), 0)
    guard case .unavailable = StateDirLock.acquire(.instance, in: directory) else {
      return XCTFail("ロックに対応しないことが分からない")
    }
  }

  func testALinkInPlaceOfTheLockFileLeavesItsTargetUntouched() throws {
    let target = directory.appendingPathComponent("target")
    let content = Data("content".utf8)
    try content.write(to: target)
    try FileManager.default.createSymbolicLink(at: lockFile, withDestinationURL: target)

    guard case .unavailable = StateDirLock.acquire(.instance, in: directory) else {
      return XCTFail("リンク先を専有した")
    }

    XCTAssertEqual(try Data(contentsOf: target), content)
  }

  private struct NotAcquired: Error {
    let result: StateDirLock.Acquisition
  }

  private func acquire() throws -> StateDirLock {
    let result = StateDirLock.acquire(.instance, in: directory)
    guard case .acquired(let lock) = result else { throw NotAcquired(result: result) }
    return lock
  }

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

  private func spawnChild() throws -> pid_t {
    var pid: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("60"), nil]
    defer { argv.forEach { free($0) } }
    let status = posix_spawn(&pid, "/bin/sleep", nil, nil, argv, environ)
    guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
    return pid
  }
}
