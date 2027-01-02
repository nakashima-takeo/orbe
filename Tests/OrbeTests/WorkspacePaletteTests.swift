import XCTest

@testable import Orbe

@MainActor
final class WorkspacePaletteTests: OrbeTestCase {
  static let ids = (0..<4).map { _ in UUID() }

  func palette() -> WorkspacePaletteModel {
    WorkspacePaletteModel(localization: LocalizationStore(language: .ja))
  }

  func items(_ names: [(String, Bool)]) -> [WorkspacePaletteModel.Item] {
    names.enumerated().map {
      WorkspacePaletteModel.Item(
        id: Self.ids[$0.offset], name: $0.element.0, isActive: $0.element.1,
        dir: "/tmp/\($0.element.0)", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false))
    }
  }

  func send(_ p: WorkspacePaletteModel, _ selector: Selector) {
    if selector == enter {
      p.render.onActivate()
    } else if selector == esc {
      p.render.onEscape()
    } else if selector == down {
      p.render.onDown()
    } else if selector == up {
      p.render.onUp()
    } else if selector == right {
      _ = p.render.onRight()
    }
  }
  var enter: Selector { #selector(NSResponder.insertNewline(_:)) }
  var esc: Selector { #selector(NSResponder.cancelOperation(_:)) }
  var down: Selector { #selector(NSResponder.moveDown(_:)) }
  var up: Selector { #selector(NSResponder.moveUp(_:)) }
  var right: Selector { #selector(NSResponder.moveRight(_:)) }

  func key(_ p: WorkspacePaletteModel, _ keyCode: UInt16) {
    switch keyCode {
    case kDown: p.render.onDown()
    case kUp: p.render.onUp()
    case kReturn: p.render.onActivate()
    case kLeft: p.render.onLeft()
    case kEsc: p.render.onEscape()
    default: break
    }
  }
  let kDown: UInt16 = 125, kUp: UInt16 = 126, kReturn: UInt16 = 36, kLeft: UInt16 = 123,
    kEsc: UInt16 = 53

  func type(_ p: WorkspacePaletteModel, _ text: String) {
    p.render.query = text
    p.render.onQueryChange()
  }

  func testMoveUpFromTopWrapsToCreateFlowRow() {
    let p = palette()
    var switched: UUID?
    var createFlow = false
    p.onSwitch = { switched = $0 }
    p.onCreateFlow = { _ in createFlow = true }
    p.setItems(items([("a", true), ("b", false)]))
    send(p, up)
    send(p, enter)
    XCTAssertTrue(createFlow, "末尾の常設 createFlow 行へラップし Enter で作成フォームへ")
    XCTAssertNil(switched)
  }

  func testTypingFilterIsCaseInsensitive() {
    let p = palette()
    var switched: UUID?
    p.onSwitch = { switched = $0 }
    p.setItems(items([("Default", true), ("API", false), ("Web", false)]))
    type(p, "WE")
    send(p, enter)
    XCTAssertEqual(switched, Self.ids[2], "'WE' は大小無視で 'Web' に一致")
  }

  func testDormantWorkspaceRowIsDimmed() {
    let p = palette()
    p.setItems([
      WorkspacePaletteModel.Item(
        id: Self.ids[0], name: "live", isActive: true, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false)),
      WorkspacePaletteModel.Item(
        id: Self.ids[1], name: "sleep", isActive: false, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: true)),
    ])
    XCTAssertEqual(p.render.rows.count, 3, "2 workspace ＋ 末尾の常設 createFlow 行")
    XCTAssertFalse(p.render.rows[0].dimmed, "起きている workspace の行は減光しない")
    XCTAssertTrue(p.render.rows[1].dimmed, "休眠 workspace の行は減光する")
    XCTAssertTrue(p.render.rows[2].createStyle, "末尾は作成導線（createFlow）の行")
  }

  func testRightArrowDrillsThenRenameCommits() {
    let p = palette()
    var renamed: (UUID, String)?
    p.onRename = { renamed = ($0, $1) }
    p.setItems(items([("default", true), ("api", false)]))
    send(p, down)
    send(p, right)
    key(p, kReturn)
    send(p, enter)
    XCTAssertEqual(renamed?.0, Self.ids[1], "改名対象は潜った先の workspace")
    XCTAssertEqual(renamed?.1, "api", "改名は現名プリフィルで確定")
  }

  func testCloseKeepsTheSelectedActionUntilTheActiveWorkspaceIsReloaded() {
    let p = palette()
    p.setItems(items([("origin", false), ("B", true), ("C", false), ("D", false)]))
    var requested: UUID?
    p.onClose = { requested = $0 }
    type(p, "B")
    send(p, right)
    p.render.onJumpBottom()
    let closeRow = p.render.selected

    key(p, kReturn)
    XCTAssertEqual(requested, Self.ids[1], "絞り込んでも B を指す")
    XCTAssertEqual(p.render.breadcrumb, "‹ B")
    XCTAssertEqual(p.render.selected, closeRow)

    p.setItems(items([("origin", false), ("C", true), ("D", false)]), resetToActive: true)
    XCTAssertNil(p.render.breadcrumb)
    XCTAssertTrue(p.render.fieldVisible)
    XCTAssertEqual(p.render.query, "")
    XCTAssertEqual(p.render.rows[p.render.selected].label, "C")
  }

  func testDrillThenSetDirCommitsWithPrefill() {
    let p = palette()
    var setDir: (UUID, String)?
    p.onSetDir = { setDir = ($0, $1) }
    p.setItems(items([("default", true), ("api", false)]))
    send(p, down)
    send(p, right)
    key(p, kDown)
    key(p, kReturn)
    send(p, enter)
    XCTAssertEqual(setDir?.0, Self.ids[1], "対象は潜った先の workspace")
    XCTAssertEqual(setDir?.1, "/tmp/api", "現ディレクトリをプリフィルして確定")
  }

  func testSetDirEmptyDoesNotCommit() {
    let p = palette()
    var setDir: (UUID, String)?
    p.onSetDir = { setDir = ($0, $1) }
    p.setItems(items([("default", true)]))
    send(p, right)
    key(p, kDown)
    key(p, kReturn)
    XCTAssertEqual(p.render.query, "/tmp/default", "setDir モードに入り現 dir がプリフィルされている")
    type(p, "   ")
    send(p, enter)
    XCTAssertNil(setDir, "空ディレクトリの確定は無視（現状維持）")
  }

  func testSubmenuFollowsItemPermissions() {
    let l10n = LocalizationStore(language: .ja)
    for (canSetDir, canClose, expected) in [
      (true, false, [l10n.string(.wsActionRename), l10n.string(.wsActionSetDir)]),
      (false, false, [l10n.string(.wsActionRename)]),
    ] {
      let p = palette()
      p.setItems([
        WorkspacePaletteModel.Item(
          id: Self.ids[0], name: "only", isActive: true, dir: "/", canSetDir: canSetDir,
          canClose: canClose, live: .init(rollup: [], dormant: false))
      ])
      send(p, right)
      XCTAssertEqual(
        p.render.rows.map(\.label), expected, "canSetDir=\(canSetDir) canClose=\(canClose)")
    }
  }

  func testLeftAndEscReturnFromSubmenuToListWithoutDismissing() {
    for (name, back) in [("←", kLeft), ("Esc", kEsc)] {
      let p = palette()
      var switched: UUID?
      var dismissed = false
      p.onSwitch = { switched = $0 }
      p.onDismiss = { dismissed = true }
      p.setItems(items([("default", true), ("api", false)]))
      send(p, right)
      key(p, back)
      XCTAssertFalse(dismissed, "\(name) は詳細→一覧で、パレットは閉じない")
      send(p, enter)
      XCTAssertEqual(switched, Self.ids[0], "\(name) で一覧へ戻り Enter で先頭へ切り替わる")
    }
  }

  func testEscFromListDismisses() {
    let p = palette()
    var dismissed = false
    p.onDismiss = { dismissed = true }
    p.setItems(items([("default", true)]))
    send(p, esc)
    XCTAssertTrue(dismissed, "一覧の Esc は onDismiss")
  }

  func testEscDuringRenameReturnsToSubmenuNotDismiss() {
    let p = palette()
    var dismissed = false
    var renamed: (UUID, String)?
    p.onDismiss = { dismissed = true }
    p.onRename = { renamed = ($0, $1) }
    p.setItems(items([("default", true), ("api", false)]))
    send(p, down)
    send(p, right)
    key(p, kReturn)
    send(p, esc)
    XCTAssertFalse(dismissed, "改名中の Esc はパレットを閉じない")
    XCTAssertNil(renamed, "Esc 取消では改名を確定しない")
    XCTAssertEqual(p.render.breadcrumb, "‹ api", "改名中の Esc は api の詳細メニューへ戻る")
  }
}

extension WorkspacePaletteTests {

  func testListReloadPreservesFilterAndSelectionUnlessResetToActive() {
    let p = palette()
    p.setItems(items([("api", false), ("api-dev", false), ("web", true), ("docs", false)]))
    type(p, "api")
    send(p, down)
    let remaining = items([("api", false), ("api-dev", false), ("web", true)])

    p.setItems(remaining, resetToActive: false)
    XCTAssertEqual(p.render.query, "api")
    XCTAssertEqual(p.render.rows[p.render.selected].label, "api-dev")

    p.setItems(remaining, resetToActive: true)
    XCTAssertEqual(p.render.query, "")
    XCTAssertEqual(p.render.rows[p.render.selected].label, "web")
  }
}
