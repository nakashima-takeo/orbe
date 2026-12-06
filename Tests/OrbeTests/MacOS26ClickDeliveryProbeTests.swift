import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// macOS 26 CI のクリック `leftMouseUp` 消失原因を 1 ランで切り分ける一時プローブテスト（必ず通過）。
@MainActor
final class MacOS26ClickDeliveryProbeTests: PaletteCardWindowTestCase {
  private static let iterations = 10
  private static let maxAbnormalDetails = 2

  func testDiagMacOS26ClickDeliveryProbe() {
    let initialIMPs = AppKitEventQueueHook.currentIMPs()
    addTeardownBlock { MainActor.assumeIsolated { AppKitEventQueueHook.uninstall() } }

    let os = ProcessInfo.processInfo.operatingSystemVersionString
    EmptyListClickDiagnostics.emit("=== probe start (os=\(os)) ===")

    probeEmptyListLoop()
    probeFilterSpaceLoop()
    probeTextComponents()
    probeControlListPaneLoop()

    AppKitEventQueueHook.uninstall()
    let restoredAfterStop = AppKitEventQueueHook.currentIMPs() == initialIMPs
    EmptyListClickDiagnostics.emit(
      "c. stop IMP restored=\(restoredAfterStop) hook=\(AppKitEventQueueHook.installedNextSelectorName)"
    )

    probePostStopFilterSpaceLoop()

    let finalRestored = AppKitEventQueueHook.currentIMPs() == initialIMPs
    EmptyListClickDiagnostics.emit("=== probe end (finalRestored=\(finalRestored)) ===")
  }

  private func mountCard(_ model: WorktreePaletteModel) -> (NSWindow, NSView)? {
    let window = host(
      NSHostingView(rootView: WorktreePaletteCard(model: model, maxHeight: 580).frame(width: 768)),
      size: NSSize(width: 800, height: 580))
    _ = waitUntil(5) { window.firstResponder is NSTextView }
    placeOffscreen(window)
    guard let content = window.contentView else { return nil }
    return (window, content)
  }

  private func typeText(_ text: String, into window: NSWindow) {
    for ch in text { send(0, String(ch), to: window) }
  }

  private func firstScroll(in root: NSView) -> NSScrollView? {
    if let s = root as? NSScrollView { return s }
    for sub in root.subviews { if let f = firstScroll(in: sub) { return f } }
    return nil
  }

  /// a-1. `emptyList` 相当 10 回（フック有効）。
  private func probeEmptyListLoop() {
    var ev1 = 0
    var paneFail = 0
    var perStepEv1 = [0, 0, 0, 0]
    var details: [String] = []
    var baseline: [String]?

    for i in 1...Self.iterations {
      let recs = runEmptyListOnce(index: i)
      for (idx, rec) in recs.enumerated() {
        let badEv = rec.eventCount != 2
        let badPane = idx >= 1 && rec.paneAfter != .list
        if badEv {
          ev1 += 1
          perStepEv1[idx] += 1
        }
        if badPane { paneFail += 1 }
        if badEv || badPane, details.count < Self.maxAbnormalDetails {
          details.append(rec.detailLines.joined(separator: "\n"))
        } else if idx == 1, !badEv, baseline == nil {
          baseline = rec.detailLines
        }
      }
    }

    EmptyListClickDiagnostics.emit(
      "a. emptyList(\(Self.iterations)x4): evNot2=\(ev1) perStep=\(perStepEv1)"
        + " paneFail=\(paneFail) hook=\(AppKitEventQueueHook.installedNextSelectorName)")
    emitSampleDetails(label: "a. emptyList", abnormals: details, baseline: baseline)
  }

  private func runEmptyListOnce(index: Int) -> [EmptyListClickDiagnostics.ClickRecord] {
    let model = DesignSceneFixtures.worktreePaletteIssuesModel()
    model.onOpenURL = { _ in }
    guard let (window, content) = mountCard(model) else { return [] }
    let diag = EmptyListClickDiagnostics(
      tag: "a.empty#\(index)", model: model, window: window, content: content,
      stackLimit: 15, emitSummaryOnFinish: false, installHook: false)
    diag.attachToQueueHook()
    defer { diag.stop() }

    model.move(1)
    model.focusFilter(.assigned)
    flush(window)
    guard let s1 = firstScroll(in: content) else { return [] }
    let f1 = s1.convert(s1.bounds, to: nil)
    let p1 = NSPoint(x: f1.maxX - 25, y: f1.maxY - 20)
    let r1 = diag.recordClick("c1(open)", at: p1) { click(p1, in: window) }

    typeText("221", into: window)
    guard let s2 = firstScroll(in: content) else { return [r1] }
    let f2 = s2.convert(s2.bounds, to: nil)
    model.focusFilter(.assigned)
    flush(window)
    let p2 = NSPoint(x: f2.midX, y: f2.minY + 12)
    let r2 = diag.recordClick("c2(filter)", at: p2) { click(p2, in: window) }

    model.focusRail()
    flush(window)
    let p3 = NSPoint(x: f2.midX + 40, y: f2.minY + 12)
    let r3 = diag.recordClick("c3(rail)", at: p3) { click(p3, in: window) }

    model.query = "worktree"
    model.onQueryChanged()
    model.toggleFilter(.assigned)
    model.focusFilter(.assigned)
    flush(window)
    let p4 = NSPoint(x: f2.midX - 40, y: f2.minY + 12)
    let r4 = diag.recordClick("c4(zero)", at: p4) { click(p4, in: window) }
    return [r1, r2, r3, r4]
  }

