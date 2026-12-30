import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testWindowPin() throws {
    for dark in [true, false] {
      let stage = try WindowPinFlowStage(size: NSSize(width: 760, height: 460), dark: dark)
      defer { stage.tearDown() }
      let dir = previewDir("flows")

      stage.settle(0.2)
      try stage.capture(0, "off", dir: dir)
      stage.controller.handleWindowCommand(.toggleWindowPin)
      stage.settle(Theme.Motion.windowPinFlash * 0.2)
      try stage.capture(1, "flash", dir: dir)
      stage.settle(Theme.Motion.windowPinFlash * 2)
      try stage.capture(2, "pinned", dir: dir)
      stage.controller.model.windowIsMain = false
      stage.settle(0.2)
      try stage.capture(3, "pinned_not_main", dir: dir)
      stage.controller.model.windowIsMain = true
      stage.controller.handleWindowCommand(.toggleHelp)
      stage.settle(0.2)
      try stage.capture(4, "pinned_help", dir: dir)
      stage.controller.dismissHelp()
      stage.controller.handleWindowCommand(.toggleWindowPin)
      stage.settle(0.2)
      try stage.capture(5, "off_again", dir: dir)
    }
  }
}

@MainActor
private final class WindowPinFlowStage {
  let controller: WindowController
  private let window: OrbeWindowFake
  private let dark: Bool
  private let appearance: NSAppearance

  init(size: NSSize, dark: Bool) throws {
    self.dark = dark
    appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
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

    window = OrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.appearance = appearance
    window.isUnoccluded = true
    controller = WindowController(window: window)
    controller.model.windowIsMain = true

    let opened = try XCTUnwrap(
      controller.session.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let body = try XCTUnwrap(controller.session.controlResolveTab(opened.tabId)?.harnessBody)
    body.cancelResumeTask()
    Self.populate(try XCTUnwrap(controller.harnessHost(of: body)?.streamModel))
  }

  func tearDown() {
    controller.session.finalizeHarnessForTermination()
    window.contentView = nil
    settle(0.02)
  }

  func settle(_ seconds: TimeInterval) {
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    window.contentView?.layoutSubtreeIfNeeded()
  }

  func capture(_ index: Int, _ label: String, dir: URL) throws {
    let frame = try XCTUnwrap(window.contentView?.superview)
    let shot = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
    frame.cacheDisplay(in: frame.bounds, to: shot)

    let margin: CGFloat = 48
    let size = NSSize(
      width: frame.bounds.width + margin * 2, height: frame.bounds.height + margin * 2)
    let scale: CGFloat = 2
    let canvas = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
        pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    canvas.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
    (dark ? NSColor(white: 0.05, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
    NSRect(origin: .zero, size: size).fill()
    let windowRect = NSRect(origin: NSPoint(x: margin, y: margin), size: frame.bounds.size)
    if controller.windowPin.showsAura(parentIsVisible: true) {
      let inset = Theme.WindowPinAura.inset
      try aura(scale: scale).draw(in: windowRect.insetBy(dx: -inset, dy: -inset))
    }
    let radius = Theme.WindowPinAura.windowCornerRadius
    NSBezierPath(
      cgPath: CGPath(
        roundedRect: windowRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ).addClip()
    shot.draw(in: windowRect)
    NSGraphicsContext.restoreGraphicsState()

    let file = dir.appendingPathComponent(
      String(format: "window_pin_%02d_%@%@.png", index, label, dark ? "" : "_light"))
    try XCTUnwrap(canvas.representation(using: .png, properties: [:])).write(to: file)
    print("[flow] wrote \(file.path)")
  }

  private func aura(scale: CGFloat) throws -> NSImage {
    let image = try XCTUnwrap(
      WindowPinAuraRenderer.image(
        isMain: controller.model.windowIsMain, appearance: appearance, scale: scale))
    let side = CGFloat(image.width) / scale
    let cap = WindowPinAuraRenderer.contentsCenter.minX * side
    let aura = NSImage(cgImage: image, size: NSSize(width: side, height: side))
    aura.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
    aura.resizingMode = .stretch
    return aura
  }

  private static func populate(_ stream: HarnessStreamModel) {
    let entries: [HarnessEntry] = [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .human, summary: "主窓を最前面に固定できるようにしたい",
          shown: "主窓を最前面に固定できるようにしたい")
      ]),
      .message(
        text: """
          固定中は、窓の全周に `1px` の縁を引き、外側へ淡い光を広げます。

          - 他のアプリを操作していても、Orbe は手前に残ります。
          - 本文の側へは光を広げません。
          """),
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-7", durationMs: 4_800))),
    ]
    stream.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe",
      sessions: [
        HarnessStreamSessionSummary(
          id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
          model: "claude-opus-4-7", state: .idle)
      ],
      entriesBySession: ["s1": entries], pendingBySession: [:], activeGroupsByParent: [:],
      inquiries: [], waitsBySession: [:], previewNow: DesignSceneFixtures.designOpenedAt,
      workingLocation: DesignSceneFixtures.harnessWorkingLocation())
    stream.reloadAll()
  }
}
