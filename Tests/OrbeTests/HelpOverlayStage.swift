import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class HelpOverlayStage {
  struct Stroke {
    let characters: String
    let charactersIgnoringModifiers: String
    let held: NSEvent.ModifierFlags
    var ownFlags: NSEvent.ModifierFlags = []
    let keyCode: UInt16

    private static let leftOption = NSEvent.ModifierFlags(rawValue: 0x0020).union(.option)
    private static let leftCommand = NSEvent.ModifierFlags(rawValue: 0x0008).union(.command)
    private static let leftControl = NSEvent.ModifierFlags(rawValue: 0x0001).union(.control)

    static let optionUp = up(leftOption)
    static let commandOptionUp = up(leftCommand.union(leftOption))
    static let controlO = Stroke(
      characters: "\u{0F}", charactersIgnoringModifiers: "o", held: leftControl, keyCode: 31)
    static let controlA = Stroke(
      characters: "\u{01}", charactersIgnoringModifiers: "a", held: leftControl, keyCode: 0)

    private static func up(_ held: NSEvent.ModifierFlags) -> Stroke {
      let character = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
      return Stroke(
        characters: character, charactersIgnoringModifiers: character, held: held,
        ownFlags: [.function, .numericPad], keyCode: 126)
    }
  }

  let window: OffscreenOrbeWindowFake
  let model = HelpModel()

  init(language: Language = .ja, size: NSSize = NSSize(width: 920, height: 720)) {
    window = OffscreenOrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = NSHostingView(
      rootView: ZStack {
        BackgroundGlow()
        HelpOverlay(model: model)
      }
      .frame(width: size.width, height: size.height)
      .environment(\.localization, LocalizationStore(language: language)))
    window.isKey = true
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return window.firstResponder is NSTextView
      }, "検索欄に焦点が入る")
  }

  func tearDown() {
    window.contentView = nil
    nextTurn()
  }

  func field() throws -> NSTextView {
    try XCTUnwrap(window.firstResponder as? NSTextView, "検索欄に焦点がある")
  }

  func press(_ stroke: Stroke) {
    send(.flagsChanged, stroke)
    send(.keyDown, stroke)
  }

  func release(_ stroke: Stroke) {
    send(.keyUp, stroke)
    deliver(event(.flagsChanged, flags: [], characters: "", ignoring: "", keyCode: 0))
  }

  func event(_ type: NSEvent.EventType, _ stroke: Stroke) -> NSEvent {
    if type == .flagsChanged {
      return event(type, flags: stroke.held, characters: "", ignoring: "", keyCode: 0)
    }
    return event(
      type, flags: stroke.held.union(stroke.ownFlags), characters: stroke.characters,
      ignoring: stroke.charactersIgnoringModifiers, keyCode: stroke.keyCode)
  }

  func settle() {
    for _ in 0..<3 {
      nextTurn()
      window.contentView?.layoutSubtreeIfNeeded()
    }
  }

  private func send(_ type: NSEvent.EventType, _ stroke: Stroke) {
    deliver(event(type, stroke))
  }

  private func deliver(_ event: NSEvent) {
    if let passed = HelpKeyMonitor.handle(event, model: model) { window.sendEvent(passed) }
    settle()
  }

  private func event(
    _ type: NSEvent.EventType, flags: NSEvent.ModifierFlags, characters: String, ignoring: String,
    keyCode: UInt16
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: characters, charactersIgnoringModifiers: ignoring,
      isARepeat: false, keyCode: keyCode)!
  }
}
