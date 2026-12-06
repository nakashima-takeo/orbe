import AppKit
import Darwin
import XCTest

@testable import Orbe

/// macOS 26 CI で断続失敗するクリック配送の一時診断記録。全出力行に `[DIAG593]` を付与する。
@MainActor
final class EmptyListClickDiagnostics {
  static let prefix = "[DIAG593]"
  private static let maxQueueEntriesPerClick = 32

  struct ClickRecord {
    let eventCount: Int
    let paneAfter: WorktreePalettePane
    let tokBefore: Int
    let tokAfter: Int
    let nextCount: Int
    let discardCount: Int
    let postCount: Int
    let pendingUp: String
    let queueLines: [String]
    let summaryLine: String
    let detailLines: [String]
  }

  private let tag: String
  private let model: WorktreePaletteModel?
  private let window: NSWindow
  private let content: NSView
  private let stackLimit: Int
  private let emitSummaryOnFinish: Bool
  private let ownsHook: Bool
  private var monitor: Any?
  private var lines: [String] = []
  private var records: [ClickRecord] = []
  private var printedDetail = false
  private var printedLineCount = 0
  private var hasFailed = false
  private var totalEvents = 0
  private var recentEvents: [String] = []
  private var recentResponders: [String] = []
  private var recentQueueCalls: [String] = []
  private var recentNextCount = 0
  private var recentDiscardCount = 0
  private var recentPostCount = 0
  private var droppedQueueCalls = 0
  private var stopped = false

