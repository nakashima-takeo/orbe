import Foundation

struct SidebarRows {
  let rowHeight: CGFloat
  var viewport = CGRect.zero
  var contentTop: CGFloat = 0

  func index(at point: CGPoint) -> Int? {
    guard viewport.contains(point) else { return nil }
    return Int(((point.y - contentTop) / rowHeight).rounded(.down))
  }
}
