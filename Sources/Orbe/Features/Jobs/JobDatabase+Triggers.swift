import Foundation
import OrbeJobCore

extension JobDatabase {
  /// 無くなったか、種類の変わったきっかけの行は、予定への変更ごと消す。新しいきっかけと内容の変わったきっかけは、
  /// 今の時刻までを評価済みにし、始め直す。`previous` は、前の定義を読めなければ空。
  func replaceTriggers(
    of job: JobKey, _ previous: [JobTrigger], with triggers: [JobTrigger], now: Date
  ) throws {
    let kinds = Dictionary(uniqueKeysWithValues: triggers.map { ($0.id, $0.kind.rawValue) })
    for (id, kind) in try triggerKinds(of: job) where kinds[id] != kind {
      try db.run(
        "DELETE FROM triggers WHERE job_number = \(Self.jobNumber) AND id = ?3",
        Self.values(job) + [.text(id)])
    }
    for trigger in triggers where !previous.contains(trigger) {
      try db.run(
        """
        INSERT INTO triggers (job_number, id, kind, evaluated_at)
        VALUES (\(Self.jobNumber), ?3, ?4, ?5) ON CONFLICT (job_number, id) DO NOTHING
        """, Self.values(job) + [.text(trigger.id), .text(trigger.kind.rawValue), .date(now)])
      let address = TriggerAddress(job: job, trigger: trigger.id)
      try advance(address, to: now)
      let line = trigger.watchedCommandLine
      // 間隔や時間帯を直しただけで、その間の変化を見落とさないように、同じコマンドなら前回の結果と比べ続ける。
      try restart(
        address,
        keepsCheck: line != nil
          && line == previous.first { $0.id == trigger.id }?.watchedCommandLine)
    }
  }

  func triggerKinds(of job: JobKey) throws -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: try db.select(
        "SELECT id, kind FROM triggers WHERE job_number = \(Self.jobNumber)", Self.values(job)
      ) { (try $0.requiredText(at: 0), try $0.requiredText(at: 1)) })
  }

  /// できごとで起動するきっかけを始め直す。待っているできごと・停止・続いた回数を捨てる。`keepsCheck` でなければ、監視コマンドの
  /// 前回の結果も捨てる。
  func restart(_ trigger: TriggerAddress, keepsCheck: Bool) throws {
    try db.run(
      """
      UPDATE triggers SET
        stopped_at = NULL, stop_reason = NULL, pending_json = NULL,
        repeat_count = NULL, repeat_since = NULL
        \(keepsCheck ? "" : ", checked_at = NULL, check_json = NULL")
      WHERE job_number = \(Self.jobNumber) AND id = ?3
      """, Self.values(trigger.job) + [.text(trigger.trigger)])
  }

  /// きっかけの ID ごとの、できごとの状態。読めない待ちと結果は、無いものとして扱う。
  func eventStates(of job: JobKey) throws -> [String: EventTriggerState] {
    Dictionary(
      uniqueKeysWithValues: try db.select(
        """
        SELECT id, stopped_at, stop_reason, launched_at, pending_json, repeat_count, repeat_since,
          checked_at, check_json
        FROM triggers WHERE job_number = \(Self.jobNumber)
        """, Self.values(job)
      ) { row in
        let state = EventTriggerState(
          stop: row.optionalDate(at: 1).flatMap { at in
            row.text(at: 2).map { EventTriggerState.Stop(at: at, reason: $0) }
          },
          launchedAt: row.optionalDate(at: 3),
          pending: row.text(at: 4).flatMap(PendingEvent.init(json:)),
          repeats: row.optionalDate(at: 6).map {
            EventTriggerState.Repeats(count: row.int(at: 5), since: $0)
          },
          lastCheck: row.optionalDate(at: 7).flatMap { at in
            row.text(at: 8).flatMap { WatchCheck(at: at, json: $0) }
          })
        return (try row.requiredText(at: 0), state)
      })
  }

  /// きっかけが無くなっていれば、何も書かない。
  func setEventState(_ trigger: TriggerAddress, _ state: EventTriggerState) throws {
    try db.run(
      """
      UPDATE triggers SET
        stopped_at = ?4, stop_reason = ?5, launched_at = ?6, pending_json = ?7,
        repeat_count = ?8, repeat_since = ?9, checked_at = ?10, check_json = ?11
      WHERE job_number = \(Self.jobNumber) AND id = ?3
      """,
      Self.values(trigger.job) + [
        .text(trigger.trigger), .optional(state.stop?.at), .optional(state.stop?.reason),
        .optional(state.launchedAt), .optional(state.pending?.json),
        .optional(state.repeats?.count), .optional(state.repeats?.since),
        .optional(state.lastCheck?.at), .optional(state.lastCheck?.json),
      ])
  }
}