  /// a-2. `filterSpace` 相当 10 回（フック有効）。
  private func probeFilterSpaceLoop() {
    var ev1 = 0
    var paneFail = 0
    var details: [String] = []
    var baseline: [String]?

    for i in 1...Self.iterations {
      let model = DesignSceneFixtures.worktreePaletteIssuesModel()
      guard let (window, content) = mountCard(model) else { continue }
      let diag = EmptyListClickDiagnostics(
        tag: "a.filter#\(i)", model: model, window: window, content: content,
        stackLimit: 15, emitSummaryOnFinish: false, installHook: false)
      diag.attachToQueueHook()
      defer { diag.stop() }

      typeText("22", into: window)
      send(126, "\u{F700}", to: window)
      model.query = "221"
      model.focusFilter(.assigned)
      flush(window)
      send(49, " ", to: window)
      send(49, " ", repeating: true, to: window)

      let pt = NSPoint(x: content.bounds.midX, y: content.bounds.maxY - 24)
      let rec = diag.recordClick("c1(field)", at: pt) { click(pt, in: window) }
      let badEv = rec.eventCount != 2
      let badPane = rec.paneAfter != .list
      if badEv { ev1 += 1 }
      if badPane { paneFail += 1 }
      if badEv || badPane, details.count < Self.maxAbnormalDetails {
        details.append(rec.detailLines.joined(separator: "\n"))
      } else if !badEv, baseline == nil {
        baseline = rec.detailLines
      }
    }

    EmptyListClickDiagnostics.emit(
      "a. filterSpace(\(Self.iterations)x1): evNot2=\(ev1) paneFail=\(paneFail)")
    emitSampleDetails(label: "a. filterSpace", abnormals: details, baseline: baseline)
  }

