import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `WindowController` と実 `HarnessTabHostView` の上に会話を出し、ポインタの操作を届けて撮る舞台。
@MainActor
class HarnessWindowShotStage {
  let window: OrbeWindowFake
  let controller: WindowController
  let tab: WorkspaceTab
  let host: HarnessTabHostView
  let stream: HarnessStreamModel
  private let flow: String
  private let isDark: Bool

  init(flow: String, size: NSSize, dark: Bool) throws {
    self.flow = flow
    isDark = dark
    let dir = TestScratch.caseDir.path
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir, activeTab: 0,
          tabs: [TabState(cwd: dir, agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(state).write(to: try XCTUnwrap(WorkspacePersistence.fileURL))

    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window = OrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.appearance = appearance
    controller = WindowController(window: window)
    window.contentView?.appearance = appearance
    window.isKey = true

    let opened = try XCTUnwrap(
      controller.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    tab = try XCTUnwrap(controller.controlResolveTab(opened.tabId))
    tab.harnessBody?.cancelResumeTask()
    host = try XCTUnwrap(tab.harnessBody?.hostView)
    stream = try XCTUnwrap(host.streamModel)
  }

  func tearDown() {
    host.teardownLinkHover()
    controller.finalizeHarnessForTermination()
    window.contentView = nil
    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
  }

  func show(
    entries: [HarnessEntry], cwd: String = "/Users/demo/github/orbe",
    inquiries: [HarnessInquiry] = []
  ) {
    stream.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil),
      cwd: cwd,
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: ["s1": entries],
      pendingBySession: [:],
      activeGroupsByParent: [:],
      inquiries: inquiries,
      waitsBySession: [:],
      previewNow: DesignSceneFixtures.designOpenedAt,
      workingLocation: DesignSceneFixtures.harnessWorkingLocation())
    stream.reloadAll()
    settle()
  }

  static func human(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
  }

  /// SwiftUI の onHover は、本物と同じく SwiftUI のホスティングビューが受けるポインタイベントで動く。
  func movePointer(to windowPoint: NSPoint) {
    window.pointer = windowPoint
    guard let content = window.contentView, let event = pointerEvent(at: windowPoint) else {
      return XCTFail("ポインタイベントを作れない")
    }
    for view in allViews(NSView.self, in: content)
    where String(describing: type(of: view)).hasPrefix("NSHostingView<") {
      view.mouseExited(with: event)
      view.mouseEntered(with: event)
      view.mouseMoved(with: event)
    }
    settle()
  }

  func capture(index: Int, label: String, dir: URL) throws {
    let target = try XCTUnwrap(window.contentView)
    let rep = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: target.bounds))
    target.cacheDisplay(in: target.bounds, to: rep)
    let file = dir.appendingPathComponent(
      String(format: "%@_%02d_%@%@.png", flow, index, label, isDark ? "" : "_light"))
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
    print("[flow] wrote \(file.path)")
  }

  func allViews<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
    ([root as? V].compactMap { $0 }) + root.subviews.flatMap { allViews(type, in: $0) }
  }

  func settle() {
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    window.contentView?.layoutSubtreeIfNeeded()
  }

  func pointerEvent(
    _ type: NSEvent.EventType = .mouseMoved, at windowPoint: NSPoint
  ) -> NSEvent? {
    NSEvent.mouseEvent(
      with: type, location: windowPoint, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1, pressure: 0)
  }
}
