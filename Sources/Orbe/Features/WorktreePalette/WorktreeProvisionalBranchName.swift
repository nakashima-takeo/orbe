import Foundation

enum WorktreeProvisionalBranchName {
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
