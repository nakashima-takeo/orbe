import SwiftUI

/// カード直下に常設する 1 行のフッター帯。左は作業場所（フォルダ・ブランチ。クリック不可）、右は消費指標
/// （コンテキスト使用率・閲覧中 CLI の `5h`・`7d` 使用率とリセットまでの残り時間）で、右の塊だけがクリックで
/// 詳細 Usage ポップオーバーを開閉する。幅が足りないときはブランチ名、次いでフォルダ名だけが末尾から省略される。
/// コンテキスト使用量と使用量の購読はこのビューの `body` に閉じる（カードや入力欄を再評価させない）。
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

/// フッター帯左の作業場所。フォルダを優先して残し、ブランチ名から省略する。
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
      // 見えない最短表記が最小幅を決め、省略しても先頭と省略記号が読める幅を残す。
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

  /// 省略時にも残す先頭の文字数。これに省略記号を足した長さ以下の名前は省略しない。
  private static let keptPrefixLength = 2

  static func shortestForm(of text: String) -> String {
    text.count > keptPrefixLength + 1 ? String(text.prefix(keptPrefixLength)) + "…" : text
  }
}

/// フッター帯右の消費指標。`ctx | 5h | 7d` を 1px の縦線で区切り、ホバー・開状態だけ薄い面を敷く。
/// 閲覧中のモデルに効くプールが温存中なら `温存` を差し込み、`5h`・`7d` を減光する。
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
    if isReserved(quota) {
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
      .opacity(isReserved(quota) ? Theme.Opacity.harnessUsageFooterReserved : 1)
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
    let reserved = target.policy.reservedPools()
    guard reserved.contains(where: { $0.kind == kind }) else { return false }
    return !HarnessQuotaPool.reservedPoolIdsForModel(
      kind: kind, model: state.activeModel,
      applicablePools: quota?.applicablePools(forModel: state.activeModel, at: now) ?? [],
      reservedPools: reserved
    ).isEmpty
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
