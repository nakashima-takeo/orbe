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
final class HarnessStreamApprovalPolicyTests: OrbeTestCase {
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
  /// `hasUnappliedStrictApprovalDowngrade` と `WindowController` 開中パレットの次ターン案内行へ投影され、
  /// ライブ接続下での旧ターン完了による UI 投影解除・開中パレットライブ同期、非ライブ化解除、
  /// および `preview` 経路が一貫投影される。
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

    let flags = TurnFlags(ready: readyFlag, done: doneFlag)
    try verifyLiveTurnCompletionAndOpenPaletteSync(
      wc: wc, tab: tab, stream: stream, hub: hub, flags: flags)
    try verifyNonLiveAndPreviewProjection(body: body, stream: stream, hub: hub, flags: flags)
  }

  private struct TurnFlags {
    let ready: String
    let done: String
  }

  private func verifyLiveTurnCompletionAndOpenPaletteSync(
    wc: WindowController,
    tab: WorkspaceTab,
    stream: HarnessStreamModel,
    hub: HarnessHub,
    flags: TurnFlags
  ) throws {
    hub.submitHuman("run-codex-1")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: flags.ready) }, timeout: Support.timeout)
    XCTAssertFalse(stream.hasUnappliedStrictApprovalDowngrade)

    // パレットを開いたまま .never → .ask 引き下げ → ライブ接続下で警告投影と案内行の下配置を確認。
    wc.showHarnessApprovalPolicyPalette(for: tab)
    let palette = try XCTUnwrap(wc.model.harnessApprovalPolicyPalette)
    XCTAssertEqual(palette.render.rows.count, 4, "codex 進行中ターンありで次ターン反映案内行が末尾に出る")
    XCTAssertEqual(
      palette.render.rows[3].label,
      wc.localization.string(.harnessApprovalPaletteNextTurnNotice))

    let switched = try Support.awaitMain { await hub.setApprovalPolicy(.ask) }
    XCTAssertEqual(switched, .switched(.ask))
    XCTAssertEqual(stream.approvalPolicy, .ask)
    XCTAssertTrue(stream.hasUnappliedStrictApprovalDowngrade)
    XCTAssertEqual(palette.render.rows.count, 4, "開中パレットもライブ追従で現在値印を更新し案内行を維持")
    XCTAssertEqual(palette.render.rows[0].label, "● 確認あり")

    // パレットを開いたままかつライブ接続のまま旧ターン完了 → UI 投影解除と開中パレット案内行消滅を検証。
    try Data("1".utf8).write(to: URL(fileURLWithPath: flags.done))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(
      until: { !stream.hasUnappliedStrictApprovalDowngrade && palette.render.rows.count == 3 },
      timeout: Support.timeout, "ライブ接続下の旧ターン完了で UI 警告が解除され開中パレット案内行が消える")
    XCTAssertEqual(palette.render.rows.map(\.label), ["● 確認あり", "  自動判定", "  確認なし"])
    wc.dismissPalette()
  }

  private func verifyNonLiveAndPreviewProjection(
    body: HarnessTabBody,
    stream: HarnessStreamModel,
    hub: HarnessHub,
    flags: TurnFlags
  ) throws {
    // 2 ターン目で未反映警告を立てた状態から非ライブ化し、即 false へ落ちることを検証する。
    try? FileManager.default.removeItem(atPath: flags.ready)
    try? FileManager.default.removeItem(atPath: flags.done)
    let restored = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    XCTAssertEqual(restored, .switched(.never))
    hub.submitHuman("run-codex-2")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: flags.ready) }, timeout: Support.timeout)
    let downgraded = try Support.awaitMain { await hub.setApprovalPolicy(.ask) }
    XCTAssertEqual(downgraded, .switched(.ask))
    XCTAssertTrue(stream.hasUnappliedStrictApprovalDowngrade)

    body.binding = .failed("disconnected")
    XCTAssertFalse(stream.hasUnappliedStrictApprovalDowngrade, "非ライブ化で未反映警告は落ちる")
    try Data("1".utf8).write(to: URL(fileURLWithPath: flags.done))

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
