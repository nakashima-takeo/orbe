import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testEditorPr() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "PR の中身と手元とのずれが揃う")
    var current = scene
    var others: [PrFixtures.Scene] = []
    defer { others.forEach { $0.cleanup() } }
    let switchTo = { (answer: PrFixtures.Answer) in
      guard
        let next = try? PrFixtures.scene(answer, queriesRoot: queriesRoot, in: TestScratch.caseDir)
      else { return XCTFail("fixture") }
      next.warmUp()
      pumpMain(until: { next.isReady }, "答えが出る")
      others.append(next)
      current = next
    }
    try flow(
      "editor_pr", size: NSSize(width: 1100, height: 640), render: { current.view },
      until: {
        current.isReady && (current.pane.diffList == nil || current.isDiffReady)
          && (!current.panel.isDescriptionOpen
            || (current.pane.diffList?.lead as? PrOverviewZone)?.isDescriptionSettled == true)
      },
      appearances: [true, false],
      steps: prPanelSteps(scene) + prFilterSteps(scene) + prOverviewSteps(scene)
        + prAnswerSteps(switchTo))
  }

  private func prPanelSteps(_ scene: PrFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let panel = scene.panel
    let pane = scene.pane
    var closeMenu: () -> Void = {}
    return [
      (
        "open",
        {
          panel.click(.file("src/agent/StateHooks.swift"))
          pumpMain(
            until: { pane.showsDiff(of: "src/agent/StateHooks.swift") }, "押した行の diff")
        }
      ),
      (
        "menu",
        {
          guard let row = panel.layout.index[.file("README.md")] else {
            return XCTFail("README.md の行が無い")
          }
          closeMenu = self.openMenu(pane.pullRequestList.list, row: row)
        }
      ),
      (
        "viewed",
        {
          closeMenu()
          panel.toggleViewed("README.md")
        }
      ),
      (
        "folder_unviewed",
        {
          panel.toggleViewed(folder: [
            "src/agent/EmitBuffer.swift", "src/agent/HookRegistry.swift",
          ])
        }
      ),
      ("list", { pane.sidebar.setPullRequestFilesAsTree(false) }),
    ]
  }

  private func prFilterSteps(_ scene: PrFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let panel = scene.panel
    let pane = scene.pane
    return [
      (
        "filtered",
        {
          pane.sidebar.setPullRequestFilesAsTree(true)
          panel.setFilterText("hook")
        }
      ),
      (
        "unviewed_only",
        {
          panel.setFilterText("")
          panel.toggleUnviewedOnly()
        }
      ),
      (
        "commented_only",
        {
          panel.toggleUnviewedOnly()
          panel.toggleCommentedOnly()
        }
      ),
      (
        "no_match",
        {
          panel.toggleCommentedOnly()
          panel.setFilterText("zzz")
        }
      ),
      (
        "commits",
        {
          panel.setFilterText("")
          pane.selectPullRequestTab(.commits)
        }
      ),
    ]
  }

  private func prOverviewSteps(_ scene: PrFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let panel = scene.panel
    let pane = scene.pane
    return [
      (
        "overview",
        {
          pane.selectPullRequestTab(.files)
          panel.click(.overview)
        }
      ),
      ("description", { panel.isDescriptionOpen = true }),
      ("focus", { pane.toggleSidebar() }),
    ]
  }

  private func prAnswerSteps(_ switchTo: @escaping (PrFixtures.Answer) -> Void) -> [(
    label: String, action: () -> Void
  )] {
    [
      ("no_pull_request", { switchTo(.noPullRequest(published: true)) }),
      ("unpublished", { switchTo(.noPullRequest(published: false)) }),
      ("gh_unauthed", { switchTo(.unavailable(.ghUnauthed)) }),
      ("not_fetched", { switchTo(.notFetched) }),
      ("default_branch", { switchTo(.defaultBranch) }),
      ("emoji", { switchTo(.emoji) }),
      ("no_files", { switchTo(.noFiles) }),
    ]
  }
}
