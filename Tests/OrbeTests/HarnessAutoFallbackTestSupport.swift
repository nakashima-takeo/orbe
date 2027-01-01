import Foundation
import XCTest

@testable import Orbe

@MainActor
final class HarnessFallbackWorld {
  typealias Fixture = HarnessFallbackFixtures

  struct ScheduledTimer {
    let fireAt: Date
    let onFire: @MainActor () -> Void
    var isCancelled = false
  }

  var chain: [HarnessFallbackCandidate]
  var quotas: [HarnessAgentKind: HarnessCLIQuota] = [:]
  var overagePolicy: HarnessOveragePolicy = .never
  var reserved: Set<HarnessQuotaPoolKey> = []
  var availableAdapters: Set<HarnessAgentKind>?
  var modelHints: HarnessQuotaModelHints = .empty
  var now = Fixture.now
  private(set) var timers: [ScheduledTimer] = []
  private(set) var refreshRequests: [[HarnessAgentKind]] = []
  var refreshedQuotas: [[HarnessAgentKind: HarnessCLIQuota]] = []
  var holdsRefresh = false
  private var heldRefresh: CheckedContinuation<Void, Never>?

  init(chain: [HarnessFallbackCandidate]) {
    self.chain = chain
  }

  var context: HarnessFallbackLaunchContext {
    var state = HarnessFallbackConfigState()
    state.globalChain = chain
    return HarnessFallbackLaunchContext(
      config: HarnessConfigSnapshot(
        isAvailable: true, unavailableReason: nil, fallback: state),
      policy: HarnessFallbackPolicyContext(
        threshold: .limitOnly, overagePolicy: overagePolicy, reservedPools: reserved,
        quotasByKind: quotas,
        adapterStatuses: availableAdapters.map { Fixture.statuses(available: $0) },
        modelHints: modelHints, now: now))
  }

  var pendingTimers: [ScheduledTimer] { timers.filter { !$0.isCancelled } }

  func install(on hub: HarnessHub) {
    hub.fallbackLaunchContextProvider = { self.context }
    installTimer(on: hub)
    hub.recoveryServices.agyAdapterCommand = nil
    hub.recoveryServices.connectedAgyQuota = { _, verified, _ in
      verified?.quota ?? self.quotas[.agy]
    }
    hub.recoveryServices.agyQueryProgress = { _, _ in
      let count = UInt64(self.refreshRequests.count)
      return (count, count)
    }
    hub.recoveryServices.refreshUsage = { kinds in
      self.refreshRequests.append(kinds)
      if self.holdsRefresh {
        await withCheckedContinuation { self.heldRefresh = $0 }
      }
      if !self.refreshedQuotas.isEmpty {
        self.quotas.merge(self.refreshedQuotas.removeFirst()) { _, new in new }
      }
    }
  }

  func installTimer(on hub: HarnessHub) {
    hub.now = { self.now }
    hub.recoveryServices.scheduleTimer = { fireAt, onFire in
      let index = self.timers.count
      self.timers.append(ScheduledTimer(fireAt: fireAt, onFire: onFire))
      return { self.timers[index].isCancelled = true }
    }
  }

  var isRefreshHeld: Bool { heldRefresh != nil }

  func releaseRefresh() {
    heldRefresh?.resume()
    heldRefresh = nil
  }

  func fireLatestTimer(file: StaticString = #filePath, line: UInt = #line) {
    guard let index = timers.lastIndex(where: { !$0.isCancelled }) else {
      return XCTFail("発火できる再確認の予約がない", file: file, line: line)
    }
    timers[index].isCancelled = true
    timers[index].onFire()
  }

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

@MainActor
final class HarnessAgyConnectionWorld {
  let connected: HarnessAdapterCommand
  private let world: HarnessFallbackWorld
  private var effective: HarnessAdapterCommand

  init(connected: HarnessAdapterCommand, world: HarnessFallbackWorld) {
    self.connected = connected
    self.world = world
    effective = connected
  }

  func install(on hub: HarnessHub) {
    hub.recoveryServices.agyAdapterCommand = { self.effective }
  }

  func load(_ percent: Int) {
    let pool = HarnessFallbackFixtures.pool("gemini", fiveHour: percent, resetsIn: nil)
    world.quotas[.agy] = HarnessFallbackFixtures.quota(.agy, pools: [pool])
  }

  func changeCommand() {
    effective = HarnessAdapterCommand(executable: "/opt/other/agy", arguments: ["acp"])
    world.quotas[.agy] = nil
  }

  func changePATH() {
    let path = "/opt/other/bin:\(connected.environment?["PATH"] ?? "")"
    effective = HarnessAdapterCommand(
      executable: connected.executable, arguments: connected.arguments,
      environment: connected.environment?.merging(["PATH": path]) { $1 },
      resolvesExecutableByPATH: connected.resolvesExecutableByPATH, agyLaunch: connected.agyLaunch)
  }
}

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
