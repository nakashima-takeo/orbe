import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTerminationAndCloseGateTests {
  private struct RewritingWindow {
    let wc: WindowController
    let tab: WorkspaceTab
    let body: HarnessTabBody
    let stream: HarnessStreamModel
  }

  func testEndingWhileRewindingKeepsBothTexts() throws {
    let endings: [(name: String, end: (RewritingWindow) throws -> Void)] = [
      ("タブを閉じる", { $0.wc.session.closeTab($0.tab, origin: .controlAPI) }), ("終了", { _ in }),
      ("会話の異常終了", endFatally),
    ]
    for (name, end) in endings {
      for isSubmitted in [false, true] {
        let env = try openWindowRewritingAnUtterance(isSubmitted: isSubmitted)

        try end(env)
        env.wc.session.finalizeHarnessForTermination()
        Support.shutdownAll(env.wc.harnessHubRegistry)

        let store = HarnessConversationStore.open(holding: [env.body.conversationId.uuidString])
        defer { store.close() }
        let scope = HarnessConversationScope.conversation(env.body.conversationId)
        let message = "\(name) 送信済み: \(isSubmitted)"
        XCTAssertEqual(try store.loadStash(scope: scope).map(\.text), ["書き換え"], message)
        XCTAssertEqual(try store.loadComposerDraft(scope: scope), "書きかけ", message)
      }
    }
  }

  func testACancelledRewindReturnsTheRewrittenTextToTheComposer() throws {
    let env = try openWindowRewritingAnUtterance(isSubmitted: true)
    defer {
      Support.shutdownAll(env.wc.harnessHubRegistry)
      env.wc.session.finalizeHarnessForTermination()
    }

    env.stream.interruptConversation()
    pumpMain(until: { env.stream.canCompose }, timeout: Support.timeout, "巻き戻しの取消")

    XCTAssertEqual(env.stream.composer.draft, "書き換え")
    XCTAssertEqual(env.body.stash.items, [])
    XCTAssertEqual(env.wc.session.pushNotices.map(\.id), [], "取り消した巻き戻しを、完了として通知する")
  }

  func testAnInstructionThatArrivesBeforeTheRewindStartsGoesToTheCurrentConversation() throws {
    for isSubmitted in [false, true] {
      let env = try openWindowRewritingAnUtterance(isSubmitted: isSubmitted)
      defer {
        Support.shutdownAll(env.wc.harnessHubRegistry)
        env.wc.session.finalizeHarnessForTermination()
      }
      let hub = try hub(of: env)
      XCTAssertTrue(env.tab.acceptsInstruction)

      XCTAssertEqual(try send("!say 指示", to: env), SendInstructionReply(outcome: .sent))
      Support.waitForOutcomes(in: hub, atLeast: 2)
      pumpMain(until: { !env.stream.isRewinding }, timeout: Support.timeout, "巻き戻しの取りやめ")

      let message = "送信済み: \(isSubmitted)"
      XCTAssertEqual(utterances(in: hub), ["!permission gate", "!say 指示"], message)
      XCTAssertEqual(env.stream.composer.draft, "書きかけ", message)
      XCTAssertEqual(env.body.stash.items.map(\.text), ["書き換え"], message)
    }
  }

  func testAnInstructionIsRefusedWhileTheConversationRewinds() throws {
    let env = try openWindowRewritingAnUtterance(isSubmitted: true)
    defer {
      Support.shutdownAll(env.wc.harnessHubRegistry)
      env.wc.session.finalizeHarnessForTermination()
    }
    let hub = try hub(of: env)
    let seen = MarkReadRequest(
      tabId: env.tab.id,
      stateChangedAt: RemoteTimestamp(try XCTUnwrap(env.tab.agentStatus).stateChangedAt))
    pumpMain(
      until: { hub.rootSession.isReplacingConnection }, timeout: Support.timeout, "巻き戻しの開始")

    XCTAssertFalse(env.tab.acceptsInstruction)
    for queue in [nil, true] {
      XCTAssertThrowsError(try send("!say 指示", to: env, queue: queue)) {
        XCTAssertEqual(($0 as? ControlError)?.code, -32000)
      }
    }
    XCTAssertEqual(try env.wc.session.controlMarkRead(seen), MarkReadReply(outcome: .superseded))

    FileManager.default.createFile(atPath: connectionGate.path, contents: nil)
    pumpMain(
      until: { env.body.rewind == nil && !hub.hasRunningTurn }, timeout: Support.timeout,
      "書き換えた発話への応答")
    XCTAssertEqual(utterances(in: hub), ["書き換え"])
    XCTAssertEqual(try env.wc.session.controlMarkRead(seen), MarkReadReply(outcome: .superseded))
    XCTAssertTrue(env.tab.acceptsInstruction)
  }

  func testARewindAndAnInstructionPushOnlyTheirOwnCompletions() throws {
    let user = UserPresenceFake()
    UserPresence.makeOverride = { user.presence }
    let env = try openWindowRewritingAnUtterance(isSubmitted: true)
    defer {
      Support.shutdownAll(env.wc.harnessHubRegistry)
      env.wc.session.finalizeHarnessForTermination()
    }
    let hub = try hub(of: env)
    pumpMain(
      until: { hub.rootSession.isReplacingConnection }, timeout: Support.timeout, "巻き戻しの開始")
    user.change { $0.isLocked = true }
    let push = try PushFixture(env.wc.session)
    addTeardownBlock { @MainActor in push.stop() }
    _ = try push.register()
    XCTAssertEqual(env.wc.session.pushNotices.map(\.id), [], "巻き戻す前の完了を通知する")

    FileManager.default.createFile(atPath: connectionGate.path, contents: nil)
    XCTAssertEqual(try push.sent(1).last?.message().orbe.kind, "done")
    push.awaitRecord { $0.sent.count == 1 }
    pumpMain(until: { env.body.rewind == nil }, timeout: Support.timeout, "巻き戻しの終わり")

    XCTAssertEqual(try send("!say 指示", to: env), SendInstructionReply(outcome: .sent))
    XCTAssertEqual(try push.sent(2).last?.message().orbe.kind, "done")
    push.awaitRecord { $0.sent.count == 1 }

    let completion = try XCTUnwrap(env.tab.agentStatus)
    let read = MarkReadRequest(
      tabId: env.tab.id, stateChangedAt: RemoteTimestamp(completion.stateChangedAt))
    XCTAssertEqual(try env.wc.session.controlMarkRead(read), MarkReadReply(outcome: .read))
    push.awaitRecord { $0.sent.isEmpty }
    XCTAssertEqual(push.apple.sent.count, 2, "余分な通知")
  }

  private var connectionGate: URL {
    TestScratch.caseDir.appendingPathComponent("connection.gate")
  }

  private func hub(of env: RewritingWindow) throws -> HarnessHub {
    guard case .live(let hub) = env.body.binding else { throw HarnessHubError.hubClosed }
    return hub
  }

  private func send(
    _ text: String, to env: RewritingWindow, queue: Bool? = nil
  ) throws -> SendInstructionReply {
    let started = try env.wc.session.controlSendInstruction(
      SendInstructionRequest(tabId: env.tab.id, text: text, requestId: UUID(), queue: queue))
    return try Support.awaitMain { await started.finish(.observing()) }
  }

  private func utterances(in hub: HarnessHub) -> [String] {
    Support.deliveredItems(in: hub, sessionId: "s1").joined()
      .filter(\.kind.isUserInput).map(\.shown)
  }

  private func openWindowRewritingAnUtterance(isSubmitted: Bool) throws -> RewritingWindow {
    let gate = connectionGate
    FileManager.default.createFile(atPath: gate.path, contents: nil)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    let tab = try openSpoken(
      in: wc, launcher: Support.fakeLauncher(defaultArgs: ["--new-session-gate", gate.path]))
    try FileManager.default.removeItem(at: gate)
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    stream.composer.updateDraftFromUser("書きかけ")
    stream.beginRewind()
    XCTAssertEqual(stream.composer.draft, "!permission gate", "前提: 戻す発話を選んでいる")
    stream.composer.updateDraftFromUser("書き換え")
    stream.rewindConfirmGuard.disarm()
    if isSubmitted { stream.submitComposer() }
    XCTAssertEqual(stream.canCompose, !isSubmitted, "前提: 送った発話は接続を待つ")
    return RewritingWindow(wc: wc, tab: tab, body: body, stream: stream)
  }

  private func endFatally(_ env: RewritingWindow) throws {
    try hub(of: env).triggerFatalShutdown(message: "終了")
    pumpMain(until: { env.body.rewind == nil }, timeout: Support.timeout, "巻き戻しの終わり")
    XCTAssertEqual(env.body.stash.items.map(\.text), ["書き換え"])
    XCTAssertEqual(env.stream.composer.draft, "書きかけ")
  }
}
