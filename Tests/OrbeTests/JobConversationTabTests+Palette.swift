import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobConversationTabTests {
  private func openJobs() throws -> AttentionPaletteModel {
    wc.showAttentionPalette()
    let palette = try XCTUnwrap(wc.model.attentionPalette)
    palette.render.selected = try XCTUnwrap(palette.render.pinnedRowIndex, "ジョブの行が無い")
    palette.activate()
    return palette
  }

  func testAskingAboutAJobStartsAConversationWithADraft() throws {
    let run = try start(["name": "夜間テスト"], steps: [JobRunnerTests.shell("a", "exit 1")])
    try awaitRun(run)
    let workspace = wc.current
    let elsewhere = TestScratch.caseDir.appendingPathComponent("elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    _ = wc.session.openTab(workspaceIndex: wc.activeWorkspace, cwd: elsewhere.path)
    let before = workspace.tabs.count
    wc.session.createWorkspace(name: "other", rootPath: TestScratch.caseDir.path)

    let palette = try openJobs()
    XCTAssertEqual(palette.render.rows.map(\.label), ["夜間テスト"])
    palette.activate()

    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertTrue(wc.current === workspace, "ジョブの workspace へ移らない")
    XCTAssertEqual(workspace.tabs.count, before + 1)
    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    XCTAssertEqual(body.cwd, workspace.rootPath, "選んでいたタブのフォルダで開いた")
    XCTAssertTrue(wc.harnessHubRegistry.activeHubs.isEmpty, "送信するまで、CLI を起動しない")
    let draft = try XCTUnwrap(wc.session.attention.listedJobs().first).draft(wc.localization)
    XCTAssertEqual(wc.harnessHost(of: body)?.streamModel?.composer.draft, draft)
    XCTAssertEqual(
      try wc.harnessConversationStore.loadComposerDraft(scope: body.storageScope), draft)
  }

  func testAWaitingJobOpensItsConversationAndTheListFollowsTheAnswer() throws {
    let run = try start("!permission deploy")
    let wait = try XCTUnwrap(awaitJobPill().jobNotice?.wait)

    let palette = try openJobs()
    palette.activate()

    XCTAssertEqual(wc.presentedOverlay, .none)
    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    XCTAssertEqual(body.conversationId, wait.conversation)

    let reopened = try openJobs()
    XCTAssertEqual(reopened.render.hintKeys.first?.label, "会話を開いて答える")
    try allow(in: body)
    pumpMain(until: { reopened.render.hintKeys.first?.label == "AI に聞く" }, timeout: 20, "一覧が変わらない")
    try awaitRun(run)
  }
}
