import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class WorktreePaletteFooterTests: OrbeTestCase {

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

  func testNarrowFooterCollapsesKeyedCleanActionButtonsWithoutExtraGap() {
    let list = DesignSceneFixtures.worktreePaletteModel()
    let cleanList = DesignSceneFixtures.worktreeCleanModel()
    let cleanRail = DesignSceneFixtures.worktreeCleanRailModel()
    let cleanEmpty = DesignSceneFixtures.worktreeCleanEmptyModel()
    let cleanFailed = DesignSceneFixtures.worktreeCleanFailureModel()

    for language in Language.allCases {
      let close = PaletteKeyHint(
        key: "esc", label: L10n.string(.worktreePaletteHintClose, language)
      ).font(Font.theme.meta).fixedSize().padding(.horizontal, 14)
      let closeWidth = NSHostingView(rootView: close).fittingSize.width
      for model in [cleanList, cleanRail, cleanEmpty] {
        XCTAssertEqual(
          footerSize(model, width: 1, language: language).width, closeWidth, accuracy: 0.5,
          "選択画面の最小幅は閉じる案内と左右の余白のみ")
      }
      let listMin = footerSize(list, width: 1, language: language).width
      XCTAssertGreaterThan(listMin, closeWidth)
      XCTAssertEqual(
        footerSize(cleanFailed, width: 1, language: language).width, listMin, accuracy: 0.5,
        "再試行ボタンを畳んだ一部失敗画面と一覧の最小幅が一致する")
    }
    XCTAssertGreaterThan(
      naturalFooterSize(cleanList).width, naturalFooterSize(cleanEmpty).width,
      "前提: 十分な幅では削除ボタンが幅を持って表示される")
  }

  func testFooterKeepsNaturalSingleLineHeightAcrossProposedHeights() throws {
    let refresh = DesignSceneFixtures.worktreePaletteRefreshModel()
    let basePicker = DesignSceneFixtures.worktreePaletteBasePickerModel()
    XCTAssertEqual(refresh.mode, .refresh)
    XCTAssertEqual(basePicker.mode, .basePicker)
    let emptyPicker = DesignSceneFixtures.worktreePaletteBasePickerModel()
    let picker = try XCTUnwrap(emptyPicker.basePicker)
    picker.query = "no-matching-base"
    XCTAssertTrue(picker.items.isEmpty)
    let stopping = DesignSceneFixtures.worktreeCleanDeletingModel()
    stopping.clean.cancelRun()
    let last = DesignSceneFixtures.worktreeCleanFailureModel()
    let path = try XCTUnwrap(last.clean.failureTargetPath)
    last.retryClean()
    last.clean.markRunning(path: path)
    for model in [
      DesignSceneFixtures.worktreePaletteModel(),
      refresh, DesignSceneFixtures.worktreePaletteRefreshUpdatingModel(),
      basePicker, emptyPicker,
      DesignSceneFixtures.worktreeCleanModel(),
      DesignSceneFixtures.worktreeCleanEmptyModel(),
      DesignSceneFixtures.worktreeCleanRailModel(),
      DesignSceneFixtures.worktreeCleanDeletingModel(),
      stopping, last,
      DesignSceneFixtures.worktreeCleanFailureModel(),
    ] {
      let natural = naturalFooterSize(model).height
      XCTAssertEqual(natural, 33, accuracy: 0.01, "\(model.mode)")
      for proposedHeight: CGFloat in [0, 400] {
        for width: CGFloat in [1, 240, 388, 768] {
          XCTAssertEqual(
            footerSize(model, width: width, height: proposedHeight).height, 33, accuracy: 0.01,
            "\(model.mode) の幅 \(width)・提案高 \(proposedHeight) で 1 行の自然高を保つ")
        }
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

  func footerSize(
    _ model: WorktreePaletteModel, width: CGFloat, height: CGFloat = 40,
    language: Language = .systemDefault, displayScale: CGFloat = 1
  ) -> CGSize {
    let footer = WorktreePaletteFooter(model: model)
      .environment(\.localization, LocalizationStore(language: language))
      .environment(\.displayScale, displayScale)
    return NSHostingController(rootView: footer)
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
