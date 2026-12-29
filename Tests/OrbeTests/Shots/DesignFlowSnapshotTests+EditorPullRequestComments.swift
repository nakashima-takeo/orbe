import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DesignFlowSnapshotTests {
  func testEditorPrComments() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp(size: Self.size)
    pumpMain(until: { scene.isReady }, "PR の中身と帯が揃う")
    let steps = CommentSteps(scene: scene)
    try flow(
      "editor_pr_comments", size: Self.size, render: { scene.view },
      until: { scene.isReady && scene.isDiffReady },
      steps: [
        ("threads", steps.open),
        ("mark_hover", steps.hoverMark),
        ("new_comment", steps.newComment),
        ("writing", steps.write),
        ("failed", steps.fail),
        ("replied", steps.reply),
        ("collapsed", steps.collapse),
        ("side", steps.side),
      ])
    scene.warmUp(size: Self.size)
    try renderInPlace(
      scene.pane, name: "editor_pr_review", dir: previewDir("flows"), appearances: [true, false],
      steps: [
        ("open", steps.openReview),
        ("approve", { steps.choose(.approve) }),
        ("changes", { steps.choose(.requestChanges) }),
        ("reveal", steps.revealPending),
        ("submitting", steps.submitReview),
        ("failed", steps.failReview),
        ("sent", steps.sendReview),
      ])
    try flow(
      "editor_pr_comments_after", size: Self.size, render: { scene.view },
      until: { scene.isReady && scene.isDiffReady },
      steps: [
        ("line_gone", steps.rewriteDraftLine)
      ])
    try renderEntry(queriesRoot: queriesRoot)
  }

  func testEditorPrReview() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let own = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { own.cleanup() }
    own.review.viewerIsAuthor = true
    own.warmUp(size: Self.size)
    pumpMain(until: { own.isReady }, "PR の中身と帯が揃う")
    try renderInPlace(
      own.pane, name: "editor_pr_review_own", dir: previewDir("flows"), appearances: [true, false],
      steps: [("open", { Self.openReview(own, draft: "指摘いただいた点に対応しました。") })])
    let blocked = try PrFixtures.scene(
      .notFetched, queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { blocked.cleanup() }
    blocked.warmUp(size: Self.size)
    pumpMain(until: { blocked.isReady }, "PR の中身が揃う")
    try renderInPlace(
      blocked.pane, name: "editor_pr_review_blocked", dir: previewDir("flows"),
      appearances: [true, false], steps: [("no_diff", { Self.openReview(blocked, draft: "") })])
  }

  func testEditorPrFailureCards() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp(size: Self.size)
    pumpMain(until: { scene.isReady }, "PR の中身と帯が揃う")
    let pane = scene.pane
    let panel = scene.panel
    let state = try XCTUnwrap(panel.state)
    try renderInPlace(
      pane, name: "editor_pr_cards", dir: previewDir("flows"), appearances: [true, false],
      steps: [
        (
          "viewed",
          {
            scene.openDiff()
            pumpMain(until: { scene.isDiffReady }, "StateHooks.swift の diff が揃う")
            pane.sidebar.setOpen(false)
            scene.faults.viewed = .rateLimited
            panel.toggleViewed(PrFixtureReview.path)
            pumpMain(until: { state.viewedFailure != nil }, "確認済みの書き込みが失敗する")
          }
        ),
        (
          "reading",
          {
            scene.faults.content = .unreachable
            scene.review.readFailure = .unreachable
            panel.refresh()
            pumpMain(
              until: { state.contentFailure != nil && state.reviewFailure != nil }, "読みが失敗する")
          }
        ),
        (
          "submission",
          {
            scene.faults.content = nil
            scene.review.readFailure = nil
            panel.refresh()
            pumpMain(
              until: { state.contentFailure == nil && state.reviewFailure == nil }, "読めるようになる")
            Self.openReview(scene, draft: "見ました。")
            scene.review.writes = .hold
            pane.reviewPopup.submit()
            pane.reviewPopup.toggle()
            scene.review.writes = .fail(.unreachable)
            scene.review.release()
            pumpMain(until: { state.submissionFailure != nil }, "閉じた後に送信が失敗する")
          }
        ),
        (
          "dismissed",
          {
            let cards = PrFailureCards.cards(
              of: panel.pullRequest, reviewIsOpen: pane.reviewPopup.isOpen,
              LocalizationStore(language: .ja))
            for card in cards { card.dismiss() }
          }
        ),
      ])
  }

  @MainActor
  private static func openReview(_ scene: PrFixtures.Scene, draft: String) {
    let review = scene.pane.reviewPopup
    pumpMain(until: { review.canOpen }, "レビューのやりとりが届く")
    scene.panel.state?.reviewDraft.body = draft
    review.toggle()
    pumpMain(until: { review.isOpen }, "ポップアップが開く")
  }

  private static let size = NSSize(width: 1100, height: 760)
}

@MainActor
private struct CommentSteps {
  let scene: PrFixtures.Scene

  private var diff: EditorDiff? { scene.pane.diff }
  private var surface: MetalTextSurface? { diff?.newSurface as? MetalTextSurface }

