import AppKit
import SwiftUI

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
