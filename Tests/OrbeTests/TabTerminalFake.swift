import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

@testable import Orbe

final class TabTerminalsFake: TabTerminals {
  var isListing = false
  var isUnavailable = false
  var canStartTerminals: Bool { !isListing && !isUnavailable }
  let sizeInWindow: TerminalSize? = HostedShell.size
  var onListed: ((_ running: [RunningTerminal], _ isRemainingHost: Bool) -> Void)?
  var onUnavailable: (() -> Void)?
  var onLost: ((_ showsNotice: Bool) -> Void)?
  var needsConfirmQuit = false
  var stopping: @MainActor () async -> Void = {}
  var leaving: @MainActor () async -> Void = {}
  var statusOnEnteringWindow: TerminalStatus?
  var statusOnStart: TerminalStatus?
  var showsScreen = false
  private(set) var made: [TabTerminalFake] = []
  private var onCaughtUp: (() -> Void)?

  func makeTerminal(for tabId: Int) -> any TabTerminal {
    let terminal = TabTerminalFake(tabId: tabId)
    terminal.statusOnEnteringWindow = statusOnEnteringWindow
    terminal.statusOnStart = statusOnStart
    terminal.showsScreen = showsScreen
    made.append(terminal)
    return terminal
  }

  func whenCaughtUp(_ body: @escaping () -> Void) { onCaughtUp = body }

  func finishCatchingUp() {
    let body = onCaughtUp
    onCaughtUp = nil
    body?()
  }

  func finishListing(_ running: [RunningTerminal] = [], isRemainingHost: Bool = false) {
    isListing = false
    isUnavailable = false
    onListed?(running, isRemainingHost)
  }

  func failConnecting() {
    isListing = false
    isUnavailable = true
    onUnavailable?()
  }

  func stopAll() async { await stopping() }
  func leaveAll() async { await leaving() }
}

final class TabTerminalFake: TabTerminal {
  enum Input: Equatable {
    case text(String)
    case key(TerminalKeyPress)
  }

  enum Ending {
    case inWindow
    case outOfWindow
  }

  static let visibleText = "visible"
  static let wholeText = "history and visible"

  let tabId: Int
  var onEvent: ((TerminalEvent) -> Void)?
  var onStatusChange: (() -> Void)?
  var status = TerminalStatus.available { didSet { onStatusChange?() } }
  var isAwaitingStart = false
  let acceptsInput = true
  var hasRunningShell: Bool { !launches.isEmpty || !reconnections.isEmpty }
  var isCatchingUp = false
  var isAtPrompt = false
  var passesInput = true
  var isReadable = true
  private(set) var inputs: [Input] = []
  private(set) var launches: [TerminalLaunch] = []
  private(set) var reconnections: [RunningTerminal] = []
  private(set) var kept: Data?
  var onKeep: ((Data) -> Void)?
  private(set) var recoveries = 0
  var statusAfterRecovery: TerminalStatus?
  var statusOnEnteringWindow: TerminalStatus?
  var statusOnStart: TerminalStatus?
  var showsScreen = false
  private(set) var ending: Ending?
  private(set) weak var view: SurfaceView?
  private var surface: GhosttySurface?

  var isInWindow: Bool { view?.window != nil }

  init(tabId: Int = TestTabIds.next()) { self.tabId = tabId }

  func start(_ launch: TerminalLaunch) {
    isAwaitingStart = false
    launches.append(launch)
    if let statusOnStart { status = statusOnStart }
  }

  func reconnect(to terminal: RunningTerminal) {
    isAwaitingStart = false
    reconnections.append(terminal)
  }

  func keep(_ value: Data) {
    kept = value
    onKeep?(value)
  }

  func paste(_ text: String) { inputs.append(.text(text)) }

  func press(_ key: TerminalKeyPress) { inputs.append(.key(key)) }

  func discardHeldInputs() { inputs = [] }

  func readText(scrollback: Bool, completion: @escaping (String?) -> Void) {
    let text = isReadable ? (scrollback ? Self.wholeText : Self.visibleText) : nil
    DispatchQueue.main.async { completion(text) }
  }

  func makeSurface(in view: SurfaceView) -> GhosttySurface? {
    self.view = view
    if let statusOnEnteringWindow { status = statusOnEnteringWindow }
    if showsScreen {
      let connection = HostTerminalConnection()
      surface = GhosttySurface(
        HostScreen(connection, staysOpenAfterExit: false),
        inputs: TerminalInputQueue(connection), in: view)
    }
    return surface
  }

  func recover() {
    recoveries += 1
    if let statusAfterRecovery { status = statusAfterRecovery }
  }

  func close() {
    ending = isInWindow ? .inWindow : .outOfWindow
    surface = nil
  }
}
