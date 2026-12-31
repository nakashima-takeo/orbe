import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPluginCoordinatorTests {
  func testUnregisteringDuringAnUpdateDiscardsTheUpdate() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.skill("review")
    remote.publish()
    let registered = try registerAll(remote, env)
    let id = try XCTUnwrap(registered.first?.id)
    try remote.skill("review", body: "次の本文")
    remote.publish()

    try remote.holdConnections()
    let connections = remote.connections
    let update = try env.coordinator.update(id)
    pumpMain(until: { remote.connections > connections }, "更新の開始")
    try env.coordinator.unregister(id)
    try remote.releaseConnections()

    XCTAssertThrowsError(try finish(update)) {
      XCTAssertEqual($0 as? HarnessPluginError, .cancelled)
    }
    XCTAssertEqual(env.configStore.registeredPlugins, [])
    pumpMain(until: { self.packages().isEmpty && self.stagings().isEmpty }, "版の回収")
  }

  func testAutomaticCheckUpdatesOnlyPluginsThatOptedIn() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    let names = ["sales", "legal", "design"]
    for name in names { try remote.skill("draft", body: "最初", in: name) }
    try remote.marketplace(
      """
      {"name":"acme","plugins":[
        {"name":"sales","source":"./sales"},{"name":"legal","source":"./legal"},
        {"name":"design","source":"./design"}
      ]}
      """)
    remote.publish()
    XCTAssertEqual(try registerAll(remote, env).map(\.id), names)
    for name in ["sales", "design"] { try env.coordinator.setAutoUpdate(name, true) }
    var connections = remote.connections
    HarnessEngineTestSupport.awaitMainVoid { await env.coordinator.updateAutomatically() }
    XCTAssertEqual(remote.connections, connections + 1, "同じリポジトリと ref は、1 回の通信で確かめる")
    for name in names { try remote.skill("draft", body: "次", in: name) }
    let next = remote.publish()

    try remote.holdConnections()
    connections = remote.connections
    let automatic = Task { await env.coordinator.updateAutomatically() }
    pumpMain(until: { remote.connections > connections }, "自動更新の開始")
    try env.coordinator.setAutoUpdate("design", false)
    try remote.releaseConnections()
    HarnessEngineTestSupport.awaitMainVoid { await automatic.value }

    XCTAssertEqual(env.skillBody("sales:draft"), "次")
    XCTAssertEqual(env.skillBody("legal:draft"), "最初")
    XCTAssertEqual(env.skillBody("design:draft"), "最初", "途中で自動更新をオフにしたプラグインの更新は捨てる")
    XCTAssertNil(env.coordinator.lastChecks["legal"])
    XCTAssertNotNil(env.coordinator.lastChecks["sales"])
    XCTAssertNil(env.coordinator.lastChecks["sales"]?.error)

    try remote.marketplace(#"{"name":"acme","plugins":[]}"#)
    remote.publish()
    HarnessEngineTestSupport.awaitMainVoid { await env.coordinator.updateAutomatically() }

    XCTAssertEqual(env.coordinator.lastChecks["sales"]?.error, .itemNotFound("sales"))
    XCTAssertThrowsError(try finish(env.coordinator.update("sales")), "手動の更新も失敗として返す") {
      XCTAssertEqual($0 as? HarnessPluginError, .itemNotFound("sales"))
    }
    XCTAssertEqual(env.configStore.registeredPlugin("sales")?.gitHub?.commit, next)
    XCTAssertEqual(env.skillBody("sales:draft"), "次")

    try remote.marketplace(#"{"name":"acme","plugins":[{"name":"sales","source":"./sales"}]}"#)
    remote.publish()
    _ = try finish(env.coordinator.update("sales"))
    XCTAssertNotNil(env.coordinator.lastChecks["sales"])
    XCTAssertNil(env.coordinator.lastChecks["sales"]?.error, "手動の更新が成功すると、以前の失敗を示さない")
  }

  func testManualUpdateReplacesTheAutomaticUpdateInProgress() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    let first = remote.publish()
    _ = try registerAll(remote, env)
    try env.coordinator.setAutoUpdate("kit", true)
    try remote.skill("review", body: "次の本文")
    let second = remote.publish()
    TestEnvironment.set(["SSH_ASKPASS": "/opt/gui-askpass"])

    try remote.holdConnections()
    let connections = remote.connections
    let automatic = Task { await env.coordinator.updateAutomatically() }
    pumpMain(until: { remote.connections > connections }, "自動更新の開始")
    let manual = try env.coordinator.update("kit")
    HarnessEngineTestSupport.awaitMainVoid { await automatic.value }
    XCTAssertEqual(try env.coordinator.update("kit"), manual)
    HarnessEngineTestSupport.awaitMainVoid { await env.coordinator.updateAutomatically() }
    XCTAssertNil(env.coordinator.lastChecks["kit"], "手動の更新中は、自動では確かめない")
    try remote.releaseConnections()

    XCTAssertEqual(
      try finish(manual), HarnessPluginUpdateResult(previousCommit: first, commit: second))
    XCTAssertEqual(env.skillBody("kit:review"), "次の本文")
    let askpasses = remote.askpasses.dropFirst(connections)
    XCTAssertEqual(askpasses.first, "/usr/bin/false", "自動更新では認証情報の入力を求めない")
    XCTAssertEqual(Set(askpasses.dropFirst()), ["/opt/gui-askpass"])
  }

  func testFailedCheckRemainsUntilTheNextOneSucceeds() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    remote.publish()
    _ = try registerAll(remote, env)
    try env.coordinator.setAutoUpdate("kit", true)
    try remote.refuseConnections("ERROR: Repository not found.")
    HarnessEngineTestSupport.awaitMainVoid { await env.coordinator.updateAutomatically() }
    func failure() -> HarnessPluginError? { env.coordinator.lastChecks["kit"]?.error }
    XCTAssertEqual(failure(), .repositoryNotAccessible)
    try remote.acceptConnections()

    try remote.holdConnections()
    var connections = remote.connections
    let automatic = Task { await env.coordinator.updateAutomatically() }
    pumpMain(until: { remote.connections > connections }, "自動更新の開始")
    try env.coordinator.setAutoUpdate("kit", false)
    HarnessEngineTestSupport.awaitMainVoid { await automatic.value }
    XCTAssertEqual(failure(), .repositoryNotAccessible, "オフにして捨てた更新は、確認に数えない")

    connections = remote.connections
    let manual = try env.coordinator.update("kit")
    pumpMain(until: { remote.connections > connections }, "手動の更新の開始")
    manual.cancel()
    XCTAssertThrowsError(try finish(manual))
    XCTAssertEqual(failure(), .repositoryNotAccessible, "取り消した更新は、確認に数えない")
    try remote.releaseConnections()

    try remote.refuseConnections("Host key verification failed.")
    XCTAssertThrowsError(try finish(env.coordinator.update("kit")))
    XCTAssertEqual(failure(), .unknownHostKey)
    try remote.acceptConnections()
    _ = try finish(env.coordinator.update("kit"))
    XCTAssertNil(failure())
  }

  func testAutomaticChecksRunAtLaunchAndEveryHour() throws {
    let (controller, env) = try makeWindow()
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    remote.publish()
    _ = try registerAll(remote, env)
    try env.coordinator.setAutoUpdate("kit", true)
    let intervals = LockedBox<[TimeInterval]>([])
    let gates = (0..<3).map { _ in AsyncGate() }
    env.coordinator.sleepBeforeNextCheck = { interval in
      let count = intervals.mutate {
        $0.append(interval)
        return $0.count
      }
      _ = await gates[count - 1].wait()
      try Task.checkCancellation()
    }
    func commit() -> String? { env.configStore.registeredPlugin("kit")?.gitHub?.commit }

    try remote.skill("review", body: "起動の前の更新")
    let second = remote.publish()
    env.runtime.updatesPluginsAutomatically = true
    controller.startHarnessPluginMaintenance()
    pumpMain(until: { intervals.get().count == 1 }, "起動時の確認の終わり")
    XCTAssertEqual(commit(), second)

    try remote.skill("review", body: "次の更新")
    let third = remote.publish()
    try remote.refuseConnections("ssh: Could not resolve hostname github.com")
    gates[0].release()
    pumpMain(until: { intervals.get().count == 2 }, "接続できない確認の終わり")
    XCTAssertNotNil(env.coordinator.lastChecks["kit"]?.error)
    XCTAssertEqual(commit(), second, "失敗しても、今の版を使い続ける")

    try remote.acceptConnections()
    gates[1].release()
    pumpMain(until: { intervals.get().count == 3 }, "次の確認の終わり")
    XCTAssertEqual(commit(), third)
    XCTAssertNil(env.coordinator.lastChecks["kit"]?.error)

    HarnessEngineTestSupport.awaitMainVoid { await env.coordinator.cancelAllAndWait() }
    XCTAssertEqual(intervals.get(), [3600, 3600, 3600])
    XCTAssertFalse(env.coordinator.hasPendingWork)
  }
}
