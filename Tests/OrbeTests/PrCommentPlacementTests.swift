import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class PrCommentPlacementTests: OrbeTestCase {
  private let base = "one\ntwo\nthree\nfour\n"
  private let ends = PullRequestState.DiffEnds(mergeBase: "B", head: "H1", renames: [:])

  private func placement(line: Int) -> PrCommentPlacement {
    PrCommentPlacement(
      zone: PrCommentZone(subject: .draft(0), lines: .at(.new, line + 1), fieldID: "draft"),
      origin: PullRequestState.CommentSpot(
        range: .at(.new, line), ends: ends, basis: EditorDiff.SideTexts(old: base, new: base)))
  }

  private func follow(_ placement: PrCommentPlacement, to head: String, _ text: String) {
    var done = false
    placement.follow(
      PullRequestState.DiffEnds(mergeBase: "B", head: head, renames: [:]),
      shown: EditorDiff.SideTexts(old: base, new: text), commentable: nil
    ) { done = true }
    pumpMain(until: { done }, "行差分を取り終える")
  }

  func testAMovedLineCannotBeSentUntilItIsChecked() {
    let kept = placement(line: 3)
    follow(kept, to: "H2", "zero\n" + base)
    XCTAssertEqual(kept.range, .at(.new, 4))
    XCTAssertFalse(kept.zone.canSend, "移し終えても、確かめるまでは送れない")

    let current = PullRequestState.DiffEnds(mergeBase: "B", head: "H2", renames: [:])
    let shown = EditorDiff.SideTexts(old: base, new: "zero\n" + base)
    kept.follow(current, shown: shown, commentable: Self.hunks(new: 0..<5)) {}
    XCTAssertTrue(kept.zone.canSend)
    XCTAssertFalse(kept.isGone)

    let outside = placement(line: 3)
    follow(outside, to: "H2", "zero\n" + base)
    outside.follow(current, shown: shown, commentable: Self.hunks(new: 0..<2)) {}
    XCTAssertTrue(outside.isGone, "印を出せない行は無くなったとする")
  }

  func testANewerHeadBeforeTheCheckIsFollowedAgain() {
    let placement = placement(line: 3)
    follow(placement, to: "H2", "zero\n" + base)
    follow(placement, to: "H3", "zero\nzero\n" + base)
    XCTAssertEqual(placement.ends.head, "H3")
    XCTAssertEqual(placement.range, .at(.new, 5))
  }

  func testALineGoneInOneHeadComesBackWhenALaterHeadRestoresIt() {
    let placement = placement(line: 2)
    follow(placement, to: "H2", "one\ntwo\nTRES\nfour\n")
    XCTAssertTrue(placement.isGone, "前提: 書き換えられた行は無くなる")

    follow(placement, to: "H3", base)
    placement.follow(
      PullRequestState.DiffEnds(mergeBase: "B", head: "H3", renames: [:]),
      shown: EditorDiff.SideTexts(old: base, new: base), commentable: Self.hunks(new: 0..<4)
    ) {}
    XCTAssertEqual(placement.range, .at(.new, 2))
    XCTAssertFalse(placement.isGone)
    XCTAssertTrue(placement.zone.canSend)
  }

  func testARangeMovesWholeOrIsGone() {
    let range = DiffLineRange(
      start: DiffLine(version: .new, line: 1), end: DiffLine(version: .new, line: 2))
    let spot = { (text: String) in
      PrCommentPlacement.target(
        of: range, from: EditorDiff.SideTexts(old: self.base, new: self.base),
        to: EditorDiff.SideTexts(old: self.base, new: text))
    }
    let moved = spot("zero\n" + base)
    XCTAssertFalse(moved.isGone)
    XCTAssertEqual(moved.range.start?.line, 2)
    XCTAssertEqual(moved.range.end.line, 3)
    XCTAssertTrue(spot("one\ntwo\nadded\nthree\nfour\n").isGone, "範囲の内側に足された行")
    XCTAssertTrue(spot("one\nTWO\nthree\nfour\n").isGone, "書き換えられた始まりの行")
    XCTAssertFalse(spot("one\ntwo\nthree\nadded\nfour\n").isGone, "範囲の後に足された行")

    let hunks = DiffRows.CommentHunks(items: [
      .init(old: 0..<0, new: 0..<2), .init(old: 0..<0, new: 2..<4),
    ])
    XCTAssertFalse(hunks.holds(range), "両端が別のまとまり")
    XCTAssertTrue(Self.hunks(new: 0..<4).holds(range))
  }

  func testARangeAcrossSidesMovesEachSideOrIsGone() {
    let changed = "one\ntwo\nTHREE\nfour\n"
    let range = DiffLineRange(
      start: DiffLine(version: .old, line: 2), end: DiffLine(version: .new, line: 2))
    let spot = { (old: String, new: String) in
      PrCommentPlacement.target(
        of: range, from: EditorDiff.SideTexts(old: self.base, new: changed),
        to: EditorDiff.SideTexts(old: old, new: new))
    }
    let pushed = spot(base, "zero\n" + changed)
    XCTAssertFalse(pushed.isGone)
    XCTAssertEqual(pushed.range.start, DiffLine(version: .old, line: 2), "古い側は変わらない")
    XCTAssertEqual(pushed.range.end, DiffLine(version: .new, line: 3))
    let rebased = spot("zero\n" + base, changed)
    XCTAssertFalse(rebased.isGone)
    XCTAssertEqual(rebased.range.start, DiffLine(version: .old, line: 3), "古い側だけずれる")
    XCTAssertEqual(rebased.range.end, DiffLine(version: .new, line: 2))
    XCTAssertTrue(spot(base, "one\ntwo\nTHREE!\nfour\n").isGone, "書き換えられた新しい側の行")
    XCTAssertTrue(spot("one\ntwo\nthree!\nfour\n", changed).isGone, "書き換えられた古い側の行")
  }

  func testARangeAcrossSidesOfAPairedLineIgnoresTheOtherPairs() {
    let texts = { (first: Int, second: Int) in "let a = \(first)\nlet b = \(second)\n" }
    let range = DiffLineRange(
      start: DiffLine(version: .old, line: 1), end: DiffLine(version: .new, line: 1))
    let target = PrCommentPlacement.target(
      of: range, from: EditorDiff.SideTexts(old: texts(1, 1), new: texts(2, 2)),
      to: EditorDiff.SideTexts(old: texts(1, 1), new: texts(3, 2)))
    XCTAssertFalse(target.isGone)
    XCTAssertEqual(target.range, range)
  }

  private static func hunks(new: Range<Int>) -> DiffRows.CommentHunks {
    DiffRows.CommentHunks(items: [.init(old: 0..<0, new: new)])
  }
}
