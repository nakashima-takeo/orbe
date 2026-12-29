import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderEditorShellSnapshots(dir: URL) throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try EditorShellFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "git バッジが揃う")
    try writePNG(
      scene.view, size: NSSize(width: 1100, height: 640), name: "editor_shell.png", dir: dir)
    try writePNG(
      scene.view, size: NSSize(width: 360, height: 480), name: "editor_shell_narrow.png", dir: dir)
  }

  func renderEditorBarSnapshots(dir: URL) throws {
    try writePNG(
      EditorShellFixtures.barParts(), size: NSSize(width: 900, height: 240),
      name: "editor_bar_parts.png", dir: dir)
    let widths: [CGFloat] = [1100, 820, 600]
    for (screen, name) in [
      (EditorScreen.changes, "changes"), (.pullRequest, "pull_request"), (.files, "files"),
    ] {
      try writePNG(
        EditorShellFixtures.bars(screen, widths: widths), size: NSSize(width: 1100, height: 148),
        name: "editor_bar_\(name).png", dir: dir)
    }
    try writePNG(
      EditorShellFixtures.filesFindBars(), size: NSSize(width: 1100, height: 236),
      name: "editor_bar_files_find.png", dir: dir)
    try writePNG(
      EditorShellFixtures.filesActionBars(), size: NSSize(width: 1100, height: 368),
      name: "editor_bar_files_action.png", dir: dir)
  }

  func renderEditorDockSnapshots(dir: URL) throws {
    let size = NSSize(width: 760, height: 420)
    let plain = EditorShellFixtures.DockPopupOwner(popup: nil)
    try writePNG(
      EditorShellFixtures.dock(owner: plain, cards: false, height: 300), size: size,
      name: "editor_dock_popup.png", dir: dir)
    try writePNG(
      EditorShellFixtures.dock(owner: plain, cards: true, height: 300), size: size,
      name: "editor_dock_cards.png", dir: dir)
    let tinted = EditorShellFixtures.DockPopupOwner(popup: nil, tint: Color.theme.success)
    try writePNG(
      EditorShellFixtures.dock(owner: tinted, cards: false, height: 300), size: size,
      name: "editor_dock_tinted.png", dir: dir)
    try writePNG(
      EditorShellFixtures.dock(owner: nil, cards: true, height: 300), size: size,
      name: "editor_dock_cards_only.png", dir: dir)
    let menu = EditorShellFixtures.DockPopupOwner(popup: nil)
    menu.showsMenu = true
    try writePNG(
      EditorShellFixtures.dock(owner: menu, cards: true, height: 300), size: size,
      name: "editor_dock_menu.png", dir: dir)
    let long = EditorShellFixtures.DockPopupOwner(popup: nil)
    long.field.string = (1...10).map { "行 \($0)" }.joined(separator: "\n")
    try writePNG(
      EditorShellFixtures.dock(owner: long, cards: true, height: 220), size: size,
      name: "editor_dock_short.png", dir: dir)
  }

  func renderEditorShellOpenFilesSnapshots(dir: URL) throws {
    let scene = try openFilesScene(size: NSSize(width: 1100, height: 640))
    defer { scene.cleanup() }
    let pane = scene.pane
    let session = scene.group.editor
    func activate(_ name: String) {
      if let document = session.documents.first(where: { $0.url.lastPathComponent == name }) {
        session.activate(document.url)
      }
    }
    try renderInPlace(
      pane, name: "editor_shell_open_files", dir: dir, appearances: [true, false],
      steps: [
        ("list", { pane.shell.toggleItemList() }),
        ("detail_preview", { self.listKey(pane, Self.arrow(.rightArrow)) }),
        (
          "detail_file",
          {
            self.listKey(pane, Self.arrow(.leftArrow))
            self.listKey(pane, Self.arrow(.downArrow))
            self.listKey(pane, Self.arrow(.rightArrow))
          }
        ),
        (
          "bar_preview",
          {
            self.listKey(pane, "\u{1b}"); activate("tokens.json")
          }
        ),
        ("bar_preview_search_field", { pane.showProjectSearch(seed: nil) }),
        ("bar_preview_key", { pane.window?.makeFirstResponder(pane.searchResults.list) }),
        (
          "bar_unsaved",
          {
            pane.filesPanel = .files; activate("notes.txt")
          }
        ),
        ("bar_disk_changed", { activate("README.md") }),
      ])
  }
}
