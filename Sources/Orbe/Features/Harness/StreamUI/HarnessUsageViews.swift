import SwiftUI

extension HarnessUsageTone {
  /// 閾値を越えたときだけ色を付ける。
  func color(normal: Color) -> Color {
    switch self {
    case .normal: normal
    case .warning: Color.theme.stateWaiting
    case .danger: Color.theme.danger
    }
  }
}

/// 角丸の横棒（Usage の各バー共通）。
struct HarnessUsageBar: View {
  let fraction: Double
  let tone: HarnessUsageTone
  let height: CGFloat
  var normalFill: Color = Color.theme.harnessUsageBarFill

  var body: some View {
    Capsule()
      .fill(Color.theme.harnessUsageBarTrack)
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          Capsule()
            .fill(tone.color(normal: normalFill))
            .frame(width: proxy.size.width * min(max(fraction, 0), 1))
        }
      }
      .frame(height: height)
  }
}

/// コンテキスト使用率の円弧。
struct HarnessContextRingView: View {
  let fraction: Double
  let tone: HarnessUsageTone

  var body: some View {
    let stroke = Theme.Layout.harnessUsageRingStroke
    ZStack {
      Circle().stroke(Color.theme.harnessUsageBarTrack, lineWidth: stroke)
      Circle()
        .trim(from: 0, to: min(max(fraction, 0), 1))
        .stroke(
          tone.color(normal: Color.theme.textSecondary),
          style: StrokeStyle(lineWidth: stroke, lineCap: .round)
        )
        .rotationEffect(.degrees(-90))
    }
    .frame(width: Theme.Layout.harnessUsageRingSize, height: Theme.Layout.harnessUsageRingSize)
  }
}

/// 代表プールの残量を `5h 82% · 週 64%` の 1 行で示す（モデルポップオーバーの見出し右端）。
struct HarnessQuotaInlineText: View {
  let pool: HarnessQuotaPool
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: 0) {
      if let five = pool.fiveHour {
        part(.harnessUsageFiveHourShort, five)
      }
      if pool.fiveHour != nil, pool.weekly != nil {
        Text(" · ").foregroundStyle(Color.theme.textMuted)
      }
      if let weekly = pool.weekly {
        part(.harnessUsageWeeklyShort, weekly)
      }
    }
    .font(Font.theme.harnessPopoverSectionMeta)
    .lineLimit(1)
    .fixedSize()
  }

  private func part(_ label: L10nKey, _ window: HarnessQuotaWindow) -> some View {
    Text("\(l10n.string(label)) \(HarnessUsagePresentation.remainingPercent(window))%")
      .foregroundStyle(
        HarnessUsagePresentation.quotaTone(window).color(normal: Color.theme.textMuted))
  }
}
