import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `WindowController` + `OrbeWindowFake` を通した排他キー配送（`OrbeWindow.onKeyDown` vs
/// `HarnessTabHostView.performKeyEquivalent`・IME 変換中素通し・`seq` 昇順循環・1 セッション no-op）と、
/// `OrbeWindow.onWillLeftMouseDown` の焦点復帰／非奪取（パレット開放・既存内部焦点）契約を守る。
extension HarnessStreamNavigationAndKeyTests {
  /// 非変換時は `⌥↑↓`・`⌃O` が `OrbeWindow.onKeyDown`、`⌘⌥↑↓` が `performKeyEquivalent` へ排他配送され、
  /// IME 変換中・overlay 表示中・全面ブラウザ中はすべて素通しされる。
  func testWindowKeyRoutingExclusiveDispatchIMEProtectionAndSessionCycling() throws {
    let env = try makeWiredHarnessWindow(multiSession: true)
    let (wc, window, body, model) = (env.wc, env.window, env.body, env.model)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let host = body.hostView
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
    host.addSubview(editor)
    window.makeFirstResponder(editor)
    XCTAssertTrue(host.ownsKeyRouting)

    let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)

    assertIMEComposingPassesThrough(
      host: host, editor: editor, window: window, model: model, down: down)

    deliverKeyDown(.key(down, .option), to: window)
    let scrollAfterOptDown = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertFalse(window.performKeyEquivalent(with: .key(down, .option)))
    XCTAssertEqual(model.sessionStates["s1"]?.scrollRequest, scrollAfterOptDown)

    deliverKeyDown(.key("o", .control), to: window)
    XCTAssertTrue(model.expandAllLogs, "⌃O で全ログ展開が切り替わる")
    XCTAssertFalse(window.performKeyEquivalent(with: .key("o", .control)))
    XCTAssertTrue(model.expandAllLogs, "performKeyEquivalent では ⌃O が二重発火しない")

    deliverKeyDown(.key(down, [.command, .option]), to: window)
    XCTAssertNil(model.inspectedSessionId, "⌘⌥↓ は onKeyDown 経路では発火しない")
    XCTAssertTrue(window.performKeyEquivalent(with: .key(down, [.command, .option])))
    XCTAssertEqual(model.inspectedSessionId, "s2")
    XCTAssertTrue(window.performKeyEquivalent(with: .key(down, [.command, .option])))
    XCTAssertEqual(model.inspectedSessionId, "s3")
    XCTAssertTrue(window.performKeyEquivalent(with: .key(down, [.command, .option])))
    XCTAssertNil(model.inspectedSessionId, "末尾から s1(nil) へ循環する")
    XCTAssertTrue(window.performKeyEquivalent(with: .key(up, [.command, .option])))
    XCTAssertEqual(model.inspectedSessionId, "s3", "逆方向 ⌘⌥↑ は末尾セッションへ循環する")

    wc.showHelp()
    deliverKeyDown(.key("o", .control), to: window)
    XCTAssertTrue(model.expandAllLogs, "overlay 表示中は ⌃O を横取りしない")
    XCTAssertFalse(window.performKeyEquivalent(with: .key(down, [.command, .option])))
    wc.dismissHelp()

