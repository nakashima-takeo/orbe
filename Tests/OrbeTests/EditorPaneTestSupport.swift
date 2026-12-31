import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

private final class TrackingExitEvent: NSEvent {
  private var area: NSTrackingArea?
  override var type: NSEvent.EventType { .mouseExited }
  override var trackingArea: NSTrackingArea? { area }

  convenience init(area: NSTrackingArea) {
    self.init()
    self.area = area
  }
}

extension OrbeTestCase {
  func caseFile(_ name: String, _ text: String) throws -> URL {
    let dir = TestScratch.caseDir
    let url = dir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  @discardableResult
  func hostEditor(_ tab: LoneTab, width: CGFloat, height: CGFloat = 400) -> NSWindow {
    holdUntilTestEnds(mountEditor(tab, width: width, height: height))
  }

  func mountEditor(_ tab: LoneTab, width: CGFloat, height: CGFloat = 400) -> NSWindow {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = tab.faces.view
    tab.faces.view.show(.editor, animated: false)
    tab.faces.view.layoutSubtreeIfNeeded()
    return window
  }

  @MainActor
  func bodyText(
    _ document: EditorDocument, file: StaticString = #filePath, line: UInt = #line
  ) -> String {
    let engine = engineUnits(document)
    XCTAssertEqual(
      Array(document.text.contiguousUnits()), engine, "文書の写しが面の本文と違う", file: file, line: line)
    return String(decoding: engine, as: UTF16.self)
  }

  @MainActor
  func engineUnits(_ document: EditorDocument) -> [UInt16] {
    guard let text = (document.surface as? MetalTextSurface)?.currentContent?.text
    else { return [] }
    return Array(text.substring(NSRange(location: 0, length: text.length)).utf16)
  }

  @MainActor
  func catchUp(_ document: EditorDocument, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(document.waitUntilCaughtUp(), "裏の仕事が追いつかない", file: file, line: line)
  }

  @MainActor
  func catchUp(_ pane: EditorPaneView, file: StaticString = #filePath, line: UInt = #line) {
    guard let document = pane.document else { return }
    catchUp(document, file: file, line: line)
  }

  func panePoint(_ pane: EditorPaneView, _ x: CGFloat) -> NSPoint {
    pane.convert(NSPoint(x: x, y: 200), to: nil)
  }

  func probe(
    _ pane: EditorPaneView, file: StaticString = #filePath, line: UInt = #line,
    until ready: (PaneProbe) throws -> Bool
  ) throws -> PaneProbe {
    var probe: PaneProbe?
    let settled = try waitUntil(5) {
      let measured = try PaneProbe(pane)
      probe = measured
      return try ready(measured)
    }
    XCTAssertTrue(settled, "5 秒以内に成立しない", file: file, line: line)
    return try XCTUnwrap(probe)
  }

  func inputField(_ pane: EditorPaneView, in window: NSWindow) throws -> NSTextView {
    pumpMain(
      until: { (window.firstResponder as? NSView)?.isDescendant(of: pane.sideHost) == true },
      "入力欄が焦点を取る")
    return try XCTUnwrap(window.firstResponder as? NSTextView)
  }

  @MainActor
  func movePointer(
    _ pane: EditorPaneView, to point: NSPoint, over host: NSView,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let local = host.convert(point, from: pane)
    guard let target = host.hitTest(host.convert(local, to: host.superview)) else {
      XCTFail("ポインタを動かす点 \(point) の下に view が無い", file: file, line: line)
      return
    }
    let event = timedMouse(.mouseMoved, at: pane.convert(point, to: nil), in: pane.window)
    target.mouseExited(with: event)
    target.mouseEntered(with: event)
    target.mouseMoved(with: event)
    forEachExplorerTracker(from: target, through: host) { tracker, _ in
      tracker.mouseMoved(with: event)
    }
  }

  @MainActor
  func movePointerOut(
    _ pane: EditorPaneView, from point: NSPoint, over host: NSView,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let local = host.convert(point, from: pane)
    guard let target = host.hitTest(host.convert(local, to: host.superview)) else {
      XCTFail("ポインタを出す点 \(point) の下に view が無い", file: file, line: line)
      return
    }
    for area in target.trackingAreas where area.owner === target {
      if area.options.contains(.mouseEnteredAndExited) {
        target.mouseExited(with: TrackingExitEvent(area: area))
      }
    }
    forEachExplorerTracker(from: target, through: host) { tracker, area in
      guard area.options.contains(.mouseEnteredAndExited) else { return }
      tracker.mouseExited(with: TrackingExitEvent(area: area))
    }
  }

  @MainActor
  private func forEachExplorerTracker(
    from target: NSView, through host: NSView,
    deliver: (ExplorerScrollHoverTracker, NSTrackingArea) -> Void
  ) {
    var view: NSView? = target
    var delivered = Set<ObjectIdentifier>()
    while let current = view {
      for area in current.trackingAreas {
        guard let tracker = area.owner as? ExplorerScrollHoverTracker,
          delivered.insert(ObjectIdentifier(tracker)).inserted
        else { continue }
        deliver(tracker, area)
      }
      if current === host { break }
      view = current.superview
    }
  }

  @MainActor
  func treeThumbFrame(_ pane: EditorPaneView) -> NSRect? {
    guard let tree = scrollView(in: pane.sideHost), let document = tree.documentView else {
      return nil
    }
    let visible = tree.documentVisibleRect
    let geometry = SidebarScrollbar.Metrics(
      position: visible.minY, total: document.frame.height, visible: visible.height
    ).geometry
    let width = Theme.Layout.editorSidebarScrollbar
    return tree.convert(
      NSRect(
        x: tree.bounds.maxX - width, y: geometry.sliderPosition, width: width,
        height: geometry.sliderLength), to: nil)
  }

  @MainActor
  func click(
    _ view: NSView, at point: NSPoint, count: Int = 1,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let window = try XCTUnwrap(view.window, file: file, line: line)
    deliverClick(
      at: view.convert(point, to: nil), in: window, clickCount: count, file: file, line: line)
  }

  private func timedMouse(
    _ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow?
  ) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: location, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
  }

