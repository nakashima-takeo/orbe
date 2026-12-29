import Darwin
import Foundation
import SQLite3
import XCTest

func withFullDisk(in folder: URL, _ body: () throws -> Void) throws {
  let vfs = try XCTUnwrap(sqlite3_vfs_find(nil))
  let current = try XCTUnwrap(vfs.pointee.xGetSystemCall)
  let replace = try XCTUnwrap(vfs.pointee.xSetSystemCall)
  fullFolder = try XCTUnwrap(
    folder.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
  sqliteTruncate = unsafeBitCast(try XCTUnwrap(current(vfs, "ftruncate")), to: Truncate.self)
  sqliteWrite = unsafeBitCast(try XCTUnwrap(current(vfs, "pwrite")), to: Write.self)
  let truncate: Truncate = { exceedsFullDisk($0, $1) ? -1 : sqliteTruncate($0, $1) }
  let write: Write = {
    exceedsFullDisk($0, $3 + off_t($2)) ? -1 : sqliteWrite($0, $1, $2, $3)
  }
  let calls = [
    ("ftruncate", unsafeBitCast(truncate, to: sqlite3_syscall_ptr.self)),
    ("pwrite", unsafeBitCast(write, to: sqlite3_syscall_ptr.self)),
  ]
  defer { for (name, _) in calls { _ = replace(vfs, name, nil) } }
  for (name, call) in calls {
    XCTAssertEqual(replace(vfs, name, call), SQLITE_OK, "\(name) を差し替えられない")
  }
  try body()
}

private typealias Truncate = @convention(c) (Int32, off_t) -> Int32
private typealias Write = @convention(c) (Int32, UnsafeRawPointer?, Int, off_t) -> Int

private nonisolated(unsafe) var fullFolder = ""
private nonisolated(unsafe) var sqliteTruncate: Truncate = ftruncate
private nonisolated(unsafe) var sqliteWrite: Write = pwrite

private func exceedsFullDisk(_ file: Int32, _ size: off_t) -> Bool {
  var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
  var status = stat()
  guard fcntl(file, F_GETPATH, &path) == 0, String(cString: path).hasPrefix(fullFolder + "/"),
    fstat(file, &status) == 0, size > status.st_size
  else { return false }
  errno = ENOSPC
  return true
}
