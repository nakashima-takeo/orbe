import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 承認ポリシーの次ターン反映（#34）に関する UI 投影境界——
/// `HarnessStreamEntryMapper.mapApprovalPolicy` の `appliesOnNextTurn` 写像、
/// `HarnessStreamModel` の `hasUnappliedStrictApprovalDowngrade`（`.live` / `.preview` / 非ライブ）、
/// および `WindowController` 承認ポリシーパレットへの `hasRunningNextTurnApprovalSession` 伝播を守る。
@MainActor
final class HarnessStreamApprovalPolicyTests: PaletteCardWindowTestCase {
  private typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  /// `appliesOnNextTurn == true` の切替履歴は `.warning` ドット・次ターン反映注記・詳細案内行へ写像され、
  /// 対照の `false` は通常 `.done` ドット・通常注記・詳細案内行なしへ写像される。
  func testMapApprovalPolicyAppliesOnNextTurnProjection() throws {
    let context = HarnessStreamEntryMapper.Context(
      isRootSession: true,
      sessionsById: [:],
      activeGroups: [],
      activeInquiries: [],
      sessionWaits: [],
      markdownBlocks: { _ in [] },
      diffResult: { _, _ in
        HarnessDiffResult(rows: [], addedCount: 0, removedCount: 0, truncatedRowCount: 0)
      }
    )
    let nextTurnEntry = HarnessEntry.approvalPolicy(
      .init(
        result: .switched, policy: .ask, requestedMode: "workspace-write",
        appliedMode: "workspace-write", error: nil, appliesOnNextTurn: true))
    let immediateEntry = HarnessEntry.approvalPolicy(
      .init(
        result: .switched, policy: .ask, requestedMode: "default",
        appliedMode: "default", error: nil, appliesOnNextTurn: false))

    let items = HarnessStreamEntryMapper.mapCommitted(
      [nextTurnEntry, immediateEntry], context: context
    ).items
    XCTAssertEqual(items.count, 2)
    guard case .log(let nextTurnLog) = items[0].kind,
      case .log(let immediateLog) = items[1].kind
    else {
      return XCTFail("approvalPolicy エントリは log 項目へ写像される")
    }

    XCTAssertEqual(nextTurnLog.dot, .warning)
    XCTAssertEqual(nextTurnLog.note, .key(.harnessLogNoteApprovalSwitchedNextTurn))
    XCTAssertTrue(
      nextTurnLog.bodyBlocks.contains(.detailLine(.key(.harnessLogDetailApprovalNextTurn))),
      "appliesOnNextTurn == true の詳細に次ターン反映案内行を含む")

    XCTAssertEqual(immediateLog.dot, .done)
    XCTAssertEqual(immediateLog.note, .key(.harnessLogNoteModelSwitched))
    XCTAssertFalse(
      immediateLog.bodyBlocks.contains(.detailLine(.key(.harnessLogDetailApprovalNextTurn))),
      "対照: appliesOnNextTurn == false では次ターン反映案内行を出さない")
  }

