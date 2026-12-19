import SwiftUI

/// 生成中キャレットの表示指定。`isStatic` は固定時刻プレビューで点滅させず常時表示にする。
struct HarnessStreamingCaret: Equatable {
  let isStatic: Bool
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

  var body: some View {
    HarnessStreamingCaretTimeline(caret: caret) { visible in
      RoundedRectangle(cornerRadius: Theme.Layout.harnessStreamCaretRadius)
        .fill(Color.theme.stateWorking)
        .frame(
          width: Theme.Layout.harnessStreamCaretWidth,
          height: Theme.Layout.harnessStreamCaretHeight
        )
        .opacity(visible ? 1 : 0)
    }
    .accessibilityHidden(true)
  }
}

/// コードブロック等の単純 `Text` 末尾へ点滅キャレットを重ねるモディファイア。
struct HarnessStreamingCaretModifier: ViewModifier {
  let caret: HarnessStreamingCaret?

  func body(content: Content) -> some View {
    if let caret {
      HarnessStreamingCaretTimeline(caret: caret) { visible in
        content
          .textRenderer(StreamingCaretTextRenderer(isCaretVisible: visible))
      }
      .padding(.trailing, StreamingCaretTextRenderer.trailingExtent)
    } else {
      content
    }
  }
}

/// 本文の行をそのまま描き、最終行の字幅の直後へ角丸の縦棒キャレットを重ねる描画器。
struct StreamingCaretTextRenderer: TextRenderer {
  let isCaretVisible: Bool

  /// キャレットが本文の右へはみ出す幅（字との間隔＋棒の幅）。
  static let trailingExtent =
    Theme.Layout.harnessStreamCaretLeadingGap + Theme.Layout.harnessStreamCaretWidth

  var displayPadding: EdgeInsets {
    EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: Self.trailingExtent)
  }

  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for line in layout {
      context.draw(line)
    }
    guard isCaretVisible, let bounds = layout.last?.typographicBounds else { return }
    context.fill(
      Path(
        roundedRect: Self.caretRect(lineBounds: bounds),
        cornerRadius: Theme.Layout.harnessStreamCaretRadius),
      with: .color(Color.theme.stateWorking)
    )
  }

  /// 最終行の字幅の右端から間隔を空け、行の字面（ascent〜descent）の中央へ縦棒を置く。
  static func caretRect(lineBounds bounds: Text.Layout.TypographicBounds) -> CGRect {
    let height = Theme.Layout.harnessStreamCaretHeight
    let centerY = bounds.origin.y - (bounds.ascent - bounds.descent) / 2
    return CGRect(
      x: bounds.origin.x + bounds.width + Theme.Layout.harnessStreamCaretLeadingGap,
      y: centerY - height / 2,
      width: Theme.Layout.harnessStreamCaretWidth,
      height: height
    )
  }
}
