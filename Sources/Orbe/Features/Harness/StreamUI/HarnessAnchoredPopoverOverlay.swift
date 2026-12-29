import SwiftUI

struct HarnessAnchoredPopoverOverlay<Content: View>: View {
  let kind: HarnessPopoverAnchorKind
  var preferredWidth: CGFloat?
  let anchor: HarnessPopoverAnchorGeometry?
  let topSafeInset: CGFloat
  var fallbackPlacement: HarnessPopoverPlacement = .above
  let onDismiss: () -> Void
  @ViewBuilder let content: (CGFloat) -> Content

  var body: some View {
    GeometryReader { proxy in
      let geometry =
        anchor
        ?? HarnessPopoverLayout.fallbackAnchor(windowSize: proxy.size, placement: fallbackPlacement)
      let frame = HarnessPopoverLayout.compute(
        kind: kind, preferredWidth: preferredWidth, anchor: geometry, windowSize: proxy.size,
        topSafeInset: topSafeInset)
      ZStack(alignment: .topLeading) {
        Color.clear
          .contentShape(Rectangle())
          .onTapGesture { onDismiss() }
        GlassPanel(level: .popup, cornerRadius: Theme.Layout.harnessPopoverRadius) {
          content(frame.maxHeight)
        }
        .frame(width: frame.width)
        .frame(
          width: frame.width, height: frame.maxHeight,
          alignment: frame.placement == .above ? .bottom : .top
        )
        .offset(x: frame.x, y: frame.frameMinY)
      }
    }
    .ignoresSafeArea()
  }
}
