import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// エディター面の左下 URL プレビュー配置（`PrCommentBody` の許可リンクのみ `linkPreview` 付与・
/// 実テキスト面→`EditorPaneView`→`LinkHoverOverlay` の結合と Z 順・diff 行選択バナー下の配置領域・
/// 非モーダル `dockHost` 札と重ならない左上退避・全表示ゲートとウィンドウ横断遷移での張り付き防止）を守る。
///
/// 壊れると何が起きるか。Markdown リンクでプレビューが出ない／危険 scheme にリンクが付く、コード本文の
/// ⌘ ホバーがオーバーレイへ届かない、本体切替や選択バナー・失敗札とチップが重なる、一覧・確認幕・パレット・
/// タブ改名・画面切替・非アクティブ化後にチップが張り付く。
@MainActor
final class EditorLinkHoverTests: OrbeTestCase {
  /// `PrCommentBody.make` は許可リンク（Markdown リンク・本文直書き http(s) URL・mailto）にのみ
  /// `linkPreview` を付与し、非許可 scheme（`file://`・`javascript:`）はリンクボタンにしない。
  func testPrCommentBodyAttachesLinkPreviewOnlyToAllowedLinks() {
    let source = """
      [仕様](https://github.com/nakashima-takeo/orbe/pull/685)
      https://example.com/auto
      [連絡](mailto:security@orbe.dev)
      [ローカル](file:///etc/hosts)
      file:///etc/hosts
      [脚本](javascript:alert(1))
      """
    let body = PrCommentBody.make(source, comment: "c1", suggestion: nil, width: 600)
    let buttons = body.layer.elements.compactMap { element -> ZoneButton? in
      if case .button(let button) = element { return button }
      return nil
    }
    XCTAssertTrue(buttons.allSatisfy { $0.linkPreview != nil }, "生成されたリンクボタンはすべて linkPreview を持つ")
    XCTAssertEqual(
      Set(buttons.compactMap(\.linkPreview)),
      Set([
        "https://github.com/nakashima-takeo/orbe/pull/685",
        "https://example.com/auto",
        "mailto:security@orbe.dev",
      ]))
  }

  /// 実 `MetalTextView` のコード本文 `⌘` ホバーが `EditorPaneView` 経由で `LinkHoverOverlay` へ届き、
  /// 本文ペイン（`bodyRect`）へ配置され、別ファイル切替後も本体より手前・`dockHost` より背面の Z 順を維持する。
  func testEditorCodeBodyCommandHoverFlowsEndToEndToOverlayAndRespectsZOrder() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let fx = try makeEditorPaneFixture()
    let (window, group, pane) = (fx.window, fx.group, fx.pane)
    let urlA = "https://github.com/nakashima-takeo/orbe/pull/685"
    let urlB = "https://example.com/file-b"

    try hoverCodeURL(urlA, in: fx.documentA, window: window)
    let overlay = try XCTUnwrap(pane.linkHover)
    XCTAssertFalse(overlay.isHidden)
    XCTAssertEqual(visibleHoverText(pane), urlA, "実テキスト面の ⌘ ホバーがオーバーレイへ届く")
    XCTAssertEqual(overlay.frame, pane.bodyRect, "本文ペイン（サイドバーの右・上バーの下）へ配置される")

    let bodyViewA = try XCTUnwrap(pane.belowBar.subviews.first { $0 === group.editor.body.view })
    try assertOverlayZOrder(overlay, in: pane, above: bodyViewA)

    // 別ファイルへ差し替えた直後はクリアされ、新ファイル上の ⌘ ホバーでも Z 順が壊れない。
    let docB = try group.editor.open(fx.fileB, as: .pinned)
    pane.sessionDidChange()
    flush(window)
    XCTAssertNil(visibleHoverText(pane), "本体切替（show）で即クリアされる")

