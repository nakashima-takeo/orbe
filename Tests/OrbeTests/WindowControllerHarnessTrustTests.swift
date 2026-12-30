import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WindowControllerHarnessTrustTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private struct Opened {
    let tab: WorkspaceTab
    let body: HarnessTabBody
    let stream: HarnessStreamModel
  }

  private var workspace: TempGitRepo!
  private var library: TempGitRepo!
  private var elapsed: TimeInterval = 0

  override func setUpWithError() throws {
    try super.setUpWithError()
    workspace = try TempGitRepo(name: "workspace")
    library = try TempGitRepo(name: "library")
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
  }

  private func openWindow(hasCLI: Bool = true, tabs: [TabState] = []) throws -> WindowController {
    var global = SettingsLayer()
    if hasCLI { global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand }
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: workspace.root, activeTab: 0, tabs: tabs)
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController(window: OrbeWindowFake())
    addTeardownBlock { @MainActor in
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    return wc
  }

  private var fakeACPCommand: String { "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude" }

  private func launch(
    in wc: WindowController, cwd: String? = nil, firstInput: String? = nil
  ) throws -> Opened {
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: cwd ?? library.root, firstInput: firstInput))
    return try resolve(XCTUnwrap(wc.session.controlResolveTab(opened.tabId)), in: wc)
  }

  private func resolve(_ tab: WorkspaceTab, in wc: WindowController) throws -> Opened {
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    let now = stream.trustPrompt.confirmGuard.monotonicNow
    stream.trustPrompt.confirmGuard.monotonicNow = { [unowned self] in now() + elapsed }
    return Opened(tab: tab, body: body, stream: stream)
  }

  private func choose(_ choice: HarnessTrustPromptModel.Choice, in stream: HarnessStreamModel) {
    elapsed += 1
    stream.trustPrompt.choose(choice)
  }

  private func awaitOutcome(
    of opened: Opened, file: StaticString = #filePath, line: UInt = #line
  ) throws -> HarnessHub {
    pumpMain(
      until: {
        guard case .live(let hub) = opened.body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      }, timeout: Support.timeout, "会話が始まらない: \(opened.body.binding)", file: file, line: line)
    return try XCTUnwrap(opened.body.binding.liveHub, file: file, line: line)
  }

  func testTrustingRecordsTheRepositoryAndSendsTheText() throws {
    let wc = try openWindow()
    let opened = try launch(in: wc)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: library.root))
    opened.stream.composer.updateDraftFromUser("!say trusted-send")
    opened.stream.submitComposer()

    XCTAssertFalse(opened.body.isConnecting)
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries)
    XCTAssertEqual(
      opened.stream.trustPrompt.request, HarnessTrustRequest(target: target, start: .fresh))
    XCTAssertEqual(opened.stream.screenMode, .draft(banner: nil))
    XCTAssertEqual(opened.stream.composer.draft, "!say trusted-send")
    XCTAssertFalse(opened.stream.canCompose)
    XCTAssertFalse(opened.stream.canStop)
    XCTAssertEqual(wc.harnessConfigStore.trustedRepositories(), [])

    choose(.trust, in: opened.stream)
    XCTAssertFalse(opened.stream.asksTrust)
    XCTAssertEqual(opened.stream.composer.draft, "")
    XCTAssertEqual(wc.harnessConfigStore.trustedRepositories().map(\.scope), [target.scope])
    let hub = try awaitOutcome(of: opened)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("trusted-send"))

    let second = try launch(in: wc, firstInput: "!say again")
    XCTAssertFalse(second.stream.asksTrust)
    _ = try awaitOutcome(of: second)
  }

  func testTheLocationOfAWorkspaceStartsWithoutAsking() throws {
    let wc = try openWindow()
    let opened = try launch(in: wc, cwd: workspace.root, firstInput: "!say x")
    XCTAssertFalse(opened.stream.asksTrust)
    _ = try awaitOutcome(of: opened)
    XCTAssertEqual(wc.harnessConfigStore.trustedRepositories(), [], "記録は作らない")
  }

  func testDecliningReturnsToTheDraftWithTheTextAndAsksAgainOnTheNextSend() throws {
    let wc = try openWindow()
    let opened = try launch(in: wc, firstInput: "!say kept")
    XCTAssertTrue(opened.stream.asksTrust)

    choose(.decline, in: opened.stream)
    XCTAssertFalse(opened.stream.asksTrust)
    XCTAssertNil(opened.body.connectFailure)
    XCTAssertEqual(opened.stream.screenMode, .draft(banner: nil))
    XCTAssertEqual(opened.stream.composer.draft, "!say kept")
    XCTAssertTrue(opened.stream.canCompose)
    XCTAssertEqual(wc.harnessConfigStore.trustedRepositories(), [])

    opened.stream.submitComposer()
    XCTAssertTrue(opened.stream.asksTrust)
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries)
  }

  func testAMissingCLIIsReportedBeforeAskingAndItsRecoveryLeadsToTheQuestion() throws {
    let wc = try openWindow(hasCLI: false)
    let opened = try launch(in: wc, firstInput: "!say later")
    XCTAssertEqual(opened.body.connectFailure, .adapterNotInstalled(nil))
    XCTAssertFalse(opened.stream.asksTrust)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand), scope: .global)
    XCTAssertTrue(opened.stream.asksTrust, "自動の再試行でも確認する")
    XCTAssertFalse(opened.body.isConnecting)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, "x"), scope: .global)
    XCTAssertTrue(opened.stream.asksTrust, "アダプタの変化では確認を閉じない")
    choose(.trust, in: opened.stream)
    let hub = try awaitOutcome(of: opened)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("later"))
  }

  func testAFailedSaveKeepsAskingAndStartsNothing() throws {
    let wc = try openWindow()
    let opened = try launch(in: wc, firstInput: "!say x")
    wc.harnessConfigStore.close()

    choose(.trust, in: opened.stream)
    XCTAssertTrue(opened.stream.asksTrust)
    XCTAssertNotNil(opened.stream.trustPrompt.errorMessage)
    XCTAssertFalse(opened.body.isConnecting)
    XCTAssertEqual(opened.stream.composer.draft, "!say x")

    choose(.decline, in: opened.stream)
    opened.stream.submitComposer()
    XCTAssertTrue(opened.stream.asksTrust)
    XCTAssertNil(opened.stream.trustPrompt.errorMessage, "新しい確認に前の理由を残さない")
  }

  func testAStashedTextIsSentAsItStandsOrDroppedWithItsItem() throws {
    let wc = try openWindow()
    let opened = try launch(in: wc)
    opened.stream.composer.updateDraftFromUser("書きかけ")
    let item = try XCTUnwrap(opened.body.stash.add("!say stashed"))

    XCTAssertFalse(opened.stream.submit(.stash(item)))
    XCTAssertTrue(opened.stream.asksTrust)
    XCTAssertEqual(opened.stream.composer.draft, "書きかけ")
    opened.body.stash.remove(seq: item.seq)
    choose(.trust, in: opened.stream)
    XCTAssertFalse(opened.stream.asksTrust)
    XCTAssertFalse(opened.body.isConnecting, "送る文が無ければ始めない")
    XCTAssertEqual(opened.stream.screenMode, .draft(banner: nil))

    let other = try TempGitRepo(name: "other")
    let second = try launch(in: wc, cwd: other.root)
    let kept = try XCTUnwrap(second.body.stash.add("!say from-stash"))
    XCTAssertFalse(second.stream.submit(.stash(kept)))
    choose(.trust, in: second.stream)
    let hub = try awaitOutcome(of: second)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("from-stash"))
    XCTAssertEqual(second.body.stash.items, [])
  }

  func testReopeningASavedConversationAsksAndDecliningLeavesItDisconnected() throws {
    let id = UUID()
    seedConversation(id: id, cwd: library.root)
    let wc = try openWindow(tabs: [
      .terminal(cwd: workspace.root), .harness(cwd: library.root, conversationId: id),
    ])
    let tab = wc.current.tabs[1]
    wc.session.select(.tab(tab))
    let opened = try resolve(tab, in: wc)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: library.root))

    XCTAssertEqual(
      opened.stream.trustPrompt.request, HarnessTrustRequest(target: target, start: .resume))
    XCTAssertEqual(opened.stream.screenMode, .stream(banner: nil))
    XCTAssertEqual(opened.stream.composer.draft, "")

    choose(.decline, in: opened.stream)
    XCTAssertFalse(opened.stream.asksTrust)
    guard case .stream(let banner?) = opened.stream.screenMode else {
      return XCTFail("未接続のバナーへ戻る: \(opened.stream.screenMode)")
    }
    XCTAssertEqual(banner.primaryAction, .reconnect)

    opened.stream.actions.onRetryConnect()
    XCTAssertTrue(opened.stream.asksTrust)
    choose(.trust, in: opened.stream)
    XCTAssertFalse(opened.stream.asksTrust)
    pumpMain(
      until: { opened.body.binding.liveHub != nil }, timeout: Support.timeout,
      "会話を再開しない: \(opened.body.binding)")
    XCTAssertEqual(wc.harnessConfigStore.trustedRepositories().map(\.scope), [target.scope])
  }

  func testReopeningAgainWithoutTrustReplacesTheConnectionInProgressWithTheQuestion() throws {
    let id = UUID()
    seedConversation(id: id, cwd: library.root)
    let wc = try openWindow(tabs: [
      .terminal(cwd: workspace.root), .harness(cwd: library.root, conversationId: id),
    ])
    try Support.trust(library.root, in: wc.harnessConfigStore)
    let tab = wc.current.tabs[1]
    wc.session.select(.tab(tab))
    let opened = try resolve(tab, in: wc)
    XCTAssertTrue(opened.body.isConnecting, "前提: 会話を再開している")
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: library.root))
    XCTAssertTrue(try wc.harnessConfigStore.revokeRepositoryTrust(scope: target.scope))

    wc.session.loadAndBindConversation(body: opened.body, tab: tab, workspace: wc.current)

    XCTAssertFalse(opened.body.isConnecting, "前の接続を残さない")
    XCTAssertEqual(
      opened.stream.trustPrompt.request, HarnessTrustRequest(target: target, start: .resume))
  }

  private func seedConversation(id: UUID, cwd: String) {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: cwd, workspaceId: UUID(), workspaceRootPath: cwd,
          title: "保存会話", createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
              model: "fake-small", agentSessionId: "agent-s1", startSeq: 0,
              newEntries: [.message(text: "hello")])
          ])))
  }
}

extension HarnessTabBinding {
  fileprivate var liveHub: HarnessHub? {
    if case .live(let hub) = self { hub } else { nil }
  }
}
