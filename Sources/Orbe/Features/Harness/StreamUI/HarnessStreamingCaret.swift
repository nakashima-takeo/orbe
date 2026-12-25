import SwiftUI

struct HarnessStreamingCaret: Equatable {
  let isStatic: Bool

  static func trailingExtent(_ textMetrics: HarnessTextMetrics) -> CGFloat {
    textMetrics.length(
      Theme.Layout.harnessStreamCaretLeadingGap + Theme.Layout.harnessStreamCaretWidth)
  }
}

enum HarnessStreamingCaretClock {
  static let epoch = Date(timeIntervalSinceReferenceDate: 0)
  static let halfPeriod = Theme.Motion.blink / 2

  static func isVisible(at date: Date) -> Bool {
    let step = Int((date.timeIntervalSince(epoch) / halfPeriod).rounded(.down))
    return step.isMultiple(of: 2)
  }
}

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
