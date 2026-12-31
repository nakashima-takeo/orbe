import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPluginCoordinatorTests {
  func testRegistrationWaitsForASilentServerOnlyWhileItsScreenIsOpen() throws {
    let server = try SilentServer(makeEnv())
    let selected = try finish(server.fetch(.attended))
    let single = try finish(server.fetch(.attended))

    try assertTimesOut(server, "制御 API からの取得") { server.fetch(.detached) }
    try assertWaits(server, "画面からの取得") { server.fetch(.attended) }
    try assertTimesOut(server, "項目を選んだ後の登録") { server.register(selected, .detached) }
    try assertWaits(server, "項目の選択が要らない登録") { server.register(single, .attended) }
  }

  func testUpdatesDoNotWaitForASilentServer() throws {
    let server = try SilentServer(makeEnv())
    let coordinator = server.coordinator
    _ = try finish(server.register(finish(server.fetch(.detached)), .detached))

    try assertTimesOut(server, "手動の更新") { try coordinator.update("kit") }
    XCTAssertEqual(coordinator.lastChecks["kit"]?.error, .noResponse)
    _ = try finish(coordinator.update("kit"))
    XCTAssertNil(coordinator.lastChecks["kit"]?.error)

    let automatic: Task<Void, Error> = try server.hold {
      Task { await coordinator.updateAutomatically() }
    }
    server.reachIdleLimit()
    try finish(automatic)
    XCTAssertEqual(coordinator.lastChecks["kit"]?.error, .noResponse, "自動更新")
    try server.remote.releaseConnections()
  }

  private func assertTimesOut<Value>(
    _ server: SilentServer, _ message: String, line: UInt = #line,
    _ start: () throws -> Task<Value, Error>
  ) throws {
    let task = try server.hold(start)
    server.reachIdleLimit()
    XCTAssertThrowsError(try finish(task), message, line: line) {
      XCTAssertEqual($0 as? HarnessPluginError, .noResponse, message, line: line)
    }
    try server.remote.releaseConnections()
  }

  private func assertWaits<Value>(
    _ server: SilentServer, _ message: String, line: UInt = #line,
    _ start: () throws -> Task<Value, Error>
  ) throws {
    let task = try server.hold(start)
    let sleeper = try XCTUnwrap(server.clock.awaitSleeper(until: nil), message, line: line)
    server.clock.advance(by: 86_400)
    XCTAssertTrue(server.clock.isAsleep(sleeper), message, line: line)
    task.cancel()
    XCTAssertThrowsError(try finish(task), message, line: line) {
      XCTAssertEqual($0 as? HarnessPluginError, .cancelled, message, line: line)
    }
    try server.remote.releaseConnections()
  }

  @MainActor
  private struct SilentServer {
    let clock = ManualClock()
    let remote: HarnessPluginRemoteFixture
    let coordinator: HarnessPluginCoordinator
    private let input: HarnessPluginRemoteInput

    init(_ env: Env) throws {
      remote = try HarnessPluginRemoteFixture()
      try remote.manifest("kit")
      try remote.skill("review")
      remote.publish()
      coordinator = HarnessPluginCoordinator(
        configStore: env.configStore, packageUsage: HarnessPluginPackageUsage(),
        gitRunner: GitRunner(clock: clock.waits), hasUsableDatabases: { true })
      input = try XCTUnwrap(HarnessPluginRemoteInput(remote.url))
    }

    func fetch(_ mode: HarnessPluginRequestMode) -> Task<HarnessPluginFetch, Error> {
      coordinator.fetch(input, mode: mode, progress: HarnessPluginProgress())
    }

    func register(
      _ fetched: HarnessPluginFetch, _ mode: HarnessPluginRequestMode
    ) -> Task<HarnessPluginRegistrationReport, Error> {
      coordinator.register(
        fetched, plugins: [], autoUpdate: true, mode: mode, progress: HarnessPluginProgress())
    }

    func hold<Value>(_ start: () throws -> Task<Value, Error>) throws -> Task<Value, Error> {
      let connections = remote.connections
      try remote.holdConnections()
      let task = try start()
      pumpMain(until: { remote.connections > connections }, "接続の開始")
      return task
    }

    func reachIdleLimit() {
      XCTAssertTrue(
        waitUntil(10) { clock.advance(ifNextDeadlineIsAfter: GitRunner.idleTimeout) != nil },
        "無出力の上限まで待つ")
    }
  }
}