extension JobDatabase {
  func recordCheck(_ event: WatchCheckEvent) throws {
    switch event {
    case .launched(let trigger, let check, let group):
      try db.run(
        """
        UPDATE triggers SET check_id = ?4, check_group = ?5
        WHERE job_number = \(Self.jobNumber) AND id = ?3
        """,
        Self.values(trigger.job) + [
          .text(trigger.trigger), .uuid(check), .integer(Int64(group)),
        ])
    case .ended(let trigger, let check):
      try db.run(
        """
        UPDATE triggers SET check_id = NULL, check_group = NULL
        WHERE job_number = \(Self.jobNumber) AND id = ?3 AND check_id = ?4
        """, Self.values(trigger.job) + [.text(trigger.trigger), .uuid(check)])
    }
  }

  /// 終わりの記録が無い監視コマンドのプロセス。
  func openChecks() throws -> [OpenWatchCheck] {
    try db.select(
      """
      SELECT jobs.workspace_id, jobs.id, triggers.id, check_id, check_group
      FROM triggers JOIN jobs ON jobs.number = triggers.job_number
      WHERE check_id IS NOT NULL
      """, []
    ) { row in
      OpenWatchCheck(
        trigger: TriggerAddress(
          job: JobKey(workspace: try row.requiredUUID(at: 0), id: try row.requiredText(at: 1)),
          trigger: try row.requiredText(at: 2)),
        id: try row.requiredUUID(at: 3),
        processGroup: pid_t(row.int(at: 4)))
    }
  }
}

extension JobTrigger {
  fileprivate var watchedCommandLine: CommandLineSpec? {
    if case .event(.watchCommand(let line, _, _, _), _) = source { line } else { nil }
  }
}

extension JSONValue {
  fileprivate static func date(_ date: Date) -> JSONValue {
    .number(Decimal(date.millisSince1970))
  }

  fileprivate var date: Date? {
    integer.map { Date(millisSince1970: Int64($0)) }
  }

  fileprivate var integer: Int? {
    if case .number(let number) = self { Int(number.description) } else { nil }
  }

  fileprivate var text: String? {
    if case .string(let text) = self { text } else { nil }
  }

  /// 値を 1 つのオブジェクトに入れて保存した JSON の項目。
  fileprivate static func fields(json: String) -> [String: JSONValue]? {
    guard case .object(let fields)? = try? JSONValue(json: Data(json.utf8), outerNest: 1) else {
      return nil
    }
    return fields
  }
}

extension PendingEvent {
  fileprivate init?(json: String) {
    guard let fields = JSONValue.fields(json: json), let firstAt = fields["firstAt"]?.date,
      let lastAt = fields["lastAt"]?.date, let payload = fields["payload"],
      case .bool(let isDuringRun)? = fields["isDuringRun"]
    else { return nil }
    self.init(firstAt: firstAt, lastAt: lastAt, payload: payload, isDuringRun: isDuringRun)
  }

  fileprivate var json: String {
    JSONValue.object([
      "firstAt": .date(firstAt), "lastAt": .date(lastAt), "payload": payload,
      "isDuringRun": .bool(isDuringRun),
    ]).compactText
  }
}

extension WatchCheck {
  fileprivate init?(at: Date, json: String) {
    guard let fields = JSONValue.fields(json: json),
      case .bool(let succeeded)? = fields["succeeded"]
    else { return nil }
    self.init(
      at: at, succeeded: succeeded, exitCode: fields["exitCode"]?.integer,
      reason: fields["reason"]?.text, outputDigest: fields["outputDigest"]?.text,
      failures: fields["failures"]?.integer ?? 0)
  }

  fileprivate var json: String {
    var fields: [String: JSONValue] = [
      "succeeded": .bool(succeeded), "failures": .number(Decimal(failures)),
    ]
    fields["exitCode"] = exitCode.map { .number(Decimal($0)) }
    fields["reason"] = reason.map(JSONValue.string)
    fields["outputDigest"] = outputDigest.map(JSONValue.string)
    return JSONValue.object(fields).compactText
  }
}
