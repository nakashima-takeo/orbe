import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// Changes の区分の一覧と個別の flow（fixture は `ScmFixtures.sectionsScene`——見本の左の列に近い区分の中身。窓は見本と同じ
/// 1440×1000 で、差分は並列）: 自動で出た「変更」の一覧（先頭の帯つき）→ ステージ済みの見出しを押した一覧 → 一覧のパスから
/// 入った個別（「一覧」の戻りボタン）→ 「一覧」で戻った一覧 → 窓を 1100 に狭めたインラインの一覧 → 行の無いファイルの個別（左の列に選択が無い）→ 絞り込みで
/// 合う行が無い → 左の列を閉じた ⌘P の一覧（区分の親の行とファイルの行）→ 親の行を決めた一覧（今の項目は区分の一覧の名前）→
/// ステージ済みをコミットして空になった区分の「なし」と、空の区分の一覧。各手順を dark と light（`_light`）の両方で撮る。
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
      steps: [("changes_list", {})] + sidebarSteps(scene) + itemListSteps(scene))
  }

  private static let stream = "Sources/Orbe/Features/Editor/ChangesStream.swift"

  /// 左の列と見出しから一覧と個別を行き来する手順。
  private func sidebarSteps(_ scene: ScmFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let pane = scene.pane
    let panel = scene.panel
    let stream = Self.stream
    return [
      (
        "staged_list",
        {
          panel.click(ScmRowID(section: .staged, path: nil))
          pumpMain(until: { Self.listIsPlaced(pane) }, "ステージ済みの一覧")
        }
      ),
      (
        "from_list",
        {
          let key = EditorDiff.Key(root: panel.root, path: stream, kind: .staged)
          pane.diffList?.headers[key]?.zone(.pressed(DiffHeaderControl.path))
          pumpMain(until: { pane.showsDiff(of: stream) }, "パスから入った個別")
        }
      ),
      (
        "back",
        {
          let key = EditorDiff.Key(root: panel.root, path: stream, kind: .staged)
          pane.diffList?.headers[key]?.zone(.pressed(DiffHeaderControl.back))
          pumpMain(until: { Self.listIsPlaced(pane) }, "戻った一覧")
        }
      ),
      (
        "inline_list",
        {
          pane.window?.setContentSize(NSSize(width: 1100, height: 1000))
          pane.layoutSubtreeIfNeeded()
          pumpMain(
            until: { Self.listIsPlaced(pane) && Self.everySectionHasOneSide(pane) }, "インラインの一覧")
        }
      ),
      (
        "unlisted",
        {
          pane.window?.setContentSize(NSSize(width: 1440, height: 1000))
          pane.layoutSubtreeIfNeeded()
          let key = EditorDiff.Key(root: panel.root, path: "README.md", kind: .workingTree)
          pane.openScmDiff(key, .browse)
          pumpMain(until: { pane.showsDiff(of: "README.md") }, "行の無いファイルの個別")
        }
      ),
      (
        "filter_none",
        {
          panel.setFilter("zzz")
          pumpMain(until: { panel.layout.items.count == 4 }, "合う行の無い 2 区分")
        }
      ),
    ]
  }

  /// 左の列を閉じた ⌘P の一覧から区分の一覧を出し、ステージ済みを空にする手順。
  private func itemListSteps(_ scene: ScmFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let pane = scene.pane
    let panel = scene.panel
    let stream = Self.stream
    return [
      (
        "item_list",
        {
          panel.setFilter("")
          let row = ScmRowID(section: .changes, path: stream)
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

  /// 一覧の用意した区画が、どれもインライン（面 1 枚）で並んだ。
  private static func everySectionHasOneSide(_ pane: EditorPaneView) -> Bool {
    guard let list = pane.diffList else { return false }
    return list.prepared.values.allSatisfy { $0.content != .ready || $0.shownSurfaces.count == 1 }
  }

  /// 本体に区分の一覧が出て、見えている区画の差分が揃った（区画が無ければ一覧が出ただけで揃ったとする）。
  static func listIsPlaced(_ pane: EditorPaneView) -> Bool {
    guard pane.diff == nil, let list = pane.diffList else { return false }
    let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
    return visible.allSatisfy { list.diff(of: $0)?.content == .ready }
  }
}
