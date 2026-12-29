import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
extension EngineTestCase {
  func host(_ opened: Opened, size: CGSize = CGSize(width: 800, height: 600)) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = opened.surface.placed.view
    opened.surface.placed.reduceMotion = false
    window.makeFirstResponder(opened.surface.placed.view)
    opened.surface.placeStateDidChange(size: size, scale: 2, visible: false)
    addTeardownBlock { @MainActor in window.contentView = nil }
    return window
  }

  func hosted(
    _ text: String, size: CGSize = CGSize(width: 800, height: 400), wraps: Bool = true
  ) throws -> Opened {
    let opened = try open(text, size: size, wraps: wraps)
    _ = host(opened, size: size)
    opened.surface.placed.reduceMotion = true
    _ = opened.surface.snapshot()
    return opened
  }

  func rows(_ count: Int, width: Int = 10) -> String {
    (0..<count).map { "row \($0) " + String(repeating: "x", count: width) }.joined(separator: "\n")
      + "\n"
  }

  func key(
    _ opened: Opened, _ characters: String, _ flags: NSEvent.ModifierFlags = [],
    keyCode: UInt16 = 0,
    timestamp: TimeInterval = CACurrentMediaTime()
  ) throws {
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: timestamp,
        windowNumber: opened.surface.placed.view.window?.windowNumber ?? 0, context: nil,
        characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
        keyCode: keyCode))
    opened.surface.placed.view.keyDown(with: event)
  }

  func type(_ opened: Opened, _ string: String) {
    for character in string { opened.surface.placed.view.insertText(String(character)) }
  }

  func mouse(
    _ opened: Opened, _ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1,
    flags: NSEvent.ModifierFlags = []
  ) throws {
    let view = opened.surface.placed.view
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: view.convert(point, to: nil), modifierFlags: flags,
        timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
    switch type {
    case .leftMouseDown: view.mouseDown(with: event)
    case .leftMouseDragged: view.mouseDragged(with: event)
    default: view.mouseUp(with: event)
    }
  }

  func point(_ opened: Opened, row: Int, column: CGFloat) -> CGPoint {
    let config = opened.surface.config
    let text = opened.document.text
    return CGPoint(
      x: config.columnWidth(lineCount: text.lineCount) + (column + 0.3) * config.cell,
      y: config.topInset + (CGFloat(row) + 0.5) * config.lineHeight)
  }

  func caretX(_ opened: Opened, row: Int, offset: Int) -> CGFloat {
    let config = opened.surface.config
    let source = LineShaper.source(fieldRow: row, in: opened.document.text).source
    let tab = config.tabWidth(columns: opened.document.indentation.unit)
    return LineShaper.shape(source, font: config.font, tabWidth: tab).carets
      .x(at: ShownOffset(offset))
  }

  func click(
    _ opened: Opened, row: Int, column: CGFloat, clicks: Int = 1, flags: NSEvent.ModifierFlags = []
  )
    throws
  {
    let at = point(opened, row: row, column: column)
    try mouse(opened, .leftMouseDown, at: at, clicks: clicks, flags: flags)
    try mouse(opened, .leftMouseUp, at: at, clicks: clicks, flags: flags)
  }

  func text(_ document: EditorDocument) -> String {
    document.text.substring(NSRange(location: 0, length: document.text.length))
  }

  func pixel(_ image: CGImage, x: Int, y: Int) -> [Int] {
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = CGContext(
      data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(
      image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return bytes.map(Int.init)
  }
}

extension WrappedLine {
  func column(ofSegment segment: Int) -> Int { start(of: segment).index }
}
