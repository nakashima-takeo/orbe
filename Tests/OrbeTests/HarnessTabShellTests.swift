import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスタブ殻（タイトル優先順・`closureTitle`・`HarnessTabBody` ハブ購読と `.fatal` 遷移）、
/// `GroupFacesView` Z=0 層の端末＋ハーネス混在（PTY 寸法不変・`wantsRendering`・`.peek` クリップ）、
/// および `HarnessTabHostView` の透過・`hitTest`・`focusTarget` 契約を守る。
///
/// 壊れると何が起きるか。休眠・利用不可閉鎖で cwd 派生名が本来の会話タイトルを潰す。
/// 端末↔ハーネス切替で兄弟端末の PTY がリサイズされる。透過ウィンドウで不透明矩形が背景を塞ぎ、
/// プレースホルダクリックで焦点が戻らなくなる。
@MainActor
final class HarnessTabShellTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  var wire: ControlWire?

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  override func tearDown() {
    wire?.teardown()
    wire = nil
    super.tearDown()
  }

  private func armEvent(id: Int, kind: String, tabId: Int) -> ControlWire {
    let w = wire ?? ControlWire(target: nil)
    wire = w
    w.send([
      "jsonrpc": "2.0", "id": id, "method": "wait_for_event",
      "params": ["kinds": [kind], "tabId": tabId],
    ])
    w.barrier()
    return w
  }

  /// タイトル優先順（`explicitTitle` → 非空 `conversationTitle`〔`cwd` 同値も採用〕→ cwd 派生）と
  /// 既知タイトル限定の `closureTitle`、および端末専用状態操作の無害性を守る。
  func testHarnessTabTitlePrecedenceAndClosureTitleExcludeCwdFallback() {
    let cwd = "/repo/feature"
    let tab = WorkspaceTab.aloneHarness(cwd: cwd, binding: .dormant)
    let body = tab.harnessBody!

    XCTAssertNil(tab.agentState)
    XCTAssertEqual(tab.reportedTitle, "")
    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/repo"), "r/feature")
    XCTAssertNil(body.closureTitle(explicitTitle: tab.explicitTitle), "未取得時は cwd 派生名を返さない")

    body.syncConversationTitle(cwd)
    XCTAssertEqual(tab.reportedTitle, cwd)
    XCTAssertEqual(
      tab.displayTitle(workspaceRoot: "/repo"), cwd, "ハーネスは cwd 同値でも conversationTitle を採用")
    XCTAssertEqual(body.closureTitle(explicitTitle: tab.explicitTitle), cwd)

    tab.explicitTitle = "固定名"
    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/repo"), "固定名")
    XCTAssertEqual(tab.reportedTitle, cwd, "reportedTitle に explicitTitle は混ぜない")
    XCTAssertEqual(body.closureTitle(explicitTitle: tab.explicitTitle), "固定名")

    tab.explicitTitle = ""
    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/repo"), cwd)
    XCTAssertEqual(body.closureTitle(explicitTitle: tab.explicitTitle), cwd)

    // 端末専用操作はハーネスで no-op。
    tab.consumeDoneState()
    tab.resetAgentState()
    tab.recordDetached(origin: .gesture)
    XCTAssertNil(tab.agentState)
  }

  private func makeCrashOnPromptScript() throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "crash_on_prompt.py",
      body: """
        import json, os, signal, sys
        signal.alarm(30)
        for line in sys.stdin:
          msg = json.loads(line)
          method, mid = msg.get("method"), msg.get("id")
          if method == "initialize":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{
              "protocolVersion":1,"agentInfo":{"name":"py","version":"1"},
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}
            }}), flush=True)
          elif method == "session/new":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1","configOptions":[]}}), flush=True)
          elif method == "session/prompt":
            os._exit(2)
        """)
  }

  /// `HarnessTabBody` はタイトル実変化でのみ `title` イベントを流し、`deinit` で `tab_closed` を流す。
  /// 別 `conversationId`・`isClosed` 後の `attachHub` は拒否し、`.fatal` で直前タイトルを保ったまま `.failed` へ移る。
  func testHarnessTabBodyTitleEventsHubGuardsAndFatalTransition() throws {
    let convId = UUID()
    let otherId = UUID()
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }

    let crashScript = try makeCrashOnPromptScript()
    let launcher: HarnessAdapterLauncher = { _ in
      HarnessAdapterCommand(
        executable: crashScript, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
    }
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(conversationId: convId.uuidString, launcher: launcher))
    }
    let otherHub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: otherId.uuidString))
    }

    var tab: WorkspaceTab? = WorkspaceTab.aloneHarness(
      cwd: "/repo", conversationId: convId, binding: .fresh)
    let tabId = tab!.id
    let body = tab!.harnessBody!

    let w = armEvent(id: 1, kind: "title", tabId: tabId)
    body.syncConversationTitle("")
    w.barrier()  // nil -> "" は正規化で変化なしのため発火しない

    body.attachHub(otherHub)
    if case .live = body.binding { XCTFail("別 conversationId の hub は結合しない") }

    body.attachHub(hub)
    hub.updateTitle("設計会議")
    let ev = try XCTUnwrap(
      (w.nextResponse()?["result"] as? [String: Any])?["event"] as? [String: Any])
    XCTAssertEqual(ev["value"] as? String, "設計会議")

    _ = armEvent(id: 2, kind: "title", tabId: tabId)
    body.syncConversationTitle("設計会議")
    w.barrier()  // 同値再設定は発火しない

    hub.submitHuman("trigger crash")
    pumpMain(
      until: {
        guard case .failed = body.binding else { return false }
        return true
      },
      "親予期せぬ終了による .failed 遷移")
    XCTAssertEqual(body.conversationTitle, "設計会議", ".fatal 後も直前タイトルを保持する")

    body.detachForClose()
    body.attachHub(hub)
    if case .live = body.binding { XCTFail("isClosed 後は attachHub しない") }

    _ = armEvent(id: 3, kind: "tab_closed", tabId: tabId)
    tab = nil
    let closed = try XCTUnwrap(
      (w.nextResponse()?["result"] as? [String: Any])?["event"] as? [String: Any])
    XCTAssertEqual(closed["tabId"] as? Int, tabId)
  }

  /// 同一連の端末＋ハーネス混在で切替・`.editor`・`.peek` を行っても端末寸法は不変で、描画要否のみ端末へ同期される。
  func testGroupFacesViewMixedTerminalAndHarnessPreservesFrameAndSyncsRendering() throws {
    let size = NSSize(width: 960, height: 420)
    let terminalTab = WorkspaceTab.alone(cwd: "/repo")
    let group = terminalTab.group
    let harnessTab = WorkspaceTab(
      harnessConversationId: UUID(), cwd: "/repo", group: group, binding: .fresh)
    let faces = group.view
    faces.frame = NSRect(origin: .zero, size: size)
    faces.add(face: harnessTab.tabFace)
    faces.layoutSubtreeIfNeeded()

    let window = OrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = faces
    faces.reduceMotion = false
    faces.layoutSubtreeIfNeeded()
    _ = holdUntilTestEnds(window)
    defer { window.contentView = nil }

    let terminal = terminalTab.terminal!
    let surface = terminalTab.surface!
    let host = harnessTab.harnessBody!.hostView
    XCTAssertTrue(surface.wantsRendering)
    XCTAssertEqual(terminal.frame.size, size)

    faces.show(face: harnessTab.tabFace)
    XCTAssertFalse(surface.wantsRendering, "ハーネス表示中は非表示端末の描画を止める")
    XCTAssertFalse(host.isHidden)
    XCTAssertEqual(terminal.frame.size, size, "端末→ハーネス切替で兄弟端末の寸法を変えない")

    faces.show(.editor, animated: false)
    faces.show(.peek, animated: false)
    let tabContainer = try XCTUnwrap(host.superview)
    XCTAssertEqual(tabContainer.frame.origin.y, Theme.Layout.editorBar, "peek はバー下端でクリップ")
    XCTAssertEqual(terminal.frame.size, size, "editor / peek でも兄弟端末の寸法を変えない")
    XCTAssertTrue(faces.hitTest(NSPoint(x: 100, y: 200)) === faces, "peek 中は器がクリックを吸収")

    faces.show(.editor, animated: false)
    faces.show(.tab, animated: true)
    XCTAssertTrue(faces.isFading)
    XCTAssertTrue(
      faces.hitTest(NSPoint(x: 100, y: 200)) === host, "閉じるフェード中のクリックはハーネス面へ届く")

    faces.show(face: terminalTab.tabFace)
    XCTAssertTrue(surface.wantsRendering, "端末へ戻すと描画を再開する")
    XCTAssertEqual(terminal.frame.size, size)
  }

  /// `HarnessTabHostView` は自身・子ビューとも非不透明レイヤを保ち、プレースホルダ時のみクリックを自身へ回収して焦点化する。
  func testHarnessTabHostViewTranslucencyHitTestAndFocusTarget() {
    let host = HarnessTabHostView()
    host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    host.layoutSubtreeIfNeeded()

    let window = OrbeWindowFake(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    _ = holdUntilTestEnds(window)
    defer { window.contentView = nil }

    XCTAssertTrue(host.wantsLayer)
    XCTAssertEqual(host.layer?.isOpaque, false)
    XCTAssertEqual(host.subviews.first?.wantsLayer, true)
    XCTAssertEqual(host.subviews.first?.layer?.isOpaque, false)

    let center = NSPoint(x: 200, y: 150)
    XCTAssertTrue(host.hitTest(center) === host, "プレースホルダ表示中はクリックを自身へ回収する")
    host.mouseDown(with: host.mouseEvent(.leftMouseDown, at: center))
    XCTAssertTrue(window.firstResponder === host)

    let child = NSTextView(frame: host.bounds)
    host.setContent(child)
    XCTAssertTrue(child.wantsLayer)
    XCTAssertEqual(child.layer?.isOpaque, false)
    XCTAssertTrue(host.hitTest(center) === child, "setContent 後は子ビューの hitTest へ委譲する")

    host.focusTarget = { child }
    window.makeFirstResponder(nil)
    host.focus(in: window)
    XCTAssertTrue(window.firstResponder === child, "focusTarget が優先される")
  }
}
