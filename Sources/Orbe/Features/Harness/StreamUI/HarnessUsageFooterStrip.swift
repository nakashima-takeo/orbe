import SwiftUI

/// カード直下に常設する Usage フッター帯。左にコンテキスト使用率（ドラフトは CLI 名）、右に閲覧中 CLI の
/// 5 時間枠・週間枠の残量を示し、クリックで詳細 Usage ポップオーバーを開閉する。
/// コンテキスト使用量と残量の購読はこのビューの `body` に閉じる（カードや入力欄を再評価させない）。
struct HarnessUsageFooterStrip: View {
  let target: HarnessUsageTarget
  let isOpen: Bool
  let onTap: () -> Void
  @State private var isHovered = false
  @Environment(\.localization) private var l10n

  var body: some View {
    Group {
      if let now = target.previewNow {
        content(now: now)
      } else {
        TimelineView(.periodic(from: .now, by: 60)) { context in
          content(now: context.date)
        }
      }
    }
    .padding(.horizontal, Theme.Layout.harnessUsageFooterPadX)
    .padding(.vertical, Theme.Layout.harnessUsageFooterPadY)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.harnessUsageFooterRadius, style: .continuous)
        .fill(Color(nsColor: Theme.Color.surfaceInk).opacity(backgroundOpacity))
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture {
      guard target.usageStore != nil else { return }
      onTap()
    }
    .help(l10n.string(.harnessUsageFooterHelp))
  }

  private var backgroundOpacity: CGFloat {
    if isOpen { return Theme.Opacity.harnessUsageFooterOpen }
    return isHovered ? Theme.Opacity.harnessUsageFooterHover : 0
  }

  private func content(now: Date) -> some View {
    let state = target.readState()
    return HStack(spacing: Theme.Layout.harnessUsageFooterGroupGap) {
      leading(state)
      Spacer(minLength: Theme.Space.step)
      trailing(state, now: now)
    }
  }

  @ViewBuilder
  private func leading(_ state: HarnessUsageTargetState) -> some View {
    if state.isDraft {
      Text(state.activeKind?.rawValue ?? "")
        .font(Font.theme.harnessUsageFooterCli)
        .foregroundStyle(Color.theme.harnessTextSubtle)
    } else if let usage = state.contextUsage {
      let tone = HarnessUsagePresentation.contextTone(percent: usage.usagePercent)
      HStack(spacing: Theme.Layout.harnessUsageFooterMetricGap) {
        HarnessContextRingView(fraction: usage.usageFraction, tone: tone)
        Text("ctx")
          .font(Font.theme.harnessUsageFooterMono)
          .foregroundStyle(Color.theme.harnessTextSubtle)
        Text("\(usage.usagePercent)%")
          .font(Font.theme.harnessUsageFooterMono)
          .foregroundStyle(tone.color(normal: Color.theme.textSecondary))
      }
    }
  }

  @ViewBuilder
  private func trailing(_ state: HarnessUsageTargetState, now: Date) -> some View {
    let quota = state.activeKind.flatMap { target.usageStore?.quota(for: $0) }
    if let pool = quota?.primaryPool(forModel: state.activeModel, at: now) {
      HStack(spacing: Theme.Layout.harnessUsageFooterGroupGap) {
        if let five = pool.fiveHour {
          metric(.harnessUsageFiveHourShort, five)
        }
        if pool.fiveHour != nil, pool.weekly != nil {
          Text("·")
            .font(Font.theme.harnessUsageFooter)
            .foregroundStyle(Color.theme.textMuted)
        }
        if let weekly = pool.weekly {
          metric(.harnessUsageWeeklyShort, weekly)
        }
      }
    } else if let quota, quota.state == .loading || quota.isRefreshing {
      StatusGlyphView(kind: .working, size: Theme.Layout.harnessUsageRefreshGlyph)
    } else {
      Text("—")
        .font(Font.theme.harnessUsageFooter)
        .foregroundStyle(Color.theme.textMuted)
    }
  }

  private func metric(_ label: L10nKey, _ window: HarnessQuotaWindow) -> some View {
    let tone = HarnessUsagePresentation.quotaTone(window)
    let percent = HarnessUsagePresentation.remainingPercent(window)
    return HStack(spacing: Theme.Layout.harnessUsageFooterMetricGap) {
      Text(l10n.string(label))
        .font(Font.theme.harnessUsageFooterMono)
        .foregroundStyle(Color.theme.harnessTextSubtle)
      HarnessUsageBar(
        fraction: Double(percent) / 100, tone: tone,
        height: Theme.Layout.harnessUsageMiniBarHeight
      )
      .frame(width: Theme.Layout.harnessUsageMiniBarWidth)
      Text("\(percent)%")
        .font(Font.theme.harnessUsageFooterMono)
        .foregroundStyle(tone.color(normal: Color.theme.textSecondary))
    }
  }
}
