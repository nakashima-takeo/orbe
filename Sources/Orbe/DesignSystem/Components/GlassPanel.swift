import SwiftUI

struct VisualEffectView: NSViewRepresentable {
  var material: NSVisualEffectView.Material

  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.blendingMode = .withinWindow
    v.state = .active
    v.material = material
    return v
  }

  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
    nsView.material = material
  }
}

struct GlassPanel<Content: View>: View {
  @Environment(\.chromeTranslucency) private var translucency
  var level: Theme.GlassLevel = .panel
  var cornerRadius: CGFloat?
  var materialOverride: NSVisualEffectView.Material?
  var elevationOverride: Theme.ElevationLevel?
  var borderColor: Color?
  @ViewBuilder let content: () -> Content

  private var material: NSVisualEffectView.Material {
    if let materialOverride { return materialOverride }
    switch level {
    case .panel, .settings, .help: return .hudWindow
    case .popup: return .menu
    }
  }

  private var elevation: Theme.ElevationLevel {
    if let elevationOverride { return elevationOverride }
    switch level {
    case .panel, .settings: return .panel
    case .popup: return .popup
    case .help: return .help
    }
  }

  var body: some View {
    let shape = RoundedRectangle(
      cornerRadius: cornerRadius ?? Theme.Glass.radius(level), style: .circular)
    content()
      .background {
        ZStack {
          if !translucency.translucent || translucency.blur {
            VisualEffectView(material: material)
          }
          Color(nsColor: Theme.Glass.surface(level)).opacity(translucency.effectiveOpacity)
        }
      }
      .clipShape(shape)
      .overlay(
        shape.strokeBorder(
          borderColor ?? Color(nsColor: Theme.Glass.border(level)),
          lineWidth: Theme.Stroke.hairline)
      )
      .elevation(elevation)
  }
}

#if DEBUG
  #Preview("GlassPanel") {
    let lines = (0..<24).map { "\($0)  let value = compute(\($0)) // backdrop sample" }
    ZStack {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(lines, id: \.self) { line in
          Text(line)
            .font(Font.theme.code)
            .foregroundStyle(Color.theme.textSecondary)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .padding(Theme.Space.bar)
      .background(Color.theme.bgSunken)

      HStack(spacing: Theme.Space.phrase) {
        panel(.panel, "panel .72")
        panel(.settings, "settings .85")
        panel(.popup, "popup .90")
      }
      .padding(Theme.Space.phrase)
    }
    .frame(width: 720, height: 420)
  }

  @ViewBuilder private func panel(_ level: Theme.GlassLevel, _ label: String) -> some View {
    GlassPanel(level: level) {
      VStack(alignment: .leading, spacing: Theme.Space.step) {
        Text(label)
          .font(Font.theme.title)
          .foregroundStyle(Color.theme.textPrimary)
        Text("The quick brown fox")
          .font(Font.theme.body)
          .foregroundStyle(Color.theme.textSecondary)
      }
      .padding(Theme.Space.bar)
      .frame(width: 180, alignment: .leading)
    }
  }
#endif
