import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  private func editorScene() throws -> EditorShellFixtures.Scene {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try EditorShellFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "git バッジが揃う")
    return scene
  }

  func testEditorShell() throws {
    let scene = try editorScene()
    defer { scene.cleanup() }
    let pane = scene.pane
    let group = scene.group
    try flow(
      "editor_shell", size: NSSize(width: 1100, height: 640), render: { scene.view },
      appearances: [true, false],
      steps: [
        ("open", {}),
        (
          "menu_file",
          { pane.tree.menuTarget = "Sources/Orbe/Features/Editor/EditorSession.swift" }
        ),
        ("menu_chain_segment", { pane.tree.menuTarget = "Sources/Orbe/Features" }),
        ("menu_chain_deepest", { pane.tree.menuTarget = "Sources/Orbe/Features/Editor" }),
        (
          "sidebar_handle_hover",
          {
            pane.tree.menuTarget = nil
            pane.sidebarHandle.hover(true)
          }
        ),
        (
          "sidebar_closed",
          {
            pane.sidebarHandle.hover(false)
            pane.toggleSidebar()
          }
        ),
        ("sidebar_open", { pane.toggleSidebar() }),
        ("new_file_input", { pane.shell.createFile() }),
        ("new_folder_input", { pane.shell.createDirectory() }),
        (
          "input_cancelled",
          { pane.tree.cancelInput() }
        ),
        (
          "rename_input",
          { pane.beginRename("README.md", isDirectory: false) }
        ),
        ("rename_cancelled", { pane.tree.cancelInput() }),
        (
          "empty",
          { for document in group.editor.documents { group.editor.close(document) } }
        ),
      ])
  }

  func testEditorShellNarrow() throws {
    let scene = try editorScene()
    defer { scene.cleanup() }
    let pane = scene.pane
    try flow(
      "editor_shell_narrow", size: NSSize(width: 360, height: 480), render: { scene.view },
      steps: [
        ("trimmed", {}),
        ("drag_right_clamped", { pane.resizeSidebar(to: pane.shownSidebarWidth + 40) }),
        ("drag_left", { pane.resizeSidebar(to: pane.shownSidebarWidth - 2) }),
      ])
  }

  func testEditorBarNarrowing() throws {
    var width: CGFloat = 1100
    let steps = [1100, 1000, 900, 800, 700, 640, 600, 560].map { next in
      (label: "w\(next)", action: { width = CGFloat(next) })
    }
    try flow(
      "editor_bar_narrowing", size: NSSize(width: 1100, height: 148),
      render: {
        VStack(alignment: .leading, spacing: 8) {
          ForEach([EditorScreen.changes, .pullRequest, .files], id: \.self) { screen in
            EditorShellFixtures.bar(screen).frame(width: width)
          }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.theme.bgBase)
        .environment(\.localization, LocalizationStore(language: .ja))
      }, steps: steps)
  }

  func testEditorShellReveal() throws {
    let scene = try editorScene()
    defer { scene.cleanup() }
    let pane = scene.pane
    let group = scene.group
    let shallow = try XCTUnwrap(
      group.editor.documents.first { $0.url.lastPathComponent == "tokens.json" })
    let deep = try XCTUnwrap(
      group.editor.documents.first { $0.url.lastPathComponent == "FileTree.swift" })
    scene.warmUp(size: NSSize(width: 1100, height: 240))
    pane.window?.appearance = NSAppearance(named: .darkAqua)
    let steps: [(label: String, action: () -> Void)] = [
      ("shallow_active", { group.editor.activate(shallow) }),
      ("deep_active", { group.editor.activate(deep) }),
      ("new_file_input", { pane.shell.createFile() }),
    ]
    for (idx, step) in steps.enumerated() {
      step.action()
      RunLoop.main.run(until: Date().addingTimeInterval(0.2))
      let rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
      pane.cacheDisplay(in: pane.bounds, to: rep)
      let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
      let url = previewDir("flows").appendingPathComponent(
        String(format: "editor_shell_reveal_%02d_%@.png", idx, step.label))
      try data.write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }
}

extension ShotTestCase {
  func openFilesScene(size: NSSize) throws -> EditorShellFixtures.Scene {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try EditorShellFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    scene.warmUp(size: size)
    pumpMain(until: { scene.isReady }, "git バッジが揃う")
    try scene.openMoreFiles()
    pumpMain(until: { scene.isOpenFilesReady }, "印と状態の字が揃う")
    return scene
  }

  func renderInPlace(
    _ pane: EditorPaneView, name: String, dir: URL, appearances: [Bool],
    steps: [(label: String, action: () -> Void)]
  ) throws {
    for (idx, step) in steps.enumerated() {
      step.action()
      for dark in appearances {
        pane.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        pane.layoutSubtreeIfNeeded()
        let data = try XCTUnwrap(capturePNG(pane))
        let url = dir.appendingPathComponent(
          String(format: "%@_%02d_%@%@.png", name, idx, step.label, dark ? "" : "_light"))
        try data.write(to: url)
        print("[shot] wrote \(url.path)")
      }
    }
  }

