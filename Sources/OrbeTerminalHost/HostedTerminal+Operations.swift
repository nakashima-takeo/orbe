import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

extension HostedTerminal {
  private static let formFeed: UInt8 = 0x0C

  func write(_ input: [UInt8], from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] viewer in
      guard let viewer, !acceptsAnyInput(from: viewer) else {
        return process.write(input, from: viewer?.input)
      }
      guard let input = passiveInputFilter(for: viewer).passing(input) else { return }
      process.write(input, from: viewer.input)
    }
  }

  func press(_ key: TerminalKeyPress, from sender: (any TerminalReceiver)? = nil) {
    performForMain(sender) { [self] in process.write(screen.encoded(key)) }
  }

  func paste(_ text: [UInt8], from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] viewer in
      if let viewer, viewer.role != .main, !acceptsAnyInput(from: viewer) { return }
      process.write(screen.encoded(pasting: text), from: viewer?.input)
    }
  }

  func resize(_ size: TerminalSize, from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] in
      if exit == nil { accept(size, from: $0) }
    }
  }

  func apply(_ settings: TerminalSettings, from sender: (any TerminalReceiver)? = nil) {
    performForMain(sender) { [self] in
      // 同じ設定でも、付け直すと、プログラムが変えたカーソルの点滅が既定に戻る。
      if exit == nil, settings != screen.settings { screen.apply(settings) }
    }
  }

  func setVisible(_ isVisible: Bool, from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] viewer in
      viewer?.setVisible(isVisible)
      changeVisibility(viewer == nil ? isVisible : viewers.isAnyVisible)
    }
  }

  func clear(from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] viewer in
      let wasAtPrompt = screen.isAtPrompt
      screen.clear()
      checkPrompt()
      resendScreens(except: viewer)
      // 操作中の側の分は、その画面の描画の部品が送る。
      if wasAtPrompt, let viewer, !viewers.isInControl(viewer) {
        process.write([Self.formFeed], from: viewer.input)
      }
    }
  }

  func reset(from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] in
      screen.reset()
      checkPrompt()
      resendScreens(except: $0)
    }
  }

  func readText(
    scrollback: Bool, from sender: (any TerminalReceiver)? = nil,
    completion: @escaping @Sendable (String) -> Void
  ) {
    performForMain(sender) { [self] in completion(screen.text(scrollback: scrollback)) }
  }

  func stop(from sender: (any TerminalReceiver)? = nil) {
    performForMain(sender) { [self] in process.stop() }
  }

  func keep(_ value: Data, from sender: any TerminalReceiver) {
    performForMain(sender) { [self] in kept = value }
  }

  private func acceptsAnyInput(from viewer: TerminalViewer) -> Bool {
    let isTyped = viewer.takeTypedInput()
    return isTyped || viewers.isInControl(viewer)
  }

  private func passiveInputFilter(for viewer: TerminalViewer) -> PassiveInputFilter {
    PassiveInputFilter(
      cell: viewer.cell, terminalCell: CellSize(screen.size),
      usesUTF8Mouse: screen.isReportingMouseInUTF8,
      usesPixelMouse: screen.isReportingMouseInPixels,
      scrollsWithArrows: screen.scrollsWithArrows)
  }
}
