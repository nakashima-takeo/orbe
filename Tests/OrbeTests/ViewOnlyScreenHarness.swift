import AppKit
import GhosttyKit
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

// 偽の端末ホストにつながり、ウィンドウに載った画面。
final class ScreenInWindow: SurfaceTerminal {
  struct Control {
    let takes: Int
    let before: String
    let after: String
  }

  static let grid = TerminalGrid(columns: 20, rows: 5, isInControl: false, controller: nil)

  var onStatusChange: (() -> Void)?
  let status = TerminalStatus.available
  let window = OrbeWindowFake()
  let host: FakeHostPeer
  var answersScreenRequests = true
  private(set) var sizesInWindow: [TerminalSize] = []
  private(set) var events: [HostTerminalConnection.Event] = []
  private(set) lazy var view = SurfaceView(
    frame: NSRect(x: 0, y: 0, width: 800, height: 500), terminal: self)
  private let connection = HostTerminalConnection()
  private let afterHistoryDelay: (@escaping () -> Void) -> Void
  private let resumeLimit: DispatchTimeInterval
  private var screen: HostScreen?
  private var surface: GhosttySurface?

  init(
    _ pair: (screen: Int32, host: FakeHostPeer), isAdditional: Bool, output: String,
    grid: TerminalGrid?, afterHistoryDelay: @escaping (@escaping () -> Void) -> Void,
    resumeLimit: DispatchTimeInterval = HostScreen.resumeLimit
  ) {
    self.resumeLimit = resumeLimit
    host = pair.host
    self.afterHistoryDelay = afterHistoryDelay
    connection.onEvent = { [weak self] in self?.events.append($0) }
    host.onRequest = { [weak self] request in
      guard let self, answersScreenRequests, case .requestScreen = request else { return }
      host.send(.state(.blank), .output(Array(output.utf8)), .screenEnd)
    }
    if isAdditional {
      connection.view(TerminalID(1), name: "別の画面", isVisible: true, over: pair.screen)
    } else {
      connection.open(
        TerminalID(1), settings: HostedShell.settings(.dark), isVisible: true, over: pair.screen)
    }
    window.setContentSize(view.frame.size)
    window.contentView?.addSubview(view)
    window.makeFirstResponder(view)
    host.send(.attached)
    if let grid { host.send(.grid(grid)) }
  }

  var text: String { surface?.readText(scrollback: true) ?? "" }

  var gridSize: TerminalSize? { surface?.gridSize }

  var screenRequests: [(size: TerminalSize, historyRows: Int?)] {
    host.requests.compactMap {
      if case .requestScreen(let size, _, let historyRows) = $0 { (size, historyRows) } else { nil }
    }
  }

  // 操作を引き継いだ回数と、引き継ぐ前と後に端末へ書いた列。
  var control: Control {
    let parts = host.requests.split(separator: .takeControl, omittingEmptySubsequences: false)
    let inputs = parts.map { part in
      let bytes = part.flatMap { request -> [UInt8] in
        if case .input(let bytes) = request { return bytes }
        return []
      }
      return String(bytes: bytes, encoding: .utf8) ?? ""
    }
    return Control(
      takes: parts.count - 1, before: inputs[0], after: inputs.dropFirst().joined())
  }

  func waitForText(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(until: { text.contains(expected) }, "画面: \(text)", file: file, line: line)
  }

  func point(column: Int, row: Int) -> NSPoint {
    let cell = ghostty_surface_size(surface?.ptr)
    let size = gridSize!
    let scale = view.backingScale
    let padding = (
      x: CGFloat(cell.width_px - UInt32(size.columns) * size.cellWidth) / 2,
      y: CGFloat(cell.height_px - UInt32(size.rows) * size.cellHeight) / 2
    )
    return NSPoint(
      x: (padding.x + (CGFloat(column) - 0.5) * CGFloat(size.cellWidth)) / scale,
      y: view.bounds.height
        - (padding.y + (CGFloat(row) - 0.5) * CGFloat(size.cellHeight)) / scale)
  }

  func close() {
    window.contentView = nil
    screen?.stop()
    screen = nil
    surface = nil
    connection.close()
  }

  func makeSurface(in view: SurfaceView) -> GhosttySurface? {
    let screen = HostScreen(
      connection, staysOpenAfterExit: false, afterHistoryDelay: afterHistoryDelay,
      resumeLimit: resumeLimit)
    let surface = GhosttySurface(screen, inputs: TerminalInputQueue(connection), in: view)
    guard let surface else { return nil }
    surface.onSizeInWindow = { [weak self] in self?.sizesInWindow.append($0) }
    self.screen = screen
    self.surface = surface
    screen.start(surface)
    return surface
  }

  func recover() {}
}

extension OrbeTestCase {
  func stageViewOnlyConfig() throws {
    let staged = try XCTUnwrap(BundledResources.root).appendingPathComponent("orbe-view-only.conf")
    let repoRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    try FileManager.default.copyItem(
      at: repoRoot.appendingPathComponent("app/orbe-view-only.conf"), to: staged)
    Ghostty.shared.reloadConfig()
    addTeardownBlock { try? FileManager.default.removeItem(at: staged) }
  }

  func screenInWindow(
    isAdditional: Bool = true, output: String = "ready", grid: TerminalGrid? = ScreenInWindow.grid,
    afterHistoryDelay: @escaping (@escaping () -> Void) -> Void = HostScreen.afterHistoryDelay,
    resumeLimit: DispatchTimeInterval = HostScreen.resumeLimit
  ) -> ScreenInWindow {
    let screen = ScreenInWindow(
      connectedPair(), isAdditional: isAdditional, output: output, grid: grid,
      afterHistoryDelay: afterHistoryDelay, resumeLimit: resumeLimit)
    addTeardownBlock { screen.close() }
    screen.waitForText("ready")
    return screen
  }
}
