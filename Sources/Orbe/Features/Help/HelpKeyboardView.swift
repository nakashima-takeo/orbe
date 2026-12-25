import AppKit
import Combine
import SwiftUI

struct HelpKeyboardView: View {
  @Bindable var model: HelpModel
  let ink: HelpInk
  @Environment(\.localization) private var l10n
  @State private var keyHover: String?
  @State private var monitor: Any?

  private let unit: CGFloat = 34
  private let gap: CGFloat = 4

  var body: some View {
    VStack(spacing: gap) {
      VStack(alignment: .leading, spacing: gap) {
        ForEach(Array(HelpCatalog.keyboard.enumerated()), id: \.offset) { rowIndex, row in
          HStack(spacing: gap) {
            ForEach(row, id: \.id) { key in
              keyCap(key, fnRow: rowIndex == 0)
            }
          }
        }
      }
      Text(l10n.string(.helpKeyboardCaption))
        .font(Font.theme.helpCaption)
        .foregroundStyle(Color.theme.textMuted)
        .opacity(0.8)
        .multilineTextAlignment(.center)
        .padding(.top, Theme.Space.hair)
    }
    .padding(.vertical, 10)
    .padding(.horizontal, Theme.Space.bar)
    .frame(maxWidth: .infinity)
    .onAppear(perform: installMonitor)
    .onDisappear(perform: removeMonitor)
    .onReceive(
      NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)
    ) { _ in
      model.pressed = []
    }
  }

  private func keyCap(_ key: HelpCatalog.Key, fnRow: Bool) -> some View {
    let isSel = key.id == model.fkey
    let isLit = litKeys.contains(key.id)
    let usable = HelpCatalog.usedKeys.contains(key.id)
    let bottomAligned = !fnRow && HelpCatalog.bottomLabelKeys.contains(key.id)
    let shape = RoundedRectangle(cornerRadius: 5)
    return Text(key.label)
      .font(font(for: key, fnRow: fnRow))
      .lineSpacing(1)
      .multilineTextAlignment(.center)
      .foregroundStyle(textColor(isActive: isSel || isLit, usable: usable))
      .padding(.bottom, bottomAligned ? Theme.Space.tick : 0)
      .frame(
        width: (unit * key.width + gap * (key.width - 1)).rounded(),
        height: fnRow ? 18 : 30,
        alignment: bottomAligned ? .bottom : .center
      )
      .background(
        shape.fill(
          isSel || isLit
            ? Color.theme.accentPrimary.opacity(0.3)
            : usable ? ink.surface(0.06) : ink.surface(0.03))
      )
      .overlay(alignment: .bottom) {
        if !(isSel || isLit) {
          keycapShadow.frame(height: 1).clipShape(shape)
        }
      }
      .overlay(shape.strokeBorder(borderColor(isSel: isSel, isLit: isLit, id: key.id)))
      .shadow(
        color: isSel || isLit ? Color.theme.accentPrimary.opacity(0.4) : .clear, radius: 7
      )
      .contentShape(shape)
      .onTapGesture {
        guard usable else { return }
        model.fkey = model.fkey == key.id ? nil : key.id
      }
      .onHover { entered in
        if entered {
          keyHover = key.id
        } else if keyHover == key.id {
          keyHover = nil
        }
      }
      .animation(
        .linear(duration: Theme.Motion.quick),
        value: [isSel, isLit, keyHover == key.id])
  }

  private var litKeys: Set<String> {
    Set(model.hoverRow?.combo ?? []).union(model.pressed)
  }

  private func font(for key: HelpCatalog.Key, fnRow: Bool) -> Font {
    if fnRow { return Font.theme.helpKeyFn }
    if key.id == "ud" { return Font.theme.helpKeyArrow }
    return Font.theme.meta
  }

  private func textColor(isActive: Bool, usable: Bool) -> Color {
    if isActive { return Color.theme.textPrimary }
    return usable ? Color.theme.kbKeyText : Color.theme.kbKeyMutedText
  }

  private func borderColor(isSel: Bool, isLit: Bool, id: String) -> Color {
    if isSel { return Color.theme.accentPrimary.opacity(0.85) }
    if isLit { return Color.theme.accentPrimary.opacity(0.6) }
    if keyHover == id { return Color.theme.accentPrimary.opacity(0.5) }
    return ink.border(0.1)
  }

  private var keycapShadow: Color {
    ink.dark
      ? Color.black.opacity(0.25)
      : Color(red: 90 / 255, green: 70 / 255, blue: 150 / 255).opacity(0.12)
  }

  private func installMonitor() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.keyDown, .keyUp, .flagsChanged]
    ) { event in
      HelpKeyMonitor.handle(event, model: model)
    }
  }

  private func removeMonitor() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    model.pressed = []
  }
}

