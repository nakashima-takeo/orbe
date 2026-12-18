import Foundation

extension HarnessModelPopoverRows {
  /// モデル候補行の識別と選択時の動作。
  struct ModelRowSpec {
    let id: String
    let kind: HarnessAgentKind
    let modelId: String
    var label: String?
    let isCurrent: Bool
    let showsDefaultBadge: Bool
    let action: HarnessModelPopoverRow.Action
  }

  /// 行が表すモデル ID と行の組（利用枠のサブ見出しへの振り分けに使う）。
  struct ModelLine {
    let modelId: String
    let row: HarnessModelPopoverRow
  }

  /// 1 CLI 分の利用枠の表示配置。
  struct QuotaLayout {
    let quota: HarnessCLIQuota
    let now: Date
    /// モデル行を利用枠ごとのサブ見出しへ分けるか。
    let splitsPools: Bool
    let headerPool: HarnessQuotaPool?

    /// モデル候補行。効く利用枠の積で上限到達なら減光し、表示中の見出しに出ていない超過枠を右端に示す。
    func line(_ spec: ModelRowSpec, enabled: Bool) -> ModelLine {
      let summary = quota.exhaustionSummary(forModel: spec.modelId, at: now)
      let shownPoolId = shownPoolId(forModel: spec.modelId)
      let hidden =
        summary.exhaustedPools.contains { $0.id == shownPoolId }
        ? nil : summary.exhaustedPools.first { $0.id != shownPoolId }
      let hiddenText = hidden.flatMap(Self.exhaustedWindowText)
      let row = HarnessModelPopoverRow(
        id: spec.id, kind: spec.kind, style: .model,
        label: spec.label ?? HarnessTextSanitizer.sanitizeTitle(spec.modelId, limit: 120),
        trailing: hiddenText, isCurrent: spec.isCurrent, showsDefaultBadge: spec.showsDefaultBadge,
        action: spec.action, isEnabled: enabled, isAutoSelectable: true,
        isExhausted: summary.isExhausted, trailingTone: hiddenText == nil ? .normal : .danger)
      return ModelLine(modelId: spec.modelId, row: row)
    }

    /// モデル行を `pools` の順に所属プールのサブ見出しへ振り分け、どれにも属さない行を末尾へ置く。
    func groups(
      _ kind: HarnessAgentKind,
      lines: [ModelLine],
      pools: [HarnessQuotaPool],
      tail: [HarnessModelPopoverRow]
    ) -> [HarnessModelPopoverGroup] {
      var groups = pools.compactMap { pool -> HarnessModelPopoverGroup? in
        let rows = lines.filter { groupPool(forModel: $0.modelId)?.id == pool.id }.map(\.row)
        guard !rows.isEmpty else { return nil }
        return HarnessModelPopoverGroup(id: "\(kind.rawValue)/\(pool.id)", pool: pool, rows: rows)
      }
      let rest = lines.filter { groupPool(forModel: $0.modelId) == nil }.map(\.row) + tail
      if !rest.isEmpty {
        groups.append(HarnessModelPopoverGroup(id: "\(kind.rawValue)/other", pool: nil, rows: rest))
      }
      return groups
    }

    private func groupPool(forModel modelId: String) -> HarnessQuotaPool? {
      quota.applicablePools(forModel: modelId, at: now).first
    }

    /// モデル行から見て使用量が既に表示されているプール。
    private func shownPoolId(forModel modelId: String) -> String? {
      splitsPools ? groupPool(forModel: modelId)?.id : headerPool?.id
    }

    /// 上限到達した最初のウィンドウの要約（`7d 100%`）。
    private static func exhaustedWindowText(_ pool: HarnessQuotaPool) -> String? {
      let windows: [(HarnessQuotaPool.Slot, HarnessQuotaWindow?)] = [
        (.fiveHour, pool.fiveHour), (.weekly, pool.weekly),
      ]
      for case let (slot, window?) in windows where window.isExhausted {
        return
          "\(HarnessUsagePresentation.windowLabel(slot)) \(HarnessUsagePresentation.usedPercent(window))%"
      }
      return nil
    }
  }
}
