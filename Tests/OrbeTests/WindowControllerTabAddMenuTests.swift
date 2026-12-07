import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// タブ追加メニュー（選んでいるタブの連の右端の「＋」から開くメニュー）の提示・キー操作・閉鎖・起動と、「既定に」で替わる
/// 実効の既定エージェント。実 `WindowController` の窓で確かめる。
///
/// 壊れると何が起きるか。メニューが焦点を取れないと、↑↓・↵ が端末へ流れる。閉じても焦点が戻らないと、続けて打った文字が
/// どこにも入らない。選択が替わっても閉じないと、別のタブの連の上にメニューが残る。別のパレットへ差し替わってもメニューが
/// 残ると、そのパレットの上に重なる。行を選んでも選んでいるタブの場所で開かないと、別の worktree にタブが増える。workspace に
/// `default-agent` の上書きがあるのに全体の設定へ書くと、「既定に」を押しても ⌘⇧C の起動先が替わらない。
///
/// 重要: 実 NSWindow に WindowController を接続するため **libghostty ランタイムを起動する**（GhosttyKit 必須）。
final class WindowControllerTabAddMenuTests: OrbeTestCase {
  private enum Key {
    static let escape: UInt16 = 53
    static let down: UInt16 = 125
  }

  private let otherId = UUID()

