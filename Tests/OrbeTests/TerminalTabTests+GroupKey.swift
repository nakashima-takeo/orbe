import OrbeTestSupport
import XCTest

@testable import Orbe

extension TerminalTabTests {

  private func gitRoot() throws -> URL {
    let root = TestScratch.caseDir.appendingPathComponent("orbe-tab-key")
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
    return root
  }

  func testPwdChangeNotifiesWithoutMovingTheGroup() throws {
    let root = try gitRoot()
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let group = tab.group
    let key = tab.groupKey
    var notified = false
    tab.onEvent = { event in
      if case .pwd = event { notified = true }
    }

    tab.report(.pwd(root.appendingPathComponent("src").path))

    XCTAssertTrue(notified)
    XCTAssertTrue(tab.group === group)
    XCTAssertEqual(tab.groupKey, key)
  }
}
