import SwiftUI
import XCTest

@testable import Orbe

/// worktree パレットのフッター（`WorktreePaletteFooterLayout`・`WorktreePaletteFooter`）の幅配分・狭幅畳み・
/// 1 行自然高の契約。
///
/// 壊れると何が起きるか: 狭い窓で幅 0 に畳まれた子の両側に二重余白が入ってカード幅を超過・伸縮する。
/// 確認ダイアログの無い削除・再試行ボタンがキー表記だけの無説明ボタンとして残る。
/// 固定高を持たないフッターが提案高を返すと、高い窓や git 外カードで縦に膨張し、低い窓で圧潰して
/// `chromeHeight` 経由で本体一覧高まで縮んだまま戻らなくなる。
@MainActor
final class WorktreePaletteFooterTests: OrbeTestCase {

  /// `WorktreePaletteFooterLayout` は幅 0 超の子どうしの間だけ `spacing` を置き、`layoutPriority` の高い子へ先に
  /// 幅を配って右端群を右寄せする。予算を超える要求は採用せず、残りの幅を後続へ回す。
  func testLayoutOmitsGapsForZeroWidthChildrenAndAllocatesByPriority() {
    let wide = layoutFrames(width: 260, actionMin: 50, overflowsWhenVisible: false)
    XCTAssertEqual(wide.declared, 260, accuracy: 0.5)
    XCTAssertEqual(wide.frames[0].minX, 0, accuracy: 0.5)
    XCTAssertEqual(wide.frames[1], CGRect(x: 50, y: 0, width: 100, height: 10), "中央は自然幅")
    XCTAssertEqual(wide.frames[2].minX, 170, accuracy: 0.5, "余白 slack 10 を先頭 priority > 0 子の前へ入れる")
    XCTAssertEqual(wide.frames[3].maxX, 260, accuracy: 0.5, "右端群が右寄せされる")

    let competing = layoutFrames(width: 180, actionMin: 50, overflowsWhenVisible: false)
    XCTAssertEqual(competing.frames[2].width, 50, accuracy: 0.5, "priority 1 の action が先に幅を取る")
    XCTAssertEqual(competing.frames[1].width, 30, accuracy: 0.5, "残りから priority 0 の center が取る")
    XCTAssertEqual(competing.frames[3].maxX, 180, accuracy: 0.5)

    let collapsedAction = layoutFrames(width: 130, actionMin: 50, overflowsWhenVisible: false)
    XCTAssertEqual(collapsedAction.frames[2].width, 0, accuracy: 0.5, "最小幅未満の action は畳む")
    XCTAssertEqual(collapsedAction.frames[1].width, 40, accuracy: 0.5, "畳んだ action の gap を消費しない")
    XCTAssertEqual(
      collapsedAction.frames[3].minX - collapsedAction.frames[1].maxX, 10, accuracy: 0.5,
      "幅 0 の子を挟んでも二重余白が入らない")

    let minimum = layoutFrames(width: 80, actionMin: 50, overflowsWhenVisible: false)
    XCTAssertEqual(minimum.declared, 80, accuracy: 0.5, "幅 0 子の spacing で最小幅を超過しない")
    XCTAssertEqual(minimum.frames[3].minX - minimum.frames[0].maxX, 10, accuracy: 0.5)

    let rejected = layoutFrames(width: 130, actionMin: 60, overflowsWhenVisible: true)
    XCTAssertEqual(rejected.frames[2].width, 0, accuracy: 0.5, "予算超過の要求は採用しない")
    XCTAssertEqual(rejected.frames[1].width, 40, accuracy: 0.5, "不採用にした幅を center へ回す")
  }

  /// 極狭幅では掃除の削除・再試行ボタンがキー表記（`⌘↵` / `↵`）の有無を問わず枠ごと幅 0 に畳まれ、
  /// ボタンを持たない一覧モードと同一の最小幅に収まる。
  func testNarrowFooterCollapsesKeyedCleanActionButtonsWithoutExtraGap() {
    let list = DesignSceneFixtures.worktreePaletteModel()
    let cleanList = DesignSceneFixtures.worktreeCleanModel()
    let cleanRail = DesignSceneFixtures.worktreeCleanRailModel()
    let cleanEmpty = DesignSceneFixtures.worktreeCleanEmptyModel()
    let cleanFailed = DesignSceneFixtures.worktreeCleanFailureModel()

    let listMin = footerWidth(list, proposed: 1)
    XCTAssertEqual(
      footerWidth(cleanList, proposed: 1), listMin, accuracy: 0.5,
      "選択画面（⌘↵ 付き）の削除ボタンも枠ごと畳まれ余分な間隔を残さない")
    XCTAssertEqual(
      footerWidth(cleanRail, proposed: 1), listMin, accuracy: 0.5,
      "左レール操作中（キー表記なし）の削除ボタンも枠ごと畳まれる")
    XCTAssertEqual(
      footerWidth(cleanFailed, proposed: 1), listMin, accuracy: 0.5,
      "一部失敗画面（↵ 付き）の再試行ボタンも枠ごと畳まれる")
    XCTAssertGreaterThan(
      naturalFooterSize(cleanList).width, naturalFooterSize(cleanEmpty).width,
      "前提: 十分な幅では削除ボタンが幅を持って表示される")
  }

