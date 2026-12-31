import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessCLIProcessTests {
  func testPluginFailuresAreReportedFromTheCommandLine() throws {
    let control = try startControlProcess()
    func orb(_ args: [String]) -> ControlProcess.Outcome {
      control.orb(["harness", "plugin"] + args)
    }
    let remote = try HarnessPluginRemoteFixture("acme/market")
    try remote.skill("draft", in: "sales")
    try remote.marketplace(
      #"{"name":"acme","plugins":[{"name":"sales","source":"./sales"}]}"#)
    let commit = String(remote.publish().prefix(7))
    XCTAssertEqual(orb(["register", remote.url]).status, 0)

    let again = orb(["register", remote.url])
    XCTAssertEqual(again.status, 1, "登録できる項目が残っていないときは、選択を求めない")
    XCTAssertTrue(again.stderr.hasPrefix("failed: sales\t"), again.stderr)

    try remote.refuseConnections("Host key verification failed.")
    XCTAssertEqual(orb(["update", "sales"]).status, 1)
    let listed = orb(["list"]).stdout
    XCTAssertTrue(
      listed.contains("\tgithub:acme/market@\(commit) auto:off failed:"), "失敗を示す: \(listed)")
    try remote.acceptConnections()
    XCTAssertEqual(orb(["update", "sales"]).status, 0)
    XCTAssertTrue(orb(["list"]).stdout.hasSuffix("auto:off\n"))
  }

  @MainActor
  func testStoppingTheCommandCancelsARegistrationButNotAnUpdate() throws {
    let control = try startControlProcess()
    let coordinator = control.target.harnessRuntime.pluginCoordinator
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    remote.publish()
    func startAndStop(_ args: [String]) throws {
      try remote.holdConnections()
      let connections = remote.connections
      let process = Process()
      process.executableURL = ControlProcess.executable("orbe-cli")
      process.arguments = ["harness", "plugin"] + args
      process.environment = ControlProcess.childEnv()
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      pumpMain(until: { remote.connections > connections }, "接続の開始")
      process.interrupt()
      pumpMain(until: { !process.isRunning }, "コマンドの終了")
    }

    try startAndStop(["register", remote.url])
    pumpMain(until: { !coordinator.hasPendingWork }, "登録の取消")
    try remote.releaseConnections()
    XCTAssertEqual(control.target.harnessConfigStore.registeredPlugins, [])

    XCTAssertEqual(control.orb(["harness", "plugin", "register", remote.url]).status, 0)
    try remote.skill("review", body: "次の本文")
    let next = remote.publish()
    try startAndStop(["update", "kit"])
    try remote.releaseConnections()
    pumpMain(until: { !coordinator.hasPendingWork }, "更新の完了")
    XCTAssertEqual(
      control.target.harnessConfigStore.registeredPlugin("kit")?.gitHub?.commit, next)
  }
}
