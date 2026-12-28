import Foundation

@testable import Orbe

final class TabTerminalsFake: TabTerminals {
  var onLost: ((_ showsNotice: Bool) -> Void)?
  let needsConfirmQuit = false
  private(set) var made: [TabTerminalFake] = []

  func makeTerminal(for tabId: Int) -> any TabTerminal {
    let terminal = TabTerminalFake(tabId: tabId)
    made.append(terminal)
    return terminal
  }

  func stopAll() async {}
}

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

  let tabId: Int
  var onEvent: ((TerminalEvent) -> Void)?
  var onStatusChange: (() -> Void)?
  let status = TerminalStatus.available
  let acceptsInput = true
  private(set) var inputs: [Input] = []
  private(set) var ending: Ending?
  private weak var view: SurfaceView?

  var isInWindow: Bool { view?.window != nil }

  init(tabId: Int) { self.tabId = tabId }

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

  func recover() {}

  func close() { ending = isInWindow ? .inWindow : .outOfWindow }
}
