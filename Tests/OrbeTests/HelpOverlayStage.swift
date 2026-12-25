import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ヘルプを 1 枚の窓に載せ、検索欄に焦点を入れて、本物と同じ並びの打鍵で試し押しする土台。
@MainActor
final class HelpOverlayStage {
  /// 試し押しする組み合わせ。文字・修飾フラグ・キーコードは、実際の打鍵の値と揃える。
  struct Stroke {
    let characters: String
    let charactersIgnoringModifiers: String
    /// 修飾キーを押したときのフラグ（左右の別を表すビットつき）。
    let held: NSEvent.ModifierFlags
    /// キー自体が打鍵に付けるフラグ。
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

  /// 検索欄を編集中の NSTextView。
  func field() throws -> NSTextView {
    try XCTUnwrap(window.firstResponder as? NSTextView, "検索欄に焦点がある")
  }

  /// 修飾キー → キーの順に押し、押したままにする。
  func press(_ stroke: Stroke) {
    send(.flagsChanged, stroke)
    send(.keyDown, stroke)
  }

  /// キー → 修飾キーの順に離す。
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

  /// main のキューに積まれた処理と、それに続く画面の更新を済ませる。
  func settle() {
    for _ in 0..<3 {
      nextTurn()
      window.contentView?.layoutSubtreeIfNeeded()
    }
  }

  private func send(_ type: NSEvent.EventType, _ stroke: Stroke) {
    deliver(event(type, stroke))
  }

  /// ヘルプが既定の経路へ渡すと判定したイベントだけを、窓へ届ける。`NSApp.sendEvent` は、key になれない窓へ打鍵を
  /// 届けないので、それで送ると、消費しなくても検索欄が変わらない。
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
