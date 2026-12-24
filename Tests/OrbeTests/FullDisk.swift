import Darwin
import Foundation
import SQLite3
import XCTest

/// `body` の間、`folder` の中のファイルを大きくする SQLite の書き込みを、空き容量の不足で失敗させる。満杯の APFS と同じく、空の
/// ファイルを作ることと、書き込み済みの範囲の上書きはできる。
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

// 差し替えている間は書き換えない。SQLite は、差し替えた関数を裏のスレッドからも呼ぶ。
private nonisolated(unsafe) var fullFolder = ""
/// 差し替える前の関数。macOS は、SQLite が保護を付けて開いたファイルに `pwrite` で直に書いたプロセスを、強制終了する。
private nonisolated(unsafe) var sqliteTruncate: Truncate = ftruncate
private nonisolated(unsafe) var sqliteWrite: Write = pwrite

/// `fullFolder` の中のファイルを、今より大きい `size` にするなら、`errno` を設定して true を返す。
private func exceedsFullDisk(_ file: Int32, _ size: off_t) -> Bool {
  var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
  var status = stat()
  guard fcntl(file, F_GETPATH, &path) == 0, String(cString: path).hasPrefix(fullFolder + "/"),
    fstat(file, &status) == 0, size > status.st_size
  else { return false }
  errno = ENOSPC
  return true
}
