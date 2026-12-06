import AppKit
import Darwin
import XCTest

@testable import Orbe

/// macOS 26 CI で断続失敗する空き余白クリックテストの一時診断記録。失敗時にのみ出力する。
@MainActor
final class EmptyListClickDiagnostics {
  private static let maxQueueEntriesPerClick = 32
  private static let maxStackFrames = 15

  private let model: WorktreePaletteModel
  private let window: NSWindow
  private let content: NSView
  private var monitor: Any?
  private var lines: [String] = []
  private var printedLineCount = 0
  private var hasFailed = false
  private var totalEvents = 0
  private var recentEvents: [String] = []
  private var recentResponders: [String] = []
  private var recentQueueCalls: [String] = []
  private var droppedQueueCalls = 0
  private var stopped = false

  init(model: WorktreePaletteModel, window: NSWindow, content: NSView) {
    (self.model, self.window, self.content) = (model, window, content)
    let handler: (NSEvent) -> NSEvent? = { [weak self] event in
      MainActor.assumeIsolated { self?.record(event) }
      return event
    }
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseUp], handler: handler)
    (window as? OrbeWindow)?.onFirstResponderChange = { [weak self] in
      self?.recentResponders.append(Self.typeName($0))
    }
    AppKitEventQueueHook.install(
      onNext: { [weak self] entry in
        MainActor.assumeIsolated { self?.appendQueueCall(Self.formatNext(entry)) }
      },
      onDiscard: { [weak self] mask, before, stack in
        MainActor.assumeIsolated {
          self?.appendQueueCall(Self.formatDiscard(mask: mask, before: before, stack: stack))
        }
      },
      onPost: { [weak self] event, atStart, peek in
        MainActor.assumeIsolated {
          self?.appendQueueCall(Self.formatPost(event: event, atStart: atStart, peek: peek))
        }
      })
  }

  /// フックとモニターを解除し、失敗があった場合は未出力の後続トレース（#3・#4 等）を標準出力へ出す。
  func finish(failed: Bool = false) {
    let shouldDump = hasFailed || failed
    stop()
    guard shouldDump else { return }
    if printedLineCount == 0 {
      emitStdout(summary())
      printedLineCount = lines.count
    } else if printedLineCount < lines.count {
      let tail =
        (["--- click diag tail (totalEv=\(totalEvents)) ---"] + lines[printedLineCount...])
        .joined(separator: "\n")
      emitStdout(tail)
      printedLineCount = lines.count
    }
  }

  func stop() {
    guard !stopped else { return }
    stopped = true
    AppKitEventQueueHook.uninstall()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    (window as? OrbeWindow)?.onFirstResponderChange = nil
  }

  func recordNote(_ label: String, frame: NSRect) {
    lines.append("[\(label)] frame=\(Self.rect(frame)) \(snapshot(point: nil))")
  }

  func recordClick(_ label: String, at point: NSPoint, perform: () -> Void) {
    if !recentEvents.isEmpty { lines.append("[\(label) strayEvents] \(recentEvents)") }
    resetRecent()
    lines.append("[\(label) before] pt=\(Self.point(point)) \(snapshot(point: point))")
    AppKitEventQueueHook.withTracing(perform)
    let pending = NSApp.nextEvent(
      matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false
    ).map(Self.formatRawEvent)
    lines.append("[\(label) after] pt=\(Self.point(point)) \(snapshot(point: point))")
    lines.append(
      "[\(label) ev(\(recentEvents.count))] \(recentEvents)"
        + " frSeq=\(recentResponders) pendingUp=\(pending ?? "nil")")
    let dropNote = droppedQueueCalls > 0 ? " dropped=\(droppedQueueCalls)" : ""
    lines.append("[\(label) queue(\(recentQueueCalls.count)\(dropNote))]")
    for entry in recentQueueCalls { lines.append("  \(entry)") }
    resetRecent()
  }

  func assertReturnedToList(
    _ label: String, extraFlush: () -> Void, _ reason: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let pane = model.activePane
    guard pane != .list else { return }
    hasFailed = true
    let tok = model.focusToken
    resetRecent()
    AppKitEventQueueHook.withTracing(extraFlush)
    lines.append(
      "[\(label) extraFlush] pane=\(pane)->\(model.activePane)"
        + " tok=\(tok)->\(model.focusToken) fr=\(Self.typeName(window.firstResponder))"
        + " ev=\(recentEvents) frSeq=\(recentResponders) queue(\(recentQueueCalls.count))")
    for entry in recentQueueCalls { lines.append("  \(entry)") }
    let report = summary()
    emitStdout(report)
    printedLineCount = lines.count
    XCTAssertEqual(pane, .list, "\(reason)\n\(report)", file: file, line: line)
  }

  func summary() -> String {
    let os = ProcessInfo.processInfo.operatingSystemVersionString
    let dbl = String(format: "%.3f", NSEvent.doubleClickInterval)
    let head =
      "--- click diag (os=\(os), dbl=\(dbl)s, totalEv=\(totalEvents),"
      + " nextHook=\(AppKitEventQueueHook.installedNextSelectorName)) ---"
    return ([head] + lines).joined(separator: "\n")
  }

  private func emitStdout(_ text: String) {
    print(text)
    fflush(stdout)
  }

  private func resetRecent() {
    (recentEvents, recentResponders, recentQueueCalls) = ([], [], [])
    droppedQueueCalls = 0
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
    return "\(Self.eventKind(e.type))(loc=\(Self.rawPoint(e.locationInWindow)),"
      + "win=\(e.windowNumber),clicks=\(e.clickCount),num=\(e.eventNumber),ts=\(ts),"
      + "fr=\(Self.typeName(window.firstResponder)),pane=\(model.activePane),"
      + "tok=\(model.focusToken),afmHit=\(hitAFM.map(String.init) ?? "nil"),"
      + "afmRoot=\(content.acceptsFirstMouse(for: e)))"
  }

  private func snapshot(point: NSPoint?) -> String {
    let scrolls = Self.allScrollViews(in: content).map { s in
      let addr = Unmanaged.passUnretained(s).toOpaque()
      let doc = s.documentView.map { Self.rect($0.frame) } ?? "nil"
      return "\(addr):\(Self.rect(s.convert(s.bounds, to: nil)))/doc=\(doc)"
    }
    let card = content.subviews.first.map { Self.rect($0.convert($0.bounds, to: nil)) } ?? "nil"
    let hit = point.map { p in
      content.hitTest(p).map { "\(Self.typeName($0))@\(Self.rect($0.convert($0.bounds, to: nil)))" }
        ?? "nil"
    }
    return "winF=\(Self.rect(window.frame)) winNum=\(window.windowNumber)"
      + " vis=\(window.isVisible) key=\(window.isKeyWindow) cardF=\(card)"
      + " pane=\(model.activePane) tok=\(model.focusToken) sel=\(model.selected)"
      + " items=\(model.items.count) fr=\(Self.typeName(window.firstResponder))"
      + " scrolls(\(scrolls.count))=\(scrolls)\(hit.map { " hit=\($0)" } ?? "")"
  }

  private static func formatNext(_ entry: AppKitEventQueueHook.NextCall) -> String {
    let exp = formatExpiration(entry.expiration, calledAt: entry.calledAt)
    let ret = entry.returned.map(formatRawEvent) ?? "nil"
    let frames = entry.stack.prefix(maxStackFrames).joined(separator: "\n    ")
    return "nextEvent(mask=0x\(String(entry.mask, radix: 16)),exp=\(exp),"
      + "mode=\(entry.mode ?? "nil"),deq=\(entry.dequeue)) -> \(ret)\n    \(frames)"
  }

  private static func formatDiscard(mask: UInt64, before: NSEvent?, stack: [String]) -> String {
    let b = before.map {
      "\(eventKind($0.type))(num=\($0.eventNumber),ts=\(String(format: "%.6f", $0.timestamp)))"
    }
    let frames = stack.prefix(maxStackFrames).joined(separator: "\n    ")
    return "discardEvents(mask=0x\(String(mask, radix: 16)),before=\(b ?? "nil"))\n    \(frames)"
  }

  private static func formatPost(event: NSEvent, atStart: Bool, peek: NSEvent?) -> String {
    let peekStr = event.type == .leftMouseUp ? (peek.map(formatRawEvent) ?? "nil") : "skip"
    return "postEvent(\(formatRawEvent(event)),atStart=\(atStart)) peekUp=\(peekStr)"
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

/// `NSApplication` のイベントキュー操作 3 メソッドを対象テストのクリック実行中だけ一時フックする。
private enum AppKitEventQueueHook {
  struct NextCall {
    let mask: UInt64
    let expiration: Date?
    let calledAt: Date
    let mode: String?
    let dequeue: Bool
    let returned: NSEvent?
    let stack: [String]
  }

  private struct Swizzle {
    let method: Method
    let original: IMP
    let installed: IMP

    func restore() {
      _ = method_setImplementation(method, original)
      imp_removeBlock(installed)
    }
  }

  private typealias NextFn =
    @convention(c) (AnyObject, Selector, UInt64, NSDate?, NSString?, Bool) -> NSEvent?
  private typealias NextBlock =
    @convention(block) (AnyObject, UInt64, NSDate?, NSString?, Bool) -> NSEvent?
  private typealias DiscardFn = @convention(c) (AnyObject, Selector, UInt64, NSEvent?) -> Void
  private typealias PostFn = @convention(c) (AnyObject, Selector, NSEvent, Bool) -> Void

  private nonisolated(unsafe) static var installed = false
  private nonisolated(unsafe) static var isTracing = false
  private nonisolated(unsafe) static var isInsideHook = false
  private nonisolated(unsafe) static var nextSwizzle: Swizzle?
  private nonisolated(unsafe) static var discardSwizzle: Swizzle?
  private nonisolated(unsafe) static var postSwizzle: Swizzle?
  private nonisolated(unsafe) static var nextSelector: Selector?
  private(set) nonisolated(unsafe) static var installedNextSelectorName = "none"

  private nonisolated(unsafe) static var onNext: ((NextCall) -> Void)?
  private nonisolated(unsafe) static var onDiscard: ((UInt64, NSEvent?, [String]) -> Void)?
  private nonisolated(unsafe) static var onPost: ((NSEvent, Bool, NSEvent?) -> Void)?

  static func withTracing(_ body: () -> Void) {
    let previous = isTracing
    isTracing = true
    defer { isTracing = previous }
    body()
  }

  static func install(
    onNext: @escaping (NextCall) -> Void,
    onDiscard: @escaping (UInt64, NSEvent?, [String]) -> Void,
    onPost: @escaping (NSEvent, Bool, NSEvent?) -> Void
  ) {
    uninstall()
    self.onNext = onNext
    self.onDiscard = onDiscard
    self.onPost = onPost
    installNext()
    installDiscard()
    installPost()
    installed = true
  }

  static func uninstall() {
    isTracing = false
    isInsideHook = false
    onNext = nil
    onDiscard = nil
    onPost = nil
    guard installed else { return }
    postSwizzle?.restore()
    discardSwizzle?.restore()
    nextSwizzle?.restore()
    (postSwizzle, discardSwizzle, nextSwizzle) = (nil, nil, nil)
    nextSelector = nil
    installed = false
  }

  private static func installNext() {
    let privateSel = NSSelectorFromString("_nextEventMatchingEventMask:untilDate:inMode:dequeue:")
    let publicSel = #selector(NSApplication.nextEvent(matching:until:inMode:dequeue:))
    let (sel, method): (Selector, Method?) =
      if let m = class_getInstanceMethod(NSApplication.self, privateSel) {
        (privateSel, m)
      } else {
        (publicSel, class_getInstanceMethod(NSApplication.self, publicSel))
      }
    guard let method else {
      installedNextSelectorName = "missing"
      return
    }
    let original = method_getImplementation(method)
    nextSelector = sel
    installedNextSelectorName = NSStringFromSelector(sel)
    let block: NextBlock = { obj, mask, exp, mode, deq in
      let calledAt = Date()
      let event = unsafeBitCast(original, to: NextFn.self)(obj, sel, mask, exp, mode, deq)
      guard Thread.isMainThread, isTracing, !isInsideHook else { return event }
      isInsideHook = true
      defer { isInsideHook = false }
      let call = NextCall(
        mask: mask, expiration: exp as Date?, calledAt: calledAt, mode: mode as String?,
        dequeue: deq, returned: event, stack: Array(Thread.callStackSymbols.prefix(15)))
      onNext?(call)
      return event
    }
    let imp = imp_implementationWithBlock(block)
    let previous = method_setImplementation(method, imp)
    nextSwizzle = Swizzle(method: method, original: previous, installed: imp)
  }

  private static func installDiscard() {
    let sel = #selector(NSApplication.discardEvents(matching:before:))
    guard let method = class_getInstanceMethod(NSApplication.self, sel) else { return }
    let original = method_getImplementation(method)
    let block: @convention(block) (AnyObject, UInt64, NSEvent?) -> Void = { obj, mask, before in
      if Thread.isMainThread, isTracing, !isInsideHook {
        isInsideHook = true
        onDiscard?(mask, before, Array(Thread.callStackSymbols.prefix(15)))
        isInsideHook = false
      }
      unsafeBitCast(original, to: DiscardFn.self)(obj, sel, mask, before)
    }
    let imp = imp_implementationWithBlock(block)
    let previous = method_setImplementation(method, imp)
    discardSwizzle = Swizzle(method: method, original: previous, installed: imp)
  }

  private static func installPost() {
    let sel = #selector(NSApplication.postEvent(_:atStart:))
    guard let method = class_getInstanceMethod(NSApplication.self, sel) else { return }
    let original = method_getImplementation(method)
    let nextOriginal = nextSwizzle?.original
    let nSel = nextSelector
    let block: @convention(block) (AnyObject, NSEvent, Bool) -> Void = { obj, event, atStart in
      unsafeBitCast(original, to: PostFn.self)(obj, sel, event, atStart)
      guard Thread.isMainThread, isTracing, !isInsideHook else { return }
      isInsideHook = true
      defer { isInsideHook = false }
      var peek: NSEvent?
      if event.type == .leftMouseUp, let nextOriginal, let nSel {
        peek = unsafeBitCast(nextOriginal, to: NextFn.self)(
          obj, nSel, NSEvent.EventTypeMask.leftMouseUp.rawValue,
          Date.distantPast as NSDate, RunLoop.Mode.default.rawValue as NSString, false)
      }
      onPost?(event, atStart, peek)
    }
    let imp = imp_implementationWithBlock(block)
    let previous = method_setImplementation(method, imp)
    postSwizzle = Swizzle(method: method, original: previous, installed: imp)
  }
}
