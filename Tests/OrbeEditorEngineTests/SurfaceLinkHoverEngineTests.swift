import AppKit
import Carbon.HIToolbox
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// テキストエンジン単一ホバー解決点（コード本文の `⌘` ホバー元記述文字列・通常文書スクロール追従・
/// 焦点喪失／`makeKey`／`stackTextDidTakePrimary` 解除、および `ZoneButton.linkPreview` の PR コメント／
/// PR 概要通常ホバー・`ZoneHits.hasSameTargets` 差分・ドラッグ／右クリック／退出／非表示／デタッチ解除）を守る。
@MainActor
final class SurfaceLinkHoverEngineTests: EngineTestCase {
  /// コード本文は焦点あり＋`⌘` ホバーでのみパーセント符号化前の元記述文字列を通知し、
  /// 通常コード画面のスクロール・`⌘` 解除・焦点喪失・ドラッグ・右クリックで即座に消去する。
  func testCodeBodyCommandHoverReportsRawURLTracksScrollAndClearsOnReleaseAndFocusLoss() throws {
    let rawURL = "https://example.com/日本語/\u{202E}spoof"
    let text = "prefix \(rawURL) suffix\n" + (0..<40).map { "line \($0)" }.joined(separator: "\n")
    let host = RecordingHost()
    let fx = makeCodeDocument(text: text, host: host)
    let (surface, stack, window) = (fx.surface, fx.stack, fx.window)
    let view = stack.place.view
    let urlPoint = try XCTUnwrap(findURLPoint(in: surface, rawURL: rawURL))
    let windowPoint = view.convert(urlPoint, to: nil)
    window.pointer = windowPoint

    // 1. 無修飾では発火せず、⌘ 押下＋焦点ありで元記述文字列が通知される。
    view.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "無修飾のコード本文ホバーでは通知しない")

    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [.command], in: window))
    XCTAssertEqual(
      host.latestHoveredLink, rawURL,
      "⌘ ホバーでパーセント符号化前の日本語・Bidi 制御文字を含む元記述文字列を返す")
    XCTAssertTrue(stack.place.hasPointerTargets, "通常コード文書でもスクロール追従対象になる")

    // 2. 通常コード画面のスクロールで refreshPointerIfDirty が走り、行が離れると自動消去される。
    surface.scroll(to: RowPosition(line: 20))
    stack.flush()
    XCTAssertNil(host.latestHoveredLink, "通常コード画面のスクロールでリンクが外れると即消去する")

    // 3. 先頭へ戻し、flagsChanged での ⌘ 押下／解放・ドラッグ・右クリック・焦点喪失で消去される。
    surface.scroll(to: RowPosition(line: 0))
    stack.flush()
    view.flagsChanged(
      with: try makeFlagsEvent(keyCode: UInt16(kVK_Command), flags: [.command], in: window))
    XCTAssertEqual(host.latestHoveredLink, rawURL)
    view.flagsChanged(
      with: try makeFlagsEvent(keyCode: UInt16(kVK_Command), flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "⌘ 解放で即消去する")

    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [.command], in: window))
    XCTAssertEqual(host.latestHoveredLink, rawURL)
    view.mouseDragged(
      with: try makeMouseEvent(.leftMouseDragged, at: windowPoint, flags: [.command], in: window))
    XCTAssertNil(host.latestHoveredLink, "ドラッグ開始で即消去する")

    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [.command], in: window))
    XCTAssertEqual(host.latestHoveredLink, rawURL)
    _ = view.menu(
      for: try makeMouseEvent(.rightMouseDown, at: windowPoint, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "右クリックメニュー要求で即消去する")

    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [.command], in: window))
    XCTAssertEqual(host.latestHoveredLink, rawURL)
    window.makeFirstResponder(nil)
    XCTAssertNil(host.latestHoveredLink, "フォーカス喪失でコード本文の ⌘ ホバーを即消去する")
  }

  /// 絵の差し込み（PR コメント）とスタック絵区画（PR 概要）の `ZoneButton.linkPreview` は
  /// 通常ホバーで通知され、非リンクボタンでは通知されず、`linkPreview` 変更のみの `redrawZone` にも追従する。
  func testZoneButtonLinkPreviewSupportsNormalHoverDistinguishesUIButtonsAndTracksRedraw() throws {
    let fx = makePullRequestZonesFixture()
    let (host, stack, window, view) = (fx.host, fx.stack, fx.window, fx.stack.place.view)

    // 1. PR 概要の Markdown リンク（通常ホバー、⌘ 不要）。
    let overviewLinkWin = view.convert(CGPoint(x: 40, y: 20), to: nil)
    window.pointer = overviewLinkWin
    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: overviewLinkWin, flags: [], in: window))
    XCTAssertEqual(host.latestHoveredLink, fx.overviewURL, "PR 概要のリンクボタンは通常ホバーで通知される")

    // 2. 同一矩形のまま linkPreview だけ書き換わった redrawZone にも追従する（hasSameTargets 検証）。
    fx.setOverviewURL("https://github.com/nakashima-takeo/orbe/pull/700")
    stack.redrawZone(fx.overviewZone)
    stack.flush()
    XCTAssertEqual(
      host.latestHoveredLink, fx.overviewURL,
      "同一矩形のまま linkPreview のみ変わった描き直しでもホバー URL が更新される")

    // 3. linkPreview == nil の UI ボタン上ではプレビューを出さない。
    let uiButtonWin = view.convert(CGPoint(x: 180, y: 20), to: nil)
    window.pointer = uiButtonWin
    view.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: uiButtonWin, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "非リンク UI ボタン上では URL プレビューを出さない")

    // 4. PR コメント zone 内のリンクボタンへ移ると通常ホバーで通知され、フォーカス喪失では消えず exit/hide/detach で消える。
    let commentBlock = try XCTUnwrap(
      fx.surface.rows.block(ofZone: ObjectIdentifier(fx.commentZone)))
    let commentButtonY = 60 + CGFloat(fx.surface.rows.top(ofBlock: commentBlock)) + 18
    let commentLinkWin = view.convert(
      CGPoint(x: fx.surface.surfaceLayout.text.minX + 40, y: commentButtonY), to: nil)
    window.pointer = commentLinkWin
    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: commentLinkWin, flags: [], in: window))
    XCTAssertEqual(
      host.latestHoveredLink, "https://example.com/pr-comment",
      "PR コメントのリンクボタンは通常ホバーで通知される")

    stack.place.updateFocus(false)
    XCTAssertEqual(
      host.latestHoveredLink, "https://example.com/pr-comment",
      "フォーカス喪失で通常ホバーの PR リンクは消さない")

    try assertZoneLinkClears(at: commentLinkWin, view: view, host: host, window: window)
  }

  /// AppKit 合成の `.cursorUpdate`（座標 `(0, 0)`・修飾キー空）や修飾キー空の `.mouseEntered` が届いても、
  /// 現在のポインタ位置と修飾キー状態を参照して `⌘` ホバーの下線・プレビューがちらつかず維持・解除される。
  func testSyntheticCursorUpdateAndMouseEnteredPreserveCommandHoverState() throws {
    let rawURL = "https://example.com/cursor-update-stable"
    let host = RecordingHost()
    let fx = makeCodeDocument(text: "see \(rawURL) here\n", host: host)
    let (surface, stack, window) = (fx.surface, fx.stack, fx.window)
    let view = stack.place.view
    let urlPoint = try XCTUnwrap(findURLPoint(in: surface, rawURL: rawURL))
    let windowPoint = view.convert(urlPoint, to: nil)
    window.pointer = windowPoint

    var liveFlags: NSEvent.ModifierFlags = [.command]
    view.currentModifierFlags = { liveFlags }

    // 1. ⌘ ホバー成立中に AppKit 合成 .cursorUpdate（location: .zero, flags: []）が届いても維持される。
    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [.command], in: window))
    XCTAssertNotNil(surface.linkPointer)
    XCTAssertEqual(host.latestHoveredLink, rawURL)

    let syntheticCursorUpdate = try makeEnterExitEvent(.cursorUpdate, at: .zero, in: window)
    view.cursorUpdate(with: syntheticCursorUpdate)
    XCTAssertNotNil(surface.linkPointer, "合成 .cursorUpdate でも ⌘ 押下中は下線を維持する")
    XCTAssertEqual(host.latestHoveredLink, rawURL, "合成 .cursorUpdate でも ⌘ 押下中はプレビューを維持する")

    // 2. ⌘ が離れている状態で合成 .cursorUpdate が届けば下線・プレビューともに消去される。
    liveFlags = []
    view.cursorUpdate(with: syntheticCursorUpdate)
    XCTAssertNil(surface.linkPointer, "⌘ 非押下時の合成 .cursorUpdate では下線を消去する")
    XCTAssertNil(host.latestHoveredLink, "⌘ 非押下時の合成 .cursorUpdate ではプレビューを消去する")

    // 3. ⌘ 押下中に修飾キー空の .mouseEntered が届いても下線とプレビューが揃う。
    liveFlags = [.command]
    view.mouseEntered(with: try makeEnterExitEvent(.mouseEntered, at: windowPoint, in: window))
    XCTAssertNotNil(surface.linkPointer, "修飾キー空の .mouseEntered でも ⌘ 押下中は下線を付ける")
    XCTAssertEqual(host.latestHoveredLink, rawURL, "修飾キー空の .mouseEntered でも ⌘ 押下中はプレビューを出す")
  }

  // MARK: - Helpers

  private struct CodeFixture {
    let surface: MetalTextSurface
    let stack: MetalSurfaceStack
    let window: PointerWindow
  }

  private struct PullRequestZonesFixture {
    let host: RecordingHost
    let stack: MetalSurfaceStack
    let surface: MetalTextSurface
    let overviewZone: DynamicLinkZone
    let commentZone: DynamicLinkZone
    let window: PointerWindow
    let getOverviewURL: () -> String
    let setOverviewURL: (String) -> Void
    var overviewURL: String { getOverviewURL() }
  }

  private func assertZoneLinkClears(
    at windowPoint: NSPoint, view: MetalTextView, host: RecordingHost, window: PointerWindow
  ) throws {
    view.mouseExited(with: try makeExitEvent(at: windowPoint, in: window))
    XCTAssertNil(host.latestHoveredLink, "mouseExited で即消去する")

    view.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [], in: window))
    XCTAssertNotNil(host.latestHoveredLink)
    view.isHidden = true
    XCTAssertNil(host.latestHoveredLink, "viewDidHide で即消去する")
    view.isHidden = false

    view.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [], in: window))
    XCTAssertNotNil(host.latestHoveredLink)
    window.contentView = nil
    XCTAssertNil(host.latestHoveredLink, "デタッチ（viewWillMove(toWindow: nil)）で即消去する")
  }

  private func makePullRequestZonesFixture() -> PullRequestZonesFixture {
    let host = RecordingHost()
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.host = host
    let window = makePointerWindow(hosting: stack.view, width: 500, height: 320)

    var overviewURL = "https://github.com/nakashima-takeo/orbe/pull/685"
    let overviewZone = DynamicLinkZone {
      ZonePicture.single(
        height: 60,
        elements: [
          .button(
            ZoneButton(
              id: "overview-link", frame: CGRect(x: 10, y: 10, width: 120, height: 24),
              linkPreview: overviewURL)),
          .button(
            ZoneButton(
              id: "overview-ui-btn", frame: CGRect(x: 150, y: 10, width: 100, height: 24),
              linkPreview: nil)),
        ])
    }

    let rope = TextRope("code line 0\ncode line 1")
    let content = SurfaceContent(text: rope, roles: RoleRuns(length: rope.length), version: 1)
    let delegate = StaticContentDelegate(content: content)
    let surface = MetalTextSurface(style: Self.style(), omittedLabel: { "\($0)" })
    surface.delegate = delegate
    surface.host = host
    let commentZone = DynamicLinkZone {
      ZonePicture.single(
        height: 44,
        elements: [
          .button(
            ZoneButton(
              id: "comment-link", frame: CGRect(x: 10, y: 8, width: 120, height: 24),
              linkPreview: "https://example.com/pr-comment"))
        ])
    }
    var presentation = SurfacePresentation()
    presentation.showsMinimap = false
    var rows = SurfaceRows()
    rows.insertions = [RowInsertion(line: 1, content: .zone(commentZone))]
    surface.setPresentation(presentation, rows: rows)

    stack.setSections(
      [
        StackSection(id: "overview", header: nil, body: .picture(overviewZone)),
        StackSection(id: "diff", header: nil, body: .surface(surface)),
      ], layout: StackLayout())
    stack.keySurface = surface
    stack.flush()
    addTeardownBlock { @MainActor in
      _ = delegate
      window.contentView = nil
      stack.close()
    }
    return PullRequestZonesFixture(
      host: host, stack: stack, surface: surface, overviewZone: overviewZone,
      commentZone: commentZone, window: window,
      getOverviewURL: { overviewURL }, setOverviewURL: { overviewURL = $0 })
  }

  private func makeCodeDocument(text: String, host: RecordingHost) -> CodeFixture {
    let style = Self.style()
    let surface = MetalTextSurface(style: style, omittedLabel: { "\($0)" })
    let rope = TextRope(text)
    let delegate = StaticContentDelegate(
      content: SurfaceContent(text: rope, roles: RoleRuns(length: rope.length), version: 1))
    surface.delegate = delegate
    surface.host = host
    let stack = MetalSurfaceStack(style: style, overview: .document)
    stack.host = host
    stack.setSections(
      [StackSection(id: "doc", header: nil, body: .surface(surface))], layout: .init())
    stack.keySurface = surface
    let window = makePointerWindow(hosting: stack.view, width: 640, height: 320)
    window.makeFirstResponder(stack.view)
    stack.flush()
    addTeardownBlock { @MainActor in
      _ = delegate
      window.contentView = nil
      stack.close()
    }
    return CodeFixture(surface: surface, stack: stack, window: window)
  }

  private func makePointerWindow(hosting view: NSView, width: CGFloat, height: CGFloat)
    -> PointerWindow
  {
    let rect = NSRect(x: 0, y: 0, width: width, height: height)
    let window = PointerWindow(
      contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
    window.answersAsKey = true
    view.frame = rect
    window.contentView = view
    return window
  }

  private func findURLPoint(in surface: MetalTextSurface, rawURL: String) -> CGPoint? {
    let y = surface.topInset + surface.config.lineHeight / 2
    let startX = surface.surfaceLayout.column + 2
    for step in 0..<80 {
      let pt = CGPoint(x: startX + CGFloat(step) * 6, y: y)
      if surface.linkMatch(at: pt)?.raw == rawURL {
        return pt
      }
    }
    return nil
  }

  private func makeMouseEvent(
    _ type: NSEvent.EventType, at windowPoint: NSPoint, flags: NSEvent.ModifierFlags,
    in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: windowPoint, modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
        pressure: 0))
  }

  private func makeFlagsEvent(
    keyCode: UInt16, flags: NSEvent.ModifierFlags, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode))
  }

  private func makeExitEvent(at windowPoint: NSPoint, in window: NSWindow) throws -> NSEvent {
    try makeEnterExitEvent(.mouseExited, at: windowPoint, in: window)
  }

  private func makeEnterExitEvent(
    _ type: NSEvent.EventType, at windowPoint: NSPoint, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: type, location: windowPoint, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil))
  }
}

@MainActor
private final class StaticContentDelegate: TextSurfaceDelegate {
  let content: SurfaceContent
  init(content: SurfaceContent) { self.content = content }
  func surface(_ surface: any TextSurface, didChange edits: [TextEdit]) {}
  func surface(_ surface: any TextSurface, focusDidChange focused: Bool) {}
  func surfaceDidChangeViewport(_ surface: any TextSurface) {}
  func surfaceDidChangeSelection(_ surface: any TextSurface) {}
  func surfaceContent(_ surface: any TextSurface) -> SurfaceContent { content }
}

@MainActor
private final class DynamicLinkZone: SurfaceZone {
  let build: () -> ZonePicture
  init(_ build: @escaping () -> ZonePicture) { self.build = build }
  func picture(width: CGFloat) -> ZonePicture { build() }
  func zone(_ event: ZoneEvent) {}
}