  private func settle() {
    let scene = scene
    pumpMain(until: { scene.isDiffReady }, "PR の diff が揃う")
    if let diff {
      diff.old?.waitUntilCaughtUp()
      diff.newRevision?.waitUntilCaughtUp()
      for surface in diff.shownSurfaces { (surface as? MetalTextSurface)?.flush() }
    } else if let list = scene.pane.diffList {
      for diff in list.prepared.values {
        diff.old?.waitUntilCaughtUp()
        diff.newRevision?.waitUntilCaughtUp()
      }
      (list.stack as? MetalSurfaceStack)?.place.flush()
    }
  }

  private func zone(_ id: String) -> PrCommentZone? {
    diff?.comments?.zone(thread: id)
  }

  func open() {
    scene.openDiff()
    settle()
    surface?.scroll(toFirstLine: 6)
    settle()
  }

  func hoverMark() {
    guard let surface else { return XCTFail("前提: 面がある") }
    let y =
      surface.config.topInset + CGFloat(surface.rows.y(ofLine: 7) - surface.scrollPosition.y)
      + surface.config.lineHeight / 2
    surface.hover(at: CGPoint(x: Theme.Layout.editorPrMarkColumn / 2, y: y))
    settle()
  }

  func newComment() {
    surface?.hover(at: nil)
    diff?.comments?.openDraft(.at(.new, 7))
    settle()
    guard let draft = diff?.comments?.draft(at: .at(.new, 7)) else { return XCTFail("前提: 欄が開く") }
    surface?.replaceText(of: draft.composer.field, with: "queue の label は定数に寄せたい")
    settle()
  }

  func write() {
    scene.review.writes = .hold
    guard let draft = diff?.comments?.draft(at: .at(.new, 7)) else { return XCTFail("前提: 欄") }
    draft.zone(.pressed(PrCommentControl.add))
    settle()
  }

  func fail() {
    scene.review.writes = .succeed
    scene.review.release()
    settle()
    surface?.scroll(toFirstLine: 11)
    scene.review.writes = .fail(.unreachable)
    guard let thread = zone("T_coalesce") else { return XCTFail("前提: 既定のスレッド") }
    thread.surface?.replaceText(of: thread.composer.field, with: "了解。それなら OK")
    thread.zone(.pressed(PrCommentControl.reply(.toPendingReview, resolve: false)))
    settle()
  }

  func reply() {
    scene.review.writes = .succeed
    zone("T_coalesce")?.zone(.pressed(PrCommentControl.reply(.toPendingReview, resolve: false)))
    settle()
  }

  func collapse() {
    zone("T_coalesce")?.zone(.pressed(PrCommentControl.collapse))
    settle()
  }

  func side() {
    zone("T_coalesce")?.zone(.pressed(PrCommentControl.expand))
    scene.pane.sidebar.setOpen(false)
    let pane = scene.pane
    pumpMain(until: { pane.diff.map { $0.shownSurfaces.count == 2 } ?? false }, "並列になる")
    settle()
  }

  func openReview() {
    scene.pane.sidebar.setOpen(true)
    let pane = scene.pane
    pumpMain(until: { pane.diff.map { $0.shownSurfaces.count == 1 } ?? false }, "インラインになる")
    settle()
    scene.panel.state?.reviewDraft.body = "コメントの分岐を確かめました。"
    pane.reviewPopup.toggle()
    pumpMain(until: { pane.reviewPopup.isOpen }, "ポップアップが開く")
  }

  func choose(_ event: GitHubReviewEvent) {
    scene.panel.state?.chooseReviewEvent(event)
  }

  func revealPending() {
    guard
      let comment = scene.panel.state?.pendingComments.first(where: { $0.thread == "T_coalesce" })
    else { return XCTFail("前提: 既定のスレッドの未送信のコメント") }
    scene.pane.reviewPopup.onOpenURL = { XCTFail("置ける行ではブラウザを開かない: \($0)") }
    scene.pane.reviewPopup.press(comment)
    DesignFlowSnapshotTests.waitForThreadRevealSettled(
      in: scene, path: comment.path, thread: comment.thread)
    settle()
  }

  func submitReview() {
    let review = scene.pane.reviewPopup
    review.toggle()
    pumpMain(until: { review.isOpen }, "ポップアップが開く")
    choose(.approve)
    scene.review.writes = .hold
    review.submit()
  }

  func failReview() {
    scene.review.writes = .fail(.timedOut)
    scene.review.release()
    let panel = scene.panel
    pumpMain(until: { panel.state?.submissionFailure != nil }, "失敗が届く")
  }

  func rewriteDraftLine() {
    scene.openDiff()
    settle()
    surface?.scroll(toFirstLine: 2)
    diff?.comments?.openDraft(.at(.new, 6))
    settle()
    guard let draft = diff?.comments?.draft(at: .at(.new, 6)) else { return XCTFail("前提: 欄が開く") }
    surface?.replaceText(of: draft.composer.field, with: "label は bundle id から作りたい")
    let rewritten = EditorDiffFixtures.edited.replacingOccurrences(
      of: "\"orbe.hooks\"", with: "\"orbe.agent.hooks\"")
    XCTAssertNoThrow(try scene.push(rewritten, subject: "StateHooks: queue の label を改める"))
    let panel = scene.panel
    pumpMain(
      until: { draft.notice == .lineGone && panel.pullRequest.drift == .inSync },
      "push の後、欄の行が無くなり、帯が手元の HEAD を PR の先頭と見る")
    settle()
  }

  func sendReview() {
    scene.review.writes = .succeed
    let review = scene.pane.reviewPopup
    review.submit()
    pumpMain(until: { !review.isOpen }, "送信が通り、ポップアップが閉じる")
  }
}
