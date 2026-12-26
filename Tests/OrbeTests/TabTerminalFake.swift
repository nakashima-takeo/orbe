import Foundation

@testable import Orbe

final class TabTerminalFake: TabTerminal {
  enum Input: Equatable {
    case text(String)
    case key(SurfaceKeyInput)
  }

  enum Ending {
    case inWindow
    case outOfWindow
  }

  static let visibleText = "visible"
  static let wholeText = "history and visible"

  var onEvent: ((TerminalEvent) -> Void)?
  let acceptsInput = true
  private(set) var inputs: [Input] = []
  private(set) var ending: Ending?
  private weak var view: SurfaceView?

  var isInWindow: Bool { view?.window != nil }

  func start(_ launch: TerminalLaunch) {}

  func paste(_ text: String) { inputs.append(.text(text)) }

  func press(_ key: SurfaceKeyInput) { inputs.append(.key(key)) }

  func readText(scrollback: Bool, completion: @escaping (String) -> Void) {
    DispatchQueue.main.async { completion(scrollback ? Self.wholeText : Self.visibleText) }
  }

  func makeSurface(in view: SurfaceView) -> GhosttySurface? {
    self.view = view
    return nil
  }

  func close() { ending = isInWindow ? .inWindow : .outOfWindow }
}
