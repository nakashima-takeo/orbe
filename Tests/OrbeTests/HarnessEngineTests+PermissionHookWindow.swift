import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `Allow all` から厳しいポリシーへの切替中に届いた許可要求は、切替が終わるまで `PermissionRequest` フックを評価しない。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testPermissionHookWaitsForStricteningSwitchThenDecides() throws {
    let dir = TestScratch.caseDir
    let entered = dir.appendingPathComponent("hook-st.in").path
    let release = dir.appendingPathComponent("hook-st.go").path
    let permLog = dir.appendingPathComponent("hook-st-perm.log").path
    let ran = dir.appendingPathComponent("hook-st.ran").path
    let cmd = try makeApprovalStubCommand(
      named: "hook_st_root",
      config: ApprovalStubConfig(
        gateMode: "default", gateEnteredPath: entered, gateReleasePath: release,
        permLogPath: permLog))
    let hookScript = dir.appendingPathComponent("allow-hook")
    try ExtensionCatalogFixture.executable(
      at: hookScript, #": > '\#(ran)'; echo '{"decision":"allow"}'"#)
    let provider = StubHarnessContextProvider()
    provider.hookSource = .fixed([
      HarnessExtensionRuntimeHook(
        event: .permissionRequest, source: .user, plugin: nil, pluginRootPath: dir.path,
        command: .absolutePath(hookScript.path), args: [])
    ])
    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .never, launcher: { _ in cmd }, contextProvider: provider))
    hub.hookRunner = HarnessHookRunner()
    defer {
      try? touchFlag(atPath: release)
      Support.shutdown(hub)
    }

    hub.submitHuman("wait-flag:\(entered)\nperm:hook-win:allow_once,reject_once")
    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.ask) }
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: entered)
          && hub.stricteningPermissionWaiters.count == 1
      },
      timeout: Support.timeout, "前提: 許可要求が切替の完了を待っている")
    XCTAssertTrue(
      holds(for: 0.3) {
        !FileManager.default.fileExists(atPath: ran)
          && self.readLinesIfPresent(atPath: permLog).isEmpty
      }, "切替中はフックを評価しない")

    try touchFlag(atPath: release)
    pumpMain(until: { switchRes == .switched(.ask) }, timeout: Support.timeout)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(readLinesIfPresent(atPath: permLog), ["hook-win:opt_0_allow_once"])
    XCTAssertTrue(hasAutoApprovedEntry(in: hub, sessionId: "s1"))
  }
}
