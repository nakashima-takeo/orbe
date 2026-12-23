import SwiftUI

/// 生成中キャレットの表示指定。`isStatic` は固定時刻プレビューで点滅させず常時表示にする。
struct HarnessStreamingCaret: Equatable {
  let isStatic: Bool

  /// キャレットが本文右端から占有する幅（字との間隔＋棒の幅）。
  static func trailingExtent(_ textMetrics: HarnessTextMetrics) -> CGFloat {
    textMetrics.length(
      Theme.Layout.harnessStreamCaretLeadingGap + Theme.Layout.harnessStreamCaretWidth)
  }
}

/// 生成中キャレット共通の点滅時計（定数エポック起点・`Theme.Motion.blink / 2` 周期）。
enum HarnessStreamingCaretClock {
  static let epoch = Date(timeIntervalSinceReferenceDate: 0)
  static let halfPeriod = Theme.Motion.blink / 2

  static func isVisible(at date: Date) -> Bool {
    let step = Int((date.timeIntervalSince(epoch) / halfPeriod).rounded(.down))
    return step.isMultiple(of: 2)
  }
}

/// 生成中キャレットの点滅状態を購読し、Reduce Motion および静止プレビューでは常時表示とする共通ラッパ。
struct HarnessStreamingCaretTimeline<Content: View>: View {
  let caret: HarnessStreamingCaret
  @ViewBuilder let content: (Bool) -> Content

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if caret.isStatic || reduceMotion {
      content(true)
    } else {
      TimelineView(
        .periodic(
          from: HarnessStreamingCaretClock.epoch,
          by: HarnessStreamingCaretClock.halfPeriod)
      ) { timeline in
        content(HarnessStreamingCaretClock.isVisible(at: timeline.date))
      }
    }
  }
}

/// 空ブロック・空コードブロック・水平線直下に置く独立点滅キャレットバー。
struct HarnessStreamingCaretBar: View {
  let caret: HarnessStreamingCaret

  @Environment(\.harnessTextMetrics) private var textMetrics

  var body: some View {
    HarnessStreamingCaretTimeline(caret: caret) { visible in
      RoundedRectangle(cornerRadius: textMetrics.length(Theme.Layout.harnessStreamCaretRadius))
        .fill(Color.theme.stateWorking)
        .frame(
          width: textMetrics.length(Theme.Layout.harnessStreamCaretWidth),
          height: textMetrics.length(Theme.Layout.harnessStreamCaretHeight)
        )
        .opacity(visible ? 1 : 0)
    }
    .accessibilityHidden(true)
  }
}
