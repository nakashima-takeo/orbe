import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

struct FakeAgent {
  let path: String
  let marker: String
}

extension OrbeTestCase {
  func stageFakeAgent(_ command: String, body: String = "exec /bin/cat") throws -> FakeAgent {
    let caseDir = TestScratch.caseDir
    let dir = caseDir.appendingPathComponent("fake-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let marker = "L4AGENT_" + String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    let split = marker.replacingOccurrences(of: "_", with: "\"\"_")
    let executable = dir.appendingPathComponent(command)
    try """
    #!/bin/sh
    echo "\(split) $*"
    \(body)
    """.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: executable.path)

    let fakeDir = dir.path
    ShellPATH.shared = ShellPATH(probe: { "\(fakeDir):/usr/bin:/bin" })
    return FakeAgent(path: executable.path, marker: marker)
  }

  func waitForDetection(
    _ control: ControlProcess, _ command: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) {
        control.target.agentLauncher.detectedCommands.contains(command)
      }, "偽 \(command) が検出されない（ShellPATH の差し替えが効いていない）", file: file, line: line)
  }

  @discardableResult
  func waitForTabText(
    _ control: ControlProcess, tab: Int, contains needle: String, times: Int = 1,
    file: StaticString = #filePath, line: UInt = #line
  ) -> String {
    var text = ""
    let seen = waitUntil(ControlProcess.tabSettleTimeout) {
      text = control.orb(["tab", "text", "\(tab)", "--scrollback"]).stdout
      return text.components(separatedBy: needle).count - 1 >= times
    }
    XCTAssertTrue(
      seen, "タブ \(tab) に \"\(needle)\" が \(times) 回以上現れない: \(text)", file: file, line: line)
    return text
  }
}
