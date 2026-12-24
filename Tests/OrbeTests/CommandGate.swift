import Darwin
import Foundation
import OrbeTestSupport
import XCTest

/// テストが開けるまで、コマンドを止めておく口。コマンドは `wait` で待つ。テストのプロセスが先に終わっても開くので、待っている
/// コマンドは残らない。
final class CommandGate {
  let path: String
  private let descriptor: Int32

  init(_ name: String = "gate") throws {
    path = TestScratch.caseDir.appendingPathComponent(name).path
    XCTAssertEqual(mkfifo(path, 0o600), 0)
    descriptor = Darwin.open(path, O_RDWR | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(descriptor, 0)
  }

  deinit { close(descriptor) }

  /// 開くまで待つ、シェルの文。シェル自身が待ち、子プロセスを起こさない。
  var wait: String { "read -r _ < '\(path)'" }

  /// 待っているコマンドと、これから待つコマンドを、すべて進める。
  func open() throws {
    // 先に通常のファイルへ置き換え、後から来たものは止めない。その前に開いていたものには、1 つにつき 1 行ずつ渡す。
    let opened = path + ".opened"
    try "\n".write(toFile: opened, atomically: true, encoding: .utf8)
    XCTAssertEqual(rename(opened, path), 0)
    let lines = [UInt8](repeating: 0x0A, count: 64)
    XCTAssertEqual(write(descriptor, lines, lines.count), lines.count)
  }
}
