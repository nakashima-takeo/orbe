import OrbeTestSupport
import XCTest

@testable import Orbe

final class OrbeRuntimeEnvTests: OrbeTestCase {
  func testStrippedMarkersAreExactlyWhatTabsReceive() {
    var env: [String: String] = [:]
    OrbeRuntimeEnv.inject(into: &env, tabId: 1)

    let injected = Set(env.keys.filter { $0 != "PATH" })

    XCTAssertTrue(injected.isSubset(of: OrbeRuntimeEnv.markerNames), "\(injected)")
    XCTAssertTrue(injected.contains("ORBE_TAB"))
    XCTAssertFalse(OrbeRuntimeEnv.markerNames.contains("ORBE_STATE_DIR"))
    XCTAssertFalse(OrbeRuntimeEnv.markerNames.contains("PATH"))
  }

  func testOnlyOrbeGUIDirectoriesAreRemovedFromTheInheritedPath() throws {
    let userBin = try makeDirectory("bin", executable: "orbe")
    let orbeDev = try makeDirectory("Orbe Dev.app/Contents/MacOS", executable: "Orbe")
    let otherApp = try makeDirectory("Other.app/Contents/MacOS", executable: "Other")
    let inherited = [userBin, orbeDev, otherApp, "/usr/bin"].joined(separator: ":")

    XCTAssertEqual(
      OrbeRuntimeEnv.removingGUIDirectories(from: inherited),
      [userBin, otherApp, "/usr/bin"].joined(separator: ":"))
  }

  private func makeDirectory(_ path: String, executable: String) throws -> String {
    let directory = TestScratch.caseDir.appendingPathComponent(path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent(executable).path
    FileManager.default.createFile(
      atPath: file, contents: Data(), attributes: [.posixPermissions: 0o755])
    return directory.path
  }
}
