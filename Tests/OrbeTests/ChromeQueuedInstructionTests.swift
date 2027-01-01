import AppKit
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class ChromeQueuedInstructionTests: OrbeTestCase {
  private let queued = ["1 つ目\n続き", String(repeating: "長", count: 60)].map {
    QueuedInstruction(id: UUID(), text: $0)
  }

  private func host(_ strip: TabStrip) -> (model: StatusRowModel, window: NSWindow) {
    let model = StatusRowModel()
    model.strip = strip
    model.selection = .tab(0)
    let window = holdUntilTestEnds(
      NSWindow(
        contentRect: NSRect(
          origin: Self.offscreenOrigin, size: NSSize(width: 800, height: Chrome.barHeight)),
        styleMask: [.borderless], backing: .buffered, defer: false))
    window.contentView = NSHostingView(
      rootView: StatusRowView(model: model)
        .environment(\.localization, LocalizationStore(language: .ja)))
    flush(window)
    return (model, window)
  }

  private func menu(ofTab index: Int, in window: NSWindow) throws -> NSMenu {
    func catchers(_ view: NSView) -> [NSView] {
      (view is MiddleClickCatcher.CatcherView ? [view] : []) + view.subviews.flatMap(catchers)
    }
    let root = try XCTUnwrap(window.contentView)
    let frames = catchers(root).map { $0.convert($0.bounds, to: nil) }.sorted { $0.minX < $1.minX }
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: NSPoint(x: frames[index].midX, y: frames[index].midY),
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1))
    let menu = try XCTUnwrap(root.menu(for: event))
    menu.update()
    return menu
  }

  func testTheMenuOfATabListsItsQueuedInstructionsAndCancelsTheChosenOne() throws {
    let (model, window) = host(
      TabStrip(titles: ["a", "b"], tabIds: [7, 8], queuedInstructions: [1: queued]))
    var cancelled: [String] = []
    model.onCancelInstruction = { cancelled.append("\($0) \($1)") }

    XCTAssertEqual(try menu(ofTab: 0, in: window).items.map(\.title), ["エージェント状態をリセット"])
    let menu = try menu(ofTab: 1, in: window)
    let titles = ["1 つ目…", String(repeating: "長", count: 40) + "…"]
    XCTAssertEqual(
      menu.items.filter { !$0.isSeparatorItem }.map(\.title),
      ["エージェント状態をリセット", "予約した指示を取り消す"] + titles)

    menu.performActionForItem(at: menu.indexOfItem(withTitle: titles[1]))
    XCTAssertEqual(cancelled, ["\(queued[1].id) 8"])
  }

  func testAQueuedInstructionIsMarkedAndReadAloud() throws {
    enableSwiftUIAccessibility()
    let (model, window) = host(
      TabStrip(titles: ["a", "job"], tabIds: [7, 8], jobStart: 1, queuedInstructions: [1: queued]))
    func labels() throws -> [String] {
      try accessibilityNodes(in: window).compactMap(\.label).filter { $0.hasPrefix("予約した指示") }
    }
    XCTAssertEqual(try labels(), ["予約した指示: 2 件"])

    model.strip = TabStrip(titles: ["a", "job"], tabIds: [7, 8], jobStart: 1)
    XCTAssertEqual(try labels(), [])
  }

  func testCancellingInATabLeavesTheSelectionAndTheOtherInstructions() throws {
    let wc = WindowController()
    wc.session.newTab()
    let (tab, active) = (wc.current.tabs[0], wc.activeTab)
    setReportedState(tab, "working", sessionId: "s-1")
    let conversation = try XCTUnwrap(tab.queuedConversation)
    for instruction in queued {
      try wc.session.queuedInstructions.append(instruction, to: conversation)
    }
    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.strip.cells.map(\.queuedInstructions), [queued, []])

    wc.statusModel.onCancelInstruction(queued[0].id, tab.id)
    wc.flushChrome()

    XCTAssertEqual(wc.statusModel.strip.cells.map(\.queuedInstructions), [[queued[1]], []])
    XCTAssertTrue(wc.activeTab === active)
  }
}
