import SwiftUI

extension MarkGlyphKind {
  static func addMac(to path: inout Path, scale k: CGFloat) {
    path.addRoundedRect(
      in: CGRect(x: 1.8 * k, y: 2.8 * k, width: 12.4 * k, height: 8.4 * k),
      cornerSize: CGSize(width: 1.3 * k, height: 1.3 * k))
    path.move(to: CGPoint(x: 8 * k, y: 11.4 * k))
    path.addLine(to: CGPoint(x: 8 * k, y: 13.6 * k))
    path.move(to: CGPoint(x: 5.2 * k, y: 13.6 * k))
    path.addLine(to: CGPoint(x: 10.8 * k, y: 13.6 * k))
  }
}