  /// b. `NSTextField` / `.textSelection(.enabled)` 各 1 回の追跡ループ経路（`via=pub/priv`）。
  private func probeTextComponents() {
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
    let pressed = NSTextField(string: "押す入力欄")
    pressed.frame = NSRect(x: 20, y: 44, width: 200, height: 24)
    let other = NSTextField(string: "別の入力欄")
    other.frame = NSRect(x: 20, y: 12, width: 200, height: 24)
    content.addSubview(pressed)
    content.addSubview(other)
    let tfWin = NSWindow(
      contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    tfWin.isReleasedWhenClosed = false
    tfWin.contentView = content
    holdUntilTestEnds(tfWin)
    placeOffscreen(tfWin)
    flush(tfWin)
    tfWin.makeFirstResponder(other)
    let tfDiag = EmptyListClickDiagnostics(
      tag: "b.textField", model: nil, window: tfWin, content: content,
      stackLimit: 10, emitSummaryOnFinish: false, installHook: false)
    tfDiag.attachToQueueHook()
    let tfPt = NSPoint(x: pressed.frame.midX, y: pressed.frame.midY)
    let tfRec = tfDiag.recordClick("press", at: tfPt) { deliverClick(at: tfPt, in: tfWin) }
    let tfFocused = (tfWin.firstResponder as? NSTextView)?.delegate === pressed
    tfDiag.stop()
    EmptyListClickDiagnostics.emit(
      "b. NSTextField: focused=\(tfFocused) ev=\(tfRec.eventCount) post=\(tfRec.postCount)"
        + " next=\(tfRec.nextCount) disc=\(tfRec.discardCount) pendingUp=\(tfRec.pendingUp)")
    for line in tfRec.queueLines { EmptyListClickDiagnostics.emit("  \(line)") }

    let selHost = NSHostingView(
      rootView: Text("選べる文字").textSelection(.enabled).frame(width: 300, height: 40))
    selHost.frame = NSRect(x: 0, y: 0, width: 300, height: 40)
    let selWin = NSWindow(
      contentRect: selHost.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    selWin.isReleasedWhenClosed = false
    selWin.contentView = selHost
    holdUntilTestEnds(selWin)
    placeOffscreen(selWin)
    flush(selWin)
    let selDiag = EmptyListClickDiagnostics(
      tag: "b.selectable", model: nil, window: selWin, content: selHost,
      stackLimit: 10, emitSummaryOnFinish: false, installHook: false)
    selDiag.attachToQueueHook()
    let selPt = NSPoint(x: selHost.bounds.midX, y: selHost.bounds.midY)
    let selRec = selDiag.recordClick("press", at: selPt) { deliverClick(at: selPt, in: selWin) }
    let selFocused = (selWin.firstResponder as? NSView)?.isDescendant(of: selHost) == true
    selDiag.stop()
    EmptyListClickDiagnostics.emit(
      "b. textSelection: focused=\(selFocused) ev=\(selRec.eventCount) post=\(selRec.postCount)"
        + " next=\(selRec.nextCount) disc=\(selRec.discardCount) pendingUp=\(selRec.pendingUp)")
    for line in selRec.queueLines { EmptyListClickDiagnostics.emit("  \(line)") }
  }

  /// d. 対照実験: `pane == .list`（`interceptsFieldTap == false`、`allowsHitTesting(true)`）で 10 回。
  private func probeControlListPaneLoop() {
    var c1Ev1 = 0
    var ev1 = 0
    var tokInc = 0
    var details: [String] = []

    for i in 1...Self.iterations {
      let model = DesignSceneFixtures.worktreePaletteIssuesModel()
      model.onOpenURL = { _ in }
      guard let (window, content) = mountCard(model) else { continue }
      let diag = EmptyListClickDiagnostics(
        tag: "d.ctrl#\(i)", model: model, window: window, content: content,
        stackLimit: 15, emitSummaryOnFinish: false, installHook: false)
      diag.attachToQueueHook()
      defer { diag.stop() }

      model.move(1)
      flush(window)
      guard let s1 = firstScroll(in: content) else { continue }
      let f1 = s1.convert(s1.bounds, to: nil)
      let p1 = NSPoint(x: f1.maxX - 25, y: f1.maxY - 20)
      let r1 = diag.recordClick("c1(open)", at: p1) { click(p1, in: window) }
      if r1.eventCount != 2 { c1Ev1 += 1 }

      typeText("221", into: window)
      guard let s2 = firstScroll(in: content) else { continue }
      let f2 = s2.convert(s2.bounds, to: nil)
      let p2 = NSPoint(x: f2.midX, y: f2.minY + 12)
      let rec = diag.recordClick("c2(list)", at: p2) { click(p2, in: window) }
      if rec.eventCount != 2 {
        ev1 += 1
        if details.count < Self.maxAbnormalDetails {
          details.append(rec.detailLines.joined(separator: "\n"))
        }
      }
      if rec.tokAfter > rec.tokBefore { tokInc += 1 }
    }

    EmptyListClickDiagnostics.emit(
      "d. control(pane=.list,allowsHitTesting=true,\(Self.iterations)x1):"
        + " c1EvNot2=\(c1Ev1) c2EvNot2=\(ev1) tokInc=\(tokInc)/\(Self.iterations)")
    for (idx, text) in details.enumerated() {
      EmptyListClickDiagnostics.emit("--- d. control abnormal #\(idx + 1) ---\n\(text)")
    }
  }

  /// c. `stop()`（IMP 復元）直後の `filterSpace` 相当 10 回（`localMonitor` のみ、swizzle なし）。
  private func probePostStopFilterSpaceLoop() {
    var count = 0
    let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { ev in
      MainActor.assumeIsolated { count += 1 }
      return ev
    }
    addTeardownBlock {
      MainActor.assumeIsolated { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    var evNot2 = 0
    var paneFail = 0
    for _ in 1...Self.iterations {
      let model = DesignSceneFixtures.worktreePaletteIssuesModel()
      guard let (window, content) = mountCard(model) else { continue }
      typeText("22", into: window)
      send(126, "\u{F700}", to: window)
      model.query = "221"
      model.focusFilter(.assigned)
      flush(window)
      send(49, " ", to: window)
      send(49, " ", repeating: true, to: window)

      count = 0
      click(NSPoint(x: content.bounds.midX, y: content.bounds.maxY - 24), in: window)
      if count != 2 { evNot2 += 1 }
      if model.activePane != .list { paneFail += 1 }
    }
    EmptyListClickDiagnostics.emit(
      "c. postStop filterSpace(\(Self.iterations)x1,monitorOnly): evNot2=\(evNot2) paneFail=\(paneFail)"
    )
  }

  private func emitSampleDetails(label: String, abnormals: [String], baseline: [String]?) {
    if !abnormals.isEmpty {
      for (idx, text) in abnormals.enumerated() {
        EmptyListClickDiagnostics.emit("--- \(label) abnormal #\(idx + 1) ---\n\(text)")
      }
    } else if let baseline {
      EmptyListClickDiagnostics.emit(
        "--- \(label) baseline(ev=2) ---\n\(baseline.joined(separator: "\n"))")
    }
  }
}
