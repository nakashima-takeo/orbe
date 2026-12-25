import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessKeyboardScroll() throws {
    let model = DesignSceneFixtures.harnessKeyboardScrollModel()
    let stage = KeyboardScrollStage(model: model, size: NSSize(width: 920, height: 680))
    defer { stage.tearDown() }
    let lastTurn = model.displayedTurnAnchorIDs.count - 1

    model.jumpToBottom(animated: false)
    try stage.capture("bottom_pinned", index: 0, dir: previewDir("flows"))
    XCTAssertFalse(model.showsComposerLiveStatus)
    XCTAssertEqual(model.turnSpine.activeTurnIndex, lastTurn)

    model.jumpToTop()
    try stage.capture("cmd_up_top", index: 1, dir: previewDir("flows"))
    XCTAssertTrue(model.showsComposerLiveStatus)
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 0)

    for _ in 0..<6 {
      model.scrollPage(.next)
      stage.settle(0.1)
    }
    try stage.capture("page_down_mid", index: 2, dir: previewDir("flows"))
    XCTAssertTrue(model.showsComposerLiveStatus)
    let middleTurn = try XCTUnwrap(model.turnSpine.activeTurnIndex)
    XCTAssertTrue((1..<lastTurn).contains(middleTurn))

    model.jumpToBottom(animated: false)
    try stage.capture("cmd_down_bottom", index: 3, dir: previewDir("flows"))
    XCTAssertFalse(model.showsComposerLiveStatus)
    XCTAssertEqual(model.turnSpine.activeTurnIndex, lastTurn)

    model.scrollPage(.previous)
    try stage.capture("page_up_unpinned", index: 4, dir: previewDir("flows"))
    XCTAssertTrue(model.showsComposerLiveStatus)
    XCTAssertFalse(model.scrollTracker(for: "s1").isPinnedToBottom)
  }
}

@MainActor
private final class KeyboardScrollStage {
  private let model: HarnessStreamModel
  private let host: NSHostingView<AnyView>
  private let window: NSWindow

  init(model: HarnessStreamModel, size: NSSize) {
    self.model = model
    host = NSHostingView(
      rootView: AnyView(
        HarnessTabScreenView(model: model)
          .environment(\.chromeTranslucency, ChromeTranslucency())
          .environment(\.localization, LocalizationStore(language: .ja))
          .environment(\.chromeFontResolver, ChromeFontResolver())
          .frame(width: size.width, height: size.height)))
    host.frame = NSRect(origin: .zero, size: size)
    window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    settle(0.3)
  }

  func tearDown() {
    window.contentView = nil
    model.cancelBackgroundWork()
  }

  func capture(_ label: String, index: Int, dir: URL) throws {
    settle(0.3)
    for dark in [true, false] {
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.appearance = appearance
      host.appearance = appearance
      settle(0.05)
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      let url = dir.appendingPathComponent(
        String(format: "harness_keyboard_scroll_%02d_%@%@.png", index, label, dark ? "" : "_light"))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }

  func settle(_ seconds: TimeInterval) {
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    host.layoutSubtreeIfNeeded()
  }
}
