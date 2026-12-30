import AppKit
import Carbon.HIToolbox
import GhosttyKit

extension SurfaceView {
  override func keyDown(with event: NSEvent) {
    if completionHandleKey(event) { return }
    if let action = Keybindings.chromeAction(for: event) {
      switch action.owner {
      case .window, .eachFace:
        perform(action)
        return
      case .editor:
        break
      }
    }
    keyAction(event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS, event: event)
  }

  override func keyUp(with event: NSEvent) {
    sendKeyEvent(GHOSTTY_ACTION_RELEASE, event: event, text: "", composing: false)
  }

  override func flagsChanged(with event: NSEvent) {
    if !event.modifierFlags.contains(.command) { clearHoveredLink() }
    guard !hasMarkedText(), window?.isKeyWindow == true, window?.firstResponder === self else {
      super.flagsChanged(with: event)
      return
    }
    guard let action = Self.modifierAction(keyCode: event.keyCode, flags: event.modifierFlags)
    else {
      super.flagsChanged(with: event)
      return
    }
    let input = SurfaceKeyInput(
      keycode: UInt32(event.keyCode),
      text: "",
      unshiftedCodepoint: 0,
      mods: ghosttyMods(event.modifierFlags),
      consumedMods: GHOSTTY_MODS_NONE)
    if NSEvent.pressedMouseButtons == 0, let surface = surfacePtr, let window,
      !ownsPointer(at: window.mouseLocationOutsideOfEventStream)
    {
      clearHoveredLink()
      ghostty_surface_mouse_pos(surface, -1, -1, GHOSTTY_MODS_NONE)
    }
    surface?.send(input, action: action, composing: false)
  }

  static func modifierAction(
    keyCode: UInt16, flags: NSEvent.ModifierFlags
  ) -> ghostty_input_action_e? {
    let flag: NSEvent.ModifierFlags
    var rightMask: UInt = 0
    switch Int(keyCode) {
    case kVK_CapsLock: flag = .capsLock
    case kVK_Shift: flag = .shift
    case kVK_RightShift: (flag, rightMask) = (.shift, UInt(NX_DEVICERSHIFTKEYMASK))
    case kVK_Control: flag = .control
    case kVK_RightControl: (flag, rightMask) = (.control, UInt(NX_DEVICERCTLKEYMASK))
    case kVK_Option: flag = .option
    case kVK_RightOption: (flag, rightMask) = (.option, UInt(NX_DEVICERALTKEYMASK))
    case kVK_Command: flag = .command
    case kVK_RightCommand: (flag, rightMask) = (.command, UInt(NX_DEVICERCMDKEYMASK))
    default: return nil
    }
    guard flags.contains(flag) else { return GHOSTTY_ACTION_RELEASE }
    let pressed = rightMask == 0 || flags.rawValue & rightMask != 0
    return pressed ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE
  }

  static func eventModifierFlags(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []
    if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
    if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
    if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
    if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }
    return flags
  }

  private func translationEvent(for event: NSEvent, surface: ghostty_surface_t) -> NSEvent {
    let translated = ghostty_surface_key_translation_mods(surface, ghosttyMods(event.modifierFlags))
    let translationModsGhostty = Self.eventModifierFlags(translated)
    var translationMods = event.modifierFlags
    for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
      if translationModsGhostty.contains(flag) {
        translationMods.insert(flag)
      } else {
        translationMods.remove(flag)
      }
    }
    if translationMods == event.modifierFlags { return event }
    return NSEvent.keyEvent(
      with: event.type, location: event.locationInWindow,
      modifierFlags: translationMods, timestamp: event.timestamp,
      windowNumber: event.windowNumber, context: nil,
      characters: event.characters(byApplyingModifiers: translationMods) ?? "",
      charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
      isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
  }

  private func keyAction(_ action: ghostty_input_action_e, event: NSEvent) {
    guard let surface = surfacePtr else { return }
    let tEvent = translationEvent(for: event, surface: surface)
    keyTextAccumulator = []
    defer { keyTextAccumulator = nil }

    let composingBefore = markedText.length > 0
    interpretKeyEvents([tEvent])

    if let texts = keyTextAccumulator, !texts.isEmpty {
      for text in texts {
        sendKeyEvent(
          action, event: event, translationMods: tEvent.modifierFlags, text: text, composing: false)
      }
    } else {
      sendKeyEvent(
        action, event: event, translationMods: tEvent.modifierFlags, text: ghosttyText(tEvent),
        composing: markedText.length > 0 || composingBefore)
    }
  }

  private func ghosttyText(_ event: NSEvent) -> String {
    guard let chars = event.characters else { return "" }
    if chars.count == 1, let scalar = chars.unicodeScalars.first {
      if scalar.value < 0x20 {
        return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
          ?? ""
      }
      if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return "" }
    }
    return chars
  }

  private func sendKeyEvent(
    _ action: ghostty_input_action_e, event: NSEvent,
    translationMods: NSEvent.ModifierFlags? = nil, text: String, composing: Bool
  ) {
    let input = SurfaceKeyInput(
      keycode: UInt32(event.keyCode),
      text: text,
      unshiftedCodepoint: event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value
        ?? 0,
      mods: ghosttyMods(event.modifierFlags),
      consumedMods: ghosttyMods(
        (translationMods ?? event.modifierFlags).subtracting([.control, .command])))
    surface?.send(input, action: action, composing: composing)
  }
}
