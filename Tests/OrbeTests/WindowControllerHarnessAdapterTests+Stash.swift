import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  func testFirstSendFromStashSavesRemainingItemsWithConversation() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    let store = wc.harnessConversationStore
    let scope = HarnessConversationScope.conversation(body.conversationId)
    body.stash.add("残る文")
    let sending = try XCTUnwrap(body.stash.add("!say from-stash"))
    stream.composer.updateDraftFromUser("書きかけ")
    XCTAssertEqual(try store.listConversations(), [], "未発言の会話は DB に作らない")
    XCTAssertEqual(try store.loadStash(scope: scope), body.stash.items)

    XCTAssertTrue(stream.submit(.stash(sending)))
    XCTAssertTrue(body.isConnecting)
    XCTAssertEqual(stream.displayedStashItems.map(\.text), ["残る文"], "接続中の項目は表示しない")
    XCTAssertEqual(try store.loadStash(scope: scope).count, 2, "接続中の項目も保持する")
    XCTAssertEqual(stream.composer.draft, "書きかけ")
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "Stash の文が初回入力として送られる")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("from-stash"))
    XCTAssertEqual(body.stash.items.map(\.text), ["残る文"])
    XCTAssertEqual(stream.composer.draft, "書きかけ")
    XCTAssertEqual(try store.loadStash(scope: scope).map(\.text), ["残る文"])
    XCTAssertEqual(try store.loadComposerDraft(scope: scope), "書きかけ")

    let restored = HarnessTabBody(
      conversationId: body.conversationId, cwd: repo.root, hostView: HarnessTabHostView(),
      binding: .dormant)
    defer { restored.detachForClose() }
    wc.loadAndBindConversation(body: restored, tab: nil, workspace: nil)
    XCTAssertEqual(restored.stash.items.map(\.text), ["残る文"])
  }

  func testInterruptedStashSendReappearsInPlace() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    let middle = try addThreeStashesAndDraft(body: body, stream: stream)
    XCTAssertTrue(stream.submit(.stash(middle)))
    XCTAssertEqual(stream.displayedStashItems.map(\.text), ["三", "一"], "前提: 接続中の項目は一覧から除いている")

    stream.interruptConversation()
    XCTAssertFalse(body.isConnecting)
    XCTAssertEqual(stream.displayedStashItems.map(\.text), ["三", "!say original", "一"])
    XCTAssertEqual(stream.composer.draft, "書きかけ")
  }

  func testFailedStashSendStaysInPlaceAndRetrySendsOnlyThatItem() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    let middle = try failMiddleStashSend(body: body, stream: stream)
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(nil), "前提: 全 CLI 未導入で失敗")
    XCTAssertEqual(stream.displayedStashItems.map(\.text), ["三", "!say original", "一"])
    XCTAssertEqual(stream.composer.draft, "書きかけ")
    XCTAssertTrue(stream.canRetryFreshInput)

    body.stash.update(seq: middle.seq, text: "!say edited")
    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()))
    wc.retryHarnessConnect(for: try XCTUnwrap(wc.activeTab))
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "再試行で項目の今の本文が送られる")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("edited"))
    XCTAssertEqual(body.stash.items.map(\.text), ["三", "一"])
    XCTAssertEqual(stream.composer.draft, "書きかけ")
  }

  func testReconcileResendsFailedStashOnlyWhileUnchanged() throws {
    struct Case {
      let name: String
      let sends: Bool
      let change: (WindowController, HarnessStreamModel, Int) throws -> Void
    }
    let cases = [
      Case(name: "原文のまま", sends: true, change: { _, _, _ in }),
      Case(
        name: "編集中", sends: false,
        change: { wc, _, seq in
          wc.showHarnessStashPopover(for: try XCTUnwrap(wc.activeTab))
          try XCTUnwrap(wc.model.harnessStashPopover).beginEditing(.item(seq: seq))
        }),
      Case(
        name: "書き換え後", sends: false,
        change: { _, stream, seq in stream.stash.update(seq: seq, text: "!say edited") }),
      Case(
        name: "取り除いて同じ文を加えた後", sends: false,
        change: { _, stream, seq in
          for item in stream.stash.items where item.seq >= seq {
            stream.stash.remove(seq: item.seq)
          }
          stream.stash.add("!say original")
          XCTAssertFalse(stream.canRetryFreshInput, "対象が消えたら再試行を押せない")
        }),
    ]
    for testCase in cases {
      let (name, sends) = (testCase.name, testCase.sends)
      let wc = try restoreWorkspaces(
        [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
      defer {
        Support.shutdownAll(wc.harnessHubRegistry)
        wc.finalizeHarnessForTermination()
      }
      let (body, stream) = try launchDraft(in: wc)
      let failed = try failMiddleStashSend(body: body, stream: stream)
      try testCase.change(wc, stream, failed.seq)
      let itemsBefore = body.stash.items

      wc.settingsStore.applyGlobal(
        SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()))
      XCTAssertEqual(
        wc.reconcileHarnessTabsAfterChange(
          .adapterCommandChanged(kind: .claude, scope: .global, workspaceId: wc.current.id)),
        sends ? [.claude] : [], name)
      XCTAssertEqual(body.isConnecting, sends, name)
      XCTAssertEqual(body.stash.items, itemsBefore, "\(name): 送り終えるまで一覧の正本に残る")
      XCTAssertEqual(stream.composer.draft, "書きかけ", name)
      if !sends { XCTAssertNil(body.connectFailure, "\(name): 失敗状態を解除してドラフトへ戻す") }
      wc.settingsStore.applyGlobal(
        SettingChange(SettingKeys.harnessAdapterCommandClaude, ""))
    }
  }

  private func launchDraft(in wc: WindowController) throws -> (HarnessTabBody, HarnessStreamModel) {
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    let body = try XCTUnwrap(wc.controlResolveTab(opened.tabId)?.harnessBody)
    return (body, try XCTUnwrap(wc.harnessHost(of: body)?.streamModel))
  }

  private func addThreeStashesAndDraft(
    body: HarnessTabBody, stream: HarnessStreamModel
  ) throws -> HarnessStashItem {
    body.stash.add("一")
    let middle = try XCTUnwrap(body.stash.add("!say original"))
    body.stash.add("三")
    stream.composer.updateDraftFromUser("書きかけ")
    return middle
  }

  private func failMiddleStashSend(
    body: HarnessTabBody, stream: HarnessStreamModel
  ) throws -> HarnessStashItem {
    let middle = try addThreeStashesAndDraft(body: body, stream: stream)
    XCTAssertFalse(stream.submit(.stash(middle)), "前提: 接続を開始できない")
    return middle
  }
}
