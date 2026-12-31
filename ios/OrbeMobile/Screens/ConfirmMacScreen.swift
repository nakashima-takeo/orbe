import SwiftUI

struct ConfirmMacScreen: View {
  let registration: Registration
  @State var hasFailed: Bool

  @Environment(AppState.self) private var state
  @State private var deviceName = "iPhone"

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
        if hasFailed { RegistrationFailure(macName: registration.macName) }
      }
    }
    ScreenFooter {
      Button(hasFailed ? "再試行" : "登録") {
        hasFailed = !state.register(registration, deviceName: deviceName)
      }
      .buttonStyle(ActionButtonStyle(style: .primary))
    }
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

private struct RegistrationFailure: View {
  let macName: String

  private static let checks = [
    "iPhone と Mac の Tailscale が接続されていて、同じネットワークにある",
    "Mac がスリープしておらず、Orbe に登録の画面が表示されている",
    "Mac の Orbe の設定で「接続を受け付ける」がオンになっている",
  ]

  private var title: String { "\(macName) に接続できません。次の点を確認してください。" }

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Icon(.warning, size: 18, color: Palette.danger).padding(.top, 3)
      VStack(alignment: .leading, spacing: 8) {
        Text(title).foregroundStyle(Palette.danger)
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
      .textStyle(15, line: 23)
    }
    .onAppear { AccessibilityNotification.Announcement(title).post() }
  }
}
