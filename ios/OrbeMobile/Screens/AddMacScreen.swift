import CoreImage.CIFilterBuiltins
import SwiftUI

struct AddMacScreen: View {
  @Environment(AppState.self) private var state

  var body: some View {
    ScreenHeader("Mac を追加")
    ScreenBody(top: 8, side: 20, bottom: 20) {
      VStack(alignment: .leading, spacing: 18) {
        Text("Mac の Orbe の設定で「ほかのデバイスからの接続」›「デバイスを登録」を開き、QR コードを読み取ってください。")
          .textStyle(16, line: 25)
        Button(action: confirm) { Viewfinder() }
          .buttonStyle(RowButtonStyle())
          .accessibilityLabel("QR コードを読み取る")
        Text("先に、iPhone と Mac を同じ Tailscale のネットワークに接続してください。")
          .textStyle(14, line: 22)
          .foregroundStyle(Palette.textSecondary)
      }
    }
    ScreenFooter {
      Button("登録の情報を貼り付け", action: confirm)
        .buttonStyle(ActionButtonStyle(style: .secondary))
    }
  }

  private func confirm() {
    try? state.openRegistration(from: SampleData.registration.code)
  }
}

private struct Viewfinder: View {
  var body: some View {
    SampleCode()
      .rotationEffect(.degrees(-3))
      .padding(30)
      .overlay {
        ViewfinderCorners().stroke(Palette.accentBright, lineWidth: 3).padding(1.5)
      }
      .frame(maxWidth: .infinity)
      .frame(height: 362)
      .background {
        GeometryReader { proxy in
          let edge = Color(hex: 0x0D0B13)
          ZStack {
            edge
            Glow(
              color: Color(hex: 0x3A3648), edge: edge, radii: CGSize(width: 220, height: 200),
              reach: 1
            )
            .position(x: proxy.size.width / 2, y: proxy.size.height * 0.45)
          }
        }
      }
      .clipShape(.rect(cornerRadius: 22, style: .circular))
  }
}

private struct ViewfinderCorners: Shape {
  func path(in rect: CGRect) -> Path {
    let arm: CGFloat = 32.5
    let radius: CGFloat = 10.5
    let corner = Path { path in
      path.move(to: CGPoint(x: 0, y: arm))
      path.addArc(
        tangent1End: .zero, tangent2End: CGPoint(x: arm, y: 0), radius: radius)
      path.addLine(to: CGPoint(x: arm, y: 0))
    }
    var corners = Path()
    for (x, y) in [(1.0, 1.0), (-1, 1), (1, -1), (-1, -1)] {
      corners.addPath(
        corner,
        transform: CGAffineTransform(
          a: x, b: 0, c: 0, d: y, tx: x > 0 ? rect.minX : rect.maxX,
          ty: y > 0 ? rect.minY : rect.maxY))
    }
    return corners
  }
}

private struct SampleCode: View {
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 8, style: .circular).fill(Palette.text)
      if let image = Self.image {
        Image(decorative: image, scale: 1)
          .interpolation(.none)
          .resizable()
          .padding(5)
      }
    }
    .frame(width: 150, height: 150)
  }

  private static let image: CGImage? = {
    let code = CIFilter.qrCodeGenerator()
    code.message = Data("orbe-register:1:sample".utf8)
    let colors = CIFilter.falseColor()
    colors.inputImage = code.outputImage
    colors.color0 = CIColor(color: UIColor(Palette.onAccent))
    colors.color1 = CIColor(color: UIColor(Palette.text))
    let context = CIContext(options: [.useSoftwareRenderer: true])
    return colors.outputImage.flatMap { context.createCGImage($0, from: $0.extent) }
  }()
}
