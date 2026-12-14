import XCTest

@testable import Orbe

/// タブ追加メニューの行の並びと、キー・ポインタでの選択・起動および「会話を再開」行の有効・無効の意味（`TabAddMenuModel`）。
///
/// 壊れると何が起きるか。既定が先頭に来ないと ↵ がいつもの agent を開かない。選択が端で回らないと ↑ で末尾の有効行へ届かない。
/// 履歴 0 件の「会話を再開」行が選ばれたり起動したりすると、空のパレットが開くか無効行がハイライトされる。
/// 履歴が 0 件になったときに選択が退避しないと、無効行を指したままになる。
/// ↵ が選んでいる行と別の行を開くと、見えている行と違うタブが開く。
@MainActor
final class TabAddMenuTests: OrbeTestCase {

  private let agents = ["claude", "codex", "agy"].map {
    AgentLaunchOption.cli(
      ResolvedAgent(command: $0, source: .detected(path: "/usr/local/bin/\($0)")))
  }

  private func menu(defaultCommand: String?) -> TabAddMenuModel {
    let menu = TabAddMenuModel(workspaceId: UUID(), tabId: 1)
    menu.setAgents(agents, defaultCommand: defaultCommand)
    return menu
  }

  /// 既定の agent が先頭、ほかは検出順、続けて shell、最後に会話を再開。既定を替えて入れ直すと選択は先頭へ戻る。
  func testRowsPutTheDefaultFirstThenTheRestThenShell() {
    let menu = menu(defaultCommand: "codex")
    XCTAssertEqual(
      menu.rows,
      [.agent(agents[1]), .agent(agents[0]), .agent(agents[2]), .shell, .resumeSession])
    menu.select(at: 2)
    menu.setAgents(agents, defaultCommand: "agy")
    XCTAssertEqual(menu.rows.first, .agent(agents[2]))
    XCTAssertEqual(menu.selected, 0, "入れ直すと選択は先頭")
  }

  /// ↑↓ は端で反対側へ回る。
  func testMoveWrapsAroundAtBothEnds() {
    let menu = menu(defaultCommand: "claude")
    menu.move(-1)
    XCTAssertEqual(menu.selected, 3, "先頭から ↑ で shell")
    menu.move(1)
    XCTAssertEqual(menu.selected, 0, "末尾から ↓ で先頭")
  }

  /// ↵ は選んでいる行を開く。agent の行はその agent、shell の行は shell。
  func testEnterOpensTheSelectedRow() {
    let menu = menu(defaultCommand: "claude")
    var launched: [String] = []
    var shells = 0
    menu.onLaunch = { launched.append($0.command) }
    menu.onShell = { shells += 1 }

    menu.move(1)
    menu.activate()
    menu.move(-2)
    menu.activate()

    XCTAssertEqual(launched, ["codex"])
    XCTAssertEqual(shells, 1)
  }

  /// `.harness` を含む候補では、`defaultCommand == "harness"` で先頭配置され、
  /// 初回検出待ち（`defaultCommand == nil`）では先頭入替・既定印を付けない。
  func testHarnessOptionDefaultOrderingAndPendingSuppression() {
    let all = agents + [.harness]
    let pending = TabAddMenuModel(workspaceId: UUID(), tabId: 1)
    pending.setAgents(all, defaultCommand: nil)
    XCTAssertEqual(
      pending.rows,
      [
        .agent(agents[0]), .agent(agents[1]), .agent(agents[2]), .agent(.harness), .shell,
        .resumeSession,
      ])
    XCTAssertNil(pending.defaultCommand, "初回検出待ちは既定印を付けない")

    let explicit = TabAddMenuModel(workspaceId: UUID(), tabId: 1)
    var launched: [AgentLaunchOption] = []
    explicit.onLaunch = { launched.append($0) }
    explicit.setAgents(all, defaultCommand: "harness")
    XCTAssertEqual(explicit.rows.first, .agent(.harness), "default-agent = harness は先頭に並ぶ")
    XCTAssertTrue(explicit.isDefault(.harness))
    XCTAssertFalse(pending.isDefault(.harness))
    explicit.activate()
    XCTAssertEqual(launched, [.harness])
  }

  /// 履歴 0 件の「会話を再開」行は、指定選択でも指定起動でも選ばれず起動しない。agent が 0 個でも ↑↓ で shell に留まる。
  func testDisabledResumeRowCannotBeSelectedOrActivated() throws {
    let menu = menu(defaultCommand: "claude")
    var resumed = 0
    menu.onResumeSession = { resumed += 1 }
    let resume = try XCTUnwrap(menu.rows.firstIndex(of: .resumeSession))

    menu.select(at: resume)
    XCTAssertEqual(menu.selected, 0, "無効行は選択できない")

    menu.activate(at: resume)
    XCTAssertEqual(menu.selected, 0, "無効行の起動で選択は動かない")
    XCTAssertEqual(resumed, 0, "無効行は起動しない")

    menu.setAgents([], defaultCommand: nil)
    XCTAssertEqual(menu.rows, [.shell, .resumeSession])
    menu.move(1)
    XCTAssertEqual(menu.selected, 0, "有効行が shell のみなら ↓ でも shell に留まる")
    menu.move(-1)
    XCTAssertEqual(menu.selected, 0, "有効行が shell のみなら ↑ でも shell に留まる")
  }

  /// 履歴があるとき、「会話を再開」行は ↑↓ の循環に含まれ、↵ で再開コールバックを呼ぶ。
  func testEnabledResumeRowWrapsAndActivates() {
    let menu = menu(defaultCommand: "claude")
    var resumed = 0
    menu.onResumeSession = { resumed += 1 }
    menu.setCanResumeSession(true)

    menu.move(-1)
    XCTAssertEqual(menu.rows[menu.selected], .resumeSession, "先頭から ↑ で会話を再開")

    menu.activate()
    XCTAssertEqual(
      resumed, 1,
      "有効行は即座に再開コールバックを呼ぶ。これが待たずに成り立たなくなれば、"
        + "testDisabledResumeRowCannotBeSelectedOrActivated の確かめる時点も成り立たない")

    menu.move(1)
    XCTAssertEqual(menu.selected, 0, "会話を再開から ↓ で先頭へ戻る")
  }

  /// 履歴が 0 件になったとき、「会話を再開」を選択中なら shell へ退避し、他行を選択中なら維持する。
  func testDisablingResumeRowRetreatsOnlyWhenSelected() throws {
    let menu = menu(defaultCommand: "claude")
    menu.setCanResumeSession(true)
    menu.select(at: 1)

    menu.setCanResumeSession(false)
    XCTAssertEqual(menu.selected, 1, "他行の選択中に無効化しても動かさない")

    menu.setCanResumeSession(true)
    XCTAssertEqual(menu.selected, 1, "他行の選択中に有効化しても動かさない")

    let resume = try XCTUnwrap(menu.rows.firstIndex(of: .resumeSession))
    menu.select(at: resume)
    menu.setCanResumeSession(false)
    XCTAssertEqual(menu.rows[menu.selected], .shell, "選択中だった会話を再開から shell へ退避する")
  }
}
