import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ShellWordTests: OrbeTestCase {
  func testQuotedKeepsCombiningQuotePayloadsAsOneArgumentInSh() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("shellword-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let payloads = [
      "a'\u{0301}; touch pwned #",
      "a'\u{0308}; touch pwned #",
      "a'\u{FE0F}; touch pwned #",
      "a\u{0600}'; touch pwned #",
      "'\u{0301}$(touch pwned)'\u{0308}",
    ]

    for (index, payload) in payloads.enumerated() {
      let caseDir = dir.appendingPathComponent("case-\(index)")
      try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
      let quoted = ShellWord.quoted(payload)
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = [
        "-c", "set -- \(quoted); printf '%d\\n' \"$#\"; printf '%s' \"$1\"",
      ]
      process.currentDirectoryURL = caseDir
      let pipe = Pipe()
      process.standardOutput = pipe
      try process.run()
      process.waitUntilExit()

      XCTAssertEqual(process.terminationStatus, 0, "終了コード 0 で評価が終わる: \(payload)")
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      XCTAssertEqual(
        output, Data("1\n".utf8) + Data(payload.utf8),
        "結合文字付き単一引用符を含む入力が単一引数としてそのまま届く: \(payload)")
      XCTAssertEqual(
        try FileManager.default.contentsOfDirectory(atPath: caseDir.path), [],
        "引用脱出による任意コマンド実行が起きない: \(payload)")
    }
  }
}
