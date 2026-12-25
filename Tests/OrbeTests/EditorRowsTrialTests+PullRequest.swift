import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorRowsTrialTests {
  func pullRequest() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.dropPendingReview()
    let writes = environment["ORBE_EDITOR_ROWS_WRITES"] ?? "succeed"
    switch writes {
    case "hold": scene.review.writes = .hold
    case "fail": scene.review.writes = .fail(.unreachable)
    case "resolve-fail": scene.review.resolveFailure = .unreachable
    default: break
    }
    let window = OrbeWindow(
      contentRect: NSRect(x: 120, y: 120, width: 1200, height: 800),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "PR の試しの場（書き込みの答え方: \(writes)）"
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = scene.pane
    defer { window.orderOut(nil) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    pumpMain(until: { scene.isReady }, "PR の中身と帯が揃う")
    scene.openDiff()
    pumpMain(until: { scene.isDiffReady }, "StateHooks.swift の diff が揃う")
    if writes == "conflict" { scene.review.createPendingReviewElsewhere() }
    if let surface = scene.pane.diff?.newSurface as? MetalTextSurface {
      window.makeFirstResponder(surface.placeView)
    }
    runShownWindow(for: Double(environment["ORBE_EDITOR_ROWS_SECONDS"] ?? "") ?? 180)
  }
}

extension EditorRowsTrialTests {
  func pullRequestList() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.showOverviewThreads()
    let count = Int(environment["ORBE_EDITOR_ROWS_FILES"] ?? "") ?? 50
    let window = OrbeWindow(
      contentRect: NSRect(x: 120, y: 120, width: 1200, height: 800),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "概要の一覧の試しの場（\(count) 区画）"
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = scene.pane
    scene.pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    defer { window.orderOut(nil) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    pumpMain(until: { scene.isReady }, "PR の中身と帯が揃う")
    let state = try XCTUnwrap(scene.panel.state)
    let list = try XCTUnwrap(try scene.openOverviewList(fileCount: count))
    scene.pane.layoutSubtreeIfNeeded()
    scene.panel.onRevealThread = { thread in
      guard let key = list.files.first(where: { $0.path == thread.path }) else { return }
      list.reveal(
        .thread(thread.thread, comment: thread.comment, highlight: true), in: key,
        motion: .editorSmooth)
    }
    func follow() {
      withObservationTracking {
        list.followMarks { state.isViewed($0.path) }
      } onChange: {
        DispatchQueue.main.async { follow() }
      }
    }
    follow()
    window.makeFirstResponder(list.stack.responder)
    runShownWindow(for: Double(environment["ORBE_EDITOR_ROWS_SECONDS"] ?? "") ?? 180)
  }
}
