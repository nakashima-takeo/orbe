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
        if let confirmation {
          ConfirmationNumber(confirmation: confirmation)
        } else {
          VStack(alignment: .leading, spacing: 6) {
            Text("登録する Mac")
              .textStyle(14, line: 20)
              .foregroundStyle(Palette.textSecondary)
            Text(registration.macName).textStyle(21, line: 28, weight: .semibold)
          }
          if let mac = registration.macWithChangedKey {
            Warning(
              text: "\(mac) の鍵が、前回の登録時と異なります。"
                + "その Mac で登録をすべて解除した場合や、中継サーバーを削除した場合、"
                + "Mac を初期化した場合は、問題ありません。"
                + "心当たりが無い場合は、登録しないでください。")
          }
          nameField
          if let failure { RegistrationFailure(failure: failure).id(failure) }
        }
      }
    }
    .task { await begin() }
    if confirmation?.isAccepted != true {
      ScreenFooter {
        if let confirmation {
          choices(confirmation)
        } else if let failure, failure.needsNewCode {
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
  }

  private func begin() async {
    guard let name = state.macs.deviceName else { return }
    deviceName = name
    guard failure == nil, confirmation == nil else { return }
    await run { await state.registerAtOnce(registration) }
  }

  private var confirmation: Registration.Confirmation? { state.macs.confirmation }

  private func choices(_ confirmation: Registration.Confirmation) -> some View {
    VStack(spacing: 10) {
      Button("同じ番号が表示されている") { state.macs.accept(confirmation) }
      Button("番号が違う、または表示されていない") { Task { await state.macs.reject(confirmation) } }
    }
    .buttonStyle(ActionButtonStyle(style: .secondary))
  }

  private func register() async {
    await run {
      await state.register(registration, deviceName: Registration.deviceName(deviceName))
    }
  }

  private func run(_ registering: () async -> Registration.Failure?) async {
    guard !isRegistering else { return }
    isRegistering = true
    failure = nil
    failure = await registering()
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
    case .infoMismatch, .endpointNotChanged, .expired, .used, .declined, .rejected, .refused,
      .notSavedOnPhone:
      true
    case .unreachable, .notSavedOnMac, .cancelled: false
    }
  }

  // 登録の情報はすり替えられることがあるので、そこから読んだ Mac の名前を入れない。
  fileprivate var text: String {
    switch self {
    case .unreachable(.noAnswer), .unreachable(.unresponsive), .unreachable(.macAbsent):
      "Mac に接続できません。次の点を確認してください。"
    case .unreachable(.tailscaleOff):
      "iPhone の Tailscale が接続されていません。接続してから、もう一度登録してください。"
        + "Tailscale を使用していない場合は、Mac の Orbe で、接続方法に「Cloudflare」を選択してください。"
    case .unreachable(let obstacle): obstacle.text(on: "Mac")
    case .infoMismatch:
      "この QR コードの内容は、接続した Mac の情報と一致しません。書き換えられた可能性があるため、登録を中止しました。"
        + "Mac の Orbe に表示されている QR コードを、直接読み取ってください。"
    case .endpointNotChanged:
      "この QR コードの接続先は、Mac の接続先と異なります。"
        + "書き換えられた可能性があるため、接続先を変更しませんでした。"
        + "Mac の Orbe に表示されている QR コードを、直接読み取ってください。"
    case .expired:
      "この QR コードは使用できません。"
        + "Mac で「デバイスを登録」を開き直し、新しい QR コードを読み取ってください。"
    case .used:
      "この QR コードは、別のデバイスが使用しています。"
        + "心当たりが無い場合は、Mac で「デバイスを登録」を開き直し、新しい QR コードを読み取ってください。"
        + "Mac ですでに「登録」を選んだ場合は、Mac で登録を解除してください。"
    case .declined:
      "Mac で「登録しない」が選択されました。登録する場合は、Mac に新しい QR コードを表示し、読み取ってください。"
    case .rejected:
      "登録を中止しました。Mac ですでに「登録」を選んだ場合は、Mac で登録を解除してください。"
        + "もう一度登録するには、Mac で「デバイスを登録」を開き直し、新しい QR コードを読み取ってください。"
    case .refused:
      "Mac が登録を受け付けませんでした。"
        + "Mac で「デバイスを登録」を開き直し、新しい QR コードを読み取ってください。"
    case .notSavedOnMac: "Mac が登録を保存できませんでした。もう一度登録してください。"
    case .notSavedOnPhone:
      "この iPhone に登録を保存できませんでした。空き容量を確認し、"
        + "Mac で「デバイスを登録」を開き直して、新しい QR コードを読み取ってください。"
    case .cancelled: "登録を中止しました。"
    }
  }
}

private struct ConfirmationNumber: View {
  let confirmation: Registration.Confirmation

  private var digits: String {
    "\(confirmation.number.prefix(3)) \(confirmation.number.dropFirst(3))"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(digits)
        .textStyle(40, line: 48, weight: .semibold, isMono: true)
        .accessibilityLabel(confirmation.number.map(String.init).joined(separator: " "))
      Text(
        confirmation.isAccepted
          ? "Mac で「登録」を選ぶと、登録が完了します。" : "Mac に同じ番号が表示されていますか。"
      )
      .textStyle(16, line: 24)
    }
    .id(confirmation.number)
    .onAppear { AccessibilityNotification.ScreenChanged().post() }
  }
}

private struct Warning<Details: View>: View {
  let text: String
  @ViewBuilder var details: Details

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Icon(.warning, size: 18, color: Palette.danger).padding(.top, 3)
      VStack(alignment: .leading, spacing: 8) {
        Text(text).foregroundStyle(Palette.danger)
        details
      }
      .textStyle(15, line: 23)
    }
  }
}

extension Warning where Details == EmptyView {
  fileprivate init(text: String) { self.init(text: text) {} }
}

private struct RegistrationFailure: View {
  let failure: Registration.Failure

  private static let tailscaleCheck = "iPhone と Mac の Tailscale が接続されていて、同じネットワークにある"
  private static let checks = [
    "Mac がスリープしておらず、Orbe に登録の画面が表示されている",
    "Mac の Orbe の設定で「接続を受け付ける」がオンになっている",
  ]

  var body: some View {
    Warning(text: failure.text) {
      switch failure {
      case .unreachable(.noAnswer):
        list([Self.tailscaleCheck] + Self.checks)
        Text("確認しても接続できない場合は、Mac の Orbe で、接続方法に「Cloudflare」を選択してください。")
          .foregroundStyle(Palette.textSecondary)
      case .unreachable(.unresponsive), .unreachable(.macAbsent): list(Self.checks)
      default: EmptyView()
      }
    }
    .onAppear { AccessibilityNotification.Announcement(failure.text).post() }
  }

  private func list(_ checks: [String]) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      ForEach(checks, id: \.self) { check in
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
