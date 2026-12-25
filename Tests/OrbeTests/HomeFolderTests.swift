import AppKit
import XCTest

@testable import Orbe

final class HomeFolderTests: OrbeTestCase {
  func testLaunchCreatesTheFolderAndTheNextLaunchLeavesItsContentsAlone() throws {
    XCTAssertFalse(FileManager.default.fileExists(atPath: HomeFolder.url.path), "前提: まだ無い")

    let wc = WindowController()
    XCTAssertEqual(try XCTUnwrap(wc.workspaces.last).rootPath, HomeFolder.url.path)

    let roles = HomeFolder.url.appendingPathComponent("roles.json")
    XCTAssertNoThrow(
      try "人が書いた中身".write(to: roles, atomically: true, encoding: .utf8), "起動でフォルダができている")
    _ = WindowController()
    XCTAssertEqual(try String(contentsOf: roles, encoding: .utf8), "人が書いた中身")
  }

  func testAnIsolatedInstanceKeepsHomeInsideItsStateDir() {
    HomeFolder.urlOverride = nil

    XCTAssertEqual(
      HomeFolder.url.standardizedFileURL.path,
      TestIsolation.stateDir.appendingPathComponent("home").standardizedFileURL.path)
  }

  func testHomeIsTheChannelsFolderInTheHomeDirectoryUnlessIsolated() {
    let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
    let isolated = URL(fileURLWithPath: "/tmp/isolated-state", isDirectory: true)

    XCTAssertEqual(
      HomeFolder.url(isolatedStateDir: nil, home: home, channel: .release).path,
      "/Users/someone/orbe")
    XCTAssertEqual(
      HomeFolder.url(isolatedStateDir: nil, home: home, channel: .dev).path,
      "/Users/someone/orbe-dev")
    XCTAssertEqual(
      HomeFolder.url(isolatedStateDir: isolated, home: home, channel: .release).path,
      "/tmp/isolated-state/home")
  }
}
