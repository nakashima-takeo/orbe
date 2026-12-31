import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class EditorRowsTrialTests: OrbeTestCase {
  var environment: [String: String] { ProcessInfo.processInfo.environment }
  private static let zoneEvery = 30

  override static var presentsOnScreen: Bool { true }

  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(environment["ORBE_EDITOR_ROWS_TRIAL"] == "1", "ORBE_EDITOR_ROWS_TRIAL=1 で走る")
    NSApplication.shared.setActivationPolicy(.accessory)
    let replaced = NSApp.mainMenu
    addTeardownBlock { MainActor.assumeIsolated { NSApp.mainMenu = replaced } }
    let main = MainMenu.build(appName: "Orbe", language: .ja)
    NSApp.mainMenu = main
    NSApp.servicesMenu = MainMenu.servicesMenu(of: main)
  }

  func testTrial() throws {
    if environment["ORBE_EDITOR_ROWS_MODE"] == "synthetic" { return try synthetic() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "side" { return try sideBySide() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "side-synthetic" { return try sideSynthetic() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "pr" { return try pullRequest() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "pr-list" { return try pullRequestList() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "list" { return try list() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "stack" { return try stack() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "stack-synthetic" { return try stackSynthetic() }
    let window = try show(Self.swiftSource()).window
    defer { window.orderOut(nil) }
    runShownWindow(for: Double(environment["ORBE_EDITOR_ROWS_SECONDS"] ?? "") ?? 180)
  }

  private static func box(_ element: ZoneElement) -> ZoneBox? {
    guard case .box(let box) = element else { return nil }
    return box
  }

  private func synthetic() throws {
    let shown = try show(Self.markedSource())
    let (window, surface) = (shown.window, shown.surface)
    defer { window.orderOut(nil) }
    surface.scroll(toFirstLine: 20)
    runShownWindow(for: 0.5)
    let scale = window.backingScaleFactor
    let left = surface.surfaceLayout.text.minX
    let image = { (x: CGFloat, y: CGFloat) -> (Int, Int) in
      let point = surface.placeView.convert(NSPoint(x: x, y: y), to: nil)
      return (Int(point.x * scale), Int((window.frame.height - point.y) * scale))
    }
    let box = try XCTUnwrap(
      surface.zones.values.first?.picture.layers.lazy.flatMap(\.layer.elements).compactMap(
        Self.box
      ).first, "前提: 試しのスレッドの枠の箱")
    let recorder = WindowRecorder(
      strokeX: image(left + 4, 0).0, markerX: image(left + 30, 0).0,
      top: image(0, surface.config.topInset + 8).1,
      boxHeight: Int((box.frame.height * scale).rounded()), output: try outputDirectory())
    let started = expectation(description: "窓のコマを受け始める")
    var failure: Error?
    Task {
      do { try await recorder.start(window) } catch { failure = error }
      started.fulfill()
    }
    wait(for: [started], timeout: 10)
    if let failure { throw failure }
    runShownWindow(for: 0.3)
    let down = scroll(surface.placeView, flick: 6000)
    runShownWindow(for: 1.6)
    scroll(surface.placeView, drag: 0.4, speed: -9000)
    let bounce = scroll(surface.placeView, flick: -6000)
    runShownWindow(for: 1.6)
    let stopped = expectation(description: "コマを受け終える")
    Task {
      await recorder.stop()
      stopped.fulfill()
    }
    wait(for: [stopped], timeout: 10)
    let report = recorder.finish()
    print("[rows-trial] momentum events delivered: flick \(down), bounce \(bounce)")
    print("[rows-trial] frames \(report.frames), measured zones \(report.above.count)")
    print(
      "[rows-trial] gap above px \(report.range(report.above)), below px \(report.range(report.below))"
    )
    print("[rows-trial] wrote \(report.sheet?.path ?? "-")")
    XCTAssertGreaterThan(down, 0, "前提: はじきの momentum が面に届いた")
    XCTAssertGreaterThan(bounce, 0, "前提: 端の弾みの momentum が面に届いた")
    XCTAssertGreaterThan(report.frames, 30, "前提: スクロールの間のコマを受けた")
    XCTAssertGreaterThan(report.above.count, 30, "前提: スレッドの枠線と上下の印の行を引けた")
    XCTAssertLessThanOrEqual(
      (report.above.max() ?? 0) - (report.above.min() ?? 0), 2,
      "スレッドの上端と上の行の距離は、どのコマでも同じ（スレッドが本文と同じコマに描かれる）")
    XCTAssertLessThanOrEqual(
      (report.below.max() ?? 0) - (report.below.min() ?? 0), 2,
      "スレッドの下端と下の行の距離は、どのコマでも同じ")
    XCTAssertGreaterThan(report.above.min() ?? 0, 0, "スレッドが上の行の字に重ならない")
    XCTAssertGreaterThan(report.below.min() ?? 0, 0, "スレッドが下の行の字に重ならない")
  }

  private func outputDirectory() throws -> URL {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let directory = root.appendingPathComponent(".preview/flows/rows-trial", isDirectory: true)
    try? FileManager.default.removeItem(at: directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private struct Shown {
    let document: EditorDocument
    let window: NSWindow
    let surface: MetalTextSurface
    let stack: DocumentStack
  }

  private func show(_ text: String) throws -> Shown {
    let surfaces = EditorSurfaces(
      queriesRoot: Bundle(for: Self.self).bundleURL.deletingLastPathComponent())
    let surface = try XCTUnwrap(surfaces.make() as? MetalTextSurface)
    let url = try caseFile("trial.swift", text)
    let document = EditorDocument(
      url: url, contents: try EditorDocument.read(url), surface: surface,
      registry: surfaces.registry)
    let window = OrbeWindow(
      contentRect: NSRect(x: 120, y: 120, width: 1200, height: 800),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "差し込みの試しの場"
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    let stack = DocumentStack(
      document: document, stack: try XCTUnwrap(surfaces.makeStack(.document)))
    window.contentView = TrialGround(stack.view)
    XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60))
    let (insertions, threads) = insertions(lineCount: document.text.lineCount)
    for thread in threads { thread.surface = surface }
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: insertions, sources: [Self.removedLines]))
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    window.makeFirstResponder(surface.placeView)
    runShownWindow(for: 0.5)
    XCTAssertTrue(surface.stack?.visible == true, "前提: 窓が見えていると面の並びが知っている")
    return Shown(document: document, window: window, surface: surface, stack: stack)
  }

  private static let removedLines = TextRowSource("-   removed line\n-   // gone")

  private func insertions(lineCount: Int) -> ([RowInsertion], [SampleThreadZone]) {
    var result: [RowInsertion] = []
    var threads: [SampleThreadZone] = []
    for line in 1..<lineCount {
      if line % 13 == 0, line % Self.zoneEvery != 0 {
        result.append(
          RowInsertion(
            line: line,
            content: .lines([InsertedLine(line: 0), InsertedLine(line: 1)])))
      }
      if line % Self.zoneEvery == 0 {
        let thread = SampleThreadZone.sample(line: line, id: "reply-\(line)")
        threads.append(thread)
        result.append(RowInsertion(line: line, content: .zone(thread)))
      }
    }
    return (result, threads)
  }

  static func swiftSource() -> String {
    EditorTypingPerfTests.swiftSource(bytes: 200_000)
  }

  private static func markedSource() -> String {
    (0..<3000).map { line in
      line % zoneEvery == zoneEvery - 1 || (line % zoneEvery == 0 && line > 0)
        ? String(repeating: "\u{2588}", count: 12) : "let value\(line) = compute(\(line)) // filler"
    }.joined(separator: "\n") + "\n"
  }

  func scroll(_ view: NSView, at point: NSPoint? = nil, drag seconds: Double, speed: Double) {
    let step = 0.0057
    var events = [Planned(at: 0, phase: 1)]
    for k in 1...Int(seconds / step) {
      events.append(Planned(at: Double(k) * step, phase: 2, dy: -speed * step))
    }
    events.append(Planned(at: seconds + step, phase: 4))
    feed(view, at: point ?? view.centerInWindow, events)
  }

  @discardableResult
  func scroll(_ view: NSView, at point: NSPoint? = nil, flick peak: Double) -> Int {
    let step = 0.0057
    var events = [Planned(at: 0, phase: 1)]
    let ramp = Int(0.08 / step)
    for k in 1...ramp {
      events.append(
        Planned(at: Double(k) * step, phase: 2, dy: -peak * Double(k) / Double(ramp) * step))
    }
    var t = Double(ramp + 1) * step
    events.append(Planned(at: t, phase: 4))
    var d = -peak * step
    events.append(Planned(at: t, momentum: 1, dy: d))
    while abs(d) > 0.5 {
      t += step
      d *= 0.95
      events.append(Planned(at: t, momentum: 2, dy: d))
    }
    events.append(Planned(at: t + step, momentum: 3))
    return feed(view, at: point ?? view.centerInWindow, events)
  }

  @discardableResult
  private func feed(_ view: NSView, at point: NSPoint, _ events: [Planned]) -> Int {
    guard let window = view.window, let content = window.contentView else { return 0 }
    let start = CACurrentMediaTime()
    var receiver: NSView?
    var momentum = 0
    for planned in events {
      while CACurrentMediaTime() < start + planned.at { runShownWindow(for: 0.001) }
      guard
        let event = CGEvent(
          scrollWheelEvent2Source: SyntheticInput.source, units: .pixel, wheelCount: 1,
          wheel1: Int32(planned.dy), wheel2: 0, wheel3: 0)
      else { continue }
      event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: planned.phase)
      event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: planned.momentum)
      event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: planned.dy)
      event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: planned.dy)
      event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      event.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
      guard let scroll = NSEvent(cgEvent: event) else { continue }
      if planned.momentum == 0 {
        if planned.phase == 1 {
          receiver = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
          XCTAssertTrue(receiver === view, "前提: 窓は点の下のこの面へ配る")
        }
        window.sendEvent(scroll)
      } else if let receiver {
        receiver.scrollWheel(with: scroll)
        momentum += 1
      }
    }
    return momentum
  }
}

private struct Planned {
  var at: Double
  var phase: Int64 = 0
  var momentum: Int64 = 0
  var dy: Double = 0
}

final class TrialGround: NSView {
  init(_ content: NSView) {
    super.init(frame: .zero)
    content.autoresizingMask = [.width, .height]
    addSubview(content)
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  override func layout() {
    super.layout()
    subviews.first?.frame = bounds
  }

  override func draw(_ dirtyRect: NSRect) {
    Theme.Color.bgBase.setFill()
    dirtyRect.fill()
  }
}
