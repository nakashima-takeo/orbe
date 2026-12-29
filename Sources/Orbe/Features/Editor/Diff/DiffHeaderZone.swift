import AppKit
import OrbeEditorCore

enum DiffHeaderStyle: Equatable {
  case changes
  case review
}

struct DiffHeaderValue: Equatable {
  let header: DiffFileHeader
  let lineCounts: GitLineCounts?
  let navigation: DiffHeaderNavigation?
  let unresolvedCount: Int
  var stageState: DiffHeaderStageState?
  let style: DiffHeaderStyle
  let collapsed: Bool?
  let rulesTop: Bool
  let language: Language
}

struct DiffHeaderFacts: Equatable {
  let header: DiffFileHeader
  let lineCounts: GitLineCounts?
  let navigation: DiffHeaderNavigation?
  var unresolvedCount = 0
  var stageState: DiffHeaderStageState?
}

enum DiffHeaderNavigation: Equatable {
  enum Back: Equatable {
    case list
    case overview
    case commit(String)
  }

  case back(Back)
  case path
}

enum DiffHeaderControl: Hashable {
  case toggle
  case back
  case path
  case check
  case viewed
  case openFile
  case stageFile
  case unstageFile
  case discardFile
}

@MainActor
final class DiffHeaderZone: SurfaceZone {
  struct GuardHost {
    let window: NSWindow
    let view: NSView
    let viewFrame: CGRect
  }

  private enum DiscardGuard: Equatable {
    case armed(slot: Int)
    case awaitingSyncEnter(slot: Int)
    case blocking(slot: Int)
  }

  let key: EditorDiff.Key
  weak var owner: (any DiffHeaderZoneOwner)?
  private(set) var value: DiffHeaderValue?
  private(set) var hovered: DiffHeaderControl?
  private var pointerControl: DiffHeaderControl?
  private var discardGuard: DiscardGuard?
  private(set) var guardWatcher: DiscardGuardWatcher?
  private var asked = false

  init(key: EditorDiff.Key, owner: any DiffHeaderZoneOwner) {
    self.key = key
    self.owner = owner
  }

  func update(_ next: DiffHeaderValue?) {
    guard next != value else { return }
    let waitingSyncEnter = advanceDiscardGuard(for: next?.stageState)
    value = next
    if asked { redraw() }
    if waitingSyncEnter, case .awaitingSyncEnter = discardGuard {
      clearDiscardGuard()
      if asked { redraw() }
    }
  }

  func forget() {
    clearDiscardGuard()
    value = nil
    asked = false
    hovered = nil
    pointerControl = nil
  }

  func cancelDiscardGuard() {
    guard discardGuard != nil else { return }
    releaseDiscardGuard(restoreHover: false)
  }

  func picture(width: CGFloat) -> ZonePicture {
    asked = true
    if value == nil { value = owner?.deriveValue(of: self) }
    guard let value else { return ZonePicture(height: Theme.Layout.editorDiffHeader) }
    return DiffHeaderPicture.compose(
      value, hovered: hovered, width: width, discardBlocked: isDiscardBlocked)
  }

  func zone(_ event: ZoneEvent) {
    switch event {
    case .entered(let id):
      handleEntered(id.base as? DiffHeaderControl)
    case .exited(let id):
      handleExited(id.base as? DiffHeaderControl)
    case .pressed(let id):
      guard let control = id.base as? DiffHeaderControl else { return }
      if control == .discardFile, isDiscardBlocked { return }
      if control == .unstageFile, let slot = Self.unstageSlot(for: value?.stageState) {
        discardGuard = .armed(slot: slot)
        installGuardWatcher()
      }
      owner?.header(self, didPress: control)
    }
  }

  private var isDiscardBlocked: Bool {
    switch discardGuard {
    case .awaitingSyncEnter, .blocking: true
    case .armed, nil: false
    }
  }

  private var activeGuardControl: DiffHeaderControl? {
    switch discardGuard {
    case .armed: .unstageFile
    case .awaitingSyncEnter, .blocking: .discardFile
    case nil: nil
    }
  }

  private func handleEntered(_ control: DiffHeaderControl?) {
    pointerControl = control
    switch discardGuard {
    case .awaitingSyncEnter(let slot):
      if control == .discardFile {
        discardGuard = .blocking(slot: slot)
        installGuardWatcher()
        hover(nil)
        return
      }
      clearDiscardGuard()
    case .blocking:
      if control == .discardFile {
        hover(nil)
        return
      }
      releaseDiscardGuard(restoreHover: false)
    case .armed:
      if control != .unstageFile { clearDiscardGuard() }
    case nil:
      break
    }
    hover(control)
  }

  private func handleExited(_ control: DiffHeaderControl?) {
    if pointerControl == control { pointerControl = nil }
    switch discardGuard {
    case .awaitingSyncEnter:
      if control != .unstageFile { clearDiscardGuard() }
    case .blocking:
      releaseDiscardGuard(restoreHover: false)
    case .armed:
      if control == .unstageFile { clearDiscardGuard() }
    case nil:
      break
    }
    if hovered == control { hover(nil) }
  }

