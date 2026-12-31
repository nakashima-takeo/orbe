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
    let before = wc.current.tabs.count

    let palette = try openJobs()
    XCTAssertEqual(palette.render.rows.map(\.label), ["夜間テスト"])
    palette.activate()

    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertEqual(wc.current.tabs.count, before + 1)
    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    XCTAssertEqual(body.cwd, wc.current.rootPath)
    XCTAssertTrue(wc.harnessHubRegistry.activeHubs.isEmpty, "送信するまで、CLI を起動しない")
    let draft = "ジョブ「夜間テスト」（ID: job）が「失敗」になっています。原因を調べて、直し方を教えてください。"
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