    try hoverCodeURL(urlB, in: docB, window: window)
    XCTAssertEqual(visibleHoverText(pane), urlB)
    let bodyViewB = try XCTUnwrap(pane.belowBar.subviews.first { $0 === group.editor.body.view })
    try assertOverlayZOrder(overlay, in: pane, above: bodyViewB)
  }

  /// 差分画面で変更行選択バナーが出ている間、オーバーレイはバナーより下（`diffStackRect`）に配置されバナーへ重ならない。
  func testDiffSelectionBannerShiftsOverlayFrameBelowBanner() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let repo = try TempGitRepo()
    try repo.write("a.txt", "line 0\nline 1\nline 2\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "init"]).isSuccess)
    try repo.write("a.txt", "line 0\nchanged https://example.com/diff\nline 2\n")

    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 900, height: 540))
    window.isKey = true
    holdUntilTestEnds(window)
    let group = TabGroup(key: repo.root)
    let faces = group.view
    let pane = faces.editor
    faces.frame = NSRect(x: 0, y: 0, width: 900, height: 540)
    window.contentView = faces
    faces.show(.editor, animated: false)

    let diff = try group.editor.openDiff(
      EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree))
    group.editor.selectScreen(.changes)
    pane.sessionDidChange()
    pumpMain(until: { diff.isCaughtUp }, "差分が組まれる")
    flush(window)

    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(1), group: DiffStageBucket.unstaged.rawValue))
    flush(window)
    XCTAssertTrue(pane.showsSelectionBanner, "前提: 行選択バナーが出ている")

    pane.hoveredLinkDidChange("https://example.com/diff", at: NSPoint(x: 560, y: 240))
    let overlay = try XCTUnwrap(pane.linkHover)
    XCTAssertEqual(overlay.frame, pane.diffStackRect, "行選択バナーの下の diff 領域へ配置される")
    XCTAssertEqual(
      overlay.frame.minY, pane.bodyRect.minY + Theme.Layout.editorDiffSelectionBanner,
      accuracy: 0.5)
  }

  /// 非モーダル `dockHost` 札が上端帯に重なる間の `.topLeft` 退避ではチップ右端が札の左端手前で収まり、
  /// 札が上端帯より下へ移るか消えると控除が解除されて全幅へ広がる。
  func testEditorPaneTopLeftRetreatAvoidsOverlappingDockCard() throws {
    let fx = try makeEditorPaneFixture()
    let (window, faces, pane) = (fx.window, fx.faces, fx.pane)
    let longURL =
      "https://github.com/nakashima-takeo/orbe/blob/main/Sources/Orbe/Features/Editor/EditorPaneView.swift"

    pane.sidebar.setOpen(false)
    window.setContentSize(NSSize(width: 480, height: 540))
    faces.frame = NSRect(x: 0, y: 0, width: 480, height: 540)
    nextTurn()
    pane.needsLayout = true
    flush(window)

    let margin = EditorDockRoot.margin
    let cardWidth: CGFloat = 180
    let cardX = pane.dockHost.bounds.maxX - margin - cardWidth
    let topCardInDock = NSRect(x: cardX, y: margin, width: cardWidth, height: 40)
    pane.dockHost.itemFrames = [topCardInDock]
    pane.updateLinkHoverTopTrailingReserved()
    pane.hoveredLinkDidChange(longURL, at: NSPoint(x: 240, y: 20))

    let overlay = try XCTUnwrap(pane.linkHover)
    XCTAssertEqual(overlay.model.corner, .topLeft)
    let cardInBelowBar = pane.belowBar.convert(topCardInDock, from: pane.dockHost)
    let chipRightEdge = overlay.frame.minX + LinkHoverPlacement.inset + overlay.model.maxWidth
    XCTAssertGreaterThan(overlay.model.maxWidth, 0)
    XCTAssertLessThanOrEqual(
      chipRightEdge, cardInBelowBar.minX,
      "左上退避チップの右端が非モーダル dockHost 札の左端と重ならない")
    let widthWithTopCard = overlay.model.maxWidth

    // 上端帯より下にある札では控除されず、札無しと同じ全幅になる。
    pane.dockHost.itemFrames = [NSRect(x: cardX, y: margin + 120, width: cardWidth, height: 40)]
    pane.updateLinkHoverTopTrailingReserved()
    XCTAssertGreaterThan(
      overlay.model.maxWidth, widthWithTopCard,
      "上端帯外の札では左上退避チップの幅を狭めない")
    let widthWithLowerCard = overlay.model.maxWidth

    pane.dockHost.itemFrames = []
    pane.updateLinkHoverTopTrailingReserved()
    XCTAssertEqual(overlay.model.maxWidth, widthWithLowerCard, accuracy: 0.5)
  }

  /// 単一の表示ゲートおよび `GroupFacesView`・`WindowController` の横断遷移（透かし・ポップアップ・一覧・
  /// 確認幕・前面パレット・タブ改名・端末切替・非表示・窓／アプリ非アクティブ化・デタッチ）で
  /// ホバーが即消去され、抑止状態中の再出現も拒否される。
  func testEditorPaneDisplayGateAndWindowTransitionsClearAndBlockReappearance() throws {
    let fx = try makeWindowControllerEditorFixture()
    let (window, wc, faces, pane) = (fx.window, fx.controller, fx.faces, fx.pane)
    let url = "https://example.com/gate-check"
    let midPoint = NSPoint(x: 560, y: 240)
    let confirmContent = EditorConfirmContent(
      title: "変更を破棄しますか？", message: "元に戻せません。", confirmTitle: "破棄", label: "破棄")

    let blockingGates: [TransitionCase] = [
      .init(
        "⌥ 透かし", { faces.show(.peek, animated: false) }, { faces.show(.editor, animated: false) }),
      .init("ポップアップ", { pane.popup.open(pane.commitPopup) }, { pane.popup.close(.escape) }),
      .init("一覧", { pane.toggleItemList() }, { pane.itemList.close(.escape) }),
      .init("確認幕", { pane.confirm.show(confirmContent) {} }, { pane.confirm.close(.escape) }),
      .init("前面パレット", { wc.showWorkspacePalette() }, { wc.dismissPalette() }),
      .init("エディター非表示", { pane.isHidden = true }, { pane.isHidden = false }),
    ]
    for gate in blockingGates {
      pane.hoveredLinkDidChange(url, at: midPoint)
      XCTAssertNotNil(visibleHoverText(pane), "前提: \(gate.label) 前に表示中")
      gate.enter()
      XCTAssertNil(visibleHoverText(pane), "\(gate.label) で即消去される")
      pane.hoveredLinkDidChange(url, at: midPoint)
      XCTAssertNil(visibleHoverText(pane), "\(gate.label) 中は再出現を拒否する")
      gate.leave()
    }

    let clearTriggers: [TransitionCase] = [
      .init("タブ改名開始", { wc.beginTabRename() }, { wc.endTabRename() }),
      .init(
        "エディター→端末切替（フェード中）",
        {
          faces.reduceMotion = false
          faces.show(.tab, animated: true)
          XCTAssertTrue(faces.isFading, "前提: エディター→端末切替フェード中である")
        },
        {
          faces.show(.editor, animated: false)
          faces.reduceMotion = true
        }),
      .init("windowDidResignKey", { window.isKey = false }, { window.isKey = true }),
      .init(
        "appDidResignActive",
        {
          NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification, object: NSApp)
        }, {}),
    ]
    for trigger in clearTriggers {
      pane.hoveredLinkDidChange(url, at: midPoint)
      XCTAssertNotNil(visibleHoverText(pane), "前提: \(trigger.label) 前に表示中")
      trigger.enter()
      XCTAssertNil(visibleHoverText(pane), "\(trigger.label) で即消去される")
      trigger.leave()
    }

    pane.hoveredLinkDidChange(url, at: midPoint)
    XCTAssertNotNil(pane.linkHover)
    faces.removeFromSuperview()
    XCTAssertNil(pane.linkHover, "デタッチ時にオーバーレイを破棄する")
  }
}

