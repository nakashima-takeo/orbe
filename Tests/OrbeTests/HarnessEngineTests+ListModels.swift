import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

private typealias Support = HarnessEngineTestSupport

/// `ListModels` の自動許可と通常のツール履歴の両立、実行中の中断。
///
/// 壊れると何が起きるか: `ListModels` を呼ぶたびに許可の問い合わせで会話が止まる、または呼び出しが履歴に残らず
/// 何を調べたか追えない。中断しても一覧の取得を待ち続け、会話が止まったままになる。
extension HarnessEngineTests {
  private func toolTitles(_ hub: HarnessHub) -> [String] {
    let committed = hub.entries(forSession: "s1").compactMap { entry -> String? in
      if case .tool(let tool) = entry { return tool.title }
      return nil
    }
    let pending = hub.pendingEntries(forSession: "s1").compactMap { entry -> String? in
      if case .tool(let tool) = entry { return tool.title }
      return nil
    }
    return committed + pending
  }

  /// 3 CLI で `ListModels` の許可要求は自動で許可しつつ、呼び出しを通常のツールとして履歴に残す。
  /// 専用の表示を持つ自前ツール（`Skill`）は通常のツール履歴に出さない。
  func testListModelsIsAutoApprovedAndKeptInToolHistory() throws {
    for kind in [HarnessAgentKind.claude, .codex, .agy] {
      let hub = try Support.awaitMain {
        try await HarnessHub.start(Support.makeOptions(kind: kind))
      }
      defer { Support.shutdown(hub) }

      hub.submitHuman("!mcp-permission orbeharness ListModels\n!mcp-permission orbeharness Skill")
      Support.waitForOutcomes(in: hub, atLeast: 1)

      let entries = hub.entries(forSession: "s1")
      XCTAssertTrue(entries.contains(.autoApproved(title: "ListModels")), "\(kind)")
      XCTAssertTrue(entries.contains(.autoApproved(title: "Skill")), "\(kind)")
      XCTAssertEqual(toolTitles(hub), ["ListModels"], "\(kind)")
    }
  }

  /// エージェントの `ListModels` 呼び出しは、引数と会話が属する workspace を添えて一覧のプロバイダへ届き、結果をそのまま返す。
  func testListModelsCallReachesProviderWithConversationWorkspace() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    var received: [(HarnessListModelsInput, UUID)] = []
    registry.listModelsProvider = { input, workspaceId, _ in
      received.append((input, workspaceId))
      return #"{"clis":[]}"#
    }
    let workspace = UUID()
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(workspaceId: workspace))
    }

    hub.submitHuman(#"!tool ListModels {"cli":"agy","refresh":true}"#)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(received.map(\.0), [HarnessListModelsInput(cli: .agy, refresh: true)])
    XCTAssertEqual(received.map(\.1), [workspace])
    XCTAssertTrue(
      Support.messages(in: hub, sessionId: "s1").contains(#"tool ListModels ok: {"clis":[]}"#))
  }

  /// `ListModels` の実行中に中断すると、一覧の取得の待機を取り消してターンを中断として確定する。
  func testInterruptDuringListModelsCancelsListing() throws {
    let hub = try Support.awaitMain { try await HarnessHub.start(Support.makeOptions()) }
    defer { Support.shutdown(hub) }
    let gate = AsyncGate()
    hub.listModelsProvider = { _ in
      _ = await gate.wait()
      return "{}"
    }

    hub.submitHuman("!tool ListModels {}")
    pumpMain(until: { gate.hasEntered })
    _ = hub.interrupt()
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertTrue(gate.wasCancelled, "一覧の取得の待機を取り消す")
    XCTAssertTrue(hub.entries(forSession: "s1").contains(.outcome(.cancelled(cause: .interrupt))))
  }
}
