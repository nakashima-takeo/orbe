import Foundation
import XCTest

@testable import Orbe

/// 自動引き継ぎ・回復待ちのテストが動かす判定材料（優先順・利用枠・温存・アダプタの可否）と、手動で発火する
/// 再確認タイマー。ハブへ結線すると、評価器はこの材料を最新の判定文脈として読む（ハブが材料を保持する）。
@MainActor
final class HarnessFallbackWorld {
  typealias Fixture = HarnessFallbackFixtures

  struct ScheduledTimer {
    let fireAt: Date
    let onFire: @MainActor () -> Void
    var isCancelled = false
  }

  var chain: [HarnessFallbackCandidate]
  var roleChains: [String: [HarnessFallbackCandidate]] = [:]
  var quotas: [HarnessAgentKind: HarnessCLIQuota] = [:]
  var reserved: Set<HarnessQuotaPoolKey> = []
  /// `nil` ならアダプタの可否を判定に含めない。
  var availableAdapters: Set<HarnessAgentKind>?
  var now = Fixture.now
  private(set) var timers: [ScheduledTimer] = []
  private(set) var refreshRequests: [[HarnessAgentKind]] = []
  /// 再確認の取り直しで稼働中の接続から取得できた CLI。
  var liveVerifiedKinds: Set<HarnessAgentKind> = []
  /// 再確認の取り直しで反映する利用枠（取り直しのたびに 1 件ずつ取り出す）。
  var refreshedQuotas: [[HarnessAgentKind: HarnessCLIQuota]] = []
  /// `true` の間、再確認の取り直しを `releaseRefresh()` まで完了させない。
  var holdsRefresh = false
  private var heldRefresh: CheckedContinuation<Void, Never>?

  init(chain: [HarnessFallbackCandidate]) {
    self.chain = chain
  }

  var context: HarnessFallbackLaunchContext {
    var state = HarnessFallbackConfigState()
    state.globalChain = chain
    state.globalRoleChains = roleChains
    return HarnessFallbackLaunchContext(
      config: HarnessConfigSnapshot(
        isAvailable: true, unavailableReason: nil, trustRecords: [:], fallback: state),
      workspaceId: HarnessEngineTestSupport.defaultWorkspaceId,
      policy: HarnessFallbackPolicyContext(
        threshold: .limitOnly, overagePolicy: .never, reservedPools: reserved,
        quotasByKind: quotas,
        adapterStatuses: availableAdapters.map { Fixture.statuses(available: $0) }, now: now))
  }

  var pendingTimers: [ScheduledTimer] { timers.filter { !$0.isCancelled } }

  func install(on hub: HarnessHub) {
    hub.fallbackLaunchContextProvider = { self.context }
    hub.now = { self.now }
    var services = HarnessRecoveryServices.standalone
    services.scheduleTimer = { fireAt, onFire in
      let index = self.timers.count
      self.timers.append(ScheduledTimer(fireAt: fireAt, onFire: onFire))
      return { self.timers[index].isCancelled = true }
    }
    services.refreshUsage = { kinds in
      self.refreshRequests.append(kinds)
      if self.holdsRefresh {
        await withCheckedContinuation { self.heldRefresh = $0 }
      }
      if !self.refreshedQuotas.isEmpty {
        self.quotas.merge(self.refreshedQuotas.removeFirst()) { _, new in new }
      }
      return self.liveVerifiedKinds.intersection(kinds)
    }
    services.hasLiveQuotaConnection = { kind in
      self.liveVerifiedKinds.contains(kind)
    }
    hub.recoveryServices = services
  }

  /// 保留中の取り直しがあるか。
  var isRefreshHeld: Bool { heldRefresh != nil }

  /// 保留した取り直しを完了させる。
  func releaseRefresh() {
    heldRefresh?.resume()
    heldRefresh = nil
  }

  /// 最後に予約された有効なタイマーを発火する。
  func fireLatestTimer(file: StaticString = #filePath, line: UInt = #line) {
    guard let index = timers.lastIndex(where: { !$0.isCancelled }) else {
      return XCTFail("発火できる再確認の予約がない", file: file, line: line)
    }
    timers[index].isCancelled = true
    timers[index].onFire()
  }

  /// 5h 枠が上限に達した利用枠（`resetsIn` が `nil` なら解除時刻不明）。
  func exhaust(_ kind: HarnessAgentKind, resetsIn: TimeInterval? = 3_600) {
    quotas[kind] = Self.quota(kind, percent: 100, resetsIn: resetsIn)
  }

  func recover(_ kind: HarnessAgentKind) {
    quotas[kind] = Self.quota(kind, percent: 10, resetsIn: 3_600)
  }

  static func quota(
    _ kind: HarnessAgentKind, percent: Int, resetsIn: TimeInterval?
  ) -> HarnessCLIQuota {
    let poolId = kind == .codex ? HarnessQuotaPool.codexBasePoolId : "plan"
    return Fixture.quota(
      kind, pools: [Fixture.pool(poolId, fiveHour: percent, resetsIn: resetsIn)])
  }
}

/// 自動引き継ぎのテストが読む履歴の要約。
@MainActor
enum HarnessAutoFallbackProbe {
  static func entries(_ hub: HarnessHub, _ sessionId: String = "s1") -> [HarnessEntry] {
    hub.entries(forSession: sessionId)
  }

  static func deliveredCount(_ hub: HarnessHub, _ sessionId: String = "s1") -> Int {
    entries(hub, sessionId).filter {
      if case .delivered = $0 { return true }
      return false
    }.count
  }

  static func handoffs(_ hub: HarnessHub, _ sessionId: String = "s1") -> [HarnessParentHandoffEntry]
  {
    entries(hub, sessionId).compactMap {
      if case .parentHandoff(let entry) = $0 { return entry }
      return nil
    }
  }

  static func modelSwitches(_ hub: HarnessHub, _ sessionId: String = "s1") -> [HarnessModelEntry] {
    entries(hub, sessionId).compactMap {
      if case .model(let entry) = $0, entry.result == .switched { return entry }
      return nil
    }
  }

  static func exhaustedLogs(
    _ hub: HarnessHub, _ sessionId: String = "s1"
  ) -> [HarnessFallbackExhaustedEntry] {
    entries(hub, sessionId).compactMap {
      if case .fallbackExhausted(let entry) = $0 { return entry }
      return nil
    }
  }

  static func outcomes(_ hub: HarnessHub, _ sessionId: String = "s1") -> [HarnessTurnOutcome] {
    entries(hub, sessionId).compactMap {
      if case .outcome(let outcome) = $0 { return outcome }
      return nil
    }
  }

  static func isWaitingRecovery(_ hub: HarnessHub, _ sessionId: String = "s1") -> Bool {
    hub.sessionSnapshot(id: sessionId)?.recoveryWait != nil
  }
}