// MARK: - Helpers

extension EditorLinkHoverTests {
  fileprivate struct TransitionCase {
    let label: String
    let enter: () -> Void
    let leave: () -> Void
    init(_ label: String, _ enter: @escaping () -> Void, _ leave: @escaping () -> Void) {
      self.label = label
      self.enter = enter
      self.leave = leave
    }
  }

  fileprivate struct EditorPaneFixture {
    let window: OrbeWindowFake
    let group: TabGroup
    let faces: GroupFacesView
    let pane: EditorPaneView
    let documentA: EditorDocument
    let fileB: URL
  }

  fileprivate struct WindowControllerEditorFixture {
    let window: OrbeWindowFake
    let controller: WindowController
    let faces: GroupFacesView
    let pane: EditorPaneView
  }

  fileprivate func makeEditorPaneFixture() throws -> EditorPaneFixture {
    let dir = TestScratch.caseDir.path
    let fileA = TestScratch.caseDir.appendingPathComponent("a.swift")
    let fileB = TestScratch.caseDir.appendingPathComponent("b.swift")
    try "let a = \"https://github.com/nakashima-takeo/orbe/pull/685\"\n".write(
      to: fileA, atomically: true, encoding: .utf8)
    try "let b = \"https://example.com/file-b\"\n".write(
      to: fileB, atomically: true, encoding: .utf8)

    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 900, height: 540))
    window.isKey = true
    holdUntilTestEnds(window)

    let group = TabGroup(key: dir)
    let faces = group.view
    let pane = faces.editor
    faces.frame = NSRect(x: 0, y: 0, width: 900, height: 540)
    window.contentView = faces
    faces.show(.editor, animated: false)
    let documentA = try group.editor.open(fileA, as: .pinned)
    pane.sessionDidChange()
    flush(window)
    return EditorPaneFixture(
      window: window, group: group, faces: faces, pane: pane, documentA: documentA, fileB: fileB)
  }

  fileprivate func makeWindowControllerEditorFixture() throws -> WindowControllerEditorFixture {
    let dir = TestScratch.caseDir.path
    let fileA = TestScratch.caseDir.appendingPathComponent("wc.swift")
    try "let url = \"https://example.com/wc\"\n".write(
      to: fileA, atomically: true, encoding: .utf8)
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir, activeTab: 0,
          tabs: [TabState(cwd: dir, agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(state).write(to: workspacesFile())

    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 900, height: 540))
    let controller = WindowController(window: window)
    holdUntilTestEnds(window)
    addTeardownBlock {
      MainActor.assumeIsolated {
        nextTurn()
        _ = controller
      }
    }
    window.isKey = true
    let tab = try XCTUnwrap(controller.activeTab)
    let faces = tab.group.view
    let pane = faces.editor
    faces.show(.editor, animated: false)
    _ = try tab.group.editor.open(fileA, as: .pinned)
    pane.sessionDidChange()
    flush(window)
    return WindowControllerEditorFixture(
      window: window, controller: controller, faces: faces, pane: pane)
  }

  func hoverCodeURL(
    _ rawURL: String, in document: EditorDocument, window: OrbeWindowFake, row: Int = 0
  ) throws {
    let surface = try XCTUnwrap(document.surface as? MetalTextSurface)
    let winPoint = try findWindowPoint(for: rawURL, in: surface, row: row, window: window)
    window.pointer = winPoint
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: winPoint, modifierFlags: [.command], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
    )
    surface.placeView.mouseMoved(with: event)
  }

  func findWindowPoint(
    for rawURL: String, in surface: MetalTextSurface, row: Int, window: OrbeWindowFake
  ) throws -> NSPoint {
    let view = surface.placeView
    XCTAssertTrue(window.makeFirstResponder(view), "前提: テキスト面へフォーカスを移せる")
    surface.flush()
    let y =
      surface.topInset
      + CGFloat(surface.rows.y(ofLine: row) - surface.scrollPosition.y)
      + surface.config.lineHeight / 2
    let startX = surface.surfaceLayout.column + 2
    var localPoint: CGPoint?
    for step in 0..<120 {
      let candidate = CGPoint(x: startX + CGFloat(step) * 6, y: y)
      if surface.link(at: candidate)?.raw == rawURL {
        localPoint = candidate
        break
      }
    }
    let found = try XCTUnwrap(localPoint, "前提: 本文中の URL 座標が見つかる: \(rawURL)")
    let origin = surface.place?.origin(of: surface) ?? .zero
    return view.convert(CGPoint(x: found.x + origin.x, y: found.y + origin.y), to: nil)
  }

  fileprivate func assertOverlayZOrder(
    _ overlay: LinkHoverOverlay, in pane: EditorPaneView, above bodyView: NSView
  ) throws {
    let subs = pane.belowBar.subviews
    let bodyIdx = try XCTUnwrap(subs.firstIndex(of: bodyView))
    let handleIdx = try XCTUnwrap(subs.firstIndex(of: pane.sidebarHandle))
    let overlayIdx = try XCTUnwrap(subs.firstIndex(of: overlay))
    let dockIdx = try XCTUnwrap(subs.firstIndex(of: pane.dockHost))
    XCTAssertGreaterThan(overlayIdx, bodyIdx, "ホバーオーバーレイは本体ビューより手前")
    XCTAssertGreaterThan(overlayIdx, handleIdx, "ホバーオーバーレイは sidebarHandle より手前")
    XCTAssertLessThan(overlayIdx, dockIdx, "ホバーオーバーレイは dockHost より背面")
  }

  func visibleHoverText(_ pane: EditorPaneView) -> String? {
    guard let overlay = pane.linkHover, !overlay.isHidden, let display = overlay.model.display
    else { return nil }
    return display.runs.map(\.text).joined()
  }
}

@MainActor
private extension EditorBody {
  var view: NSView? {
    switch self {
    case .document(let shown): shown.view
    case .rendered(let shown): shown.view
    case .diff(let list): list.stack.view
    case .pullRequestNotice, .empty: nil
    }
  }
}
