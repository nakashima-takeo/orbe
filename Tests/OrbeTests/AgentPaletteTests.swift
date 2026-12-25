import XCTest

@testable import Orbe

@MainActor
final class AgentPaletteTests: OrbeTestCase {
  private let claude = AgentLaunchOption.cli(
    ResolvedAgent(command: "claude", source: .detected(path: "/opt/homebrew/bin/claude")))
  private let codex = AgentLaunchOption.cli(
    ResolvedAgent(command: "codex", source: .detected(path: "/opt/homebrew/bin/codex")))

  private func palette(_ agents: [AgentLaunchOption], default command: String? = nil)
    -> AgentPaletteModel
  {
    let p = AgentPaletteModel(localization: LocalizationStore(language: .ja))
    p.setAgents(agents, defaultCommand: command)
    return p
  }

  private func key(_ p: AgentPaletteModel, _ keyCode: UInt16) {
    switch keyCode {
    case kDown: p.render.onDown()
    case kUp: p.render.onUp()
    case kReturn: p.render.onActivate()
    case kRight: _ = p.render.onRight()
    case kLeft: p.render.onLeft()
    case kEsc: p.render.onEscape()
    default: break
    }
  }
  private let kDown: UInt16 = 125, kUp: UInt16 = 126, kReturn: UInt16 = 36, kRight: UInt16 = 124,
    kLeft: UInt16 = 123, kEsc: UInt16 = 53

  func testMoveDownThenEnterLaunchesSecond() {
    let p = palette([claude, codex])
    var launched: AgentLaunchOption?
    p.onLaunch = { launched = $0 }
    key(p, kDown)
    key(p, kReturn)
    XCTAssertEqual(launched, codex, "moveDown 後の Enter は 2 番目を起動")
  }

  func testRightThenEnterSetsDefaultAndReturnsToList() {
    let p = palette([claude, codex])
    var setDefault: AgentLaunchOption?
    var launched: AgentLaunchOption?
    p.onSetDefault = { setDefault = $0 }
    p.onLaunch = { launched = $0 }
    key(p, kDown)
    key(p, kRight)
    key(p, kReturn)
    XCTAssertEqual(setDefault, codex, "詳細メニューの Enter は潜った先をデフォルトに設定")
    key(p, kReturn)
    XCTAssertEqual(launched, claude, "設定後は一覧へ戻り Enter で起動できる")
  }

  func testLeftOrEscFromSubmenuReturnsToList() {
    let p = palette([claude, codex])
    var dismissed = false
    var launched: AgentLaunchOption?
    p.onDismiss = { dismissed = true }
    p.onLaunch = { launched = $0 }
    XCTAssertNil(p.render.breadcrumb, "ルートは breadcrumb なし（ヘッダを描かない）")
    key(p, kRight)
    XCTAssertEqual(p.render.breadcrumb, "‹ claude", "詳細メニューは「‹ 親」")
    key(p, kLeft)
    XCTAssertFalse(dismissed, "← は詳細→一覧で、パレットは閉じない")
    XCTAssertNil(p.render.breadcrumb, "一覧へ戻ると breadcrumb なしに復帰")
    key(p, kRight)
    key(p, kEsc)
    XCTAssertFalse(dismissed, "詳細メニューの Esc は一覧へ戻るだけ")
    XCTAssertNil(p.render.breadcrumb)
    key(p, kReturn)
    XCTAssertEqual(launched, claude, "一覧へ戻り Enter で起動")
  }

  func testEmptyStateSwallowsEnterAndDrillButEscDismisses() {
    let p = palette([])
    var launched: AgentLaunchOption?
    var setDefault: AgentLaunchOption?
    var dismissed = false
    p.onLaunch = { launched = $0 }
    p.onSetDefault = { setDefault = $0 }
    p.onDismiss = { dismissed = true }
    key(p, kReturn)
    key(p, kRight)
    XCTAssertNil(launched, "空状態の Enter は何も起動しない")
    XCTAssertNil(setDefault, "空状態では潜れない")
    key(p, kEsc)
    XCTAssertTrue(dismissed, "空状態でも Esc で閉じられる")
  }

  func testReloadWhileSubmenuAgentDisappearedReturnsToList() {
    let p = palette([claude, codex])
    var launched: AgentLaunchOption?
    p.onLaunch = { launched = $0 }
    key(p, kDown)
    key(p, kRight)
    p.setAgents([claude], defaultCommand: "claude")
    key(p, kReturn)
    XCTAssertEqual(launched, claude, "潜り先が消えたら一覧へ戻り、Enter は起動として働く")
  }

  func testIsDetectingSuppressesActionsAndClearedStateShowsLocalizedHarness() {
    let ja = LocalizationStore(language: .ja)
    let p = AgentPaletteModel(localization: ja)
    var launched: [AgentLaunchOption] = []
    var setDefault: [AgentLaunchOption] = []
    p.onLaunch = { launched.append($0) }
    p.onSetDefault = { setDefault.append($0) }

    p.setAgents([.harness], defaultCommand: nil, isDetecting: true)
    XCTAssertEqual(p.render.rows.map(\.enabled), [false], "検出中表示は選択不可の情報行 1 件")
    key(p, kReturn)
    key(p, kRight)
    key(p, kReturn)
    XCTAssertTrue(launched.isEmpty, "検出中表示は activate を抑止する")
    XCTAssertTrue(setDefault.isEmpty, "検出中表示は drillIn を抑止する")

    p.setAgents([.harness], defaultCommand: "harness", isDetecting: false)
    XCTAssertEqual(p.render.rows.map(\.enabled), [true], "確定時は一覧表示する")
    XCTAssertEqual(p.render.rows.map(\.label), ["● harness"])
    key(p, kReturn)
    XCTAssertEqual(launched, [.harness])

    ja.language = .en
    p.setAgents([.harness], defaultCommand: "harness", isDetecting: false)
    XCTAssertEqual(p.render.rows.map(\.label), ["● harness"])
  }
}
