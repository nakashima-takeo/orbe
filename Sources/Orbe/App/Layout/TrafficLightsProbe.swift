import AppKit
import SwiftUI

struct TrafficLightsProbe: NSViewRepresentable {
  let model: StatusRowModel
  func makeNSView(context: Context) -> NSView { ProbeView(model: model) }
  func updateNSView(_ nsView: NSView, context: Context) { (nsView as? ProbeView)?.sync() }
}

private final class ProbeView: NSView {
  let model: StatusRowModel

  init(model: StatusRowModel) {
    self.model = model
    super.init(frame: .zero)
    for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(fullScreenDidChange(_:)), name: name, object: nil)
    }
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    sync()
  }
  override func layout() {
    super.layout()
    sync()
  }

  @objc private func fullScreenDidChange(_ notification: Notification) {
    guard let transitioned = notification.object as? NSWindow, transitioned === window else {
      return
    }
    sync()
  }

  func sync() {
    let placement = Self.placement(in: window)
    DispatchQueue.main.async { [model] in
      if model.trafficLights != placement { model.trafficLights = placement }
    }
  }

  private static func placement(in window: NSWindow?) -> TrafficLights {
    guard let window, let content = window.contentView,
      let close = window.standardWindowButton(.closeButton), close.window === window
    else { return .absent }
    let r = close.convert(close.bounds, to: content)
    return .over(centerY: content.isFlipped ? r.midY : content.bounds.height - r.midY)
  }
}
