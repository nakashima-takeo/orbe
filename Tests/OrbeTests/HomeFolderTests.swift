import AppKit
import XCTest

@testable import Orbe

final class HomeFolderTests: OrbeTestCase {
  func testLaunchCreatesTheFolderAndTheNextLaunchLeavesItsContentsAlone() throws {
    XCTAssertFalse(FileManager.default.fileExists(atPath: HomeFolder.url.path), "前提: まだ無い")

    let wc = WindowController()
    XCTAssertEqual(try XCTUnwrap(wc.workspaces.last).rootPath, HomeFolder.url.path)

    let agents = HomeFolder.url.appendingPathComponent("agents")
    try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: false)
    let file = agents.appendingPathComponent("helper.md")
    let document = "---\ndescription: 補助\n---\n指示"
    try document.write(to: file, atomically: true, encoding: .utf8)
    _ = WindowController()
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), document)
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