  private func advanceDiscardGuard(for nextState: DiffHeaderStageState?) -> Bool {
    switch discardGuard {
    case .armed(let slot):
      if Self.discardSlot(for: nextState) == slot {
        discardGuard = .awaitingSyncEnter(slot: slot)
        hovered = nil
        return true
      }
      if Self.unstageSlot(for: nextState) != slot { clearDiscardGuard() }
      return false
    case .awaitingSyncEnter:
      clearDiscardGuard()
      return false
    case .blocking(let slot):
      if Self.discardSlot(for: nextState) != slot { clearDiscardGuard() }
      return false
    case nil:
      return false
    }
  }

  private func installGuardWatcher() {
    guard let control = activeGuardControl, let host = guardHost(for: control) else { return }
    if guardWatcher?.window === host.window { return }
    guardWatcher?.end()
    guardWatcher = DiscardGuardWatcher(
      window: host.window,
      isInside: { [weak self] event in self?.isInsideGuardedButton(event) ?? false },
      swallowsInsideDown: { [weak self] in self?.isDiscardBlocked ?? false },
      onEnd: { [weak self] restoreHover in self?.releaseDiscardGuard(restoreHover: restoreHover) })
  }

  private func isInsideGuardedButton(_ event: NSEvent) -> Bool {
    guard let control = activeGuardControl, let host = guardHost(for: control),
      host.window === event.window, host.view.window === host.window
    else { return false }
    guard
      host.window.contentView?.hitTest(event.locationInWindow)?.isDescendant(of: host.view) == true
    else { return false }
    let viewPoint = host.view.convert(event.locationInWindow, from: nil)
    return host.viewFrame.contains(viewPoint)
  }

  private func clearDiscardGuard() {
    guardWatcher?.end()
    guardWatcher = nil
    discardGuard = nil
  }

  private func releaseDiscardGuard(restoreHover: Bool) {
    let wasBlocked = isDiscardBlocked
    clearDiscardGuard()
    var needsRedraw = wasBlocked
    if restoreHover, wasBlocked, pointerControl == .discardFile, hovered != .discardFile {
      hovered = .discardFile
      needsRedraw = true
    }
    if needsRedraw, asked { redraw() }
  }

  private static func unstageSlot(for state: DiffHeaderStageState?) -> Int? {
    switch state {
    case .staged: 0
    case .partial(_, let canStage): canStage ? 1 : 0
    case .unstaged, nil: nil
    }
  }

  private static func discardSlot(for state: DiffHeaderStageState?) -> Int? {
    if case .unstaged(let canStage, canDiscard: true) = state {
      return canStage ? 1 : 0
    }
    return nil
  }

  private func hover(_ control: DiffHeaderControl?) {
    guard hovered != control else { return }
    hovered = control
    redraw()
  }

  private func redraw() {
    owner?.redraw(self)
  }

  private func guardHost(for control: DiffHeaderControl) -> GuardHost? {
    owner?.guardHost(of: self, for: control)
  }
}

@MainActor
final class DiscardGuardWatcher {
  static let monitoredEvents: NSEvent.EventTypeMask = [
    .leftMouseDown, .mouseMoved, .leftMouseDragged, .mouseEntered, .mouseExited, .keyDown,
    .scrollWheel,
  ]

  private(set) weak var window: NSWindow?
  private let isInside: (NSEvent) -> Bool
  private let swallowsInsideDown: () -> Bool
  private let onEnd: (_ restoreHover: Bool) -> Void
  private var monitor: Any?
  private var resignObserver: NSObjectProtocol?

  init(
    window: NSWindow,
    isInside: @escaping (NSEvent) -> Bool,
    swallowsInsideDown: @escaping () -> Bool,
    onEnd: @escaping (_ restoreHover: Bool) -> Void
  ) {
    self.window = window
    self.isInside = isInside
    self.swallowsInsideDown = swallowsInsideDown
    self.onEnd = onEnd
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: Self.monitoredEvents
    ) { [weak self] event in
      MainActor.assumeIsolated { self.map { $0.handle(event) } ?? event }
    }
    resignObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: window, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.finish(restoreHover: false) }
    }
  }

  deinit {
    MainActor.assumeIsolated { end() }
  }

  func end() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    resignObserver = nil
  }

  private func finish(restoreHover: Bool) {
    guard monitor != nil || resignObserver != nil else { return }
    end()
    onEnd(restoreHover)
  }

  @discardableResult
  func handle(_ event: NSEvent) -> NSEvent? {
    guard let window, event.window === window else { return event }
    return handleInWindow(event)
  }

  @discardableResult
  func handleInWindow(_ event: NSEvent) -> NSEvent? {
    switch event.type {
    case .keyDown, .scrollWheel:
      finish(restoreHover: true)
      return event
    case .leftMouseDown:
      guard isInside(event) else {
        finish(restoreHover: false)
        return event
      }
      return swallowsInsideDown() ? nil : event
    case .mouseMoved, .leftMouseDragged, .mouseEntered, .mouseExited:
      if !isInside(event) { finish(restoreHover: false) }
      return event
    default:
      return event
    }
  }
}
