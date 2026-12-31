import SwiftUI

extension EnvironmentValues {
  @Entry var outage: Outage?
}

struct OutageLine: View {
  let outage: Outage
  let now: Date

  var body: some View {
    HStack(alignment: .top, spacing: 9) {
      Icon(.unreachable, size: 16, color: Palette.textMuted).padding(.top, 2.5)
      VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
          Text("\(outage.mac) に接続できません")
            .textStyle(14, line: 21)
            .foregroundStyle(Palette.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
          if let date = outage.lastConnected {
            Text("最終接続: \(RelativeTime.clockOrDay(of: date, now: now))")
              .textStyle(13, line: 21)
              .foregroundStyle(Palette.textMuted)
          }
        }
        if let reason = outage.obstacle.reason {
          Text(reason)
            .textStyle(13, line: 20)
            .foregroundStyle(Palette.textMuted)
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

struct OutageNote: View {
  @Environment(\.outage) private var outage
  @Environment(AppState.self) private var state

  var body: some View {
    if let outage {
      OutageLine(outage: outage, now: state.macs.now)
        .padding(.horizontal, 4)
        .padding(.bottom, 12)
    }
  }
}
