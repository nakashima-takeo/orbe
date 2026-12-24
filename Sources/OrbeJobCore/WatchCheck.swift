import Foundation

/// 監視コマンドの、1 回の確認の結果。
public struct WatchCheck: Equatable, Sendable {
  /// 終わった時刻。
  public internal(set) var at: Date
  public let succeeded: Bool
  public let exitCode: Int?
  /// 失敗した理由。
  public let reason: String?
  /// 最後に成功したときの標準出力のハッシュ値。成功したことが無ければ nil。
  public internal(set) var outputDigest: String?
  /// 起動の条件に合うかを確かめられない失敗が、続いた回数。
  public internal(set) var failures: Int
  /// 次の確認で比べる元になる結果より後に、ジョブの実行があった。
  public internal(set) var isFollowedByRun: Bool

  public init(
    at: Date, succeeded: Bool, exitCode: Int? = nil, reason: String? = nil,
    outputDigest: String? = nil, failures: Int = 0, isFollowedByRun: Bool = false
  ) {
    self.at = at
    self.succeeded = succeeded
    self.exitCode = exitCode
    self.reason = reason
    self.outputDigest = outputDigest
    self.failures = failures
    self.isFollowedByRun = isFollowedByRun
  }

  /// 起動する実行へ渡す付帯情報。`json` の入れ子が深く、履歴から読み戻せなくなるときは nil。
  public static func payload(output: String, json: JSONValue?, exitCode: Int) -> JSONValue? {
    var fields: [String: JSONValue] = [
      "output": .string(output), "exitCode": .number(Decimal(exitCode)),
    ]
    fields["json"] = json
    let payload = JSONValue.object(fields)
    return payload.fits() ? payload : nil
  }
}

extension EventSource.WatchCondition {
  /// `check` で、起動の条件に合うかを確かめられたか。
  fileprivate func isKnown(from check: WatchCheck) -> Bool {
    switch self {
    case .outputChanged: check.succeeded
    // 0 以外の終了コードは、条件に合わないという結果。
    case .succeeded: check.succeeded || check.exitCode.map { $0 != 0 } == true
    }
  }

  /// `check` が、次の確認と比べる元になるか。
  public func isBasis(_ check: WatchCheck) -> Bool {
    switch self {
    case .outputChanged: check.succeeded
    // 失敗から成功に変わったことを見るので、失敗した回とも比べる。
    case .succeeded: true
    }
  }
}

extension EventTriggerState {
  /// 実行が終わった後の確認を、前の確認からあける時間。
  private static let gapAfterRun: TimeInterval = 10

  /// 監視コマンドを次に動かす時刻。`isAfterRun` なら、実行の間の変化を見分けるための、終わった直後の確認。
  /// 監視コマンドのきっかけでないか、止まっているか、開く時刻が無ければ nil。
  public func nextCheck(by rules: EventRules, now: Date, isAfterRun: Bool) -> Date? {
    guard stop == nil, case .watchCommand(_, let interval, _, _) = rules.source else { return nil }
    let gap = isAfterRun ? Self.gapAfterRun : TimeInterval(interval)
    let ready = max(lastCheck.map { $0.at + gap } ?? now, now)
    // `skip` のジョブは、実行の間の変化では起動しないので、比べる元を取り直すだけになる。開くまで待つと、その間のほかの変化も、
    // 実行によるものと見分けられない。前回の結果が無ければ、取り直すものが無いので、開くまで待つ。
    // ほかのジョブは、実行の間の変化でも起動する。閉じている間に動かすと、その変化を捨てるので、開くまで待つ。
    if isAfterRun, rules.skipsDuringRun, lastCheck != nil { return ready }
    return rules.hours.nextOpening(from: ready)
  }

  /// ジョブの実行があることを覚える。
  public mutating func noteRun() { lastCheck?.isFollowedByRun = true }

  /// 確認の結果を覚える。戻り値は、起動の条件に合うか。
  public mutating func record(_ check: WatchCheck, on condition: EventSource.WatchCondition) -> Bool
  {
    let previous = lastCheck
    var check = check
    if !check.succeeded { check.outputDigest = previous?.outputDigest }
    if !condition.isKnown(from: check) { check.failures = (previous?.failures ?? 0) + 1 }
    if !condition.isBasis(check) { check.isFollowedByRun = previous?.isFollowedByRun ?? false }
    lastCheck = check
    guard check.succeeded else { return false }
    return switch condition {
    case .outputChanged: previous?.outputDigest.map { $0 != check.outputDigest } ?? false
    case .succeeded: previous?.succeeded != true
    }
  }
}