  /// アクティブな workspace（`override` を上書き層に持つ）と、上書きの無いもう 1 つの workspace。どちらもタブは `cwds`
  /// の順に並び、先頭のタブを選んでいる。`claude` と `codex` を、PATH での検出に依らず全体の設定のカスタム起動コマンドで
  /// 起動できるようにしておく。
  private func restore(
    cwds: [String] = ["/tmp"], override: SettingsLayer? = nil
  ) throws -> WindowController {
    var global = SettingsLayer()
    global[SettingKeys.agentCommandClaude] = "claude --orbe-test"
    global[SettingKeys.agentCommandCodex] = "codex --orbe-test"
    SettingsPersistence.saveGlobal(global)
    let tabs = cwds.map { TabState(cwd: $0, agent: nil, explicitTitle: nil) }
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0, tabs: tabs, settingsOverride: override),
        WorkspaceState(name: "other", rootPath: "/tmp", activeTab: 0, tabs: tabs, id: otherId),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    return WindowController()
  }

  private func agent(_ command: String, in wc: WindowController) throws -> AgentLaunchOption {
    try XCTUnwrap(wc.availableGUIAgents(in: wc.current).first { $0.command == command })
  }

  private func defaultAgent(of workspaceId: UUID, in wc: WindowController) throws -> String? {
    let ws = try XCTUnwrap(wc.workspaces.first { $0.id == workspaceId })
    return wc.resolveGUIAgentState(in: ws).defaultCommand
  }

  private func press(_ keyCode: UInt16, _ characters: String, to wc: WindowController) {
    guard
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero,
        modifierFlags: keyCode == Key.down ? [.numericPad, .function] : [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: wc.window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: keyCode)
    else { return XCTFail("キーイベントを作れない") }
    deliverKeyDown(event, to: wc.window)
    flush(wc.window)
  }

  // MARK: - 提示と閉鎖

  /// 「＋」で開くとキーはメニューが受け（↓ で行が動き、端末へ流れない）、esc で閉じると焦点は端末へ戻る。
  func testMenuTakesTheKeysAndEscReturnsFocusToTheTerminal() throws {
    let wc = try restore()
    let responder = { wc.window.firstResponder }
    XCTAssertTrue(waitUntil { responder() is SurfaceView }, "前提: 起動直後は端末が焦点を持つ")

    wc.statusModel.onOpenTabAddMenu()
    let menu = try XCTUnwrap(wc.model.tabAddMenu)
    XCTAssertEqual(wc.presentedOverlay, .tabAddMenu)
    XCTAssertTrue(
      waitUntil { responder() is ChromeHostingView },
      "メニューが焦点を取る（実際: \(String(describing: responder()))）")

    press(Key.down, "\u{F701}", to: wc)
    XCTAssertEqual(menu.selected, 1, "↓ はメニューの行を動かす")

    press(Key.escape, "\u{1B}", to: wc)
    XCTAssertEqual(wc.presentedOverlay, .none, "esc で閉じる")
    XCTAssertTrue(waitUntil { responder() is SurfaceView }, "閉じると端末へ焦点が戻る")
    XCTAssertEqual(wc.current.tabs.count, 1, "閉じるだけでタブは増えない")
  }

  /// 選んでいるタブが替わると閉じる。
  func testMenuClosesWhenTheSelectedTabChanges() throws {
    let wc = try restore(cwds: ["/tmp", "/tmp"])
    wc.showTabAddMenu()
    XCTAssertEqual(wc.presentedOverlay, .tabAddMenu, "前提: 開いた")

    wc.select(1)

    XCTAssertEqual(wc.presentedOverlay, .none)
  }

  /// 別のオーバーレイへ差し替わると、メニューは残らない（モデルがある間はメニューの層が描かれる）。
  func testSwitchingToAnotherOverlayReleasesTheMenu() throws {
    let wc = try restore()
    wc.showTabAddMenu()
    wc.showHelp()
    XCTAssertEqual(wc.presentedOverlay, .help)
    XCTAssertNil(wc.model.tabAddMenu, "メニューの層は描かれない")
  }

  // MARK: - 起動

  /// shell の行も agent の行も、メニューを閉じてから、選んでいるタブの cwd の連の右端（行の末尾ではない）にタブを開く。
  /// agent の行のタブはその agent を起動する。
  func testRowsOpenATabAtTheEndOfTheSelectedTabsSegment() throws {
    let here = TestScratch.caseDir.appendingPathComponent("here", isDirectory: true)
    let there = TestScratch.caseDir.appendingPathComponent("there", isDirectory: true)
    for dir in [here, there] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    let wc = try restore(cwds: [here.path, there.path])

    wc.showTabAddMenu()
    let shellMenu = try XCTUnwrap(wc.model.tabAddMenu)
    shellMenu.activate(at: shellMenu.rows.count - 1)

    XCTAssertEqual(wc.presentedOverlay, .none, "メニューを閉じる")
    XCTAssertEqual(wc.current.tabs.count, 3)
    XCTAssertEqual(wc.current.selectedTabIndex, 1, "新しいタブを選ぶ")
    XCTAssertEqual(
      SessionStore.segments(of: wc.current.tabs), [0..<2, 2..<3], "選んでいたタブの連の右端に入る")

    wc.showTabAddMenu()
    let agentMenu = try XCTUnwrap(wc.model.tabAddMenu)
    let codex = try XCTUnwrap(agentMenu.rows.firstIndex(of: .agent(try agent("codex", in: wc))))
    agentMenu.activate(at: codex)

    XCTAssertEqual(wc.presentedOverlay, .none, "メニューを閉じる")
    XCTAssertEqual(wc.current.tabs.count, 4)
    XCTAssertEqual(wc.current.selectedTabIndex, 2, "新しいタブを選ぶ")
    XCTAssertEqual(SessionStore.segments(of: wc.current.tabs), [0..<3, 3..<4], "同じ連の右端に入る")
    let command = try XCTUnwrap(wc.current.tabs[2].surface!.initialCommand)
    XCTAssertTrue(command.contains("codex --orbe-test"), "codex を起動する（実際: \(command)）")
  }

  // MARK: - 既定エージェント

  /// 上書きの無い workspace で「既定に」を押すと、全体の既定が替わる（上書きの無いほかの workspace の既定も替わる）。
  /// メニューはその場で新しい既定を先頭に並べ直し、⌘⇧C の起動先も替わる。
  func testSetDefaultWithoutAWorkspaceOverrideChangesTheDefaultEverywhere() throws {
    let wc = try restore()
    XCTAssertEqual(wc.agentLauncher.resolvedDefaultCommand, "claude", "前提: 既定は claude")
    wc.showTabAddMenu()
    let menu = try XCTUnwrap(wc.model.tabAddMenu)

    menu.onSetDefault(try agent("codex", in: wc))

    XCTAssertEqual(wc.agentLauncher.resolvedDefaultCommand, "codex", "⌘⇧C は codex を起動する")
    XCTAssertEqual(try defaultAgent(of: otherId, in: wc), "codex", "全体の既定が替わる")
    XCTAssertEqual(menu.rows.first, .agent(try agent("codex", in: wc)), "新しい既定が先頭")
  }

  /// `default-agent` を上書きしている workspace では、メニューの「既定に」でも ⌘⇧A パレットの「デフォルトに設定」でも、
  /// その workspace の既定だけが替わる（全体の既定は替えない）。
  func testSetDefaultWithAWorkspaceOverrideChangesOnlyThatWorkspace() throws {
    let entries:
      [(name: String, setDefault: (WindowController, AgentLaunchOption) throws -> Void)] =
        [
          (
            "タブ追加メニュー",
            { wc, agent in
              wc.showTabAddMenu()
              try XCTUnwrap(wc.model.tabAddMenu).onSetDefault(agent)
            }
          ),
          (
            "⌘⇧A パレット",
            { wc, agent in
              XCTAssertTrue(wc.handleWindowKeyCommand(.showAgentPalette))
              try XCTUnwrap(try XCTUnwrap(wc.model.agentPalette).onSetDefault)(agent)
            }
          ),
        ]
    for entry in entries {
      var override = SettingsLayer()
      override[SettingKeys.defaultAgent] = "claude"
      let wc = try restore(override: override)

      try entry.setDefault(wc, try agent("codex", in: wc))

      XCTAssertEqual(
        wc.agentLauncher.resolvedDefaultCommand, "codex", "\(entry.name): ⌘⇧C は codex を起動する")
      XCTAssertEqual(
        try defaultAgent(of: otherId, in: wc), "claude", "\(entry.name): ほかの workspace の既定は替わらない")
      wc.dismissPalette()
    }
  }
}
