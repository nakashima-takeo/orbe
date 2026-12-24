import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessModelCatalog.resolveOptions` / `snapshot` の詳細優先順位と隔離境界
/// （`.ready` かつ空候補の現在タブ親隔離、`closing` ハブ除外、`currentHub` 内 `.ready` 子の優先、
/// 他 `activeHubs` の `updatedAt` 降順優先）を実 `HarnessHubRegistry` 経由で守る。
extension HarnessModelCatalogTests {
  private typealias Support = HarnessEngineTestSupport

  /// 現在タブ親が `.ready` でもモデル候補が空なら他ハブやキャッシュへ落とさず `.empty` を返し、
  /// `currentHub.closing == true` のときは現在タブ親扱いとライブ採用から除外されることを検証する。
  func testResolveOptionsIsolatesEmptyReadyRootAndClosingHub() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let customScript = try makeModelCatalogAdapterScript()

    let otherHub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude,
          launcher: { _ in
            HarnessAdapterCommand(executable: customScript, arguments: ["other-claude"])
          }))
    }
    let emptyRootHub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude,
          launcher: { _ in
            HarnessAdapterCommand(executable: customScript, arguments: ["none"])
          }))
    }
    // ライブハブ起動による自動キャッシュ書込後に別名のキャッシュを置き、ライブとキャッシュを識別する。
    registry.commitModelCache(
      kind: .claude,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "cached-claude",
        options: [HarnessACPSelectOption(value: "cached-claude", name: "Cached Claude")]),
      origin: .acp)

    // 1. 現在タブ親が .ready かつモデル候補空 → 他ハブのライブ候補にもキャッシュにもすり抜けない。
    XCTAssertEqual(emptyRootHub.rootSession.process, .ready)
    XCTAssertEqual(
      HarnessModelCatalog.resolveOptions(
        for: .claude, hubRegistry: registry, currentHub: emptyRootHub),
      .empty,
      "現在タブ親が候補空なら他ハブや model_caches へすり抜けない")

    // 2. currentHub が closing のときは無効扱いとなり、他ハブのライブ候補が選ばれ isCurrentRoot も立たない。
    emptyRootHub.prepareShutdown()
    let afterClosing = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: emptyRootHub)
    XCTAssertEqual(afterClosing.source, .live)
    XCTAssertEqual(afterClosing.options.map(\.value), ["other-claude"])

    let emptyDir = TestScratch.caseDir.appendingPathComponent(
      "closing-snap-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { emptyDir }, pathProvider: { emptyDir.path })
    let snap = HarnessModelCatalog.snapshot(
      settings: EffectiveSettings(SettingsLayer()),
      adapterResolver: resolver, installingKinds: [], hubRegistry: registry,
      currentHub: emptyRootHub)
    XCTAssertFalse(snap.entry(for: .claude).isCurrentRoot, "closing な currentHub は親扱いしない")

    // 3. 他ハブも closing になるとキャッシュへフォールバックする。
    otherHub.prepareShutdown()
    let fallbackCache = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: emptyRootHub)
    XCTAssertEqual(fallbackCache.source, .cached)
    XCTAssertEqual(fallbackCache.options.map(\.value), ["cached-claude"])
  }

  /// 非現在親 CLI の解決で `currentHub` 内 `.ready` 子セッションが他 `activeHubs` より優先され、
  /// 他 `activeHubs` 間では `updatedAt` 降順で最新ハブのライブ候補が選ばれることを検証する。
  func testResolveOptionsPrioritizesCurrentHubChildAndMostRecentlyUpdatedActiveHub() throws {
    try Support.stageBundledOrbeMcp()
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let customScript = try makeModelCatalogAdapterScript()

    let olderCodexHub = try openCatalogHub(
      registry: registry, kind: .codex, script: customScript, modelId: "older-codex")
    let newerCodexHub = try openCatalogHub(
      registry: registry, kind: .codex, script: customScript, modelId: "newer-codex")
    newerCodexHub.submitHuman("bump-newer")
    Support.waitForOutcomes(in: newerCodexHub, sessionId: "s1", atLeast: 1)
    XCTAssertGreaterThan(newerCodexHub.updatedAt, olderCodexHub.updatedAt)

    let currentClaudeHub = try openClaudeHubWithCodexWorker(
      registry: registry, codexScript: customScript, codexModelId: "child-codex")

    // 1. currentHub に codex 子がいない間は、他 activeHubs のうち updatedAt が新しいハブが選ばれる。
    let beforeChild = HarnessModelCatalog.resolveOptions(
      for: .codex, hubRegistry: registry, currentHub: currentClaudeHub)
    XCTAssertEqual(beforeChild.source, .live)
    XCTAssertEqual(beforeChild.options.map(\.value), ["newer-codex"])

    // 2. olderCodexHub を更新して最新化すると、優先順位が olderCodexHub へ移る。
    olderCodexHub.submitHuman("bump-older")
    Support.waitForOutcomes(in: olderCodexHub, sessionId: "s1", atLeast: 1)
    XCTAssertGreaterThan(olderCodexHub.updatedAt, newerCodexHub.updatedAt)
    let afterBump = HarnessModelCatalog.resolveOptions(
      for: .codex, hubRegistry: registry, currentHub: currentClaudeHub)
    XCTAssertEqual(afterBump.options.map(\.value), ["older-codex"])

    // 3. currentHub 内で .ready な codex 子が稼働中なら、他 activeHubs より currentHub 内の子が優先される。
    let spawnLine = try Support.toolLine(
      "Agent", ["role": "codex-worker", "prompt": "hold-permission"])
    currentClaudeHub.submitHuman(spawnLine)
    let gate = try Support.waitForPermission(
      in: currentClaudeHub, title: "hold-child", sessionId: "s2")
    let fromChild = HarnessModelCatalog.resolveOptions(
      for: .codex, hubRegistry: registry, currentHub: currentClaudeHub)
    XCTAssertEqual(fromChild.source, .live)
    XCTAssertEqual(
      fromChild.options.map(\.value), ["child-codex"],
      "currentHub 内の .ready 異種 CLI 子が他 activeHubs より優先される")
    try currentClaudeHub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: currentClaudeHub, sessionId: "s1", atLeast: 2)
  }

  private func openCatalogHub(
    registry: HarnessHubRegistry, kind: HarnessAgentKind, script: String, modelId: String
  ) throws -> HarnessHub {
    try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: kind,
          launcher: { _ in HarnessAdapterCommand(executable: script, arguments: [modelId]) }))
    }
  }

  private func openClaudeHubWithCodexWorker(
    registry: HarnessHubRegistry, codexScript: String, codexModelId: String
  ) throws -> HarnessHub {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "codex-worker", source: .user)))
    Support.assignRoles(registry, ["codex-worker": Support.fake(.codex, codexModelId)])
    return try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude,
          launcher: { kind in
            kind == .codex
              ? HarnessAdapterCommand(executable: codexScript, arguments: [codexModelId])
              : try await Support.fakeLauncher()(kind)
          },
          contextProvider: provider))
    }
  }

  /// 指定モデル 1 件（`"none"` のときはモデル項目なし）を返し、`"hold-permission"` 入力で
  /// 許可要求待ちに入って `.ready` を維持する最小テスト用 ACP スクリプトを生成する。
  private func makeModelCatalogAdapterScript() throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "catalog_priority_acp.py",
      body: """
        import json, sys
        model_id = sys.argv[1]
        mode_opt = {
          "id": "mode", "name": "Mode", "category": "mode", "type": "select",
          "currentValue": "auto",
          "options": [
            {"value": "default", "name": "Ask"},
            {"value": "auto", "name": "Auto"},
            {"value": "agent", "name": "Agent"},
            {"value": "bypassPermissions", "name": "Never"}
          ]
        }
        opts = [mode_opt] if model_id == "none" else [
          mode_opt,
          {"id": "model", "name": "Model", "category": "model", "type": "select",
           "currentValue": model_id,
           "options": [{"value": model_id, "name": model_id}]}
        ]
        pending_prompt = None
        def send(obj): print(json.dumps(obj), flush=True)
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            caps = {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"protocolVersion": 1, "agentCapabilities": caps}})
          elif m == "session/new":
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"sessionId": "s-cat", "configOptions": opts}})
          elif m == "session/set_config_option":
            cid = msg["params"]["configId"]
            val = msg["params"]["value"]
            for opt in opts:
              if opt["id"] == cid:
                opt["currentValue"] = val
            send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": opts}})
          elif m == "session/prompt":
            text = ""
            for block in msg.get("params", {}).get("prompt", []):
              if isinstance(block, dict) and block.get("type") == "text":
                text += block.get("text", "")
            if "hold-permission" in text:
              pending_prompt = mid
              send({"jsonrpc": "2.0", "id": 99, "method": "session/request_permission",
                    "params": {"sessionId": "s-cat",
                               "toolCall": {"toolCallId": "tc1", "title": "hold-child"},
                               "options": [{"optionId": "allow", "name": "Allow", "kind": "allow_once"}]}})
            else:
              send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
          elif mid == 99 and "result" in msg and pending_prompt is not None:
            send({"jsonrpc": "2.0", "id": pending_prompt, "result": {"stopReason": "end_turn"}})
            pending_prompt = None
        """
    )
  }
}
