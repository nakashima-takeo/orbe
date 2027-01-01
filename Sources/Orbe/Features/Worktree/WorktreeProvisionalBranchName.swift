import Foundation

enum WorktreeProvisionalBranchName {
  static func make(
    at date: Date, rules: WorktreeNewBranchRules, calendar: Calendar = .current
  ) -> String? {
    let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
    let stamp = String(
      format: "%02d%02d-%02d%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
      parts.minute ?? 0)
    let base = (rules.takenNames.contains("work") ? "work-" : "work/") + stamp
    guard rules.destination(for: base) != rules.destination(for: "\(base)-2") else { return nil }
    let limit = rules.takenNames.count + rules.worktreesByPath.count + 1
    for suffix in 1...limit {
      let name = suffix == 1 ? base : "\(base)-\(suffix)"
      if rules.allows(name) { return name }
    }
    return nil
  }
}
