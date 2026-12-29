import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest
import os

@testable import OrbeEditorEngine

extension FramePerfTests {
  func testWrappedPullRequestDiffInline() throws {
    try measurePullRequestInline()
  }

  func testPointerMovesOverAWrappedPullRequestDiff() throws {
    try measurePointerMoves()
  }

  func testTypingIntoAZoneFieldOfAWrappedPullRequestDiff() throws {
    try measurePullRequestFieldTyping()
  }

  func testPullRequestDiffSideBySide() throws {
    try measurePullRequestSide()
  }

  static let pointerSpot = CGPoint(x: 300, y: 300)

  func measurePullRequestInline() throws {
    let old = try open(
      Self.swiftSource(bytes: 1_000_000).replacingOccurrences(of: "Item", with: "Old"))
    let source = DocumentRowSource(old.document)
    _ = try measure(
      label: "1MB wrapped pr inline", text: Self.swiftSource(bytes: 1_000_000),
      pointer: Self.pointerSpot
    ) { opened in
      opened.surface.setPresentation(
        Self.pullRequestPresentation(columns: 2),
        rows:
          Self.pullRequestInlineRows(lineCount: opened.document.text.lineCount, source: source))
      opened.surface.isEditable = false
    }
  }

  func measurePullRequestSide() throws {
    let text = Self.swiftSource(bytes: 1_000_000)
    let size = CGSize(width: 800, height: 600)
    let left = try open(text.replacingOccurrences(of: "Item", with: "Old"), waitForColors: true)
    let right = try open(text, waitForColors: true)
    let rows = Self.pullRequestSideRows(lineCount: right.document.text.lineCount)
    for (opened, laid) in [(left, rows.left), (right, rows.right)] {
      opened.surface.setPresentation(
        Self.pullRequestPresentation(columns: 1), rows: laid)
      opened.surface.isEditable = false
    }
    stackSide(
      left, right, size: size,
      pointer: CGPoint(x: Self.pointerSpot.x + size.width + 1, y: Self.pointerSpot.y))
    print("PERF-FRAMES 1MB pr side lines", right.document.text.lineCount)
    for loaded in [false, true] {
      let name = loaded ? "main-load" : "no-load"
      if loaded { startLoad() }
      for driven in [left, right] {
        reset(right.surface)
        let main =
          (runDrag([driven.surface], seconds: 3, speed: 2400)
          + runFlick(driven.surface, peak: 6000)).sorted()
        waitUntilIdle(left.surface)
        waitUntilIdle(right.surface)
        let side = driven.surface === left.surface ? "driven-left" : "driven-right"
        report("1MB pr side", "\(name) \(side)", totals(right.surface))
        print(
          "PERF-FRAMES 1MB pr side", name, side, "scroll event main CPU p50",
          Self.ms(Self.quantile(main, 0.5)), "p99", Self.ms(Self.quantile(main, 0.99)))
        XCTAssertEqual(left.surface.scrollPosition, right.surface.scrollPosition, "2 面は同じ位置")
      }
      load?.invalidate()
      load = nil
    }
    let ticks = driver.ticks(right.surface.placed.id)
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    let wakes = driver.ticks(right.surface.placed.id) - ticks
    print("PERF-FRAMES 1MB pr side idle-wakes/s", wakes)
    XCTAssertEqual(wakes, 0, "止まっている間は描画スレッドを起こさない")
  }

