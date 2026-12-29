import Foundation

public enum FileNameOrder {
  public static func compare(_ a: String, _ b: String) -> ComparisonResult {
    compare(a as NSString, b as NSString)
  }

  public static func precedes(_ a: String, _ b: String) -> Bool {
    compare(a, b) == .orderedAscending
  }

  private static func compare(_ a: NSString, _ b: NSString) -> ComparisonResult {
    let result = a.localizedStandardCompare(b as String)
    guard result == .orderedSame else { return result }
    return a.compare(b as String, options: .literal)
  }

  public struct PathKey: Equatable, @unchecked Sendable {
    fileprivate let components: [NSString]

    public init(_ path: String) {
      components = path.split(separator: "/", omittingEmptySubsequences: false).map {
        NSString(string: String($0))
      }
    }
  }

  public static func comparePaths(_ a: PathKey, _ b: PathKey) -> ComparisonResult {
    let one = a.components
    let other = b.components
    var index = 0
    while true {
      let endOne = index == one.count - 1
      let endOther = index == other.count - 1
      if endOne && endOther { return compare(one[index], other[index]) }
      if endOne { return .orderedAscending }
      if endOther { return .orderedDescending }
      let result = compare(one[index], other[index])
      if result != .orderedSame { return result }
      index += 1
    }
  }
}
