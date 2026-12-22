import AppKit
import SwiftUI

/// 端末の面（`SurfaceView`）に重ねる、操作を受ける部品の器。中の SwiftUI が使わなかったマウスの入力は、親の `SurfaceView` へ
/// 渡さずここで終える。押してもフォーカスを取らない。
class SurfaceFrontView<Content: View>: NSView {
  private let host: SurfaceFrontHost<Content>

  init(rootView: Content) {
    host = SurfaceFrontHost(rootView: rootView)
    super.init(frame: .zero)
    // SwiftUI 背景の alpha を端末面まで通す（透過時に素通し半透明が端末へ抜けるよう不透明ラスタを止める）。
    host.wantsLayer = true
    host.layer?.isOpaque = false
    host.translatesAutoresizingMaskIntoConstraints = false
    addSubview(host)
    NSLayoutConstraint.activate([
      host.leadingAnchor.constraint(equalTo: leadingAnchor),
      host.trailingAnchor.constraint(equalTo: trailingAnchor),
      host.topAnchor.constraint(equalTo: topAnchor),
      host.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  /// 中身の root を差し替える。
  var rootView: Content {
    get { host.rootView }
    set { host.rootView = newValue }
  }

  /// 中身に合わせた大きさ。
  var preferredSize: NSSize {
    host.layoutSubtreeIfNeeded()
    return host.fittingSize
  }

  // ボタンを離すイベントも受ける——libghostty は左ボタンを離した時点でリンクを開くので、離すイベントだけが届いても裏の
  // リンクが起動する。
  override func mouseDown(with event: NSEvent) {}
  override func mouseDragged(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func rightMouseUp(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
  override func otherMouseUp(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}
}

/// 器の中身の host。押してもフォーカスを取らない——端末か検索欄が持ち続ける。
private final class SurfaceFrontHost<Content: View>: NSHostingView<Content> {
  override var acceptsFirstResponder: Bool { false }
}
