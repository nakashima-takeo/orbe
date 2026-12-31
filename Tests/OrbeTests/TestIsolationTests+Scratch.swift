import Foundation
import XCTest

@testable import Orbe
@testable import OrbeTestSupport

extension TestIsolationTests {
  func testScratchRootIsCreatedByMkdtempWithinPathLimit() {
    let root = TestScratch.root
    var isDir: ObjCBool = false
    XCTAssertTrue(FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir))
    XCTAssertTrue(isDir.boolValue)
    XCTAssertTrue(root.lastPathComponent.hasPrefix("orbe-t-"), root.lastPathComponent)
    XCTAssertNotEqual(root.lastPathComponent, "orbe-t-XXXXXX")
    XCTAssertLessThanOrEqual(root.path.utf8.count, TestIsolation.maxRootPathBytes)
  }

  func testCaseDirIsFreshForEachTest() throws {
    continueAfterFailure = false
    let fm = FileManager.default
    let liveDir = TestScratch.caseDir
    XCTAssertEqual(TestScratch.caseDir.path, liveDir.path)
    XCTAssertEqual(
      Set(try fm.contentsOfDirectory(atPath: liveDir.path)), ["resources", "tab-ids.json"])
    let liveResources = try XCTUnwrap(BundledResources.root)
    XCTAssertEqual(liveResources.path, liveDir.appendingPathComponent("resources").path)

    let scratchRoot = liveDir.appendingPathComponent("scratch-root", isDirectory: true)
    try fm.createDirectory(at: scratchRoot, withIntermediateDirectories: false)
    let lifecycle = TestScratch.Lifecycle(root: scratchRoot)
    var events: [String] = []
    lifecycle.addCaseHooks(
      begin: { [unowned lifecycle] in
        events.append("begin:\(lifecycle.caseDir.lastPathComponent)")
      },
      end: { [unowned lifecycle] in
        events.append("end:\(lifecycle.caseDir.lastPathComponent)")
      })
    let observer: any XCTestObservation = lifecycle

    XCTAssertNotNil(observer.testCaseWillStart?(self))
    let first = lifecycle.caseDir
    XCTAssertEqual(lifecycle.caseDir.path, first.path)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: first.path), [])
    events.append("body:\(first.lastPathComponent)")

    try Data().write(to: first.appendingPathComponent("marker.txt"))
    let locked = first.appendingPathComponent("locked", isDirectory: true)
    try fm.createDirectory(at: locked, withIntermediateDirectories: false)
    try Data().write(to: locked.appendingPathComponent("marker.txt"))
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)

    XCTAssertNotNil(observer.testCaseDidFinish?(self))
    XCTAssertFalse(fm.fileExists(atPath: first.path))

    XCTAssertNotNil(observer.testCaseWillStart?(self))
    let second = lifecycle.caseDir
    XCTAssertNotEqual(second.path, first.path)
    XCTAssertFalse(fm.fileExists(atPath: first.path))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: second.path), [])
    events.append("body:\(second.lastPathComponent)")
    XCTAssertNotNil(observer.testCaseDidFinish?(self))
    XCTAssertFalse(fm.fileExists(atPath: second.path))

    XCTAssertEqual(
      events,
      [
        "begin:\(first.lastPathComponent)",
        "body:\(first.lastPathComponent)",
        "end:\(first.lastPathComponent)",
        "begin:\(second.lastPathComponent)",
        "body:\(second.lastPathComponent)",
        "end:\(second.lastPathComponent)",
      ])
  }

  func testHarnessSocketDirectoryPointsToScratchRoot() throws {
    let base = try XCTUnwrap(HarnessSocketDirectory.baseOverride)
    XCTAssertEqual(base.path, TestScratch.root.path)
    let alloc = try HarnessSocketDirectory.allocate()
    defer { HarnessSocketDirectory.cleanup(alloc) }
    XCTAssertNil(alloc.ownedDirectory)
    XCTAssertEqual(
      URL(fileURLWithPath: alloc.socketPath).deletingLastPathComponent().path, base.path)
    XCTAssertLessThanOrEqual(alloc.socketPath.utf8.count, HarnessSocketDirectory.maxSunPathBytes)
  }
}
