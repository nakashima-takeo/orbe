import AppKit
import SwiftUI

/// 押すと OS のメニューを自分の下に出す透明な当たり（SwiftUI の Menu では狙った見た目に描けないため、見た目は SwiftUI、
/// 押下とメニューは AppKit）。押せない間はメニューを開かない。
struct ScmMenuAnchor: NSViewRepresentable {
  let help: String
  let isEnabled: Bool
  let menu: () -> NSMenu

  func makeNSView(context: Context) -> AnchorView { AnchorView() }

  func updateNSView(_ view: AnchorView, context: Context) {
    view.menuMaker = isEnabled ? menu : nil
    view.toolTip = help
  }

  final class AnchorView: NSView {
    var menuMaker: (() -> NSMenu)?

    override func mouseDown(with event: NSEvent) {
      guard let menu = menuMaker?() else { return }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: self)
    }
  }
}
