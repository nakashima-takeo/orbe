import SwiftUI

/// 詳細 Usage ポップオーバーの中身。上段にコンテキスト、下段に全 3 CLI の使用率（複数プール対応・手動更新）。
/// コンテキスト使用量と使用量の購読はこのビューの `body` に閉じる。
struct HarnessUsagePopoverCard: View {
  let model: HarnessUsagePopoverModel
  let maxHeight: CGFloat
  @FocusState private var focused: Bool
  @State private var contentHeight: CGFloat = 0

  var body: some View {
    ScrollView(.vertical) {
      content
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          contentHeight = $0
        }
    }
    .frame(height: min(contentHeight, maxHeight))
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onKeyPress(.escape) {
      model.onDismiss?()
      return .handled
    }
    .onKeyPress(keys: [.tab]) { _ in .handled }
    .onKeyPress(.backtab) { .handled }
    .simultaneousGesture(TapGesture().onEnded { model.focus() })
    .onChange(of: model.focusToken, initial: true) { focused = true }
  }

  @ViewBuilder
  private var content: some View {
    if let now = model.target.previewNow {
      HarnessUsagePopoverContent(
        target: model.target, now: now, onRefresh: model.refresh,
        onOpenSettings: model.openFallbackSettings)
    } else {
      TimelineView(.periodic(from: .now, by: 60)) { context in
        HarnessUsagePopoverContent(
          target: model.target, now: context.date, onRefresh: model.refresh,
          onOpenSettings: model.openFallbackSettings)
      }
    }
  }
}

private struct HarnessUsagePopoverContent: View {
  let target: HarnessUsageTarget
  let now: Date
  let onRefresh: () -> Void
  let onOpenSettings: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    let state = observedState()
    VStack(alignment: .leading, spacing: 0) {
      if let usage = state.contextUsage {
        contextSection(usage)
        Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
      }
      quotaSection(state)
    }
  }

  private func contextSection(_ usage: HarnessContextUsage) -> some View {
    let tone = HarnessUsagePresentation.contextTone(percent: usage.usagePercent)
    return VStack(alignment: .leading, spacing: Theme.Layout.harnessUsageSectionGap) {
      HStack {
        Text(l10n.string(.harnessUsageContextHeading))
          .font(Font.theme.harnessUsageHeading)
          .foregroundStyle(Color.theme.textMuted)
        Spacer(minLength: 0)
        Text("\(usage.usagePercent)%")
          .font(Font.theme.harnessUsageValue)
          .foregroundStyle(tone.color(normal: Color.theme.textPrimary))
      }
      HarnessUsageBar(
        fraction: usage.usageFraction, tone: tone,
        height: Theme.Layout.harnessUsageBarLargeHeight, normalFill: Color.theme.accentPrimary)
      HStack {
        Text(
          l10n.format(
            .harnessUsageTokens, HarnessUsagePresentation.formatTokens(usage.usedTokens),
            HarnessUsagePresentation.formatTokens(usage.contextWindowSize)))
        Spacer(minLength: 0)
        if let cost = usage.cost {
          Text(HarnessUsagePresentation.formatCost(cost))
        }
      }
      .font(Font.theme.harnessUsageSub)
      .foregroundStyle(Color.theme.harnessTextSubtle)
    }
    .padding(.horizontal, Theme.Layout.harnessUsageSectionPadX)
    .padding(.vertical, Theme.Layout.harnessUsageSectionPadY)
  }

  /// 判定材料（温存・切替条件）の変更でも描き直すよう、購読リビジョンを読んでから状態を読む。
  private func observedState() -> HarnessUsageTargetState {
    _ = target.policy.revision
    return target.readState()
  }

  private func quotaSection(_ state: HarnessUsageTargetState) -> some View {
    let store = target.usageStore
    let policy = target.policy
    let threshold = policy.conditions.threshold
    let reserved = policy.reservedPools()
    let canEditReserve = policy.canEditReserve()
    return VStack(alignment: .leading, spacing: Theme.Layout.harnessUsageSectionGap) {
      HStack(spacing: Theme.Layout.harnessUsageHeaderActionGap) {
        Text(l10n.string(.harnessUsageQuotaHeading))
          .font(Font.theme.harnessUsageHeading)
          .foregroundStyle(Color.theme.textMuted)
        Spacer(minLength: 0)
        settingsButton(threshold: threshold)
        refreshButton(isRefreshing: store?.isAnyRefreshing == true)
      }
      ForEach(Array(HarnessAgentKind.allCases.enumerated()), id: \.element) { index, kind in
        if index > 0 {
          Rectangle().fill(Color.theme.surface0).frame(height: Theme.Stroke.hairline)
        }
        HarnessUsageQuotaBlock(
          quota: store?.quota(for: kind) ?? .idle(kind),
          isActive: kind == state.activeKind,
          activeModel: kind == state.activeKind ? state.activeModel : nil,
          now: now,
          threshold: threshold,
          reservedPoolIds: Set(reserved.filter { $0.kind == kind }.map(\.poolId)),
          canEditReserve: canEditReserve,
          onToggleReserve: { poolId, reserve in
            policy.setReserved(reserve, HarnessQuotaPoolKey(kind: kind, poolId: poolId))
          })
      }
    }
    .padding(.horizontal, Theme.Layout.harnessUsageSectionPadX)
    .padding(.vertical, Theme.Layout.harnessUsageSectionPadY)
  }

  /// `エージェント › ハーネスのフォールバック` への直行（ツールチップに実効のしきい値を添える）。
  private func settingsButton(threshold: HarnessFallbackThreshold) -> some View {
    let help = l10n.format(.harnessUsageFallbackSettingsHelp, threshold.rawValue)
    return Button(action: onOpenSettings) {
      MarkGlyph(
        kind: .gear, width: Theme.Layout.harnessUsageSettingsGlyph,
        color: Color.theme.harnessTextSubtle
      )
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.hair)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel(help)
  }

  private func refreshButton(isRefreshing: Bool) -> some View {
    Button(action: onRefresh) {
      HStack(spacing: Theme.Space.tick) {
        if isRefreshing {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessUsageRefreshGlyph)
        } else {
          MarkGlyph(
            kind: .refresh, width: Theme.Layout.harnessUsageRefreshGlyph,
            color: Color.theme.harnessTextSubtle)
        }
        Text(l10n.string(.harnessUsageRefresh))
          .font(Font.theme.harnessUsageWindowLabel)
          .foregroundStyle(Color.theme.harnessTextSubtle)
      }
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.hair)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isRefreshing || target.usageStore == nil)
  }
}

