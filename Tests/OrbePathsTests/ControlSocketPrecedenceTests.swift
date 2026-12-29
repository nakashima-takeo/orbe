import OrbeTestSupport
import XCTest

@testable import OrbePaths

final class ControlSocketPrecedenceTests: XCTestCase {
  private var stateDir: URL!

  override func setUpWithError() throws {
    stateDir = TestScratch.caseDir
      .appendingPathComponent("orbe-paths-tests-\(UUID().uuidString)", isDirectory: true)
  }

  func testStateDirWinsOverInheritedSock() {
    let env = [
      OrbePaths.stateDirEnvVar: stateDir.path,
      OrbePaths.sockEnvVar: "/tmp/other-instance/control.sock",
    ]
    XCTAssertEqual(
      OrbePaths.controlSocketPath(env: env),
      stateDir.appendingPathComponent("control.sock", isDirectory: false).path
    )
  }

  func testSockUsedWhenStateDirUnset() {
    let env = [OrbePaths.sockEnvVar: "/tmp/injected/control.sock"]
    XCTAssertEqual(OrbePaths.controlSocketPath(env: env), "/tmp/injected/control.sock")
  }
}
