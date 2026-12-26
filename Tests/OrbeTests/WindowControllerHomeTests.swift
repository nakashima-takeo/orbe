import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WindowControllerHomeTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  private var wc: WindowController!

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
  }

  override func tearDown() {
    if let wc {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    wc = nil
    super.tearDown()
  }

  private func fakeACPCommand(cliStyle: String = "claude") -> String {
    "'\(HarnessTestSupport.fakeACPPath)' --cli-style \(cliStyle)"
  }

  private func launch(global: SettingsLayer = SettingsLayer()) throws {
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    wc = WindowController(window: OrbeWindowFake())
  }

  private func showHome() throws -> (body: HarnessTabBody, stream: HarnessStreamModel) {
    wc.switchWorkspace(to: try XCTUnwrap(wc.store.homeIndex))
    let body = try XCTUnwrap(wc.activeTab?.harnessBody)
    return (body, try XCTUnwrap(body.hostView.streamModel))
  }

  private func listedHomeTabs() throws -> (ids: [Int], active: [Int]) {
    let home = try XCTUnwrap(wc.store.home).workspaceId
    let tabs = try wc.controlListTabs(workspaceId: home).get()
    return (
      tabs.compactMap { $0["tabId"] as? Int },
      tabs.filter { $0["active"] as? Bool == true }.compactMap { $0["tabId"] as? Int }
    )
  }

  func testHomeRestoresDraftsAfterRestartWithoutOpeningHome() throws {
    try launch()
    let first = try showHome()
    first.body.stash.add("first")
    first.body.stash.add("second")
    first.stream.composer.updateDraftFromUser("/model")
    wc.switchWorkspace(to: 0)
    wc.finalizeHarnessForTermination()
    wc.flushSave()

    wc = WindowController(window: OrbeWindowFake())
    XCTAssertTrue(try XCTUnwrap(wc.store.home?.tab.harnessBody).isDormant)
    wc.finalizeHarnessForTermination()
    wc.flushSave()

    wc = WindowController(window: OrbeWindowFake())
    let restored = try showHome()
    XCTAssertEqual(restored.body.stash.items.map(\.text), ["second", "first"])
    XCTAssertEqual(restored.stream.composer.draft, "/model")
    XCTAssertFalse(restored.stream.composer.isSlashPopupOpen)
  }

  func testSendingFromHomeOpensTheConversationAsATabAndLeavesAnEmptyHome() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let sent = try showHome()
    let tabId = try XCTUnwrap(wc.activeTab).id
    XCTAssertEqual(try listedHomeTabs().ids, [], "送る前の Home は、外から操作できるタブを持たない")

    sent.stream.composer.updateDraftFromUser("!say from-home")
    wc.harnessConversationStore.flushPendingComposerDrafts()
    sent.stream.submitComposer()

    XCTAssertTrue(sent.body.isConnecting)
    XCTAssertNil(try wc.harnessConversationStore.loadComposerDraft(scope: .home))
    XCTAssertNil(try wc.harnessConversationStore.loadComposerDraft(scope: sent.body.storageScope))
    XCTAssertEqual(try listedHomeTabs().ids, [tabId])
    XCTAssertEqual(try listedHomeTabs().active, [tabId], "送った会話を見続ける")

    wc.statusModel.onSelectHome()
    let next = try showHome()
    XCTAssertNotEqual(next.body.conversationId, sent.body.conversationId)
    XCTAssertEqual(next.stream.screenMode, .draft(banner: nil))
    XCTAssertEqual(next.stream.composer.draft, "")
    XCTAssertEqual(try listedHomeTabs().ids, [tabId], "会話のタブは残る")
  }

  func testStashStaysOnHomeExceptTheItemSentFromIt() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let sent = try showHome()
    sent.body.stash.add("後で頼む文")
    let sending = try XCTUnwrap(sent.body.stash.add("!say from-stash"))
    sent.stream.composer.updateDraftFromUser("書きかけ")

    XCTAssertTrue(sent.stream.submit(.stash(sending)))

    wc.statusModel.onSelectHome()
    let next = try showHome()
    XCTAssertNotEqual(next.body.conversationId, sent.body.conversationId, "前提: 固定のタブが交代した")
    XCTAssertEqual(next.stream.displayedStashItems.map(\.text), ["後で頼む文"])
    let store = wc.harnessConversationStore
    let scope = HarnessConversationScope.conversation(sent.body.conversationId)
    XCTAssertEqual(try store.loadStash(scope: .home), next.body.stash.items)
    XCTAssertEqual(try store.loadStash(scope: scope), [sending])
    XCTAssertNil(try store.loadComposerDraft(scope: .home))
    XCTAssertEqual(try store.loadComposerDraft(scope: scope), "書きかけ")

    sent.stream.interruptConversation()
    XCTAssertEqual(
      sent.stream.displayedStashItems.map(\.text), ["!say from-stash"],
      "接続を取り消すと、送った文は送った会話の Stash に戻る")
  }

  func testASendThatCannotStartStaysOnHomeUntilTheAdapterIsConfigured() throws {
    try launch()
    let home = try showHome()
    let tab = try XCTUnwrap(wc.activeTab)

    home.stream.composer.updateDraftFromUser("!say kept")
    home.stream.submitComposer()

    XCTAssertEqual(try listedHomeTabs().ids, [])
    XCTAssertTrue(wc.activeTab === tab)
    XCTAssertEqual(home.stream.composer.draft, "!say kept")
    guard case .draft(.some) = home.stream.screenMode else {
      return XCTFail("Home の画面のまま理由を示す: \(home.stream.screenMode)")
    }

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()), scope: .global)

    XCTAssertTrue(home.body.isConnecting, "同じ文で自動で始まる")
    XCTAssertEqual(home.stream.composer.draft, "")
    XCTAssertEqual(try listedHomeTabs().ids, [tab.id])
  }

  func testReturningToHomeFollowsTheLatestSelectionUnlessADraftIsBeingWritten() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    global[SettingKeys.harnessAdapterCommandCodex] = fakeACPCommand(cliStyle: "codex")
    try launch(global: global)
    func selectElsewhere(_ kind: HarnessAgentKind) throws {
      wc.switchWorkspace(to: 0)
      try wc.harnessConfigStore.recordManualSelection(kind: kind, model: nil)
    }
    try selectElsewhere(.claude)
    let home = try showHome()
    XCTAssertEqual(home.body.draftConfig?.kind, .claude, "前提: 直近の選択で開く")

    try selectElsewhere(.codex)
    _ = try showHome()
    nextTurn()
    XCTAssertEqual(home.body.draftConfig?.kind, .codex)

    home.stream.composer.updateDraftFromUser("書きかけ")
    try selectElsewhere(.claude)
    _ = try showHome()
    nextTurn()
    XCTAssertEqual(home.body.draftConfig?.kind, .codex, "書きかけの文の送り先を変えない")
    XCTAssertEqual(home.stream.composer.draft, "書きかけ")
  }
}
