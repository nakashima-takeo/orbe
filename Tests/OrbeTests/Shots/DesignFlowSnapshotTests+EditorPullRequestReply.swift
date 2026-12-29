import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DesignFlowSnapshotTests {
  func testEditorPrReply() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.dropPendingReview()
    scene.warmUp(size: NSSize(width: 1100, height: 760))
    pumpMain(until: { scene.isReady }, "PR の中身と帯が揃う")
    let steps = ReplySteps(scene: scene)
    try renderInPlace(
      scene.pane, name: "editor_pr_reply", dir: previewDir("flows"), appearances: [true, false],
      steps: [
        ("idle", steps.open),
        ("focused", steps.focus),
        ("typing", { steps.type("FocusRestoreTests を追加して修正しました。") }),
        ("sending", steps.send),
        ("failed", steps.fail),
        ("resolve_failed", steps.failResolve),
        ("conflict", steps.conflict),
        ("typing_pending", steps.addToReview),
        ("narrow_pending", steps.narrow),
        ("narrow_publish", steps.dropPendingReview),
      ])
  }
}

@MainActor
private struct ReplySteps {
  let scene: PrFixtures.Scene

  private var diff: EditorDiff? { scene.pane.diff }
  private var thread: PrCommentZone? { diff?.comments?.zone(thread: "T_coalesce") }
  private var state: PullRequestState? { scene.panel.state }

  private func settle(_ step: String = #function) {
    let scene = scene
    pumpMain(until: { scene.isDiffReady }, "PR の diff が揃う（\(step)）")
    for surface in scene.pane.diff?.shownSurfaces ?? [] {
      (surface as? MetalTextSurface)?.flush()
    }
  }

  func open() {
    scene.openDiff()
    settle()
    (diff?.newSurface as? MetalTextSurface)?.scroll(toFirstLine: 29)
    settle()
  }

  func focus() {
    guard let thread, let surface = thread.surface else { return XCTFail("前提: 既定のスレッド") }
    surface.focus(thread.composer.field)
    settle()
  }

  func type(_ text: String) {
    guard let thread, let surface = thread.surface else { return XCTFail("前提: 既定のスレッド") }
    surface.focus(thread.composer.field)
    surface.replaceText(of: thread.composer.field, with: text)
    settle()
  }

  func send() {
    scene.review.writes = .hold
    thread?.zone(.pressed(PrCommentControl.reply(.published, resolve: false)))
    settle()
  }

  func fail() {
    scene.review.writes = .fail(.unreachable)
    scene.review.release()
    let thread = thread
    pumpMain(until: { thread?.band != nil && thread?.isWriting == false }, "失敗が届く")
    settle()
  }

  func failResolve() {
    scene.review.writes = .succeed
    scene.review.resolveFailure = .unreachable
    thread?.zone(.pressed(PrCommentControl.reply(.published, resolve: true)))
    let thread = thread
    pumpMain(until: { thread?.band != nil && thread?.isWriting == false }, "解決だけの失敗が届く")
    scene.review.resolveFailure = nil
    settle()
  }

  func conflict() {
    type("修正済みです。")
    scene.review.createPendingReviewElsewhere()
    thread?.zone(.pressed(PrCommentControl.reply(.published, resolve: false)))
    let thread = thread
    pumpMain(
      until: { thread?.band == .conflict && thread?.route != .publish }, "競合が届き、届け先が替わる")
    settle()
  }

  func addToReview() {
    thread?.zone(.pressed(PrCommentControl.reply(.toPendingReview, resolve: false)))
    let thread = thread
    pumpMain(
      until: { thread?.composer.text.isEmpty == true && thread?.isWriting == false },
      "返信がレビューに積まれる")
    type("こちらも同じ方針に揃えます。")
  }

  func narrow() {
    let pane = scene.pane
    pane.sidebar.setOpen(false)
    pumpMain(until: { pane.diff.map { $0.shownSurfaces.count == 2 } ?? false }, "並列になる")
    pane.moveDiffDivider(toLeft: pane.bodyRect.width - 420)
    settle()
    (diff?.newSurface as? MetalTextSurface)?.scroll(toFirstLine: 47)
    type("こちらも同じ方針に揃えます。")
  }

  func dropPendingReview() {
    scene.review.dropPendingReview()
    state?.reload()
    let thread = thread
    pumpMain(until: { thread?.route == .publish }, "未送信のレビューが無いと分かる")
    type("FocusRestoreTests を追加して修正しました。")
  }
}