  /// 固定高を持たないフッターは、大きい提案高や `0` を渡されても子の 1 行自然高を返し、縦膨張も圧潰も
  /// 起こさない（幅未指定の提案や、提案高に応じて伸縮する子の計測でも自然高を保つ）。
  func testFooterKeepsNaturalSingleLineHeightAcrossProposedHeights() {
    for model in [
      DesignSceneFixtures.worktreePaletteModel(),
      DesignSceneFixtures.worktreeCleanModel(),
    ] {
      let natural = naturalFooterSize(model).height
      XCTAssertGreaterThan(natural, 0)
      for proposedHeight: CGFloat in [0, 400] {
        XCTAssertEqual(
          footerSize(model, width: 768, height: proposedHeight).height, natural, accuracy: 0.5,
          "有限幅・提案高 \(proposedHeight) で 1 行の自然高を保つ")
        let unconstrainedWidth = NSHostingController(
          rootView: WorktreePaletteFooter(model: model).fixedSize(horizontal: true, vertical: false)
        ).sizeThatFits(in: NSSize(width: 768, height: proposedHeight)).height
        XCTAssertEqual(
          unconstrainedWidth, natural, accuracy: 0.5,
          "幅未指定・提案高 \(proposedHeight) でも 1 行の自然高を保つ")
      }
    }

    let flexibleChildLayout = WorktreePaletteFooterLayout(spacing: 10) {
      Color.clear.frame(
        minWidth: 20, maxWidth: 20, minHeight: 0, idealHeight: 24, maxHeight: .infinity)
    }
    for proposedHeight: CGFloat in [0, 400] {
      let height = NSHostingController(rootView: flexibleChildLayout)
        .sizeThatFits(in: NSSize(width: 200, height: proposedHeight)).height
      XCTAssertEqual(
        height, 24, accuracy: 0.5,
        "提案高 \(proposedHeight) でも子計測が引きずられず自然高を返す")
    }
  }

  private func footerWidth(_ model: WorktreePaletteModel, proposed: CGFloat) -> CGFloat {
    footerSize(model, width: proposed, height: 40).width
  }

  private func footerSize(
    _ model: WorktreePaletteModel, width: CGFloat, height: CGFloat
  ) -> CGSize {
    NSHostingController(rootView: WorktreePaletteFooter(model: model))
      .sizeThatFits(in: NSSize(width: width, height: height))
  }

  private func naturalFooterSize(_ model: WorktreePaletteModel) -> CGSize {
    NSHostingView(rootView: WorktreePaletteFooter(model: model)).fittingSize
  }

  private func layoutFrames(
    width: CGFloat, actionMin: CGFloat, overflowsWhenVisible: Bool
  ) -> (declared: CGFloat, frames: [CGRect]) {
    let boxes = (0..<4).map { _ in FrameBox() }
    let root = WorktreePaletteFooterLayout(spacing: 10) {
      FrameProbe(box: boxes[0]) { Color.clear.frame(width: 40, height: 10) }
      FrameProbe(box: boxes[1]) {
        Color.clear.frame(
          minWidth: 0, idealWidth: 100, maxWidth: 100,
          minHeight: 10, idealHeight: 10, maxHeight: 10)
      }
      FrameProbe(box: boxes[2]) {
        CollapsibleProbe(minVisible: actionMin, overflowsWhenVisible: overflowsWhenVisible) {
          Color.clear
        }
      }
      .layoutPriority(1)
      FrameProbe(box: boxes[3]) { Color.clear.frame(width: 30, height: 10) }
        .layoutPriority(2)
    }
    let declared = NSHostingController(rootView: root)
      .sizeThatFits(in: NSSize(width: width, height: 10)).width
    let host = NSHostingView(rootView: root)
    host.frame = NSRect(x: 0, y: 0, width: width, height: 10)
    host.layoutSubtreeIfNeeded()
    return (declared, boxes.map(\.rect))
  }
}

private final class FrameBox: @unchecked Sendable { var rect: CGRect = .zero }

private struct FrameProbe: Layout {
  let box: FrameBox

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews.first?.sizeThatFits(proposal) ?? .zero
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    box.rect = bounds
    subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
  }
}

/// 提案幅 0 で幅 0 を返す子。`overflowsWhenVisible` が真のときは非ゼロ提案で常に `minVisible` を返し、
/// 予算超過の棄却経路を踏む。
private struct CollapsibleProbe: Layout {
  let minVisible: CGFloat
  let overflowsWhenVisible: Bool

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let width = proposal.width else { return CGSize(width: minVisible, height: 10) }
    if overflowsWhenVisible {
      return CGSize(width: width > 0 ? minVisible : 0, height: 10)
    }
    return CGSize(width: width >= minVisible ? minVisible : 0, height: 10)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {}
}
