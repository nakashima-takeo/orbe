import XCTest

@testable import Orbe

extension WindowControllerRestoreTests {
  @MainActor func testAStoredFileComesBackUnchangedWhenSavedAgain() throws {
    HomeFolder.urlOverride = URL(fileURLWithPath: "/work/home", isDirectory: true)
    let fixture = try SavedWorkspaces.fixture()
    try fixture.write(to: workspacesFile())

    let wc = WindowController(terminals: TabTerminalsFake())
    defer { wc.session.finalizeHarnessForTermination() }
    XCTAssertTrue(wc.session.flushSave())

    XCTAssertEqual(
      try SavedWorkspaces.comparable(Data(contentsOf: workspacesFile())),
      try SavedWorkspaces.comparable(fixture))
  }
}