  func listKey(_ pane: EditorPaneView, _ chars: String) {
    pane.itemList.list.list.keyDown(with: .key(chars, []))
  }

  static func arrow(_ key: NSEvent.SpecialKey) -> String { String(UnicodeScalar(key.rawValue)!) }

  func openMenu<Source>(_ list: RowListView<Source>, row: Int) -> () -> Void {
    let rect = list.rect(ofRow: row)
    let event = list.mouseEvent(.rightMouseDown, at: NSPoint(x: rect.midX, y: rect.midY))
    guard let menu = list.menu(for: event) else {
      XCTFail("行 \(row) のメニューが出ない")
      return {}
    }
    menu.delegate?.menuWillOpen?(menu)
    return { menu.delegate?.menuDidClose?(menu) }
  }

  func pressMark(_ pane: EditorPaneView, row index: Int) {
    let list = pane.itemList.list.list
    guard
      let slot = list.subviews.compactMap({ $0 as? EditorItemListRowView }).first(where: {
        $0.row == index && !$0.isHidden
      }), let mark = slot.markRect
    else { return XCTFail("行 \(index) が見えていない") }
    list.mouseDown(with: slot.mouseEvent(.leftMouseDown, at: NSPoint(x: mark.midX, y: mark.midY)))
  }
}

extension DesignFlowSnapshotTests {
  func testEditorDock() throws {
    let size = NSSize(width: 1100, height: 640)
    let scene = try openFilesScene(size: size)
    defer { scene.cleanup() }
    let pane = scene.pane
    let owner = EditorShellFixtures.DockPopupOwner(popup: pane.popup)
    try renderInPlace(
      pane, name: "editor_dock", dir: previewDir("flows"), appearances: [true, false],
      steps: [
        ("open", { pane.popup.toggle(owner) }),
        (
          "typed",
          {
            owner.field.insertText(
              "fix: 置き場の仮の中身", replacementRange: NSRange(location: NSNotFound, length: 0))
          }
        ),
        ("escape", { owner.field.keyDown(with: .key("\u{1b}", [])) }),
        ("reopen", { pane.popup.toggle(owner) }),
        ("item_list", { _ = pane.performKeyEquivalent(with: .key("p")) }),
        ("item_list_closed", { self.listKey(pane, "\u{1b}") }),
        ("reopen_again", { pane.popup.toggle(owner) }),
        ("menu", { owner.showsMenu = true }),
        ("command_return", { _ = pane.performKeyEquivalent(with: .key("\r")) }),
      ])
  }

  func testEditorShellOpenFiles() throws {
    let size = NSSize(width: 1100, height: 640)
    let scene = try openFilesScene(size: size)
    defer { scene.cleanup() }
    let pane = scene.pane
    var closeMenu: () -> Void = {}
    try renderInPlace(
      pane, name: "editor_shell_open_files", dir: previewDir("flows"),
      appearances: [true, false],
      steps: [
        ("button", { pane.shell.toggleItemList() }),
        ("down", { self.listKey(pane, Self.arrow(.downArrow)) }),
        ("enter", { self.listKey(pane, "\r") }),
        ("command_p", { _ = pane.performKeyEquivalent(with: .key("p")) }),
        ("menu", { closeMenu = self.openMenu(pane.itemList.list.list, row: 3) }),
        (
          "detail",
          {
            closeMenu()
            self.listKey(pane, Self.arrow(.rightArrow))
          }
        ),
        ("back", { self.listKey(pane, Self.arrow(.leftArrow)) }),
        ("close_row", { self.pressMark(pane, row: 4) }),
        ("escape", { self.listKey(pane, "\u{1b}") }),
        ("sidebar_closed", { pane.toggleSidebar() }),
        ("sidebar_closed_open", { pane.shell.toggleItemList() }),
      ])
  }
}

extension DesignFlowSnapshotTests {
  func testEditorShellFilter() throws {
    let size = NSSize(width: 1100, height: 640)
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try EditorShellFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp(size: size)
    pumpMain(until: { scene.isReady }, "git バッジが揃う")
    let tree = scene.pane.tree
    func filter(_ text: String) {
      tree.setFilterText(text)
      pumpMain(until: { tree.filter.shown?.text == text }, timeout: 10, "「\(text)」の結果が届く")
    }
    try renderInPlace(
      scene.pane, name: "editor_shell_filter", dir: previewDir("flows"),
      appearances: [true, false],
      steps: [
        ("typed", { filter("e") }),
        ("folder_collapsed", { tree.toggle("docs") }),
        ("refined", { filter("ee") }),
        ("no_match", { filter("zzq") }),
        ("cleared", { tree.setFilterText("") }),
      ])
  }
}

extension ColumnResizeHandle {
  func hover(_ hovered: Bool) {
    let event = mouseEvent(.mouseMoved, at: .zero)
    if hovered { mouseEntered(with: event) } else { mouseExited(with: event) }
  }
}