  func measurePointerMoves() throws {
    let old = try open(
      Self.swiftSource(bytes: 1_000_000).replacingOccurrences(of: "Item", with: "Old"))
    let source = DocumentRowSource(old.document)
    let opened = try attach(
      Self.swiftSource(bytes: 1_000_000), pointer: Self.pointerSpot)
    let surface = opened.surface
    surface.setPresentation(
      Self.pullRequestPresentation(columns: 2),
      rows:
        Self.pullRequestInlineRows(lineCount: opened.document.text.lineCount, source: source))
    surface.isEditable = false
    surface.scroll(to: RowPosition(line: opened.document.text.lineCount / 2))
    waitUntilIdle(surface)
    let window = try XCTUnwrap(surface.placed.view.window as? PointerWindow)
    var points: [CGPoint] = []
    var y: CGFloat = 40
    var step: CGFloat = 3
    while points.count < Int(3 / 0.0057) {
      points.append(CGPoint(x: Self.pointerSpot.x, y: y))
      if y + step > 560 || y + step < 40 { step = -step }
      y += step
    }
    reset(surface)
    let moves = movePointer(surface, window, through: points)
    waitUntilIdle(surface)
    let label = "1MB wrapped pr pointer"
    report(label, "moves", totals(surface))
    let changed = moves.filter(\.changed).map(\.cpu).sorted()
    let same = moves.filter { !$0.changed }.map(\.cpu).sorted()
    let all = moves.map(\.cpu).sorted()
    print(
      "PERF-FRAMES", label, "move main CPU p50", Self.ms(Self.quantile(all, 0.5)), "p99",
      Self.ms(Self.quantile(all, 0.99)), "/ row changed", changed.count, "p50",
      Self.ms(Self.quantile(changed, 0.5)), "p99", Self.ms(Self.quantile(changed, 0.99)),
      "/ same row", same.count, "p50", Self.ms(Self.quantile(same, 0.5)), "p99",
      Self.ms(Self.quantile(same, 0.99)))
    XCTAssertGreaterThan(changed.count, 0, "前提: ポインタの下の行が変わった")
    XCTAssertLessThanOrEqual(Self.quantile(all, 0.99), 1, "ポインタの移動 1 回の main の仕事")
  }

  struct PointerMove {
    var cpu: Double
    var changed: Bool
  }

