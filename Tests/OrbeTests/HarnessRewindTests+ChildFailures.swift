import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
private final class ChildLaunch {
  struct Failure: Error {}

  var gate: AsyncGate?
  var fails = false

  func launcher(_ base: @escaping HarnessAdapterLauncher) -> HarnessAdapterLauncher {
    { kind in
      if let gate = self.gate { _ = await gate.wait() }
      if self.fails { throw Failure() }
      return try await base(kind)
    }
  }
}

extension HarnessRewindTests {
  func testAFailureOfAChildIsReportedOnlyWhileTheRequestThatFailedRemains() throws {
    struct Case {
      let name: String
      let reported: Int
      let remaining: Int
      let prepare: (HarnessHub, ChildLaunch) throws -> Void
    }
    let cases = [
      Case(
        name: "接続できずに失敗した続き", reported: 1, remaining: 0, prepare: failingToConnect),
      Case(
        name: "使用量の上限で失敗した続き", reported: 1, remaining: 0, prepare: exhaustingUsage),
      Case(
        name: "失敗した後、頼み直して成功した続き", reported: 1, remaining: 0,
        prepare: { hub, launch in
          try self.failingToConnect(hub, launch)
          self.send("ぶどう\n" + (try self.resumeChild("s2", "!say はい")), in: hub)
          self.awaitRest(of: hub)
        }),
      Case(
        name: "続きを頼んだときに実行中だった応答の失敗", reported: 1, remaining: 1,
        prepare: failingWhileAskedToContinue),
      Case(
        name: "次の発話の応答中に届いた、前の発話の続きの失敗", reported: 1, remaining: 1,
        prepare: { try self.failingBeforeNextRequest($0, $1, nextFails: false) }),
      Case(
        name: "前の発話の続きも、次の発話の続きも失敗", reported: 2, remaining: 1,
        prepare: { try self.failingBeforeNextRequest($0, $1, nextFails: true) }),
    ]
    for testCase in cases {
      let launch = ChildLaunch()
      let hub = try open(launch)
      try testCase.prepare(hub, launch)
      XCTAssertEqual(
        Support.deliveredItems(in: hub, sessionId: "s1").joined().count { $0.kind == .childFailed },
        testCase.reported, "前提: 失敗の報告が届いた \(testCase.name)")

      try rewind(hub, to: "みかん", sending: "!recall")

      assertMemory(of: hub, has: [], lacks: ["みかん"], testCase.name)
      XCTAssertEqual(
        countInMemory(of: hub, "ORBE_DELIVERY kind=\"childFailed\""), testCase.remaining,
        testCase.name)
    }
  }

  private func open(_ launch: ChildLaunch) throws -> HarnessHub {
    let launcher = launch.launcher(try launcher())
    return try Support.awaitMain { [registry, provider] in
      try await registry!.openNew(
        Support.makeOptions(kind: .claude, launcher: launcher, contextProvider: provider))
    }
  }

  private func failingToConnect(_ hub: HarnessHub, _ launch: ChildLaunch) throws {
    send("りんご\n" + (try startChild("!say はい")), in: hub)
    awaitRest(of: hub)
    launch.fails = true
    send("みかん\n" + (try resumeChild("s2", "!say はい")), in: hub)
    awaitFailure(in: hub)
    awaitRest(of: hub)
    launch.fails = false
  }

  private func exhaustingUsage(_ hub: HarnessHub, _ launch: ChildLaunch) throws {
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude)])
    world.availableAdapters = []
    send("りんご\n" + (try startChild("!say はい")), in: hub)
    awaitRest(of: hub)
    hub.fallbackLaunchContextProvider = { [unowned hub] in
      hub.rootSession.hasStartingInbox ? nil : world.context
    }
    send("みかん\n" + (try resumeChild("s2", "!say はい")), in: hub)
    awaitFailure(in: hub)
    awaitRest(of: hub)
    hub.fallbackLaunchContextProvider = nil
  }

  private func failingWhileAskedToContinue(_ hub: HarnessHub, _ launch: ChildLaunch) throws {
    send("りんご\n" + (try startChild("!permission 子の作業\n!prompt-error -32000 {}")), in: hub)
    _ = try Support.waitForPermission(in: hub, title: "子の作業")
    send("みかん\n" + (try resumeChild("s2", "!say はい")), in: hub)
    try allow("子の作業", in: hub)
    awaitFailure(in: hub)
    awaitRest(of: hub)
  }

  private func failingBeforeNextRequest(
    _ hub: HarnessHub, _ launch: ChildLaunch, nextFails: Bool
  ) throws {
    let gate = AsyncGate()
    send(try startChild("!say はい"), in: hub)
    awaitRest(of: hub)
    (launch.gate, launch.fails) = (gate, true)
    send("りんご\n" + (try resumeChild("s2", "!say はい")), in: hub)
    pumpMain(until: { gate.hasEntered }, timeout: Support.timeout, "子の接続の開始")
    let resuming = try resumeChild("s2", "!say はい")
    hub.submitHuman("みかん\n!permission 親の作業\n" + resuming)
    _ = try Support.waitForPermission(in: hub, title: "親の作業")
    gate.release()
    awaitFailure(in: hub)
    launch.fails = nextFails
    try allow("親の作業", in: hub)
    awaitRest(of: hub)
    launch.fails = false
  }

  private func awaitFailure(in hub: HarnessHub) {
    pumpMain(
      until: {
        hub.entries(forSession: "s2").contains { entry in
          if case .outcome(.failed) = entry { true } else { false }
        }
      }, timeout: Support.timeout, "子の失敗")
  }
}
