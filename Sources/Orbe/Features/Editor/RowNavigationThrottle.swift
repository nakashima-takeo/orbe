import Foundation

@MainActor
final class RowNavigationThrottle {
  static let window: TimeInterval = 0.075

  let delay = EditorDelay()
  var open: () -> Void = {}
  private var isWindowOpen = false
  private var isKeyHeld = false
  private var hasPending = false

  func didNavigate(isRepeat: Bool) {
    if !isRepeat { isKeyHeld = false }
    if isRepeat || isKeyHeld || isWindowOpen {
      hasPending = true
    } else {
      fire()
    }
    isKeyHeld = true
    if !isRepeat { startWindow() }
  }

  func keyDidRelease() {
    guard isKeyHeld else { return }
    isKeyHeld = false
    if hasPending { startWindow() }
  }

  func drop() {
    hasPending = false
    isKeyHeld = false
  }

  private func startWindow() {
    isWindowOpen = true
    delay.run(after: Self.window) { [weak self] in
      guard let self else { return }
      isWindowOpen = false
      if hasPending, !isKeyHeld { fire() }
    }
  }

  private func fire() {
    hasPending = false
    open()
  }
}