  init(
    tag: String, model: WorktreePaletteModel?, window: NSWindow, content: NSView,
    stackLimit: Int = 15, emitSummaryOnFinish: Bool = true, installHook: Bool = true
  ) {
    self.tag = tag
    self.model = model
    self.window = window
    self.content = content
    self.stackLimit = stackLimit
    self.emitSummaryOnFinish = emitSummaryOnFinish
    self.ownsHook = installHook
    let handler: (NSEvent) -> NSEvent? = { [weak self] event in
      MainActor.assumeIsolated { self?.record(event) }
      return event
    }
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseUp], handler: handler)
    (window as? OrbeWindow)?.onFirstResponderChange = { [weak self] in
      self?.recentResponders.append(Self.typeName($0))
    }
    if installHook { attachToQueueHook() }
  }

  /// 既存インストール済み `AppKitEventQueueHook` のコールバックをこのインスタンスへ差し替える。
  func attachToQueueHook() {
    AppKitEventQueueHook.install(
      onNext: { [weak self] entry in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.recentNextCount += 1
          self.appendQueueCall(Self.formatNext(entry, stackLimit: self.stackLimit))
        }
      },
      onDiscard: { [weak self] mask, before, stack in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.recentDiscardCount += 1
          self.appendQueueCall(
            Self.formatDiscard(
              mask: mask, before: before, stack: stack, stackLimit: self.stackLimit))
        }
      },
      onPost: { [weak self] event, atStart in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.recentPostCount += 1
          self.appendQueueCall("postEvent(\(Self.formatRawEvent(event)),atStart=\(atStart))")
        }
      })
  }

  /// 成否問わず 1 行サマリを出し、失敗または `ev != 2` があれば詳細を出力した上でフックを解除する。
  func finish(failed: Bool = false) {
    let anyAbnormal = hasFailed || failed || records.contains { $0.eventCount != 2 }
    stop()
    if emitSummaryOnFinish {
      for rec in records { Self.emit(rec.summaryLine) }
    }
    guard anyAbnormal else { return }
    if !printedDetail {
      Self.emit(summary())
      printedDetail = true
      printedLineCount = lines.count
    } else if printedLineCount < lines.count {
      let tail =
        (["--- \(tag) diag tail (totalEv=\(totalEvents)) ---"] + lines[printedLineCount...])
        .joined(separator: "\n")
      Self.emit(tail)
      printedLineCount = lines.count
    }
  }

  func stop() {
    guard !stopped else { return }
    stopped = true
    if ownsHook { AppKitEventQueueHook.uninstall() } else { AppKitEventQueueHook.clearCallbacks() }
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    (window as? OrbeWindow)?.onFirstResponderChange = nil
  }

  func recordNote(_ label: String, frame: NSRect) {
    lines.append("[\(tag) \(label)] frame=\(Self.rect(frame)) \(snapshot(point: nil))")
  }

  @discardableResult
  func recordClick(_ label: String, at point: NSPoint, perform: () -> Void) -> ClickRecord {
    if !recentEvents.isEmpty { lines.append("[\(tag) \(label) strayEvents] \(recentEvents)") }
    resetRecent()
    let (paneBefore, tokBefore) = (model?.activePane ?? .list, model?.focusToken ?? -1)
    let (frBefore, hitBefore) = (Self.typeName(window.firstResponder), formatHit(point))
    let beforeLine = "[\(tag) \(label) before] pt=\(Self.point(point)) \(snapshot(point: point))"
    AppKitEventQueueHook.withTracing(perform)
    let pending =
      NSApp.nextEvent(
        matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false
      ).map(Self.formatRawEvent) ?? "nil"
    let (paneAfter, tokAfter) = (model?.activePane ?? .list, model?.focusToken ?? -1)
    let frAfter = Self.typeName(window.firstResponder)
    let afterLine = "[\(tag) \(label) after] pt=\(Self.point(point)) \(snapshot(point: point))"
    let evLine =
      "[\(tag) \(label) ev(\(recentEvents.count))] \(recentEvents)"
      + " frSeq=\(recentResponders) pendingUp=\(pending)"
    let dropNote = droppedQueueCalls > 0 ? " dropped=\(droppedQueueCalls)" : ""
    let qHead =
      "[\(tag) \(label) queue(post=\(recentPostCount),next=\(recentNextCount),"
      + "disc=\(recentDiscardCount)\(dropNote))]"
    let detail = [beforeLine, afterLine, evLine, qHead] + recentQueueCalls.map { "  \($0)" }
    let summaryLine =
      "summary \(tag) \(label): ev=\(recentEvents.count) tok=\(tokBefore)->\(tokAfter)"
      + " pane=\(paneBefore)->\(paneAfter) post=\(recentPostCount) next=\(recentNextCount)"
      + " disc=\(recentDiscardCount) hit=\(hitBefore) fr=\(frBefore)->\(frAfter)"
      + " frSeq=\(recentResponders) pendingUp=\(pending)"
    let rec = ClickRecord(
      eventCount: recentEvents.count, paneAfter: paneAfter, tokBefore: tokBefore,
      tokAfter: tokAfter, nextCount: recentNextCount, discardCount: recentDiscardCount,
      postCount: recentPostCount, pendingUp: pending, queueLines: recentQueueCalls,
      summaryLine: summaryLine, detailLines: detail)
    records.append(rec)
    lines.append(contentsOf: detail)
    resetRecent()
    return rec
  }

  func assertReturnedToList(
    _ label: String, extraFlush: () -> Void, _ reason: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard let model else { return }
    let pane = model.activePane
    guard pane != .list else { return }
    hasFailed = true
    let tok = model.focusToken
    resetRecent()
    AppKitEventQueueHook.withTracing(extraFlush)
    lines.append(
      "[\(tag) \(label) extraFlush] pane=\(pane)->\(model.activePane)"
        + " tok=\(tok)->\(model.focusToken) fr=\(Self.typeName(window.firstResponder))"
        + " ev=\(recentEvents) frSeq=\(recentResponders)"
        + " queue(next=\(recentNextCount),disc=\(recentDiscardCount))")
    for entry in recentQueueCalls { lines.append("  \(entry)") }
    let report = summary()
    Self.emit(report)
    printedDetail = true
    printedLineCount = lines.count
    XCTAssertEqual(pane, .list, "\(reason)\n\(report)", file: file, line: line)
  }

  func summary() -> String {
    let os = ProcessInfo.processInfo.operatingSystemVersionString
    let dbl = String(format: "%.3f", NSEvent.doubleClickInterval)
    let head =
      "--- \(tag) diag (os=\(os), dbl=\(dbl)s, totalEv=\(totalEvents),"
      + " nextHook=\(AppKitEventQueueHook.installedNextSelectorName)) ---"
    return ([head] + lines).joined(separator: "\n")
  }

  static func emit(_ text: String) {
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      print("\(prefix) \(line)")
    }
    fflush(stdout)
  }

  private func resetRecent() {
    (recentEvents, recentResponders, recentQueueCalls) = ([], [], [])
    (recentNextCount, recentDiscardCount, recentPostCount, droppedQueueCalls) = (0, 0, 0, 0)
  }

  private func appendQueueCall(_ line: String) {
    if recentQueueCalls.count < Self.maxQueueEntriesPerClick {
      recentQueueCalls.append(line)
    } else {
      droppedQueueCalls += 1
    }
  }

  private func record(_ event: NSEvent) {
    totalEvents += 1
    recentEvents.append(formatMonitoredEvent(event))
  }

  private func formatMonitoredEvent(_ e: NSEvent) -> String {
    let hitAFM = content.hitTest(e.locationInWindow)?.acceptsFirstMouse(for: e)
    let ts = String(format: "%.6f", e.timestamp)
    let paneStr = model.map { "\($0.activePane)" } ?? "-"
    let tokStr = model.map { "\($0.focusToken)" } ?? "-"
    return "\(Self.eventKind(e.type))(loc=\(Self.rawPoint(e.locationInWindow)),"
      + "win=\(e.windowNumber),clicks=\(e.clickCount),num=\(e.eventNumber),ts=\(ts),"
      + "fr=\(Self.typeName(window.firstResponder)),pane=\(paneStr),tok=\(tokStr),"
      + "afmHit=\(hitAFM.map(String.init) ?? "nil"),"
      + "afmRoot=\(content.acceptsFirstMouse(for: e)))"
  }

  private func formatHit(_ p: NSPoint) -> String {
    content.hitTest(p).map { "\(Self.typeName($0))@\(Self.rect($0.convert($0.bounds, to: nil)))" }
      ?? "nil"
  }

  private func snapshot(point: NSPoint?) -> String {
    let scrolls = Self.allScrollViews(in: content).map { s in
      let addr = Unmanaged.passUnretained(s).toOpaque()
      let doc = s.documentView.map { Self.rect($0.frame) } ?? "nil"
      return "\(addr):\(Self.rect(s.convert(s.bounds, to: nil)))/doc=\(doc)"
    }
    let card = content.subviews.first.map { Self.rect($0.convert($0.bounds, to: nil)) } ?? "nil"
    let modelPart =
      model.map {
        " pane=\($0.activePane) tok=\($0.focusToken) sel=\($0.selected) items=\($0.items.count)"
      } ?? ""
    return "winF=\(Self.rect(window.frame)) winNum=\(window.windowNumber)"
      + " vis=\(window.isVisible) key=\(window.isKeyWindow) cardF=\(card)\(modelPart)"
      + " fr=\(Self.typeName(window.firstResponder)) scrolls(\(scrolls.count))=\(scrolls)"
      + (point.map { " hit=\(formatHit($0))" } ?? "")
  }

  private static func formatNext(_ entry: AppKitEventQueueHook.NextCall, stackLimit: Int) -> String
  {
    let exp = formatExpiration(entry.expiration, calledAt: entry.calledAt)
    let ret = entry.returned.map(formatRawEvent) ?? "nil"
    let frames = entry.stack.prefix(stackLimit).joined(separator: "\n    ")
    return "nextEvent(via=\(entry.via),mask=0x\(String(entry.mask, radix: 16)),exp=\(exp),"
      + "mode=\(entry.mode ?? "nil"),deq=\(entry.dequeue)) -> \(ret)\n    \(frames)"
  }

  private static func formatDiscard(
    mask: UInt64, before: NSEvent?, stack: [String], stackLimit: Int
  ) -> String {
    let b = before.map {
      "\(eventKind($0.type))(num=\($0.eventNumber),ts=\(String(format: "%.6f", $0.timestamp)))"
    }
    let frames = stack.prefix(stackLimit).joined(separator: "\n    ")
    return "discardEvents(mask=0x\(String(mask, radix: 16)),before=\(b ?? "nil"))\n    \(frames)"
  }

  private static func formatRawEvent(_ e: NSEvent) -> String {
    let ts = String(format: "%.6f", e.timestamp)
    return "\(eventKind(e.type))(loc=\(rawPoint(e.locationInWindow)),"
      + "win=\(e.windowNumber),num=\(e.eventNumber),ts=\(ts))"
  }

  private static func formatExpiration(_ exp: Date?, calledAt: Date) -> String {
    guard let exp else { return "nil" }
    if exp.timeIntervalSince(.distantPast) < 1 { return "distantPast" }
    if Date.distantFuture.timeIntervalSince(exp) < 1 { return "distantFuture" }
    return String(format: "now%+.6fs", exp.timeIntervalSince(calledAt))
  }

  private static func eventKind(_ type: NSEvent.EventType) -> String {
    switch type {
    case .leftMouseDown: "leftMouseDown(1)"
    case .leftMouseUp: "leftMouseUp(2)"
    case .leftMouseDragged: "leftMouseDragged(6)"
    case .mouseMoved: "mouseMoved(5)"
    case .keyDown: "keyDown(10)"
    default: "raw(\(type.rawValue))"
    }
  }

  private static func allScrollViews(in root: NSView) -> [NSScrollView] {
    ((root as? NSScrollView).map { [$0] } ?? []) + root.subviews.flatMap(allScrollViews)
  }

  private static func typeName(_ o: AnyObject?) -> String {
    o.map { String(describing: Swift.type(of: $0)) } ?? "nil"
  }

  private static func rawPoint(_ p: NSPoint) -> String { "(\(p.x),\(p.y))" }
  private static func point(_ p: NSPoint) -> String { String(format: "(%.1f,%.1f)", p.x, p.y) }
  private static func rect(_ r: NSRect) -> String {
    String(format: "(%.1f,%.1f,%.1f,%.1f)", r.origin.x, r.origin.y, r.size.width, r.size.height)
  }
}
