import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `orb` に打たれたパスが、どこを指すか。
extension OrbeCliProcessTests {
  /// `<path>` の相対パスは `orb` を呼び出した場所から、`~` 始まりはホームから解決される。
  ///
  /// 壊れると何が起きるか: 相対パスは、制御 API に断られて使えなくなるか、呼び出した場所と違う場所を指す絶対パスになる。後者の場合は
  /// exit 0 のまま、タブとエージェントが指定と違うフォルダで動く。
  func testTypedPathsResolveFromTheCallersDirectory() throws {
    let base = TestScratch.caseDir.standardizedFileURL
    let here = base.appendingPathComponent("here").path
    let sibling = base.appendingPathComponent("sibling").path
    for dir in [here, sibling] {
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }
    let control = try startControlProcess(workspaces: ["main"])
    func activeRoot() throws -> String? {
      try workspaceRows(control).first { $0["active"] as? Bool == true }?["rootPath"] as? String
    }

    _ = control.orbJSON(["ws", "new", "proj", "--dir", "."], cwd: here)
    XCTAssertEqual(try activeRoot(), here, "ws new --dir . は今いる場所")
    _ = control.orbJSON(["ws", "dir", "current", "../sibling"], cwd: here)
    XCTAssertEqual(try activeRoot(), sibling, "ws dir ../sibling は今いる場所の隣")
    _ = control.orbJSON(["ws", "dir", "current", "~/Library"], cwd: here)
    XCTAssertEqual(
      try activeRoot(), FileManager.default.homeDirectoryForCurrentUser.path + "/Library",
      "ws dir ~/Library はホームの下")

    let opened = control.orbJSON(["tab", "new", "--dir", "../sibling"], cwd: here)["tabId"] as? Int
    let tabs = try XCTUnwrap(control.orbJSON(["tab", "list"])["tabs"] as? [[String: Any]])
    XCTAssertEqual(
      tabs.first { $0["tabId"] as? Int == opened }?["cwd"] as? String, sibling,
      "tab new --dir ../sibling は今いる場所の隣で開く")
  }
}
