import SwiftUI

struct Scrim: View {
  enum Strength { case normal, strong, help }

  var strength: Strength = .strong

  var body: some View {
    ZStack {
      VisualEffectView(material: .hudWindow)
      Color(nsColor: tint)
    }
  }

  private var tint: NSColor {
    switch strength {
    case .normal: Theme.Color.scrim
    case .strong: Theme.Color.scrimStrong
    case .help: Theme.Color.scrimHelp
    }
  }
}