/// Usage ポップオーバーの 1 CLI 分の枠グループの並び。基本の枠グループ（ID の規則で決まるもの）は CLI 名の行、
/// それ以外の現在の枠グループと、現在の利用枠に無い温存中の枠グループは小見出しの行に置く。
struct HarnessUsagePoolLayout: Equatable {
  struct Subhead: Equatable {
    let poolId: String
    let label: String
    /// 現在の利用枠に無い温存中の枠グループは `nil`（ゲージを出さずトグルだけ残す）。
    let pool: HarnessQuotaPool?
  }

  let basePool: HarnessQuotaPool?
  /// CLI 名の行の温存トグルが指す枠グループ。
  let baseToggleId: String?
  let subheads: [Subhead]
  let isEmpty: Bool

  init(quota: HarnessCLIQuota, pools: [HarnessQuotaPool], reservedPoolIds: Set<String>) {
    let baseIds = HarnessQuotaPool.knownBasePoolIds(kind: quota.kind)
    let basePool = pools.first { baseIds.contains($0.id) }
    let activeIds = Set(pools.map(\.id))
    let staleReserved = reservedPoolIds.subtracting(activeIds).sorted {
      $0.utf8.lexicographicallyPrecedes($1.utf8)
    }
    let baseToggleId = basePool?.id ?? staleReserved.first { baseIds.contains($0) }
    self.basePool = basePool
    self.baseToggleId = baseToggleId
    isEmpty = pools.isEmpty
    subheads =
      pools.filter { $0.id != basePool?.id }.map { pool in
        Subhead(
          poolId: pool.id,
          label: HarnessUsagePresentation.poolLabel(poolId: pool.id, quota: quota), pool: pool)
      }
      + staleReserved.filter { $0 != baseToggleId }.map { poolId in
        Subhead(
          poolId: poolId,
          label: HarnessUsagePresentation.poolLabel(poolId: poolId, quota: quota), pool: nil)
      }
  }
}

