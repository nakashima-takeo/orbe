import AppKit
import SwiftUI

class SurfaceFrontView<Content: View>: NSView {
  private let host: SurfaceFrontHost<Content>

  init(rootView: Content) {
    host = SurfaceFrontHost(rootView: rootView)
    super.init(frame: .zero)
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

  var rootView: Content {
    get { host.rootView }
    set { host.rootView = newValue }
  }

  var preferredSize: NSSize {
    host.layoutSubtreeIfNeeded()
    return host.fittingSize
  }

  override func mouseDown(with event: NSEvent) {}
  override func mouseDragged(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func rightMouseUp(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
  override func otherMouseUp(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}
}

private final class SurfaceFrontHost<Content: View>: NSHostingView<Content> {
  override var acceptsFirstResponder: Bool { false }
}
