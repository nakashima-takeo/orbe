import AppKit

struct OptionHoldDetector {
  static let delay: TimeInterval = 0.2
  static let pointerTolerance: CGFloat = 4
  static let checkInterval: TimeInterval = 0.1

  enum Modifiers {
    case none
    case optionOnly
    case other
  }

  private enum Phase {
    case idle
    case waiting(since: TimeInterval, pointer: CGPoint)
    case holding
    case skipped
  }
  private var phase: Phase = .idle

  var isHolding: Bool {
    if case .holding = phase { true } else { false }
  }

  var waitingSince: TimeInterval? {
    if case .waiting(let since, _) = phase { since } else { nil }
  }

  mutating func modifiersChanged(
    _ modifiers: Modifiers, mouseButtonDown: Bool, pointer: CGPoint, at time: TimeInterval
  ) {
    switch (phase, modifiers) {
    case (.idle, .optionOnly):
      phase = mouseButtonDown ? .skipped : .waiting(since: time, pointer: pointer)
    case (_, .none):
      phase = .idle
    case (_, .other):
      phase = .skipped
    case (_, .optionOnly):
      break
    }
  }

  mutating func keyDown() {
    interrupt()
  }

  mutating func interrupt() {
    switch phase {
    case .waiting, .holding: phase = .skipped
    case .idle, .skipped: break
    }
  }

  mutating func mouseDown() {
    if case .waiting = phase { phase = .skipped }
  }

  mutating func expire(
    at time: TimeInterval, modifiers: Modifiers, mouseButtonDown: Bool, pointer: CGPoint,
    windowAllows: Bool
  ) {
    guard case .waiting(let since, let origin) = phase, time - since >= Self.delay else { return }
    let still = hypot(pointer.x - origin.x, pointer.y - origin.y) <= Self.pointerTolerance
    phase =
      modifiers == .optionOnly && !mouseButtonDown && still && windowAllows ? .holding : .skipped
  }

  mutating func check(_ modifiers: Modifiers) {
    guard case .holding = phase else { return }
    switch modifiers {
    case .none: phase = .idle
    case .other: phase = .skipped
    case .optionOnly: break
    }
  }

  mutating func cancel() {
    phase = .idle
  }

  static func classify(_ flags: NSEvent.ModifierFlags) -> Modifiers {
    let significant = flags.intersection([.command, .shift, .option, .control])
    if significant.isEmpty { return .none }
    return significant == .option ? .optionOnly : .other
  }
}

final class OptionHoldMonitor {
  struct Probe {
    var modifiers: () -> NSEvent.ModifierFlags
    var mouseButtonDown: () -> Bool
    var pointer: () -> CGPoint

    static let system = Probe(
      modifiers: { NSEvent.modifierFlags }, mouseButtonDown: { NSEvent.pressedMouseButtons != 0 },
      pointer: { NSEvent.mouseLocation })
  }

  var probe = Probe.system
  private var detector = OptionHoldDetector()
  var isHolding: Bool { detector.isHolding }

  var windowAllows: () -> Bool = { false }
  var onChange: () -> Void = {}

  private weak var window: NSWindow?
  private var monitors: [Any] = []
  private var deadline: Timer?
  private var deadlineFor: TimeInterval?
  private var checker: Timer?

  init(window: NSWindow) {
    self.window = window
    let mask: NSEvent.EventTypeMask = [
      .flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]
    if let monitor = NSEvent.addLocalMonitorForEvents(
      matching: mask,
      handler: { [weak self] event in
        self?.observe(event)
        return event
      })
    {
      monitors.append(monitor)
    }
  }

  deinit {
    for monitor in monitors { NSEvent.removeMonitor(monitor) }
    deadline?.invalidate()
    checker?.invalidate()
  }

  func cancel() {
    update { $0.cancel() }
  }

  func interrupt() {
    detector.interrupt()
    syncTimers()
  }

  private func observe(_ event: NSEvent) {
    guard let window, event.window === window else { return }
    switch event.type {
    case .flagsChanged:
      let modifiers = OptionHoldDetector.classify(event.modifierFlags)
      let (buttonDown, pointer) = (probe.mouseButtonDown(), probe.pointer())
      update {
        $0.modifiersChanged(
          modifiers, mouseButtonDown: buttonDown, pointer: pointer, at: event.timestamp)
      }
    case .keyDown:
      update { $0.keyDown() }
    default:
      update { $0.mouseDown() }
    }
  }

  private func update(_ change: (inout OptionHoldDetector) -> Void) {
    let wasHolding = detector.isHolding
    change(&detector)
    syncTimers()
    if detector.isHolding != wasHolding { onChange() }
  }

  private func syncTimers() {
    let since = detector.waitingSince
    if since != deadlineFor {
      deadline?.invalidate()
      deadline = nil
      deadlineFor = since
      if since != nil {
        deadline = schedule(after: OptionHoldDetector.delay, repeats: false) { [weak self] in
          self?.expire()
        }
      }
    }
    if detector.isHolding, checker == nil {
      checker = schedule(after: OptionHoldDetector.checkInterval, repeats: true) { [weak self] in
        self?.check()
      }
    } else if !detector.isHolding {
      checker?.invalidate()
      checker = nil
    }
  }

  private func schedule(after interval: TimeInterval, repeats: Bool, _ fire: @escaping () -> Void)
    -> Timer
  {
    let timer = Timer(timeInterval: interval, repeats: repeats) { _ in fire() }
    RunLoop.main.add(timer, forMode: .common)
    return timer
  }

  private func expire() {
    let modifiers = OptionHoldDetector.classify(probe.modifiers())
    let (buttonDown, pointer) = (probe.mouseButtonDown(), probe.pointer())
    let allows = windowAllows()
    let now = ProcessInfo.processInfo.systemUptime
    update {
      $0.expire(
        at: now, modifiers: modifiers, mouseButtonDown: buttonDown, pointer: pointer,
        windowAllows: allows)
    }
  }

  private func check() {
    let modifiers = OptionHoldDetector.classify(probe.modifiers())
    update { $0.check(modifiers) }
  }
}
