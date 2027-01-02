import SwiftUI

struct SettingsScreen: View {
  @State private var opened: Mac.ID?

  @Environment(AppState.self) private var state

  init(opening mac: Mac.ID?) {
    _opened = State(initialValue: mac)
  }

  var body: some View {
    ScreenHeader("設定")
    ScreenBody(top: 8, side: 14, bottom: 24) {
      VStack(alignment: .leading, spacing: 8) {
        Text("登録した Mac")
          .textStyle(14, line: 20, weight: .medium)
          .foregroundStyle(Palette.textSecondary)
          .padding(.horizontal, 16)
          .accessibilityAddTraits(.isHeader)
        VStack(spacing: 0) {
          ForEach(state.macs.all) { mac in
            RegisteredMacRow(mac: mac, isOpen: opened == mac.id) {
              opened = opened == mac.id ? nil : mac.id
            }
          }
          Button {
            state.open(.addMac)
          } label: {
            Text("Mac を追加")
              .textStyle(16, line: 24)
              .foregroundStyle(Palette.accentBright)
              .padding(.horizontal, 16)
              .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
          }
          .buttonStyle(RowButtonStyle())
        }
        .padding(.vertical, 4)
        .background(Palette.surface, in: .rect(cornerRadius: 18, style: .circular))
      }
    }
  }
}

private struct RegisteredMacRow: View {
  let mac: Mac
  let isOpen: Bool
  let toggle: () -> Void

  @Environment(AppState.self) private var state

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 10) {
        Text(mac.name)
          .textStyle(16, line: 24)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(status)
          .textStyle(14, line: 21)
          .foregroundStyle(Palette.textMuted)
        Icon(.expand, size: 14, color: Palette.textMuted)
      }
      .lineLimit(1)
      .padding(.horizontal, 16)
      .frame(minHeight: 52)
    }
    .buttonStyle(RowButtonStyle())
    .accessibilityExpanded(isOpen)
    if isOpen {
      VStack(alignment: .leading, spacing: 10) {
        Text(effect)
          .textStyle(14, line: 21)
          .foregroundStyle(Palette.textSecondary)
        if mac.outage?.obstacle == .notRegistered {
          Button("登録し直す") { state.open(.addMac) }
            .buttonStyle(ActionButtonStyle(style: .secondary))
        }
        Button("登録を解除") { Task { await state.unregister(mac.id) } }
          .buttonStyle(ActionButtonStyle(style: .destructive))
          .disabled(!state.canUnregister(mac.id))
      }
      .padding(EdgeInsets(top: 2, leading: 16, bottom: 12, trailing: 16))
    }
  }

  private var status: String {
    switch mac.link {
    case .connecting: "接続中"
    case .connected: "接続済み"
    case .unreachable(_, let date?):
      "最終接続: \(RelativeTime.clockOrDay(of: date, now: state.macs.now))"
    case .unreachable: "接続できません"
    }
  }

  private var effect: String {
    switch mac.outage?.obstacle {
    case nil: "解除すると、\(mac.name) のエージェントは表示されなくなります。"
    case .notRegistered: "\(mac.name) に、この iPhone の登録がありません。"
    case .tailscaleOff, .noAnswer, .outdatedOrbe:
      "\(mac.name) に接続できません。Mac で登録を解除した場合は、登録し直してください。"
        + "この iPhone で解除しても、Mac 側に登録が残ることがあります。残っている間は、通知も届きます。"
        + "Mac の Orbe の「登録済みのデバイス」でも解除してください。"
    }
  }
}
