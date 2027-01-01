import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI

enum CodeSource {
  case camera
  case sample(String)
}

extension EnvironmentValues {
  @Entry var codeSource = CodeSource.camera
}

struct AddMacScreen: View {
  @Environment(AppState.self) private var state
  @Environment(\.codeSource) private var source
  @State private var failure: Registration.CodeFailure?

  var body: some View {
    ScreenHeader("Mac を追加")
    ScreenBody(top: 8, side: 20, bottom: 20) {
      VStack(alignment: .leading, spacing: 18) {
        Text("Mac の Orbe の設定で「ほかのデバイスからの接続」›「デバイスを登録」を開き、QR コードを読み取ってください。")
          .textStyle(16, line: 25)
        switch source {
        case .camera: Viewfinder { CameraView(read: open) }
        case .sample(let code):
          Button {
            open(code)
          } label: {
            Viewfinder { SampleCode(code: code) }
          }
          .buttonStyle(RowButtonStyle())
          .accessibilityLabel("QR コードを読み取る")
        }
        Text("先に、iPhone と Mac を同じ Tailscale のネットワークに接続してください。")
          .textStyle(14, line: 22)
          .foregroundStyle(Palette.textSecondary)
      }
    }
    ScreenFooter {
      if let failure { FailureLine(text: failure.text).id(failure) }
      Button("登録の情報を貼り付け") { open(UIPasteboard.general.string ?? "") }
        .buttonStyle(ActionButtonStyle(style: .secondary))
    }
  }

  private func open(_ code: String) {
    guard state.path.last == .addMac else { return }
    do {
      try state.openRegistration(from: code)
      failure = nil
    } catch {
      failure = error
    }
  }
}

extension Registration.CodeFailure {
  fileprivate var text: String {
    switch self {
    case .unrecognized: "登録の情報を読み取れませんでした。Mac の Orbe に表示された QR コードか確認してください。"
    case .newerFormat: "この QR コードには対応していません。iPhone の Orbe を更新してください。"
    }
  }
}

private struct CameraView: View {
  private enum Access {
    case asking, allowed, denied, unsupported
  }

  let read: (String) -> Void

  @Environment(AppState.self) private var state
  @Environment(\.openURL) private var openURL
  @State private var access = Access.asking

  var body: some View {
    Group {
      switch access {
      case .asking: Color.clear
      case .allowed:
        CodeScanner(isScanning: state.path.last == .addMac, read: read)
          .accessibilityLabel("QR コードの読み取り")
      case .denied:
        VStack(spacing: 14) {
          reason("カメラの使用が許可されていません。設定で許可するか、登録の情報を貼り付けてください。")
          Button("設定を開く") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
          }
          .buttonStyle(ActionButtonStyle(style: .plain))
        }
      case .unsupported: reason("この iPhone では QR コードを読み取れません。登録の情報を貼り付けてください。")
      }
    }
    .task {
      guard CodeScanner.isSupported else { return access = .unsupported }
      access = await AVCaptureDevice.requestAccess(for: .video) ? .allowed : .denied
    }
  }

  private func reason(_ text: String) -> some View {
    Text(text)
      .textStyle(15, line: 23)
      .foregroundStyle(Palette.textSecondary)
      .multilineTextAlignment(.center)
      .padding(.horizontal, 28)
  }
}

private struct Viewfinder<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    content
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
  let code: String

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 8, style: .circular).fill(Palette.text)
      if let image {
        Image(decorative: image, scale: 1)
          .interpolation(.none)
          .resizable()
          .padding(5)
      }
    }
    .frame(width: 150, height: 150)
    .rotationEffect(.degrees(-3))
    .padding(30)
    .overlay {
      ViewfinderCorners().stroke(Palette.accentBright, lineWidth: 3).padding(1.5)
    }
  }

  private var image: CGImage? {
    let generator = CIFilter.qrCodeGenerator()
    generator.message = Data(code.utf8)
    let colors = CIFilter.falseColor()
    colors.inputImage = generator.outputImage
    colors.color0 = CIColor(color: UIColor(Palette.onAccent))
    colors.color1 = CIColor(color: UIColor(Palette.text))
    let context = CIContext(options: [.useSoftwareRenderer: true])
    return colors.outputImage.flatMap { context.createCGImage($0, from: $0.extent) }
  }
}
