import SwiftUI

struct WindowPinOverlay: View {
  let shown: Bool
  let flashToken: Int

  @Environment(\.windowIsMain) private var windowIsMain
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var flashStartedAt: Date?

  var body: some View {
    ZStack {
      if shown {
        WindowEdge(
          color: windowIsMain ? Color.theme.windowPinBorder : Color.theme.windowPinBorderInactive,
          width: Theme.Stroke.hairline)
        if let flashStartedAt {
          TimelineView(.animation) { context in
            WindowEdge(color: Color.theme.windowPinFlashBorder, width: 1.5)
              .opacity(
                WindowPinFlash.opacity(elapsed: context.date.timeIntervalSince(flashStartedAt)))
          }
        }
      }
    }
    .allowsHitTesting(false)
    .onChange(of: flashToken) { flashStartedAt = shown && !reduceMotion ? Date() : nil }
    .onChange(of: shown) { if !shown { flashStartedAt = nil } }
    .onChange(of: reduceMotion) { if reduceMotion { flashStartedAt = nil } }
    .task(id: flashStartedAt) {
      guard flashStartedAt != nil else { return }
      try? await Task.sleep(for: .seconds(Theme.Motion.windowPinFlash))
      guard !Task.isCancelled else { return }
      flashStartedAt = nil
    }
  }
}

private struct WindowEdge: View {
  let color: Color
  let width: CGFloat

  var body: some View {
    if #available(macOS 26, *) {
      let edge = ConcentricRectangle(
        corners: .concentric(minimum: .fixed(Theme.WindowPinAura.windowCornerRadius)))
      edge.stroke(color, lineWidth: width * 2).clipShape(edge)
    } else {
      RoundedRectangle(
        cornerRadius: Theme.WindowPinAura.windowCornerRadius, style: .continuous
      )
      .strokeBorder(color, lineWidth: width)
    }
  }
}
