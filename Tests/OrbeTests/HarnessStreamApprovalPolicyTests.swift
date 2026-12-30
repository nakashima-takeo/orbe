import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class HarnessStreamApprovalPolicyTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  func testMapApprovalPolicyAppliesOnNextTurnProjection() throws {
    let context = HarnessStreamEntryMapper.Context(
      isRootSession: true,
      sessionsById: [:],
      activeGroups: [],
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

  func testLiveAndPreviewNextTurnApprovalProjectionAndPaletteNoticePropagation() throws {
    let dir = TestScratch.caseDir
    let readyFlag = dir.appendingPathComponent("ui-nt-ready.flag").path
    let doneFlag = dir.appendingPathComponent("ui-nt-done.flag").path
    let script = try makeCodexGateScript()
    defer { try? Data("1".utf8).write(to: URL(fileURLWithPath: doneFlag)) }

    let window = OrbeWindowFake()
    window.isKey = true
    let wc = WindowController(window: window)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.session.openHarnessTab(workspaceIndex: 0, cwd: dir.path, selects: true))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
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

    wc.showHarnessApprovalPolicyPalette(for: tab)
    let palette = try XCTUnwrap(wc.model.harnessApprovalPolicyPalette)
    XCTAssertTrue(
      palette.state.hasRunningNextTurnApprovalSession, "codex 進行中ターンありで次ターン反映案内を出す")

    let switched = try Support.awaitMain { await hub.setApprovalPolicy(.ask) }
    XCTAssertEqual(switched, .switched(.ask))
    XCTAssertEqual(stream.approvalPolicy, .ask)
    XCTAssertTrue(stream.hasUnappliedStrictApprovalDowngrade)
    XCTAssertEqual(palette.state.currentPolicy, .ask, "開いているポップオーバーもライブ追従で現在値を更新する")
    XCTAssertTrue(palette.state.hasRunningNextTurnApprovalSession, "案内を維持する")

    try Data("1".utf8).write(to: URL(fileURLWithPath: flags.done))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(
      until: {
        !stream.hasUnappliedStrictApprovalDowngrade
          && !palette.state.hasRunningNextTurnApprovalSession
      },
      timeout: Support.timeout, "ライブ接続下の旧ターン完了で UI 警告と次ターン反映案内が消える")
    XCTAssertEqual(palette.state.currentPolicy, .ask)
    wc.dismissPalette()
  }

  private func verifyNonLiveAndPreviewProjection(
    body: HarnessTabBody,
    stream: HarnessStreamModel,
    hub: HarnessHub,
    flags: TurnFlags
  ) throws {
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
