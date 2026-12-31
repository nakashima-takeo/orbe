import SwiftUI

struct PaletteOverlay: View {
  @Bindable var model: PaletteModel
  @State private var chromeHeight: CGFloat = 0

  private static let topAnchor: CGFloat = 66
  static let cardWidth: CGFloat = 560
  static let sidePaneCardWidth: CGFloat = 768

  struct CardLayout {
    let top: CGFloat
    let bottom: CGFloat
    let maxHeight: CGFloat
  }

  static func layout(windowHeight: CGFloat, chromeHeight: CGFloat) -> CardLayout {
    let margins = topAnchor + Theme.Space.bar
    let scale = min(1, max(0, windowHeight - chromeHeight) / margins)
    let top = topAnchor * scale
    let bottom = Theme.Space.bar * scale
    return CardLayout(top: top, bottom: bottom, maxHeight: max(0, windowHeight - top - bottom))
  }

  private var cardWidth: CGFloat {
    model.sidePane == nil ? Self.cardWidth : Self.sidePaneCardWidth
  }

  var body: some View {
    GeometryReader { geo in
      let layout = Self.layout(windowHeight: geo.size.height, chromeHeight: chromeHeight)
      ZStack(alignment: .top) {
        Scrim(strength: model.scrimStrength)
          .contentShape(Rectangle())
          .onTapGesture { model.onScrimTap() }
        PaletteCard(model: model, maxHeight: layout.maxHeight)
          .frame(width: min(cardWidth, geo.size.width - Theme.Space.bar * 2))
          .padding(.top, layout.top)
          .frame(maxWidth: .infinity, alignment: .top)
      }
    }
    .ignoresSafeArea()
    .onPreferenceChange(ChromeHeightKey.self) { chromeHeight = $0 }
    .overlay(MouseMovedDetector { model.inputModality = .pointer })
  }
}
