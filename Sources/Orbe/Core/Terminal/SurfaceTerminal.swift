final class SurfaceTerminal: TabTerminal {
  private enum State {
    case idle
    case awaitingView(TerminalLaunch)
    case running(GhosttySurface)
    case closed
  }

  private var state = State.idle
  var onEvent: ((TerminalEvent) -> Void)?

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

  func close() { state = .closed }
}
