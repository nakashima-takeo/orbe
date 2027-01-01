import SwiftUI

struct OrbeMarkArea: View {
  var body: some View {
    ViewThatFits(in: .vertical) {
      OrbeMark(size: 56)
        .background {
          Glow(
            color: Palette.accent.opacity(0.2), radii: CGSize(width: 260, height: 200),
            reach: 0.75)
        }
      Color.clear
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
    .showingNotice()
  }
}
