import SwiftUI

struct KeyInput {
  let key: KeyEquivalent
  let modifiers: EventModifiers
  let isRepeat: Bool

  init(_ key: KeyEquivalent, modifiers: EventModifiers = [], isRepeat: Bool = false) {
    self.key = key
    self.modifiers = modifiers.intersection([.command, .option, .control, .shift])
    self.isRepeat = isRepeat
  }
}

extension KeyInput {
  init(_ press: KeyPress) {
    self.init(press.key, modifiers: press.modifiers, isRepeat: press.phase != .down)
  }
}