  func movePointer(
    _ surface: MetalTextSurface, _ window: PointerWindow, through points: [CGPoint]
  ) -> [PointerMove] {
    let done = DispatchSemaphore(value: 0)
    let target = Transfer(value: surface)
    let windowTarget = Transfer(value: window)
    let moves = OSAllocatedUnfairLock(initialState: [PointerMove]())
    let thread = Thread {
      let start = CACurrentMediaTime()
      for (k, point) in points.enumerated() {
        while CACurrentMediaTime() < start + Double(k) * 0.0057 { usleep(200) }
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            let surface = target.value
            let window = windowTarget.value
            let windowPoint = surface.placed.view.convert(point, to: nil)
            window.pointer = windowPoint
            guard
              let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: windowPoint, modifierFlags: [],
                timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0)
            else { return }
            let before = surface.leadingMarkHover?.row
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            surface.placed.view.mouseMoved(with: event)
            let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
            let changed = surface.leadingMarkHover?.row != before
            moves.withLock { $0.append(PointerMove(cpu: cpu, changed: changed)) }
          }
        }
      }
      done.signal()
    }
    thread.qualityOfService = .userInteractive
    thread.start()
    while done.wait(timeout: .now()) == .timedOut {
      RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    return moves.withLock { $0 }
  }

  func measurePullRequestFieldTyping() throws {
    let old = try open(
      Self.swiftSource(bytes: 1_000_000).replacingOccurrences(of: "Item", with: "Old"))
    let source = DocumentRowSource(old.document)
    let opened = try attach(Self.swiftSource(bytes: 1_000_000))
    let surface = opened.surface
    let field = ZoneTextField(id: "perf-reply", style: ThreadZone.fieldStyle())
    let thread = ThreadZone(comment: "打つ返信。", field: field)
    thread.surface = surface
    let lineCount = opened.document.text.lineCount
    let middle = lineCount / 2 / 8 * 8 + 2
    var rows = Self.pullRequestInlineRows(lineCount: lineCount, source: source)
    rows.insertions.insert(
      RowInsertion(line: middle, content: .zone(thread)),
      at: rows.insertions.firstIndex { $0.line > middle } ?? rows.insertions.count)
    surface.setPresentation(Self.pullRequestPresentation(columns: 2), rows: rows)
    surface.isEditable = false
    surface.updateFocus(true)
    surface.focus(field)
    surface.reveal(
      NSRange(location: opened.document.text.lineStart(middle), length: 0), policy: .center)
    gateFieldStrokes(surface, label: "zone-field 1MB wrapped pr")
    XCTAssertEqual(field.text.length, 120, "打鍵は入力欄に入る")
  }

  static func hunk(ofPeriod period: Int) -> Int? {
    period % 4 == 3 ? nil : period / 4
  }

  static func threaded(_ period: Int) -> Bool { period % 125 == 1 }

  static func pullRequestPresentation(columns: Int) -> SurfacePresentation {
    var presentation = diffPresentation(columns: columns)
    presentation.lineOverrides = [
      LineOverride(background: threadGround),
      LineOverride(background: draftGround, markColor: .systemPurple),
    ]
    presentation.leadingMark = pullRequestMark
    return presentation
  }

  static let threadGround = NSColor(srgbRed: 0.56, green: 0.41, blue: 0.94, alpha: 0.14)
  static let draftGround = NSColor(srgbRed: 0.56, green: 0.41, blue: 0.94, alpha: 0.22)

  static let pullRequestMark = LeadingMark(
    width: 24, lineWidth: 3,
    lineColor: NSColor(srgbRed: 0.56, green: 0.41, blue: 0.94, alpha: 0.55),
    size: CGSize(width: 16, height: 16),
    image: plusImage(size: 16, ground: .systemPurple, glyph: .white), dragOverride: 1)

  static func plusImage(size: CGFloat, ground: NSColor?, glyph: NSColor) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
      if let ground {
        ground.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
      }
      let path = NSBezierPath()
      path.move(to: CGPoint(x: rect.midX, y: rect.minY + 3))
      path.line(to: CGPoint(x: rect.midX, y: rect.maxY - 3))
      path.move(to: CGPoint(x: rect.minX + 3, y: rect.midY))
      path.line(to: CGPoint(x: rect.maxX - 3, y: rect.midY))
      path.lineWidth = 1.5
      glyph.setStroke()
      path.stroke()
      return true
    }
  }

  static func pullRequestInlineRows(
    lineCount: Int, source: DocumentRowSource, oneHunk: Bool = false
  ) -> SurfaceRows {
    var insertions: [RowInsertion] = []
    var spans: [LineSpan] = []
    var old = 0
    let last = source.rowSourceContent.text.lineCount - 1
    for (period, start) in stride(from: 0, to: lineCount - 8, by: 8).enumerated() {
      let group = oneHunk ? 0 : hunk(ofPeriod: period)
      if threaded(period) {
        spans.append(
          LineSpan(line: start, otherNumber: old + 1, markGroup: group, override: 0))
        spans.append(LineSpan(line: start + 1, otherNumber: old + 2, markGroup: group))
        insertions.append(
          RowInsertion(
            line: start + 1,
            content: .zone(ThreadZone(comment: "スレッド \(period) の本文。幅で折り返す。"))))
      } else {
        spans.append(LineSpan(line: start, otherNumber: old + 1, markGroup: group))
      }
      old += 6
      let removed = (0..<3).map {
        InsertedLine(line: min(old + $0, last), style: 1, markGroup: group)
      }
      insertions.append(RowInsertion(line: start + 6, content: .lines(removed)))
      old += 3
      spans.append(LineSpan(line: start + 6, style: 0, markGroup: group))
    }
    return SurfaceRows(insertions: insertions, spans: spans, sources: [source])
  }

  static func pullRequestSideRows(lineCount: Int) -> (left: SurfaceRows, right: SurfaceRows) {
    let pads = (0..<3).map { _ in InsertedLine(style: 2) }
    var left = SurfaceRows()
    var right = SurfaceRows()
    for (period, start) in stride(from: 0, to: lineCount - 12, by: 12).enumerated() {
      let group = hunk(ofPeriod: period)
      let pad = RowInsertion(line: start + 6, content: .lines(pads))
      if threaded(period) {
        let zone = ThreadZone(comment: "スレッド \(period) の本文。幅で折り返す。")
        right.spans.append(LineSpan(line: start, markGroup: group, override: 0))
        right.spans.append(LineSpan(line: start + 1, markGroup: group))
        right.insertions.append(RowInsertion(line: start + 1, content: .zone(zone)))
        left.insertions.append(RowInsertion(line: start + 1, content: .gap(zone)))
      } else {
        right.spans.append(LineSpan(line: start, markGroup: group))
      }
      left.spans.append(LineSpan(line: start, markGroup: group))
      if period % 2 == 0 { right.insertions.append(pad) } else { left.insertions.append(pad) }
    }
    return (left, right)
  }
}
