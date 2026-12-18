import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// Changes の一覧（「すべての変更」と 2 区分）と個別の flow（fixture は `ScmFixtures.sectionsScene`——見本の左の列に近い区分の中身。
/// 窓は見本と同じ 1440×1000 で、差分は並列）: 自動で出た「すべての変更」一覧（並列）→ 窓を 1100 に狭めたインラインの
/// 「すべての変更」一覧 → 1440 に戻してステージ済みの見出しを押した区分の一覧（先頭の帯と「すべて表示」）→ 帯の「すべて表示」で
/// 「すべての変更」へ戻る → 一覧のパスから入った個別（「一覧」の戻りボタン）→ 「一覧」で「すべての変更」へ戻る → 行の無いファイルの
/// 個別（左の列に選択が無い）→ 絞り込みで合う行が無い → 左の列を閉じた ⌘P の一覧（先頭に「すべての変更」親の行）→ 親の行を決めた
/// 一覧（今の項目は区分の一覧の名前）→ ステージ済みをコミットして空になった区分の「なし」と、空の区分の一覧（「すべて表示」あり）。
/// 各手順を dark と light（`_light`）の両方で撮る。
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

  /// 「すべての変更」のインライン化・区分一覧・帯の「すべて表示」を行き来する手順。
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

  /// 一覧から個別へ入り「一覧」で戻る・行の無いファイル・絞り込みで合う行が無い手順。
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