/// 1 CLI 分の使用率（見出し・使用中タグ・プールごとの `5h`／`7d`）。基本プールは CLI 名の行、名前付きのプールは
/// 小見出しの行の右端に温存トグルを置く。現在の利用枠に無いが温存中のプールも行を残し、いつでも解除できる。
private struct HarnessUsageQuotaBlock: View {
  let quota: HarnessCLIQuota
  let isActive: Bool
  let activeModel: String?
  let now: Date
  let threshold: HarnessFallbackThreshold
  let reservedPoolIds: Set<String>
  let canEditReserve: Bool
  let onToggleReserve: (_ poolId: String, _ reserve: Bool) -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    let layout = HarnessUsagePoolLayout(
      quota: quota,
      pools: HarnessUsagePresentation.orderedActivePools(
        quota: quota, forModel: activeModel, at: now),
      reservedPoolIds: reservedPoolIds)
    VStack(alignment: .leading, spacing: Theme.Layout.harnessUsageBlockGap) {
      HStack(spacing: Theme.Space.note) {
        Text(quota.kind.rawValue)
          .font(Font.theme.harnessUsageCliName)
          .foregroundStyle(Color.theme.textPrimary)
        if isActive {
          Text(l10n.string(.harnessUsageActiveTag))
            .font(Font.theme.harnessUsageTag)
            .foregroundStyle(Color.theme.accentBright)
            .padding(.horizontal, Theme.Layout.harnessUsageTagPadX)
            .background(
              RoundedRectangle(cornerRadius: Theme.Layout.harnessUsageTagRadius)
                .fill(Color.theme.selectionFill))
        }
        Spacer(minLength: 0)
        if let baseToggleId = layout.baseToggleId {
          toggle(baseToggleId)
        }
      }
      if layout.isEmpty {
        emptyLine
      }
      if let basePool = layout.basePool {
        meters(basePool)
      }
      ForEach(layout.subheads, id: \.poolId) { subhead in
        self.subhead(subhead.label, poolId: subhead.poolId)
        if let pool = subhead.pool {
          meters(pool)
        }
      }
    }
    .padding(.vertical, Theme.Layout.harnessUsageBlockGap)
  }

  private func toggle(_ poolId: String) -> some View {
    let isReserved = reservedPoolIds.contains(poolId)
    return HarnessMiniReserveToggle(
      isReserved: isReserved, isEnabled: canEditReserve,
      onToggle: { onToggleReserve(poolId, !isReserved) })
  }

  private func subhead(_ label: String, poolId: String) -> some View {
    HStack(spacing: Theme.Space.note) {
      Text(verbatim: label)
        .font(Font.theme.harnessUsageReset)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
      Spacer(minLength: 0)
      toggle(poolId)
    }
  }

  private func meters(_ pool: HarnessQuotaPool) -> some View {
    VStack(alignment: .leading, spacing: Theme.Layout.harnessUsageBlockGap) {
      if let five = pool.fiveHour {
        windowRow(.fiveHour, five)
      }
      if let weekly = pool.weekly {
        windowRow(.weekly, weekly)
      }
    }
    .opacity(reservedPoolIds.contains(pool.id) ? Theme.Opacity.harnessUsageReservedMeters : 1)
  }

  @ViewBuilder
  private var emptyLine: some View {
    if quota.state == .loading || quota.isRefreshing {
      HStack(spacing: Theme.Space.note) {
        StatusGlyphView(kind: .working, size: Theme.Layout.harnessUsageRefreshGlyph)
        Text(l10n.string(.harnessUsageLoading))
      }
      .font(Font.theme.harnessUsageWindowLabel)
      .foregroundStyle(Color.theme.textMuted)
    } else {
      Text(l10n.string(.harnessUsageUnavailable))
        .font(Font.theme.harnessUsageWindowLabel)
        .foregroundStyle(Color.theme.harnessTextSubtle)
    }
  }

  private func windowRow(_ slot: HarnessQuotaPool.Slot, _ window: HarnessQuotaWindow) -> some View {
    let tone = HarnessUsagePresentation.quotaTone(window, threshold: threshold)
    let percent = HarnessUsagePresentation.usedPercent(window)
    return HStack(spacing: Theme.Space.step) {
      Text(verbatim: HarnessUsagePresentation.windowLabel(slot))
        .font(Font.theme.harnessUsageSub)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .frame(width: Theme.Layout.harnessUsageQuotaLabelWidth, alignment: .leading)
      HarnessUsageBar(
        fraction: Double(percent) / 100, tone: tone,
        height: Theme.Layout.harnessUsageQuotaBarHeight)
      Text("\(percent)%")
        .font(Font.theme.harnessUsageSub)
        .foregroundStyle(tone.color(normal: Color.theme.textSecondary))
        .frame(width: Theme.Layout.harnessUsageQuotaPercentWidth, alignment: .trailing)
      Text(HarnessUsagePresentation.formatResetRemaining(resetsAt: window.resetsAt, now: now) ?? "")
        .font(Font.theme.harnessUsageReset)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .frame(width: Theme.Layout.harnessUsageQuotaResetWidth, alignment: .trailing)
    }
  }
}
