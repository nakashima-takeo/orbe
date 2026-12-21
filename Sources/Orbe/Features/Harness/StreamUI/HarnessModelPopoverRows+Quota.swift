import Foundation

extension HarnessModelPopoverRows {
  /// モデル候補行の識別と選択時の動作。
  struct ModelRowSpec {
    let id: String
    let kind: HarnessAgentKind
    let modelId: String
    let isCurrent: Bool
    let action: HarnessModelPopoverRow.Action
  }

  /// 行が表すモデル ID と行の組（利用枠のサブ見出しへの振り分けに使う）。
  struct ModelLine {
    let modelId: String
    let row: HarnessModelPopoverRow
  }

  /// 1 CLI 分の利用枠の表示配置。
  struct QuotaLayout {
    let kind: HarnessAgentKind
    let quota: HarnessCLIQuota
    let policy: HarnessFallbackPolicyContext
    /// モデル行を利用枠ごとのサブ見出しへ分けるか。
    let splitsPools: Bool
    let headerPool: HarnessQuotaPool?
    /// 温存中の行の右端の表示。
    let reservedText: String

    private var now: Date { policy.now }

    /// モデル候補行。温存・しきい値到達で自動選択の対象外（従量課金枠でも使えない）なら減光し、表示中の見出しに出ていない原因
    /// （しきい値へ到達した枠の要約か `温存中`）を右端に示す。
    func line(_ spec: ModelRowSpec, enabled: Bool) -> ModelLine {
      let evaluation = HarnessFallbackEvaluator.evaluate(
        kind: kind, model: spec.modelId, policy: policy)
      let shownPoolId = shownPoolId(forModel: spec.modelId)
      let trailing: (text: String, tone: HarnessModelPopoverRow.TrailingTone)?
      if evaluation.reservedPoolIds.contains(where: { $0 != shownPoolId }) {
        trailing = (reservedText, .muted)
      } else if let hidden = evaluation.reachedPools.first(where: { $0.id != shownPoolId }),
        let text = reachedWindowText(hidden)
      {
        trailing = (text, .danger)
      } else {
        trailing = nil
      }
      let row = HarnessModelPopoverRow(
        id: spec.id, kind: spec.kind, style: .model,
        label: HarnessModelPairParts.displayModelName(
          kind: spec.kind, model: spec.modelId, limit: 120)
          ?? HarnessTextSanitizer.sanitizeTitle(spec.modelId, limit: 120),
        trailing: trailing?.text, isCurrent: spec.isCurrent,
        action: spec.action, isEnabled: enabled, isAutoSelectable: true,
        isUnavailable: !evaluation.isLaunchable, trailingTone: trailing?.tone ?? .normal)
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
        return HarnessModelPopoverGroup(
          id: "\(kind.rawValue)/\(pool.id)", pool: pool,
          isPoolReserved: policy.reservedPools.contains(
            HarnessQuotaPoolKey(kind: kind, poolId: pool.id)),
          rows: rows)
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

    /// 回復を決める到達ウィンドウの要約（`7d 98%`）。
    private func reachedWindowText(_ pool: HarnessQuotaPool) -> String? {
      guard
        let recovery = HarnessQuotaThresholdRecovery(
          reachedIn: [pool], threshold: policy.threshold)
      else { return nil }
      let window = HarnessUsagePresentation.windowLabel(recovery.slot)
      return "\(window) \(HarnessUsagePresentation.usedPercent(recovery.window))%"
    }
  }
}
