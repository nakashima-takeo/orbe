import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testEditorGitFailure() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let changes = try ScmFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { changes.cleanup() }
    let pullRequest = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { pullRequest.cleanup() }
    let pullRequestGit = FixtureGit(directory: pullRequest.directory)
    try changes.git.makeUnreadable()
    try pullRequestGit.makeUnreadable()
    changes.warmUp()
    pullRequest.warmUp()
    pumpMain(
      until: { changes.panel.isUnavailable && pullRequest.isReady }, "調べられないと分かる")
    var shown = AnyView(changes.view)
    try flow(
      "editor_git_failure", size: NSSize(width: 1100, height: 640), render: { shown },
      appearances: [true, false],
      steps: [
        ("changes_failed", {}),
        (
          "changes_refreshed",
          {
            try? changes.git.makeReadable()
            changes.panel.refresh()
            pumpMain(until: { changes.isReady }, "変更の一覧になる")
            pumpMain(until: { Self.listIsPlaced(changes.pane) }, "差分の並びが揃う")
          }
        ),
        ("pull_request_failed", { shown = AnyView(pullRequest.view) }),
        (
          "pull_request_refreshed",
          {
            try? pullRequestGit.makeReadable()
            pullRequest.panel.refresh()
            pumpMain(
              until: { pullRequest.panel.state != nil && pullRequest.isReady }, "PR になる")
          }
        ),
      ])
  }
}
