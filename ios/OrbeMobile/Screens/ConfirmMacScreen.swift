import SwiftUI

struct ConfirmMacScreen: View {
  let registration: Registration
  @State var failure: Registration.Failure?

  @Environment(AppState.self) private var state
  @State private var deviceName = "iPhone"
  @State private var isRegistering = false

  var body: some View {
    ScreenHeader("Mac を追加")
    ScreenBody(top: 14, side: 20, bottom: 20) {
      VStack(alignment: .leading, spacing: 22) {
        VStack(alignment: .leading, spacing: 6) {
          Text("登録する Mac")
            .textStyle(14, line: 20)
            .foregroundStyle(Palette.textSecondary)
          Text(registration.macName).textStyle(21, line: 28, weight: .semibold)
        }
        nameField
        if let failure {
          RegistrationFailure(failure: failure, macName: registration.macName).id(failure)
        }
      }
    }
    ScreenFooter {
      if let failure, failure.needsNewCode {
        Button("QR コードを読み取り直す") { _ = state.path.popLast() }
          .buttonStyle(ActionButtonStyle(style: .primary))
      } else {
        Button {
          Task { await register() }
        } label: {
          Text(failure == nil ? "登録" : "再試行").sending(isRegistering)
        }
        .buttonStyle(ActionButtonStyle(style: .primary))
        .disabled(isRegistering || Registration.deviceName(deviceName).isEmpty)
      }
    }
  }

  private func register() async {
    guard !isRegistering else { return }
    isRegistering = true
    failure = nil
    failure = await state.register(
      registration, deviceName: Registration.deviceName(deviceName))
    isRegistering = false
  }

  private var nameField: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("iPhone の名前")
        .textStyle(14, line: 20)
        .foregroundStyle(Palette.textSecondary)
      TextField("iPhone の名前", text: $deviceName)
        .font(Font(UIFont.text(16)))
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .background(Palette.field, in: .rect(cornerRadius: 13, style: .circular))
      Text("Mac の「登録済みのデバイス」に表示されます。")
        .textStyle(14, line: 21)
        .foregroundStyle(Palette.textMuted)
    }
  }
}

extension Registration.Failure {
  fileprivate var needsNewCode: Bool {
    switch self {
    case .expired, .used, .refused: true
    case .unreachable, .tailscaleOff, .notSavedOnMac, .notSavedOnPhone: false
    }
  }

  fileprivate func text(on mac: String) -> String {
    switch self {
    case .unreachable: "\(mac) に接続できません。次の点を確認してください。"
    case .tailscaleOff: "iPhone の Tailscale が接続されていません。接続してから、もう一度登録してください。"
    case .expired: "登録の情報の期限が切れています。\(mac) の Orbe で新しい QR コードを表示し、読み取ってください。"
    case .used:
      "この QR コードは、別のデバイスの登録に使用済みです。新しい QR コードを表示し、読み取ってください。"
        + "心当たりが無い場合は、\(mac) の Orbe の「登録済みのデバイス」で、その登録を解除してください。"
    case .refused: "\(mac) が登録を受け付けませんでした。新しい QR コードを表示し、読み取ってください。"
    case .notSavedOnMac: "\(mac) が登録を保存できませんでした。もう一度登録してください。"
    case .notSavedOnPhone: "この iPhone に登録を保存できませんでした。空き容量を確認し、もう一度登録してください。"
    }
  }
}

private struct RegistrationFailure: View {
  let failure: Registration.Failure
  let macName: String

  private static let checks = [
    "iPhone と Mac の Tailscale が接続されていて、同じネットワークにある",
    "Mac がスリープしておらず、Orbe に登録の画面が表示されている",
    "Mac の Orbe の設定で「接続を受け付ける」がオンになっている",
  ]

  private var title: String { failure.text(on: macName) }

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Icon(.warning, size: 18, color: Palette.danger).padding(.top, 3)
      VStack(alignment: .leading, spacing: 8) {
        Text(title).foregroundStyle(Palette.danger)
        if failure == .unreachable { checks }
      }
      .textStyle(15, line: 23)
    }
    .onAppear { AccessibilityNotification.Announcement(title).post() }
  }

  private var checks: some View {
    VStack(alignment: .leading, spacing: 5) {
      ForEach(Self.checks, id: \.self) { check in
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          Circle()
            .frame(width: 5, height: 5)
            .frame(width: 18, alignment: .center)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
          Text(check)
        }
      }
    }
    .foregroundStyle(Palette.textSecondary)
  }
}
