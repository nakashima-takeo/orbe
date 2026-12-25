import SwiftUI

struct HarnessUsageFooterStrip: View {
  let target: HarnessUsageTarget
  let isOpen: Bool
  let onTap: () -> Void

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
    .frame(minHeight: Theme.Layout.harnessUsageFooterMinHeight)
  }

  private func content(now: Date) -> some View {
    _ = target.policy.revision
    let state = target.readState()
    return HStack(spacing: Theme.Layout.harnessUsageFooterSideGap) {
      HarnessWorkingLocationLabel(location: state.location)
        .frame(maxWidth: .infinity, alignment: .leading)
      HarnessUsageFooterTrigger(
        target: target, state: state, now: now, isOpen: isOpen, onTap: onTap
      )
      .fixedSize()
      .layoutPriority(1)
    }
  }
}

private struct HarnessWorkingLocationLabel: View {
  let location: HarnessWorkingLocation?

  var body: some View {
    if let location {
      HStack(spacing: Theme.Layout.harnessUsageFooterGroupGap) {
        item(.folder, location.folderName, color: Color.theme.textMuted)
          .layoutPriority(1)
        if let branch = location.branch {
          item(.branch, branch, color: Color.theme.harnessTextSubtle)
        }
      }
      .padding(.horizontal, Theme.Layout.harnessUsageFooterLocationPadX)
      .padding(.vertical, Theme.Layout.harnessUsageFooterLocationPadY)
      .help(location.branch.map { "\(location.fullPath) (\($0))" } ?? location.fullPath)
    }
  }

  private func item(_ glyph: MarkGlyphKind, _ text: String, color: Color) -> some View {
    HStack(spacing: Theme.Layout.harnessUsageFooterItemGap) {
      MarkGlyph(
        kind: glyph, width: Theme.Layout.harnessUsageFooterGlyph,
        color: Color.theme.harnessTextSubtle)
      ZStack(alignment: .leading) {
        Text(verbatim: Self.shortestForm(of: text))
          .fixedSize()
          .hidden()
        Text(verbatim: text)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .font(Font.theme.harnessUsageFooterMono)
      .foregroundStyle(color)
    }
  }

  private static let keptPrefixLength = 2

  static func shortestForm(of text: String) -> String {
    text.count > keptPrefixLength + 1 ? String(text.prefix(keptPrefixLength)) + "…" : text
  }
}

private struct HarnessUsageFooterTrigger: View {
  let target: HarnessUsageTarget
  let state: HarnessUsageTargetState
  let now: Date
  let isOpen: Bool
  let onTap: () -> Void
  @State private var isHovered = false
  @Environment(\.localization) private var l10n

  private var isEmphasized: Bool { isOpen || isHovered }

  var body: some View {
    HStack(spacing: Theme.Layout.harnessUsageFooterGroupGap) {
      if let usage = state.contextUsage {
        contextMetric(usage)
        HarnessUsageDivider()
      }
      quotaMetrics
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

  private func contextMetric(_ usage: HarnessContextUsage) -> some View {
    let tone = HarnessUsagePresentation.contextTone(percent: usage.usagePercent)
    return HStack(spacing: Theme.Layout.harnessUsageFooterMetricGap) {
      HarnessContextRingView(fraction: usage.usageFraction, tone: tone)
      Text(verbatim: "ctx")
        .foregroundStyle(Color.theme.harnessTextSubtle)
      Text(verbatim: "\(usage.usagePercent)%")
        .foregroundStyle(valueColor(tone))
    }
    .font(Font.theme.harnessUsageFooterMono)
  }

  @ViewBuilder
  private var quotaMetrics: some View {
    let quota = state.activeKind.flatMap { target.usageStore?.quota(for: $0) }
    let threshold = target.policy.conditions.threshold
    let reserved = isReserved(quota)
    if reserved {
      Text(l10n.string(.harnessUsageReservedLabel))
        .font(Font.theme.harnessUsageFooter)
        .foregroundStyle(Color.theme.harnessTextSubtle)
      HarnessUsageDivider()
    }
    if let pool = quota?.primaryPool(forModel: state.activeModel, at: now) {
      Group {
        if let five = pool.fiveHour {
          quotaMetric(.fiveHour, five, threshold: threshold)
        }
        if pool.fiveHour != nil, pool.weekly != nil {
          HarnessUsageDivider()
        }
        if let weekly = pool.weekly {
          quotaMetric(.weekly, weekly, threshold: threshold)
        }
      }
      .opacity(reserved ? Theme.Opacity.harnessUsageFooterReserved : 1)
    } else if let quota, quota.state == .loading || quota.isRefreshing {
      StatusGlyphView(kind: .working, size: Theme.Layout.harnessUsageRefreshGlyph)
    } else {
      Text(verbatim: "—")
        .font(Font.theme.harnessUsageFooter)
        .foregroundStyle(Color.theme.textMuted)
    }
  }

  private func isReserved(_ quota: HarnessCLIQuota?) -> Bool {
    guard let kind = state.activeKind else { return false }
    let policy = target.policy.context(quotasByKind: quota.map { [kind: $0] } ?? [:], now: now)
    return HarnessFallbackEvaluator.evaluate(kind: kind, model: state.activeModel, policy: policy)
      .isReserved
  }

  private func quotaMetric(
    _ slot: HarnessQuotaPool.Slot, _ window: HarnessQuotaWindow,
    threshold: HarnessFallbackThreshold
  ) -> some View {
    let tone = HarnessUsagePresentation.quotaTone(window, threshold: threshold)
    let percent = HarnessUsagePresentation.usedPercent(window)
    let reset = HarnessUsagePresentation.formatResetRemaining(resetsAt: window.resetsAt, now: now)
    return HStack(spacing: Theme.Layout.harnessUsageFooterMetricGap) {
      Text(verbatim: HarnessUsagePresentation.windowLabel(slot))
        .font(Font.theme.harnessUsageFooterMono)
        .foregroundStyle(tone.color(normal: Color.theme.harnessTextSubtle))
      HarnessUsageBar(
        fraction: Double(percent) / 100, tone: tone,
        height: Theme.Layout.harnessUsageMiniBarHeight
      )
      .frame(width: Theme.Layout.harnessUsageMiniBarWidth)
      Text(verbatim: "\(percent)%")
        .font(Font.theme.harnessUsageFooterMono)
        .foregroundStyle(valueColor(tone))
      if let reset {
        Text(verbatim: "(\(reset))")
          .font(Font.theme.harnessUsageReset)
          .foregroundStyle(
            isEmphasized
              ? Color.theme.textMuted
              : Color.theme.harnessTextSubtle.opacity(Theme.Opacity.harnessUsageFooterReset))
      }
    }
  }

  private func valueColor(_ tone: HarnessUsageTone) -> Color {
    tone.color(normal: isEmphasized ? Color.theme.textPrimary : Color.theme.textMuted)
  }
}
