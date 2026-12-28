import GhosttyKit

final class SurfaceTerminals: TabTerminals {
  var onLost: ((_ showsNotice: Bool) -> Void)?
  var needsConfirmQuit: Bool { ghostty_app_needs_confirm_quit(Ghostty.shared.app) }

  func makeTerminal(for tabId: Int) -> any TabTerminal { SurfaceTerminal() }

  // シェルは Orbe が持つ PTY の上で動くので、Orbe の終了とともに終わる。
  func stopAll() async {}
}

final class SurfaceTerminal: TabTerminal {
  private enum State {
    case idle
    case awaitingView(TerminalLaunch)
    case running(GhosttySurface)
    case closed
  }

  private var state = State.idle
  var onEvent: ((TerminalEvent) -> Void)?
  var onStatusChange: (() -> Void)?
  let status = TerminalStatus.available

  private var surface: GhosttySurface? {
    if case .running(let surface) = state { return surface }
    return nil
  }

  var acceptsInput: Bool { surface != nil }

  func start(_ launch: TerminalLaunch) {
    guard case .idle = state else { return }
    state = .awaitingView(launch)
  }

  func paste(_ text: String) { surface?.paste(text) }

  func press(_ key: SurfaceKeyInput) { surface?.press(key) }

  func readText(scrollback: Bool, completion: @escaping (String) -> Void) {
    completion(surface?.readText(scrollback: scrollback) ?? "")
  }

  func makeSurface(in view: SurfaceView) -> GhosttySurface? {
    guard case .awaitingView(let launch) = state,
      let surface = GhosttySurface(launch, in: view)
    else { return nil }
    surface.onEvent = { [weak self] event in self?.onEvent?(event) }
    state = .running(surface)
    return surface
  }

  func recover() {}

  func close() { state = .closed }
}
