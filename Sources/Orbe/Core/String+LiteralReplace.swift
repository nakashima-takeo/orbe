import Foundation

extension String {
  func replacingLiteral(_ target: String, with replacement: String) -> String {
    replacingOccurrences(of: target, with: replacement, options: .literal)
  }
}
