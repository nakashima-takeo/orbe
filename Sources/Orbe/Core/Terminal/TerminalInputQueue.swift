import GhosttyKit
import OrbeTerminalCore

final class TerminalInputQueue {
  enum Handling {
    case hold
    case pass
    // シェルが終わった後も、画面で押したキーは surface へ渡す。surface は、キーを受けると閉じるよう求める。
    case passToEndedScreen
    case discard
  }

  enum ScreenInput {
    case text(String)
    case key(SurfaceKeyInput, ghostty_input_action_e, composing: Bool)
    case binding(String)
  }

  enum ControlInput {
    case text(String)
    case key(TerminalKeyPress)
  }

  private enum Input {
    case screen(ScreenInput)
    case control(ControlInput)
  }

  private struct HeldInput {
    let input: Input
    let clipboard: HeldClipboard?
  }

  weak var surface: GhosttySurface?
  private let connection: HostTerminalConnection
  private var held: [HeldInput] = []
  var handling: Handling {
    didSet { if handling != .hold { releaseHeld() } }
  }

  init(_ connection: HostTerminalConnection, handling: Handling = .pass) {
    self.connection = connection
    self.handling = handling
  }

  var passesScreenInput: Bool { handling == .pass || handling == .passToEndedScreen }

  func accept(screen input: ScreenInput) { accept(.screen(input)) }
  func accept(control input: ControlInput) { accept(.control(input)) }
  func discardHeld() { held = [] }

  // 打鍵と貼り付けの変換は端末の状態で変わるので、画面が戻るまでは変換する前の形で待たせる。
  private func accept(_ input: Input) {
    switch (handling, input) {
    case (.hold, _): held.append(HeldInput(input: input, clipboard: clipboardToHold(for: input)))
    case (.pass, _), (.passToEndedScreen, .screen): pass(input)
    case (.passToEndedScreen, .control), (.discard, _): break
    }
  }

  // どの操作になるかは、渡すまで分からない。クリップボードを読むことがあるのは、キー割り当てに当たるキーと、
  // その後のキー。キー割り当ては、後に続くキーの割り当ても変える。
  private func clipboardToHold(for input: Input) -> HeldClipboard? {
    let last = held.last?.clipboard
    guard case .screen(.key(let key, let action, let composing)) = input,
      action != GHOSTTY_ACTION_RELEASE,
      last != nil || surface?.isBinding(key, action: action, composing: composing) == true
    else { return last }
    if let last, last.isUpToDate { return last }
    return HeldClipboard()
  }

  // シェルが終わった surface は、キーを受けると閉じるよう求める。待たせている間に終わったら捨てる。
  private func releaseHeld() {
    let released = held
    held = []
    guard handling == .pass, !connection.hasShellEnded else { return }
    defer { HeldClipboard.current = nil }
    for held in released {
      HeldClipboard.current = held.clipboard
      pass(held.input)
    }
  }

  private func pass(_ input: Input) {
    switch input {
    case .screen(let input): surface?.pass(input)
    case .control(let input):
      if let surface { surface.sendAfterScreenInput(input) } else { connection.send(input) }
    }
  }
}