    wc.setBrowserMode(.full, animated: false, focusingBrowser: false)
    deliverKeyDown(.key("o", .control), to: window)
    XCTAssertTrue(model.expandAllLogs, "全面ブラウザ表示中は ⌃O を横取りしない")
    XCTAssertFalse(window.performKeyEquivalent(with: .key(down, [.command, .option])))
  }

  /// 1 セッションのみのときは `⌘⌥↑`/`⌘⌥↓` が no-op になり、左クリック焦点復帰（`onWillLeftMouseDown`）は
  /// クリックでパレットが開いた場合および既に `focusIsInside` の場合に焦点を奪わない。
  func testSingleSessionCycleNoOpAndLeftMouseDownDoesNotStealFromPaletteOrInnerFocus() throws {
    let env = try makeWiredHarnessWindow(multiSession: false, offscreenClickCapable: true)
    let (wc, window, body, model) = (env.wc, env.window, env.body, env.model)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    placeOffscreen(window)
    _ = holdUntilTestEnds(window)
    let host = body.hostView
    host.focus(in: window)
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
    XCTAssertTrue(window.performKeyEquivalent(with: .key(down, [.command, .option])))
    XCTAssertNil(model.inspectedSessionId, "1 セッションのみでは ⌘⌥↓ は no-op")

    let views = installMouseFocusTargets(on: host, wc: wc, window: window)
    let openSheet: () -> Void = {
      wc.setBrowserMode(.closed, animated: false)
      wc.setBrowserMode(.sheet, animated: false, focusingBrowser: true)
      window.contentView?.layoutSubtreeIfNeeded()
      XCTAssertFalse(host.focusIsInside)
    }

    // 1. クリック中にパレットが開いた場合、postAction は host へ焦点を奪い戻さない。
    openSheet()
    XCTAssertTrue(
      window.contentView?.hitTest(views.paletteTrigger.centerInWindow) === views.paletteTrigger)
    deliverClick(at: views.paletteTrigger.centerInWindow, in: window)
    XCTAssertEqual(wc.model.overlay, .settingsPalette, "前提: クリックでパレットが開いた")
    XCTAssertFalse(host.focusIsInside, "クリックでパレットが開いたときは host へ焦点を奪わない")
    wc.dismissPalette()
    nextTurn()

    // 2. クリック先の内部ビューへ焦点が入った場合および既に focusIsInside の場合は奪い戻さない。
    openSheet()
    deliverClick(at: views.secondaryDock.centerInWindow, in: window)
    XCTAssertTrue(
      window.firstResponder === views.secondaryDock,
      "クリック先の内部ビューへ焦点が入ったときは focusTarget へ奪い戻さない")
    deliverClick(at: views.plainArea.centerInWindow, in: window)
    XCTAssertTrue(
      window.firstResponder === views.secondaryDock, "既に focusIsInside のときは焦点を奪い戻さない")

    // 3. 対の確認: 右シート焦点中に通常領域をクリックすると 1 クリックで focusTarget へ復帰する。
    openSheet()
    deliverClick(at: views.plainArea.centerInWindow, in: window)
    XCTAssertTrue(
      window.firstResponder === views.primaryField, "通常領域の 1 クリックで focusTarget へ焦点復帰する")
  }

  // MARK: - Helpers

  private struct MouseFocusTargets {
    let primaryField: NSTextView
    let secondaryDock: FocusOnMouseDownView
    let paletteTrigger: ActionOnMouseDownView
    let plainArea: AbsorbingMouseDownView
  }

  private func installMouseFocusTargets(
    on host: HarnessTabHostView, wc: WindowController, window: NSWindow
  ) -> MouseFocusTargets {
    window.contentView?.layoutSubtreeIfNeeded()
    let primaryField = NSTextView(frame: NSRect(x: 10, y: 10, width: 120, height: 40))
    let secondaryDock = FocusOnMouseDownView(frame: NSRect(x: 10, y: 60, width: 120, height: 40))
    let paletteTrigger = ActionOnMouseDownView(frame: NSRect(x: 10, y: 110, width: 120, height: 40))
    let plainArea = AbsorbingMouseDownView(frame: NSRect(x: 10, y: 160, width: 120, height: 40))
    paletteTrigger.onDown = { [weak wc] in wc?.showSettingsPalette() }

    let container = NSView(frame: host.bounds)
    container.autoresizingMask = [.width, .height]
    for sub in [primaryField, secondaryDock, paletteTrigger, plainArea] {
      container.addSubview(sub)
    }
    host.setContent(container)
    host.focusTarget = { primaryField }
    return MouseFocusTargets(
      primaryField: primaryField, secondaryDock: secondaryDock,
      paletteTrigger: paletteTrigger, plainArea: plainArea)
  }

  private func assertIMEComposingPassesThrough(
    host: HarnessTabHostView, editor: NSTextView, window: OrbeWindowFake,
    model: HarnessStreamModel, down: String
  ) {
    let mark: () -> Void = {
      editor.setMarkedText(
        "へんかん", selectedRange: NSRange(location: 4, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertTrue(editor.hasMarkedText())
    }
    mark()
    deliverKeyDown(.key(down, .option), to: window)
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "変換中は ⌥↓ を素通しする")

    mark()
    XCTAssertFalse(host.handleLocalKeyDown(.key("o", .control)), "ホスト単体入口でも変換中は ⌃O を素通しする")
    deliverKeyDown(.key("o", .control), to: window)
    XCTAssertFalse(model.expandAllLogs, "変換中は ⌃O を素通しする")

    // OrbeWindow.sendEvent 単体契約: 変換中の .keyDown は onKeyDown フック自体を呼ばない。
    let originalOnKeyDown = window.onKeyDown
    var hookInvokedDuringComposition = false
    window.onKeyDown = { _ in
      hookInvokedDuringComposition = true
      return true
    }
    mark()
    deliverKeyDown(.key("o", .control), to: window)
    XCTAssertFalse(hookInvokedDuringComposition, "OrbeWindow.sendEvent は変換中に onKeyDown を呼ばない")
    window.onKeyDown = originalOnKeyDown

    mark()
    XCTAssertFalse(window.performKeyEquivalent(with: .key(down, [.command, .option])))
    XCTAssertNil(model.inspectedSessionId, "変換中は ⌘⌥↓ を素通しする")
    editor.unmarkText()
  }

  private struct WiredHarnessWindow {
    let wc: WindowController
    let window: OrbeWindowFake
    let body: HarnessTabBody
    let model: HarnessStreamModel
  }

  private func makeWiredHarnessWindow(
    multiSession: Bool, offscreenClickCapable: Bool = false
  ) throws -> WiredHarnessWindow {
    let dir = TestScratch.caseDir.path
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: [.terminal(cwd: dir)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let window: OrbeWindowFake
    if offscreenClickCapable {
      window = OffscreenOrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
        styleMask: [.borderless], backing: .buffered, defer: false)
    } else {
      window = OrbeWindowFake()
    }
    window.isKey = true
    let wc = WindowController(window: window)
    wc.browserView.reduceMotion = true

    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let model = try XCTUnwrap(body.hostView.streamModel)

    let stamp = Date(timeIntervalSince1970: 1_000)
    var sessions = [
      HarnessSavedSession(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", agentSessionId: "a1",
        entries: [
          .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t0", shown: "問 0")]),
          .message(text: "答 0"),
          .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t1", shown: "問 1")]),
          .message(text: "答 1"),
        ])
    ]
    if multiSession {
      sessions.append(
        HarnessSavedSession(
          id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "plan", roleSource: .user,
          model: "gpt-5.4-codex", agentSessionId: "a2", entries: []))
      sessions.append(
        HarnessSavedSession(
          id: "s3", seq: 3, kind: .agy, parentId: "s1", role: "review", roleSource: .user,
          model: "gemini-3-pro", agentSessionId: "a3", entries: []))
    }
    body.applySavedConversation(
      HarnessSavedConversation(
        id: body.conversationId.uuidString, cwd: dir, workspaceId: wc.current.id,
        workspaceRootPath: dir, title: "操作テスト", createdAt: stamp, updatedAt: stamp, closure: nil,
        sessions: sessions))
    return WiredHarnessWindow(wc: wc, window: window, body: body, model: model)
  }
}

private final class OffscreenOrbeWindowFake: OrbeWindowFake {
  override var canBecomeKey: Bool { false }
}

private final class ActionOnMouseDownView: NSView {
  var onDown: (() -> Void)?

  override func mouseDown(with event: NSEvent) {
    onDown?()
  }
}

private final class FocusOnMouseDownView: NSView {
  override var acceptsFirstResponder: Bool { true }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
  }
}

/// 本番の `NSHostingView` 余白と同様に `mouseDown` を消費し、親 `HarnessTabHostView.mouseDown` へバブリングさせない。
private final class AbsorbingMouseDownView: NSView {
  override func mouseDown(with event: NSEvent) {}
}