enum HelpKeyMonitor {
  static func handle(_ event: NSEvent, model: HelpModel) -> NSEvent? {
    switch event.type {
    case .keyDown:
      let composing = IMEComposition.composingTextView(in: event.window) != nil
      let consumes = consumesKeyDown(event, composing: composing)
      if event.isARepeat { return consumes || model.pressConsumed ? nil : event }
      model.pressConsumed = consumes
      if !(composing && isTrialPress(event)), let id = keyID(for: event) {
        model.pressed.insert(id)
      }
      if consumes { return nil }
    case .keyUp:
      if let id = keyID(for: event) { model.pressed.remove(id) }
    case .flagsChanged:
      model.pressed = syncingModifiers(model.pressed, with: event)
    default:
      break
    }
    return event
  }

  static func consumesKeyDown(_ event: NSEvent, composing: Bool) -> Bool {
    guard event.modifierFlags.contains(.command) else {
      return !composing && isTrialPress(event)
    }
    return Keybindings.chromeAction(for: event) != .toggleHelp
  }

  private static func isTrialPress(_ event: NSEvent) -> Bool {
    guard let key = keyID(for: event) else { return false }
    let modifiers: [(flag: NSEvent.ModifierFlags, id: String)] = [
      (.command, "cmd"), (.shift, "shift"), (.option, "opt"), (.control, "ctrl"),
    ]
    let held = modifiers.filter { event.modifierFlags.contains($0.flag) }.map(\.id)
    return HelpCatalog.isTrialCombo(Set(held + [key]))
  }

  static func keyID(for event: NSEvent) -> String? {
    if let special = event.specialKey {
      switch special {
      case .tab, .backTab: return "tab"
      case .carriageReturn, .enter, .newline: return "return"
      case .delete, .backspace, .deleteForward: return "delete"
      case .leftArrow: return "left"
      case .rightArrow: return "right"
      case .upArrow, .downArrow: return "ud"
      default: return nil
      }
    }
    guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else {
      return nil
    }
    if scalar.value == 0x1b { return "esc" }
    if scalar.value == 0x20 { return "space" }
    var s = String(Character(scalar)).lowercased()
    if let base = shiftedSymbols[s] { s = base }
    guard "abcdefghijklmnopqrstuvwxyz0123456789`-=[];',./\\".contains(s) else { return nil }
    return s
  }

  private static let shiftedSymbols: [String: String] = [
    "~": "`", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7",
    "*": "8", "(": "9", ")": "0", "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\",
    ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/",
  ]

  static func syncingModifiers(_ pressed: Set<String>, with event: NSEvent) -> Set<String> {
    var next = pressed
    let raw = event.modifierFlags.rawValue
    let device: [(id: String, mask: UInt)] = [
      ("cmd", 0x0008), ("rcmd", 0x0010),
      ("shift", 0x0002), ("rshift", 0x0004),
      ("opt", 0x0020), ("ropt", 0x0040),
      ("ctrl", 0x0001 | 0x2000),
    ]
    for entry in device {
      if raw & entry.mask != 0 { next.insert(entry.id) } else { next.remove(entry.id) }
    }
    if event.modifierFlags.contains(.function) { next.insert("fn") } else { next.remove("fn") }
    return next.filter { HelpCatalog.modifierKeys.contains($0) }
  }
}
