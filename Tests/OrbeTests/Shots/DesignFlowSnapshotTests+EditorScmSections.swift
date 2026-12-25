import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testEditorScmSections() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try ScmFixtures.sectionsScene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp(size: NSSize(width: 1440, height: 1000))
    pumpMain(until: { scene.isSectionsReady }, "区分の中身が揃う")
    let pane = scene.pane
    pumpMain(until: { Self.listIsPlaced(pane) }, "既定の一覧が出る")
    try renderInPlace(
      pane, name: "editor_scm_sections", dir: previewDir("flows"), appearances: [true, false],
      steps: [("all_changes", {})] + listSwitchSteps(scene) + detailAndFilterSteps(scene)
        + itemListSteps(scene))
  }

  private static let stream = "Sources/Orbe/Features/Editor/ChangesStream.swift"

  private func listSwitchSteps(_ scene: ScmFixtures.Scene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    let panel = scene.panel
    return [
      (
        "all_changes_inline",
        {
          pane.window?.setContentSize(NSSize(width: 1100, height: 1000))
          pane.layoutSubtreeIfNeeded()
          pumpMain(
            until: { Self.listIsPlaced(pane) && Self.everySectionHasOneSide(pane) }, "インラインの一覧")
        }
      ),
      (
        "staged_list",
        {
          pane.window?.setContentSize(NSSize(width: 1440, height: 1000))
          pane.layoutSubtreeIfNeeded()
          panel.click(.section(.staged))
          pumpMain(
            until: { pane.shownScmList == .section(.staged) && Self.listIsPlaced(pane) },
            "ステージ済みの一覧")
        }
      ),
      (
        "show_all",
        {
          pane.diffList?.lead?.zone(.pressed(ScmListLead.Action.showAll))
          pumpMain(
            until: { pane.shownScmList == .allChanges && Self.listIsPlaced(pane) },
            "帯のすべて表示で戻る")
        }
      ),
    ]
  }

  private func detailAndFilterSteps(_ scene: ScmFixtures.Scene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    let panel = scene.panel
    let stream = Self.stream
    return [
      (
        "from_list",
        {
          let key = EditorDiff.Key(root: panel.root, path: stream, kind: .allChanges)
          pane.diffList?.header(of: key)?.zone(.pressed(DiffHeaderControl.path))
          pumpMain(until: { pane.showsDiff(of: stream) }, "パスから入った個別")
        }
      ),
      (
        "back",
        {
          let key = EditorDiff.Key(root: panel.root, path: stream, kind: .workingTree)
          pane.diffList?.header(of: key)?.zone(.pressed(DiffHeaderControl.back))
          pumpMain(
            until: { pane.shownScmList == .allChanges && Self.listIsPlaced(pane) },
            "戻ったすべての変更一覧")
        }
      ),
      (
        "unlisted",
        {
          let key = EditorDiff.Key(root: panel.root, path: "README.md", kind: .workingTree)
          pane.openScmDiff(key, .browse)
          pumpMain(until: { pane.showsDiff(of: "README.md") }, "行の無いファイルの個別")
        }
      ),
      (
        "filter_none",
        {
          panel.setFilter("zzz")
          pumpMain(until: { panel.layout.items.count == 5 }, "すべての変更と合う行の無い 2 区分")
        }
      ),
    ]
  }

  private func itemListSteps(_ scene: ScmFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let pane = scene.pane
    let panel = scene.panel
    let stream = Self.stream
    return [
      (
        "item_list",
        {
          panel.setFilter("")
          let row = ScmRowID.file(.changes, stream)
          pumpMain(until: { panel.layout.index[row] != nil }, "絞り込みを外した行の組")
          panel.click(row)
          pumpMain(until: { pane.showsDiff(of: stream) }, "変更の個別")
          pane.toggleSidebar()
          pumpMain(until: { pane.shell.currentItem != nil }, "今の項目のボタン")
          pane.shell.toggleItemList()
        }
      ),
      (
        "parent_chosen",
        {
          guard let rows = pane.itemList.content?.rows, let selection = pane.itemList.selection,
            let from = rows.index(of: selection),
            let to = rows.index(of: DiffListID.section(.staged))
          else { return }
          for _ in 0..<(from - to) { self.listKey(pane, Self.arrow(.upArrow)) }
          self.listKey(pane, "\r")
          pumpMain(until: { Self.listIsPlaced(pane) }, "親の行の一覧")
        }
      ),
      (
        "empty_staged",
        {
          pane.toggleSidebar()
          try? scene.git(["commit", "-qm", "editor: 面を重ねる"])
          pumpMain(
            until: { panel.changes.staged.isEmpty && Self.listIsPlaced(pane) },
            "空の区分の一覧")
        }
      ),
    ]
  }

  private static func everySectionHasOneSide(_ pane: EditorPaneView) -> Bool {
    guard let list = pane.diffList else { return false }
    return list.prepared.values.allSatisfy { $0.content != .ready || $0.shownSurfaces.count == 1 }
  }

  static func listIsPlaced(_ pane: EditorPaneView) -> Bool {
    guard pane.diff == nil, let list = pane.diffList else { return false }
    let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
    return visible.allSatisfy { list.diff(of: $0)?.content == .ready }
  }
}
