import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerWorkspaceTests: OrbeTestCase {

  func testRenameActiveWorkspaceUpdatesTitle() {
    let wc = WindowController()
    wc.session.createWorkspace(name: "old", rootPath: "/tmp/ws-old")
    wc.session.renameWorkspace(wc.activeWorkspace, to: "new")
    XCTAssertEqual(wc.window.title, "new", "アクティブ workspace の改名は title に反映")
  }

  func testRenameInactiveWorkspaceIsRetained() {
    let wc = WindowController()
    wc.session.createWorkspace(name: "tmp", rootPath: "/tmp/ws-tmp")
    let tmp = wc.activeWorkspace
    wc.session.switchWorkspace(to: 0)
    wc.session.renameWorkspace(tmp, to: "renamed")
    XCTAssertEqual(wc.window.title, "default", "非アクティブの改名はアクティブ title を変えない")
    wc.session.switchWorkspace(to: tmp)
    XCTAssertEqual(wc.window.title, "renamed", "切替後に改名後の名前が見える")
  }

  func testCloseActiveWorkspaceSwitchesToAnother() {
    let wc = WindowController()
    wc.session.createWorkspace(name: "second", rootPath: "/tmp/ws-second")
    XCTAssertEqual(wc.window.title, "second")
    wc.closeWorkspace(wc.activeWorkspace)
    XCTAssertEqual(wc.window.title, "default", "アクティブ削除後は残った workspace がアクティブ")
  }

  func testOnlyARemovedWorkspaceIsReported() {
    let wc = WindowController()
    var removed: [UUID] = []
    wc.session.onWorkspaceRemoved = { removed.append($0) }
    wc.session.createWorkspace(name: "second", rootPath: "/tmp/ws-second")
    let second = wc.workspaces[wc.activeWorkspace].id

    wc.closeWorkspace(wc.activeWorkspace)
    wc.closeWorkspace(wc.activeWorkspace)

    XCTAssertEqual(removed, [second])
  }

  func testPaletteSelectsActiveWorkspaceAfterClosingWithoutConfirmation() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    let states = ["origin", "current", "below", "other"].map {
      WorkspaceState(name: $0, rootPath: "/tmp", activeTab: 0, tabs: [])
    }
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 1, workspaces: states))
    let wc = WindowController(window: OrbeWindowFake())
    wc.showWorkspacePalette()
    nextTurn()

    for name in ["below", "origin", "current"] {
      try wc.requestWorkspaceCloseFromPalette(name)

      XCTAssertNil(wc.window.attachedSheet, name)
      XCTAssertFalse(wc.workspaces.contains { $0.name == name }, name)
      try wc.assertActiveWorkspaceSelected()
    }
  }

  func testOpenPaletteKeepsPointingAtTheSameWorkspaceAfterAnotherIsRemoved() throws {
    let wc = WindowController()
    for name in ["first", "second", "third"] {
      wc.session.createWorkspace(name: name, rootPath: "/tmp/ws-\(name)")
    }
    wc.showWorkspacePalette()
    let palette = try XCTUnwrap(wc.model.workspacePalette)
    let second = try XCTUnwrap(palette.items.first { $0.name == "second" })

    let first = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "first" })
    wc.session.closeWorkspace(first, origin: .controlAPI)
    palette.onRename?(second.id, "renamed")
    palette.onSwitch?(second.id)

    XCTAssertEqual(wc.regularWorkspaces.map(\.name), ["default", "renamed", "third"])
    XCTAssertEqual(wc.current.id, second.id)
    XCTAssertEqual(wc.model.overlay, .none)
  }

  func testWorkspacePaletteReceivesKeyEquivalentsOnlyWhileOpen() throws {
    let wc = WindowController()
    let commandD = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: wc.window.windowNumber, context: nil, characters: "d",
        charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2))
    let content = try XCTUnwrap(wc.window.contentView)
    wc.showWorkspacePalette()
    let palette = try XCTUnwrap(wc.model.workspacePalette)
    XCTAssertFalse(content.performKeyEquivalent(with: commandD), "受け手の無いキーは消費しない")

    var received = 0
    palette.onKey = { event in
      received += event.charactersIgnoringModifiers == "d" ? 1 : 0
      return true
    }
    XCTAssertTrue(content.performKeyEquivalent(with: commandD))
    XCTAssertEqual(received, 1)

    wc.dismissPalette()
    XCTAssertFalse(content.performKeyEquivalent(with: commandD))
    XCTAssertEqual(received, 1, "閉じた後は届かない")
  }

  func testPalettePinsHomeThenOriginWorkspace() throws {
    let t1 = Date(timeIntervalSinceReferenceDate: 1_000)
    let t2 = Date(timeIntervalSinceReferenceDate: 2_000)
    let t3 = Date(timeIntervalSinceReferenceDate: 3_000)
    func state(_ name: String, _ stamp: Date?) -> WorkspaceState {
      WorkspaceState(
        name: name, rootPath: "/", activeTab: 0,
        tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)],
        lastUsedAt: stamp)
    }
    let home = WorkspaceState(name: "Home", rootPath: "/", activeTab: 0, tabs: [])
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 4,
        workspaces: [
          home, state("origin", t1), state("never", nil), state("older", t2), state("newer", t3),
        ], homeWorkspaceId: home.id))

    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    let wc = WindowController()
    wc.showWorkspacePalette()
    try wc.assertActiveWorkspaceSelected()
    pumpMain(until: { wc.window.firstResponder is NSTextView }, "一覧の絞り込み欄にフォーカスが移る")
    let rows = try XCTUnwrap(wc.model.workspacePalette?.render.rows)
    let names = rows.dropLast().map(\.label)
    XCTAssertEqual(
      names, ["Home", "origin", "newer", "older", "never"],
      "Home → 最初の通常 workspace（最古でも固定）→ 残りは MRU（now 再刻印の newer → older → 日時の無い never）")
  }

  func testFreshLaunchHasDefaultAndHomeWithPaletteActionsFromTheStore() throws {
    let wc = WindowController()
    XCTAssertEqual(wc.workspaces.map(\.name), ["default", "Home"])
    XCTAssertEqual(wc.activeWorkspace, 0)
    XCTAssertEqual(wc.workspaces.map(\.tabs.count), [1, 0])

    wc.showWorkspacePalette()
    let items = try XCTUnwrap(wc.model.workspacePalette?.items)
    XCTAssertEqual(items.map(\.name), ["Home", "default"])
    XCTAssertEqual(items.map(\.canSetDir), [false, true])
    XCTAssertEqual(items.map(\.canClose), [false, false])

    wc.dismissPalette()
    wc.session.createWorkspace(name: "second", rootPath: "/tmp/ws-second")
    wc.showWorkspacePalette()
    let after = try XCTUnwrap(wc.model.workspacePalette?.items)
    XCTAssertEqual(
      Dictionary(uniqueKeysWithValues: after.map { ($0.name, $0.canClose) }),
      ["Home": false, "default": true, "second": true], "通常が 2 つ以上なら default も消せる")
  }
}
