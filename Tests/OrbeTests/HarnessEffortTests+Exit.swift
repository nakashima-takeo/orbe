import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

private struct ExitScene {
  let name: String
  var kind = HarnessAgentKind.claude
  var selected: String?
  let awaited: String
  let start: @MainActor (HarnessHub) -> Task<Bool, Never>?
}

extension HarnessEffortTests {
  func testCLIExitWhileHandlingEffortEndsTheConversationLikeAnyOtherExit() throws {
    try setDefault("medium", .codex, model: Self.large)
    let switchModel: @MainActor (HarnessHub) -> Task<Bool, Never>? = { hub in
      Task { await hub.setModel(Self.large, origin: .manual) == .switched(Self.large) }
    }
    let scenes = [
      ExitScene(name: "待機中の変更", awaited: "effort=low") { hub in
        Task { await hub.setEffort("low") == .changed }
      },
      ExitScene(name: "次のターンの直前", selected: "low", awaited: "effort=low") { hub in
        hub.submitHuman("!say x")
        return nil
      },
      ExitScene(
        name: "モデル切替で送る既定", kind: .codex, awaited: "reasoning_effort=medium", start: switchModel),
      ExitScene(
        name: "モデル切替の問い合わせ", selected: "low", awaited: "session/options", start: switchModel),
    ]
    for scene in scenes { try verifyExit(scene) }
  }

  private func verifyExit(_ scene: ExitScene) throws {
    requests.clear()
    var fatals = 0
    let hub = try openConversation(
      scene.kind,
      launcher: launcher([
        "--announce-model-switch", "--options-hang", "--effort-gate", "/nonexistent/gate",
      ]),
      onFatal: { _ in fatals += 1 })
    try whileRunningTurn(in: hub) {
      if let selected = scene.selected { try select(selected, in: hub) }
    }

    let change = scene.start(hub)
    pumpMain(until: { self.requests.sent.contains(scene.awaited) }, "\(scene.name): 応答待ち")
    _ = kill(try XCTUnwrap(hub.rootSession.connection).process.pid, SIGKILL)
    let registry = runtime.hubRegistry
    pumpMain(
      until: { !registry.openConversationIds.contains(hub.conversationId) },
      "\(scene.name): 会話が閉じる")

    if let change {
      XCTAssertFalse(try Support.awaitMain { await change.value }, "\(scene.name): 成功にしない")
    }
    XCTAssertEqual(fatals, 1, scene.name)
    XCTAssertEqual(requests.sent.filter { $0 == "session/prompt" }.count, 1, scene.name)
    XCTAssertEqual(try savedModelAndEffort(of: hub), [Self.small, scene.selected], scene.name)
  }
}
