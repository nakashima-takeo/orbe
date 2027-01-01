import SwiftUI

struct AgentsScreen: View {
  let agents: AgentList
  let now: Date

  @Environment(AppState.self) private var state

  var body: some View {
    VStack(spacing: 0) {
      header
      if state.macs.all.isEmpty { FirstMacGuide() } else { list }
    }
  }

  private var list: some View {
    ScrollView {
      LazyVStack(spacing: 8) {
        ForEach(state.macs.all) { mac in
          if let outage = mac.outage {
            OutageLine(outage: outage, now: now)
              .padding(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
          }
        }
        ForEach(agents.waiting) { AgentRow(row: $0, kind: .waiting, now: now) }
        ForEach(agents.done) { AgentRow(row: $0, kind: .done, now: now) }
        ForEach(agents.working) { AgentRow(row: $0, kind: .working, now: now) }
      }
      .padding(.horizontal, 12)
      .padding(.bottom, 20)
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      OrbeMark(size: 22)
      Text("Orbe")
        .textStyle(21, line: 28, weight: .semibold)
        .accessibilityAddTraits(.isHeader)
      ConnectingMark()
      Spacer()
      HStack(spacing: 12) {
        AgentCount(kind: .waiting, count: agents.waiting.count)
        AgentCount(kind: .done, count: agents.done.count)
        AgentCount(kind: .working, count: agents.working.count)
      }
      .fixedSize()
    }
    .padding(EdgeInsets(top: 8, leading: 20, bottom: 14, trailing: 20))
  }
}

private struct AgentCount: View {
  let kind: StatusGlyph.Kind
  let count: Int

  var body: some View {
    if count > 0 {
      HStack(spacing: 5) {
        StatusGlyph(kind: kind, size: 13)
        Text("\(count)")
          .textStyle(14, line: 21, isMono: true)
          .foregroundStyle(Palette.count)
      }
      .accessibilityElement(children: .combine)
    }
  }
}

private struct AgentRow: View {
  let row: AgentList.Row
  let kind: StatusGlyph.Kind
  let now: Date

  @Environment(AppState.self) private var state

  private var isWaiting: Bool { kind == .waiting }

  var body: some View {
    Button {
      state.open(.detail(row.subject))
    } label: {
      VStack(alignment: .leading, spacing: isWaiting ? 6 : 5) {
        origin
        title
        if let message = row.message {
          Text(message)
            .textStyle(15, line: 23)
            .lineLimit(isWaiting ? 3 : 2)
            .foregroundStyle(isWaiting ? Palette.waiting : Palette.textSecondary)
            .multilineTextAlignment(.leading)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.top, isWaiting ? 14 : 12)
      .padding(.bottom, isWaiting ? 15 : 12)
      .padding(.horizontal, 16)
      .background(
        isWaiting ? Palette.surface : .clear, in: .rect(cornerRadius: 18, style: .circular))
    }
    .buttonStyle(RowButtonStyle())
  }

  private var origin: some View {
    HStack(spacing: 9) {
      StatusGlyph(kind: kind, size: 16)
      Text(row.workspace)
        .textStyle(16, line: 24, weight: .semibold, isMono: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      AgentName(name: row.agent)
      Elapsed(since: row.since, now: now)
    }
    .lineLimit(1)
  }

  private var title: some View {
    HStack(spacing: 7) {
      Text(row.title).textStyle(15, line: 22, weight: .medium)
      if row.isJob {
        Icon(.job, size: 14, color: Palette.textSecondary, label: "ジョブ")
      }
      MacLabel(name: row.mac)
    }
    .lineLimit(1)
  }
}

struct AgentName: View {
  let name: String?

  var body: some View {
    Text(name ?? "")
      .textStyle(14, line: 21, weight: .semibold, isMono: true)
      .foregroundStyle(Palette.accentBright)
      .minimumScaleFactor(0.8)
      .frame(width: 52, alignment: .leading)
  }
}

struct Elapsed: View {
  let since: Date?
  let now: Date

  var body: some View {
    Text(since.map { RelativeTime.text(since: $0, now: now) } ?? "")
      .textStyle(13, line: 20, isMono: true)
      .foregroundStyle(Palette.textMuted)
      .fixedSize()
      .frame(width: 54, alignment: .trailing)
  }
}

struct ConnectingMark: View {
  @Environment(AppState.self) private var state

  var body: some View {
    let names = state.macs.all.filter { $0.link == .connecting }.map(\.name)
    if !names.isEmpty {
      ProgressLine(text: "接続中")
        .fixedSize()
        .accessibilityLabel("\(names.joined(separator: "、")) に接続中")
    }
  }
}

struct FirstMacGuide: View {
  @Environment(AppState.self) private var state

  var body: some View {
    VStack(spacing: 20) {
      OrbeMark(size: 56)
      VStack(spacing: 8) {
        Text("Mac が登録されていません")
          .textStyle(17, line: 25, weight: .semibold)
          .accessibilityAddTraits(.isHeader)
        Text("Mac の Orbe を登録すると、エージェントの状態の確認、問い合わせへの回答、指示の送信ができます。")
          .textStyle(15, line: 23)
          .foregroundStyle(Palette.textSecondary)
          .multilineTextAlignment(.center)
      }
      Button("Mac を追加") { state.open(.addMac) }
        .buttonStyle(ActionButtonStyle(style: .primary, minWidth: 200))
    }
    .padding(.horizontal, 36)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
