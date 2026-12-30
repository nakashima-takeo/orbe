import Foundation

enum HarnessPluginNaming {
  static func available(
    _ base: String, maxLength: Int, isTaken: (String) -> Bool
  ) -> String {
    let head = String(base.prefix(maxLength))
    guard isTaken(head) else { return head }
    var number = 2
    while true {
      let suffix = "-\(number)"
      let candidate = "\(base.prefix(maxLength - suffix.count))\(suffix)"
      guard isTaken(candidate) else { return candidate }
      number += 1
    }
  }
}
