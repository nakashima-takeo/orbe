import Foundation

extension HarnessModelPopoverRows {
  struct ModelRowSpec {
    let id: String
    let kind: HarnessAgentKind
    let modelId: String
    let isCurrent: Bool
    let action: HarnessModelPopoverRow.Action
    var isCandidate = false
    var displayName: String?
  }

  struct ModelLine {
    let modelId: String
    let row: HarnessModelPopoverRow
  }

  struct QuotaLayout {
    let kind: HarnessAgentKind
    let quota: HarnessCLIQuota
    let policy: HarnessFallbackPolicyContext
    let splitsPools: Bool
    let headerPool: HarnessQuotaPool?
    let reservedText: String

    private var now: Date { policy.now }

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
        label: spec.displayName ?? HarnessModelPairParts.displayModelName(
          kind: spec.kind, model: spec.modelId, limit: 120)
          ?? HarnessTextSanitizer.sanitizeTitle(spec.modelId, limit: 120),
        trailing: trailing?.text, isCurrent: spec.isCurrent,
        action: spec.action, isEnabled: enabled, isAutoSelectable: true,
        isUnavailable: !evaluation.isLaunchable, trailingTone: trailing?.tone ?? .normal,
        candidateModel: spec.isCandidate ? spec.modelId : nil)
      return ModelLine(modelId: spec.modelId, row: row)
    }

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
      quota.applicablePools(forModel: modelId, hints: policy.modelHints, at: now).first
    }

    private func shownPoolId(forModel modelId: String) -> String? {
      splitsPools ? groupPool(forModel: modelId)?.id : headerPool?.id
    }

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
