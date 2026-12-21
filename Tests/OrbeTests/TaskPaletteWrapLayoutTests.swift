import SwiftUI
import XCTest

@testable import Orbe

/// タスクパレットと許可確認カードが共用する `TaskPaletteWrapLayout` の有限幅クランプ・折り返し・
/// 幅未指定時の非クランプ・`width <= 0` 時の非負幅契約を守る。
///
/// 壊れると何が起きるか: 長い選択肢ボタンや絞り込みチップがカード幅をはみ出して見切れる。
/// 幅未指定の計測で不要な縮小が起きる。極狭幅で負幅が子ビューへ渡ってレイアウトが崩れる。
@MainActor
final class TaskPaletteWrapLayoutTests: OrbeTestCase {
  /// 有限幅提案では `maxLineWidth` を超える子（柔軟・固定とも）が `maxLineWidth` 以下へクランプされ、
  /// 通常幅の子は `spacing`・`lineSpacing`・行内縦中央揃えを保って折り返される。
  func testFiniteWidthClampsOversizedChildrenAndWrapsWithAlignment() {
    let boxes = (0..<5).map { _ in ProbeBox() }
    let root = TaskPaletteWrapLayout(spacing: 10, lineSpacing: 6) {
      WrapFrameProbe(box: boxes[0]) {
        ResizableProbe(naturalSize: CGSize(width: 200, height: 14), clampedHeight: 28) {
          Color.clear
        }
      }
      WrapFrameProbe(box: boxes[1]) {
        FixedOnlyProbe(size: CGSize(width: 180, height: 16)) { Color.clear }
      }
      WrapFrameProbe(box: boxes[2]) { Color.clear.frame(width: 50, height: 10) }
      WrapFrameProbe(box: boxes[3]) { Color.clear.frame(width: 50, height: 20) }
      WrapFrameProbe(box: boxes[4]) { Color.clear.frame(width: 50, height: 10) }
    }

    let declared = measure(root, proposal: ProposedViewSize(width: 120, height: nil))
    place(root, size: declared)

    XCTAssertEqual(declared.width, 120, accuracy: 0.5, "有限幅では提案幅を超過しない")
    // 1 行目: 柔軟な子（自然幅 200 > 120）は 120 で再計測され高さも再計測値を採用する。
    XCTAssertEqual(boxes[0].placed.width, 120, accuracy: 0.5, "柔軟な超過子は maxLineWidth 以下に収まる")
    XCTAssertEqual(boxes[0].placed.height, 28, accuracy: 0.5, "クランプ再計測後の高さを採用する")
    XCTAssertEqual(boxes[0].placed.minY, 0, accuracy: 0.5)
    // 2 行目: 固定幅の子（180）にも min(clamped.width, maxLineWidth) = 120 の配置提案幅を渡す。
    XCTAssertEqual(
      boxes[1].placedProposalWidth ?? -1, 120, accuracy: 0.5,
      "固定幅の超過子にも maxLineWidth 以下の配置提案幅を渡す")
    XCTAssertEqual(boxes[1].placed.minY, 34, accuracy: 0.5, "1 行目高 28 + lineSpacing 6 = 34")
    // 3 行目: 50 + 10 + 50 = 110 <= 120 の 2 子が縦中央揃えで並ぶ（行高 20、y=56）。
    XCTAssertEqual(boxes[2].placed, CGRect(x: 0, y: 61, width: 50, height: 10), "縦中央揃え (56 + 5)")
    XCTAssertEqual(boxes[3].placed, CGRect(x: 60, y: 56, width: 50, height: 20))
    // 4 行目: 110 + 10 + 50 = 170 > 120 のため折り返す（y = 56 + 20 + 6 = 82）。
    XCTAssertEqual(boxes[4].placed, CGRect(x: 0, y: 82, width: 50, height: 10))
    XCTAssertEqual(declared.height, 92, accuracy: 0.5, "全 4 行と行間の合計高を宣言する")
  }

  /// `proposal.width == nil` ではクランプせず子の自然幅のまま 1 行へ並べる。
  func testUnspecifiedProposalWidthDoesNotClampChildren() {
    let boxes = (0..<2).map { _ in ProbeBox() }
    let root = UnconstrainedWidthHost {
      TaskPaletteWrapLayout(spacing: 12, lineSpacing: 6) {
        WrapFrameProbe(box: boxes[0]) {
          ResizableProbe(naturalSize: CGSize(width: 220, height: 14), clampedHeight: 30) {
            Color.clear
          }
        }
        WrapFrameProbe(box: boxes[1]) { Color.clear.frame(width: 140, height: 14) }
      }
    }

    let size = NSHostingView(rootView: root).fittingSize
    XCTAssertEqual(size.width, 372, accuracy: 0.5, "幅未指定では 220 + 12 + 140 をクランプせず 1 行で返す")
    XCTAssertEqual(size.height, 14, accuracy: 0.5, "クランプ再計測が走らず自然高 14 を保つ")
    XCTAssertFalse(
      boxes[0].measuredProposedWidths.contains { $0 != nil },
      "幅未指定では有限幅のクランプ再計測を行わない")
  }

