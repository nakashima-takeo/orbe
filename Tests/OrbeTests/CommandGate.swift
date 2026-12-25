import Darwin
import Foundation
import OrbeTestSupport
import XCTest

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

  var wait: String { "read -r _ < '\(path)'" }

  func open() throws {
    let opened = path + ".opened"
    try "\n".write(toFile: opened, atomically: true, encoding: .utf8)
    XCTAssertEqual(rename(opened, path), 0)
    let lines = [UInt8](repeating: 0x0A, count: 64)
    XCTAssertEqual(write(descriptor, lines, lines.count), lines.count)
  }
}
