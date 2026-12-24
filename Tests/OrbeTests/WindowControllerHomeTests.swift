import OrbeTestSupport
import XCTest

@testable import Orbe

/// Home の固定のタブから始める会話——送信が会話のタブになること、始められなかった送信が Home に留まること、開いたままの
/// 入力欄が古い選択を持ち続けないこと——を守る。
///
/// 壊れると何が起きるか。Home で送った依頼が、一覧にも保存にも載らない会話になる。次の依頼を書く場所が Home から無くなる。
/// 始められなかった依頼の文が消えるか、CLI を導入しても送り直されない。別のタブで選び直す前のモデルに依頼を送る。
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

  /// 0 タブの workspace と Home を持つウィンドウ。Home はまだ見せていない。
  private func launch(global: SettingsLayer = SettingsLayer()) throws {
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    wc = WindowController(window: OrbeWindowFake())
  }

  /// Home へ切り替え、選んでいるタブの会話を返す。
  private func showHome() throws -> (body: HarnessTabBody, stream: HarnessStreamModel) {
    wc.switchWorkspace(to: try XCTUnwrap(wc.store.homeIndex))
    let body = try XCTUnwrap(wc.activeTab?.harnessBody)
    return (body, try XCTUnwrap(body.hostView.streamModel))
  }

  /// 制御 API が返す Home のタブと、そのうち選択中のもの。
  private func listedHomeTabs() throws -> (ids: [Int], active: [Int]) {
    let home = try XCTUnwrap(wc.store.home).workspaceId
    let tabs = try wc.controlListTabs(workspaceId: home).get()
    return (
      tabs.compactMap { $0["tabId"] as? Int },
      tabs.filter { $0["active"] as? Bool == true }.compactMap { $0["tabId"] as? Int }
    )
  }

  /// 送ると、その会話が選ばれたままタブの一覧に載り、Home のセルには別の空の会話が入る。
  func testSendingFromHomeOpensTheConversationAsATabAndLeavesAnEmptyHome() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let sent = try showHome()
    let tabId = try XCTUnwrap(wc.activeTab).id
    XCTAssertEqual(try listedHomeTabs().ids, [], "送る前の Home は、外から操作できるタブを持たない")

    sent.stream.composer.updateDraftFromUser("!say from-home")
    sent.stream.submitComposer()

    XCTAssertTrue(sent.body.isConnecting)
    XCTAssertEqual(try listedHomeTabs().ids, [tabId])
    XCTAssertEqual(try listedHomeTabs().active, [tabId], "送った会話を見続ける")

    wc.statusModel.onSelectHome()
    let next = try showHome()
    XCTAssertNotEqual(next.body.conversationId, sent.body.conversationId)
    XCTAssertEqual(next.stream.screenMode, .draft(banner: nil))
    XCTAssertEqual(next.stream.composer.draft, "")
    XCTAssertEqual(try listedHomeTabs().ids, [tabId], "会話のタブは残る")
  }

  /// CLI が未導入で始められなかった送信は、タブを増やさずに文と理由を Home に残し、CLI を設定すると同じ文で会話が始まる。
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

  /// 別のタブで CLI を選び直して Home へ戻ると、Home の選択も同じになる。書きかけの文があれば、その文の送り先は変えない。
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
