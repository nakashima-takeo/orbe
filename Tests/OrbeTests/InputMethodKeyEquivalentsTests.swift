import AppKit
import XCTest

@testable import Orbe

@MainActor
final class InputMethodKeyEquivalentsTests: OrbeTestCase {
  private final class Receiver: NSView, InputMethodKeyEquivalents {
    var imeUses = false
    private(set) var offered = 0
    override var acceptsFirstResponder: Bool { true }
    func offerKeyEquivalentToInputMethod(_ event: NSEvent) -> Bool {
      offered += 1
      return imeUses
    }
  }

  private final class FakeInputContext: NSTextInputContext {
    var onEvent: ((NSTextInputClient) -> Void)?
    private(set) var events = 0
    override func handleEvent(_ event: NSEvent) -> Bool {
      events += 1
      onEvent?(client)
      return true
    }
  }

  private struct Root {
    let view: ChromeHostingView
    let window: NSWindow
    let handled: () -> [WindowCommand]
  }

  private func root(firstResponder receiver: NSView) -> Root {
    let model = AppShellModel(statusModel: StatusRowModel(), content: receiver)
    let view = ChromeHostingView(
      rootView: AppShell(
        model: model, translucency: ChromeTranslucency(), agentIconResolver: AgentIconResolver(),
        fontResolver: ChromeFontResolver(), localization: LocalizationStore(language: .en)))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    holdUntilTestEnds(window)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    window.makeFirstResponder(receiver)
    var handled: [WindowCommand] = []
    view.onWindowCommand = {
      handled.append($0)
      return true
    }
    addTeardownBlock { @MainActor in window.contentView = nil }
    return Root(view: view, window: window, handled: { handled })
  }

  func testTheRootOffersCommandKeysToTheInputMethodFirst() {
    let receiver = Receiver()
    let root = root(firstResponder: receiver)
    let (view, handled) = (root.view, root.handled)
    XCTAssertTrue(root.window.firstResponder === receiver, "前提: 受け手が焦点")
    XCTAssertTrue(view.performKeyEquivalent(with: .key("t")))
    XCTAssertEqual(handled(), [.newTab], "IME が使わなければ今の順（⌘T は新しいタブ）")
    XCTAssertEqual(receiver.offered, 1)
    receiver.imeUses = true
    XCTAssertTrue(view.performKeyEquivalent(with: .key("t")), "IME が使ったキーは根で止まる")
    XCTAssertEqual(handled(), [.newTab], "アプリのコマンドは走らない")
    _ = view.performKeyEquivalent(with: .key("t", [.control]))
    XCTAssertEqual(receiver.offered, 2, "⌘ の付かないキーは渡さない")
  }

  func testTheRootOffersTheTerminalsCommandKeysToItsInputMethod() {
    let terminal = SurfaceView(
      frame: NSRect(x: 0, y: 0, width: 200, height: 100), terminal: SurfaceTerminal())
    let context = FakeInputContext(client: terminal)
    terminal.textInputContext = context
    let root = root(firstResponder: terminal)
    XCTAssertTrue(root.window.firstResponder === terminal, "前提: 端末が焦点")
    terminal.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    context.onEvent = {
      $0.setMarkedText(
        "かn", selectedRange: NSRange(location: 2, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    XCTAssertTrue(root.view.performKeyEquivalent(with: .key("t")))
    XCTAssertEqual(root.handled(), [], "IME が使った ⌘T では新しいタブを開かない")
    context.onEvent = { $0.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    XCTAssertTrue(root.view.performKeyEquivalent(with: .key("t")))
    XCTAssertEqual(root.handled(), [.newTab], "IME が使わなければ今の順")
    XCTAssertEqual(context.events, 2)
  }

  func testTheTerminalOffersOnlyWhileComposing() {
    let terminal = SurfaceView(
      frame: NSRect(x: 0, y: 0, width: 200, height: 100), terminal: SurfaceTerminal())
    let context = FakeInputContext(client: terminal)
    terminal.textInputContext = context
    XCTAssertFalse(terminal.offerKeyEquivalentToInputMethod(.key("v")))
    XCTAssertEqual(context.events, 0, "変換中でなければ渡さない")
    terminal.markedText = NSMutableAttributedString(string: "か")
    context.onEvent = { $0.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    XCTAssertFalse(terminal.offerKeyEquivalentToInputMethod(.key("v")), "コマンドが届いた＝使わなかった")
    context.onEvent = {
      $0.setMarkedText(
        "かn", selectedRange: NSRange(location: 2, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    XCTAssertTrue(terminal.offerKeyEquivalentToInputMethod(.key("v")), "IME が使った")
    XCTAssertEqual(terminal.markedText.string, "かn")
  }
}