  /// `codex` 進行中ターンでの `.never` → `.ask` 引き下げが `HarnessStreamModel` の
  /// `hasUnappliedStrictApprovalDowngrade` と `WindowController` パレットの次ターン案内行へ投影され、
  /// 旧ターン終了・非ライブ化で自動解除され、`preview` 経路も一貫投影される。
  func testLiveAndPreviewNextTurnApprovalProjectionAndPaletteNoticePropagation() throws {
    let dir = TestScratch.caseDir
    let readyFlag = dir.appendingPathComponent("ui-nt-ready.flag").path
    let doneFlag = dir.appendingPathComponent("ui-nt-done.flag").path
    let script = try makeCodexGateScript()
    defer { try? Data("1".utf8).write(to: URL(fileURLWithPath: doneFlag)) }

    let window = OrbeWindowFake()
    window.isKey = true
    let wc = WindowController(window: window)
    wc.browserView.reduceMotion = true
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: dir.path, selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    body.cancelResumeTask()
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body.conversationId.uuidString, cwd: dir.path,
          workspaceId: wc.current.id, workspaceRootPath: dir.path, kind: .codex,
          approvalPolicy: .never,
          launcher: { _ in
            HarnessAdapterCommand(
              executable: script, arguments: [readyFlag, doneFlag],
              environment: ["PATH": "/usr/bin:/bin"])
          },
          store: wc.harnessConversationStore))
    }
    body.attachHub(hub)

    hub.submitHuman("run-codex")
    pumpMain(until: { FileManager.default.fileExists(atPath: readyFlag) }, timeout: Support.timeout)
    XCTAssertFalse(stream.hasUnappliedStrictApprovalDowngrade)

    // WindowController のパレット開封へ hasRunningNextTurnApprovalSession == true が伝播し案内行が出る。
    wc.showHarnessApprovalPolicyPalette(for: tab)
    let palette = try XCTUnwrap(wc.model.harnessApprovalPolicyPalette)
    XCTAssertEqual(palette.render.rows.count, 4, "codex 進行中ターンありで次ターン反映案内行が表示される")
    XCTAssertEqual(
      palette.render.rows[0].label,
      wc.localization.string(.harnessApprovalPaletteNextTurnNotice))
    wc.dismissPalette()

    // .never → .ask 引き下げで .live の stream.hasUnappliedStrictApprovalDowngrade が true に投影される。
    let switched = try Support.awaitMain { await hub.setApprovalPolicy(.ask) }
    XCTAssertEqual(switched, .switched(.ask))
    XCTAssertEqual(stream.approvalPolicy, .ask)
    XCTAssertTrue(stream.hasUnappliedStrictApprovalDowngrade)

    // 非ライブ化で即 false になり、再接続前に preview 経路の投影も確認する。
    body.binding = .failed("disconnected")
    XCTAssertFalse(stream.hasUnappliedStrictApprovalDowngrade, "非ライブ化で未反映警告は落ちる")

    // 旧ターン完了で実ハブ側も自動解除される。
    try Data("1".utf8).write(to: URL(fileURLWithPath: doneFlag))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertFalse(hub.hasUnappliedStrictApprovalDowngrade)

    // preview 経路の投影契約。
    let preview = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), approvalPolicy: .ask)
    XCTAssertFalse(preview.hasUnappliedStrictApprovalDowngrade)
    preview.configurePreviewInteraction(
      approvalPolicy: .ask, hasUnappliedStrictApprovalDowngrade: true)
    XCTAssertTrue(preview.hasUnappliedStrictApprovalDowngrade)
  }

  private func makeCodexGateScript() throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "ui_codex_gate.py",
      body: """
        import json, os, sys, threading, time
        ready_flag, done_flag = sys.argv[1], sys.argv[2]
        lock = threading.Lock()
        mode = "workspace-write"
        def send(obj):
          with lock: print(json.dumps(obj), flush=True)
        def opts():
          return [{"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":mode,
                   "options":[{"value":v,"name":v} for v in ["workspace-write","agent","agent-full-access"]]}]
        def run_prompt(mid):
          with open(ready_flag + ".tmp", "w") as f: f.write("1")
          os.replace(ready_flag + ".tmp", ready_flag)
          while not os.path.exists(done_flag): time.sleep(0.005)
          send({"jsonrpc":"2.0","id":mid,"result":{"stopReason":"end_turn"}})
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            send({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}})
          elif m == "session/new":
            send({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1","configOptions":opts()}})
          elif m == "session/set_config_option":
            mode = msg["params"]["value"]
            send({"jsonrpc":"2.0","id":mid,"result":{"configOptions":opts()}})
          elif m == "session/prompt":
            threading.Thread(target=run_prompt, args=(mid,), daemon=True).start()
        """)
  }
}