  /// `width <= 0`（0・負幅）でも `max(0, width)` により子への提案幅・配置幅が負にならず 0 に収まる。
  func testZeroOrNegativeWidthNeverProducesNegativeChildWidth() {
    // 1. 0 および負の proposal.width の計測でも子へ負幅を渡さず 0 で再計測する。
    for proposedWidth: CGFloat in [0, -24] {
      let flexBox = ProbeBox()
      let fixedBox = ProbeBox()
      let root = MeasureProposalHost(proposal: ProposedViewSize(width: proposedWidth, height: nil))
      {
        TaskPaletteWrapLayout(spacing: 8, lineSpacing: 4) {
          WrapFrameProbe(box: flexBox) {
            ResizableProbe(naturalSize: CGSize(width: 100, height: 12), clampedHeight: 12) {
              Color.clear
            }
          }
          WrapFrameProbe(box: fixedBox) {
            FixedOnlyProbe(size: CGSize(width: 80, height: 12)) { Color.clear }
          }
        }
      }
      _ = NSHostingView(rootView: root).fittingSize
      let finiteWidths =
        (flexBox.measuredProposedWidths + fixedBox.measuredProposedWidths).compactMap { $0 }
      XCTAssertFalse(finiteWidths.isEmpty, "width=\(proposedWidth) でクランプ再計測が実行される")
      for width in finiteWidths {
        XCTAssertEqual(width, 0, accuracy: 0.5, "width=\(proposedWidth) で子へ負幅ではなく 0 を渡す")
      }
    }

    // 2. bounds.width == 0 の配置では柔軟子が幅 0・固定子への配置提案幅も 0 に収まる。
    let flexBox = ProbeBox()
    let fixedBox = ProbeBox()
    let zeroRoot = TaskPaletteWrapLayout(spacing: 8, lineSpacing: 4) {
      WrapFrameProbe(box: flexBox) {
        ResizableProbe(naturalSize: CGSize(width: 100, height: 12), clampedHeight: 12) {
          Color.clear
        }
      }
      WrapFrameProbe(box: fixedBox) {
        FixedOnlyProbe(size: CGSize(width: 80, height: 12)) { Color.clear }
      }
    }
    place(zeroRoot, size: CGSize(width: 0, height: 40))
    XCTAssertEqual(flexBox.placed.width, 0, accuracy: 0.5, "width=0 の柔軟子は幅 0 に収まる")
    XCTAssertEqual(
      fixedBox.placedProposalWidth ?? -1, 0, accuracy: 0.5, "width=0 の固定子への配置提案幅も 0 に収まる")
  }

  // MARK: - Helpers

  private func measure<V: View>(_ view: V, proposal: ProposedViewSize) -> CGSize {
    let target = NSSize(
      width: proposal.width ?? .greatestFiniteMagnitude,
      height: proposal.height ?? .greatestFiniteMagnitude)
    return NSHostingController(rootView: view).sizeThatFits(in: target)
  }

  private func place<V: View>(_ view: V, size: CGSize) {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
  }
}

private final class ProbeBox: @unchecked Sendable {
  var placed: CGRect = .zero
  var placedProposalWidth: CGFloat?
  var measuredProposedWidths: [CGFloat?] = []
}

private struct WrapFrameProbe: Layout {
  let box: ProbeBox

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    box.measuredProposedWidths.append(proposal.width)
    return subviews.first?.sizeThatFits(proposal) ?? .zero
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    box.placed = bounds
    box.placedProposalWidth = proposal.width
    subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
  }
}

/// `.unspecified` では `naturalSize`、有限幅提案では提案幅へ縮み `clampedHeight` を返す子。
private struct ResizableProbe: Layout {
  let naturalSize: CGSize
  let clampedHeight: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let width = proposal.width else { return naturalSize }
    if width < naturalSize.width {
      return CGSize(width: max(0, width), height: clampedHeight)
    }
    return naturalSize
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {}
}

/// 提案幅を無視して常に `size` を返す固定幅の子。
private struct FixedOnlyProbe: Layout {
  let size: CGSize

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    size
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {}
}

private struct UnconstrainedWidthHost: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews.first?.sizeThatFits(.unspecified) ?? .zero
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .unspecified)
  }
}

private struct MeasureProposalHost: Layout {
  let proposal: ProposedViewSize

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = subviews.first?.sizeThatFits(self.proposal) ?? .zero
    return CGSize(width: max(0, size.width), height: max(0, size.height))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .zero)
  }
}
