import SwiftUI

/// 右クリックで出すメニューを、押した点を渡して持ち主に問う SwiftUI の host。行の列（`RowListView`）のような中の view が
/// メニューを出さなかった右クリックも、ここまで上がってくる。
class EditorMenuHost<Content: View>: NSHostingView<Content> {
  /// 点（この view の座標）に出すメニュー（nil なら出さない）。
  var menuAt: (NSPoint) -> NSMenu? = { _ in nil }

  override func menu(for event: NSEvent) -> NSMenu? {
    menuAt(convert(event.locationInWindow, from: nil))
  }
}
