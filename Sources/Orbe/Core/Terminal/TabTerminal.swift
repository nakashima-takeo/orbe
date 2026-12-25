struct TerminalLaunch {
  let cwd: String
  var command: String?
  var env: [String: String] = [:]
}

enum TerminalEvent {
  case title(String)
  case pwd(String)
  case closeRequested
}

protocol TabTerminal: AnyObject {
  var onEvent: ((TerminalEvent) -> Void)? { get set }
  var acceptsInput: Bool { get }

  func start(_ launch: TerminalLaunch)
  func paste(_ text: String)
  func press(_ key: SurfaceKeyInput)
  func readText(scrollback: Bool, completion: @escaping (String) -> Void)
  func makeSurface(in view: SurfaceView) -> GhosttySurface?
  func close()
}
