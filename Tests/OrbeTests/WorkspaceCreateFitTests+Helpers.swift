import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension WorkspaceCreateFitTests {
  @MainActor final class ChromeProbe {
    var height: CGFloat = 0
  }

  func mountForm(
    _ model: WorkspaceCreateModel, height: CGFloat, probe: ChromeProbe? = nil
  ) -> NSWindow {
    let content = NSHostingView(
      rootView: WorkspaceCreateOverlay(model: model)
        .onPreferenceChange(ChromeHeightKey.self) { probe?.height = $0 })
    content.sizingOptions = []
    let window = host(content, size: NSSize(width: 800, height: height))
    flush(window)
    return window
  }

  func resize(_ window: NSWindow, height: CGFloat) {
    window.setContentSize(NSSize(width: 800, height: height))
    flush(window)
  }

  func views<V: NSView>(_ type: V.Type, in root: NSView?) -> [V] {
    guard let root else { return [] }
    return ([root as? V].compactMap { $0 }) + root.subviews.flatMap { views(type, in: $0) }
  }

  func cardFrame(in window: NSWindow) throws -> NSRect {
    let panels = views(NSVisualEffectView.self, in: window.contentView)
    let card = try XCTUnwrap(
      panels.first { $0.material == .hudWindow && $0.bounds.width == PaletteOverlay.cardWidth })
    return card.convert(card.bounds, to: nil)
  }

  func bodyScroll(in window: NSWindow) throws -> NSScrollView {
    let scrolls = views(NSScrollView.self, in: window.contentView)
    return try XCTUnwrap(scrolls.first { $0.bounds.width == PaletteOverlay.cardWidth })
  }

  func suggestionPopup(in body: NSScrollView) -> NSVisualEffectView? {
    views(NSVisualEffectView.self, in: body).first { $0.material == .menu }
  }

  func suggestionViews(in body: NSScrollView) throws -> (NSVisualEffectView, NSScrollView) {
    let popup = try XCTUnwrap(suggestionPopup(in: body))
    let scrolls = views(NSScrollView.self, in: body.documentView)
    return (popup, try XCTUnwrap(scrolls.first { $0.bounds.width == popup.bounds.width }))
  }

  func visible(_ view: NSView, in body: NSScrollView) -> Bool {
    let frame = view.convert(view.bounds, to: body)
    return frame.minY >= body.bounds.minY - 1 && frame.maxY <= body.bounds.maxY + 1
  }

  func awaitCaretAtEnd(_ window: NSWindow, text: String) {
    pumpMain(
      until: {
        guard let editor = window.firstResponder as? NSTextView else { return false }
        return editor.string == text
          && editor.selectedRange() == NSRange(location: text.utf16.count, length: 0)
      }, "入力欄の末尾へのキャレット配置")
    flush(window)
  }

  func assertEditorVisible(
    in body: NSScrollView, text: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: {
        guard let editor = body.window?.firstResponder as? NSTextView else { return false }
        return editor.string == text && self.visible(editor, in: body)
      }, "フォーカスのある入力欄の表示", file: file, line: line)
  }

  func atBottom(_ scroll: NSScrollView) -> Bool {
    guard let document = scroll.documentView else { return false }
    guard document.bounds.height > scroll.contentSize.height else { return false }
    let visible = scroll.documentVisibleRect
    return document.isFlipped
      ? visible.maxY >= document.bounds.maxY - 1 : visible.minY <= document.bounds.minY + 1
  }
}
