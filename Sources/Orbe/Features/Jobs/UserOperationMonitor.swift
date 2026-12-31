import AppKit

final class UserOperationMonitor {
  static let eventTypes: [NSEvent.EventType] = [
    .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
  ]

  var isActive = false {
    didSet { if isActive != oldValue { updateMonitor() } }
  }
  var onOperation: () -> Void = {}
  private weak var window: NSWindow?
  private var monitor: Any?

  init(window: NSWindow) { self.window = window }

  deinit { monitor.map(NSEvent.removeMonitor) }

  private func updateMonitor() {
    monitor.map(NSEvent.removeMonitor)
    monitor = nil
    guard isActive else { return }
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: Self.eventTypes.reduce(into: []) { $0.insert(NSEvent.EventTypeMask(type: $1)) }
    ) { [weak self] event in
      if let self, let window, event.window === window { onOperation() }
      return event
    }
  }
}