  func scrollView(in view: NSView) -> NSScrollView? {
    for subview in view.subviews {
      if let scroll = subview as? NSScrollView { return scroll }
      if let scroll = scrollView(in: subview) { return scroll }
    }
    return nil
  }
}

struct PaneProbe {
  let rep: NSBitmapImageRep
  let scale: CGFloat
  private let bottom: CGFloat

  init(_ pane: EditorPaneView) throws {
    rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
    pane.cacheDisplay(in: pane.bounds, to: rep)
    scale = CGFloat(rep.pixelsWide) / pane.bounds.width
    bottom = pane.bounds.height - 12
  }

  func rgb(_ x: CGFloat, y: CGFloat? = nil) throws -> [Int] {
    let c = try XCTUnwrap(
      rep.colorAt(x: Int(x * scale), y: Int((y ?? bottom) * scale))?.usingColorSpace(.deviceRGB))
    return [c.redComponent, c.greenComponent, c.blueComponent].map { Int($0 * 255) }
  }

  static func same(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 2 } }
}

extension EditorDiff {
  var shownSurfaces: [any TextSurface] {
    guard let new = newSurface, presented != nil else { return [] }
    guard presented == .side, let old = oldSurface else { return [new] }
    return [old, new]
  }
}

extension EditorPaneView {
  var diffNotice: L10nKey? {
    guard let key = diff?.id, let stack = diffList?.stack as? MetalSurfaceStack,
      let index = stack.index(of: AnyHashable(key)),
      case .picture(let entry) = stack.sections[index].body
    else { return nil }
    return (entry.zone as? DiffNoticeZone)?.key
  }
}

extension EditorPaneView {
  var diffHeader: DiffHeaderValue? {
    diff.flatMap { diffList?.header(of: $0.id)?.value }
  }
}

extension EditorPaneView {
  var fileAction: EditorShellModel.FileAction? {
    guard case .file(let file) = shell.currentItem else { return nil }
    return file.action
  }

  func pressFileAction(file: StaticString = #filePath, line: UInt = #line) throws {
    shell.performFileAction(try XCTUnwrap(fileAction, "右端のボタン", file: file, line: line))
  }
}

extension EditorPaneView {
  func focusDiff(_ surface: any TextSurface) {
    guard let stack = diffList?.stack else { return XCTFail("本体が差分の並びでない") }
    stack.keySurface = surface
    window?.makeFirstResponder(stack.responder)
  }
}
