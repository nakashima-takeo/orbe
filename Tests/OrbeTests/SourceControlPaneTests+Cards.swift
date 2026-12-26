import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SourceControlPaneTests {
  func dockItemFrames(_ hosted: Hosted) -> [CGRect] {
    dockItemFrames(hosted.pane, in: hosted.window)
  }

  func dockItemFrames(_ hosted: RootHosted) -> [CGRect] {
    dockItemFrames(hosted.pane, in: hosted.window)
  }

  private func dockItemFrames(_ pane: EditorPaneView, in window: NSWindow) -> [CGRect] {
    pane.layoutSubtreeIfNeeded()
    flush(window)
    return pane.dockHost.itemFrames
  }

  func testAFailureShowsTheFailureCardAndItsCloseClearsIt() throws {
    let hosted = try hostPlain()
    let control = hosted.scm.control
    let dock = hosted.pane.dockHost
    placeOffscreen(hosted.window)

    control.reportFailure(.pull, cause: .git(.noUpstream))
    let card = try XCTUnwrap(dockItemFrames(hosted).first, "失敗が立った時点で、失敗の札が出ている")

    let inset = Theme.Layout.editorCardClosePad + Theme.Layout.editorCardClose / 2
    try click(
      dock,
      at: NSPoint(x: card.maxX - inset, y: dock.isFlipped ? card.minY + inset : card.maxY - inset))
    pumpMain(until: { control.failure == nil }, "× で最後の失敗が消える")
  }

  func testALongRunningCommitShowsTheRunningCardBelowThePopupAndItsStopStopsIt() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let hang = try GitHangFixture()
    try hang.installScript("pre-commit", body: hang.waitingBody)
    XCTAssertTrue(repo.git(["config", "core.hooksPath", hang.dir.path]).isSuccess)
    let hosted = host(repo)
    let control = hosted.scm.control
    placeOffscreen(hosted.window)
    pumpMain(until: { hosted.scm.changes.staged.count == 1 }, "ステージ済みの行")

    control.message = "wip"
    hosted.scm.commitSnapshot().commit()
    XCTAssertTrue(hang.pumpUntilHung(), "前提: hook が返らない")
    pumpMain(until: { self.dockItemFrames(hosted).count == 2 }, "ポップアップと実行中の札")
    let card = try XCTUnwrap(dockItemFrames(hosted).last, "実行中の札はポップアップの下")
    XCTAssertTrue(hosted.pane.popup.isOpen, "走っている間もポップアップは開いたまま")

    try click(
      hosted.pane.dockHost,
      at: NSPoint(x: card.maxX - Theme.Layout.editorRunningPadTrailing - 4, y: card.midY))
    pumpMain(until: { control.operations.isEmpty }, "「止める」で止まる")
    XCTAssertNil(control.failure, "止めたコミットは失敗にならない")
    hang.release()
  }

  func testACommitFailureWhileThePopupIsOpenStaysOutOfTheCards() throws {
    let hosted = try hostPlain(opensPopup: true)
    let control = hosted.scm.control

    control.reportFailure(.commit, cause: .git(.reason("pre-commit failed")))
    XCTAssertTrue(hosted.pane.popup.isOpen, "前提: ポップアップは開いたまま")
    XCTAssertEqual(dockItemFrames(hosted).count, 1, "置き場にはポップアップだけ")
  }

  func testACommitFailureWhileThePopupIsClosedShowsTheFailureCardUntilItReopens() throws {
    let hosted = try hostPlain()
    let control = hosted.scm.control
    let popup = hosted.pane.commitPopup
    XCTAssertFalse(popup.isOpen, "前提: ポップアップは閉じている")

    control.reportFailure(.commit, cause: .git(.reason("pre-commit failed")))
    XCTAssertEqual(
      dockItemFrames(hosted).count, 1,
      "失敗が立った時点で、失敗の札が出ている。この時点で出ていなければ、同じ時点で札が出ないことを確かめる"
        + " testACommitFailureWhileThePopupIsOpenStaysOutOfTheCards も、確かめる時点として成り立たない")

    popup.open()
    XCTAssertEqual(dockItemFrames(hosted).count, 1, "開き直すと、置き場にはポップアップだけ")
    XCTAssertTrue(popup.isOpen)
    XCTAssertEqual(control.failure?.kind, .commit, "失敗は残る")
  }

  func testTheCardsStayBelowTheDiffHeaderOfTheBody() throws {
    let hosted = try hostPlain()
    let pane = hosted.pane
    let control = hosted.scm.control
    control.reportFailure(.pull, cause: .git(.noUpstream))
    XCTAssertNil(pane.diff, "前提: 本体は差分でない")
    func card() throws -> NSRect {
      pane.convert(try XCTUnwrap(dockItemFrames(hosted).first, "失敗の札"), from: pane.dockHost)
    }
    func hit(_ point: NSPoint) -> NSView? { pane.hitTest(pane.convert(point, to: pane.superview)) }
    let point = NSPoint(
      x: try card().midX, y: pane.bodyRect.minY + Theme.Layout.editorDiffHeader / 2)
    XCTAssertTrue(try card().contains(point), "前提: 帯が無い間、札はバーのすぐ下から並ぶ")
    XCTAssertTrue(hit(point)?.isDescendant(of: pane.dockHost) == true, "帯が無い間、その点は札が受ける")

    try pane.openDiff(EditorDiff.Key(root: hosted.root, path: "a.txt", kind: .staged))
    XCTAssertNotNil(pane.diff, "本体が差分になる")
    XCTAssertNotNil(control.failure, "前提: 失敗の札は出たまま")
    let bandBottom = pane.bodyRect.minY + Theme.Layout.editorDiffHeader
    XCTAssertGreaterThanOrEqual(try card().minY, bandBottom - 0.5, "札は帯の下から並ぶ")
    let onBand = try XCTUnwrap(hit(point))
    XCTAssertFalse(onBand.isDescendant(of: pane.dockHost), "帯の上の押下は札が受けない")
    XCTAssertTrue(
      onBand.isDescendant(of: try XCTUnwrap(pane.diffList).stack.view), "帯の上の押下は帯へ届く")
  }
}
