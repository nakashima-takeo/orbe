import Foundation

/// 名前を考えずに始めるための、時刻から作る仮のブランチ名（`work/MMDD-HHMM`）。一覧の「新しいブランチで始める」
/// 行は常に出るので、名前を返せない場合を作らない。
enum WorktreeProvisionalBranchName {
  /// 新しいブランチを作れるかの規則（`WorktreeNewBranchRules.allows`）が通る最初の名前を返す。衝突すれば `-2`、`-3`… を足す。
  /// `work` という名前が既にあると `work/…` は作れない（git は親子になる名前を同時に持てない）ので、
  /// `work-MMDD-HHMM` を使う。この形の名前は常にブランチ名として有効なので、git には問い合わせない。
  static func make(
    at date: Date, rules: WorktreeNewBranchRules, calendar: Calendar = .current
  ) -> String {
    let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
    let stamp = String(
      format: "%02d%02d-%02d%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
      parts.minute ?? 0)
    let base = (rules.takenNames.contains("work") ? "work-" : "work/") + stamp
    var suffix = 1
    while true {
      let name = suffix == 1 ? base : "\(base)-\(suffix)"
      if rules.allows(name) { return name }
      suffix += 1
    }
  }
}
