import Foundation
import OrbeJobCore

/// できごとで起動するきっかけ。
struct EventTrigger {
  let address: TriggerAddress
  let definition: JobDefinition
  let rules: EventRules
  var state: EventTriggerState
  /// 最後に知らせた理由。同じ理由が続く間は、もう一度知らせない。
  var reported: [TriggerProblem.Kind: String] = [:]
}

/// 利用者に知らせる、きっかけの問題。
struct TriggerProblem: Equatable {
  enum Kind: Hashable {
    /// 起動を繰り返しすぎたので止めた。利用者が再開するまで起動しない。
    case stopped
    /// `when` の誤り。
    case condition
  }

  let trigger: TriggerAddress
  let jobName: String
  let kind: Kind
  let reason: String
}

/// 知らせる問題。
extension JobRunner {
  /// 止めたことは、保存してから知らせる。
  func reportStop(of address: TriggerAddress) {
    if let stop = eventTriggers[address]?.state.stop {
      report(.stopped, stop.reason, of: address)
    } else {
      clearReport(.stopped, of: address)
    }
  }

  private func report(
    _ kind: TriggerProblem.Kind, _ reason: String, of address: TriggerAddress
  ) {
    guard let trigger = eventTriggers[address], trigger.reported[kind] != reason else { return }
    eventTriggers[address]?.reported[kind] = reason
    let problem = TriggerProblem(
      trigger: address, jobName: trigger.definition.name ?? address.job.id, kind: kind,
      reason: reason)
    NSLog("%@", "[jobs] trigger problem: \(problem)")
  }

  /// 問題が無くなった。次に起きたら、同じ理由でも知らせる。
  private func clearReport(_ kind: TriggerProblem.Kind, of address: TriggerAddress) {
    eventTriggers[address]?.reported[kind] = nil
  }
}
