import AppKit
import SwiftUI

enum InputModality { case keyboard, pointer }

struct ModalSelection<Value> {
  private var storage: Value

  init(_ initial: Value) { storage = initial }

  var value: Value {
    get { storage }
    set {
      storage = newValue
      modality = .keyboard
    }
  }

  var modality: InputModality = .keyboard

  mutating func hoverSelect(_ v: Value) {
    guard modality == .pointer else { return }
    storage = v
  }

  mutating func restore(_ v: Value) { storage = v }

  mutating func follow(from previous: Value, to next: Value) where Value: Equatable {
    if storage == previous { storage = next }
  }
}

struct MouseMovedDetector: NSViewRepresentable {
  let onMove: () -> Void

  func makeNSView(context: Context) -> TrackingView {
    let view = TrackingView()
    view.onMove = onMove
    return view
  }

  func updateNSView(_ nsView: TrackingView, context: Context) {
    nsView.onMove = onMove
  }

  final class TrackingView: NSView {
    var onMove: () -> Void = {}

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      trackingAreas.forEach(removeTrackingArea)
      addTrackingArea(
        NSTrackingArea(
          rect: bounds,
          options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
          owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onMove() }
  }
}
