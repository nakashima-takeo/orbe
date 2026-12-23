import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 文字サイズのキーと、画面上で大きさが変わるもの・変わらないもの。
extension HarnessTextZoomTests {
  /// キーは、押したタブと裏にあるタブの両方の会話と入力欄に効き、変えた倍率は次の起動のために記録される。
  func testTextSizeKeysResizeEveryHarnessTabAndAreRemembered() throws {
    let (controller, tabs) = try openTwoHarnessTabs()
    let window = controller.window
    controller.select(.tab(tabs[0]))
    flush(window)
    let standard = try textSizes(in: tabs[0])
    try XCTUnwrap(tabs[0].harnessBody?.hostView).focus(in: window)

    func press(_ key: String) throws -> TextSizes {
      XCTAssertTrue(window.performKeyEquivalent(with: .key(key)), "⌘\(key)")
      flush(window)
      return try textSizes(in: tabs[0])
    }

    let larger = try press("=")
    XCTAssertGreaterThan(larger.conversation, standard.conversation)
    XCTAssertGreaterThan(larger.input, standard.input)
    let largest = try press("+")
    XCTAssertGreaterThan(largest.conversation, larger.conversation)
    XCTAssertGreaterThan(largest.input, larger.input)
    XCTAssertEqual(HarnessTextZoom.loaded().percent, controller.harnessTextZoom.percent)

    controller.select(.tab(tabs[1]))
    flush(window)
    XCTAssertEqual(try textSizes(in: tabs[1]), largest, "裏にあったタブ")
    controller.select(.tab(tabs[0]))
    try XCTUnwrap(tabs[0].harnessBody?.hostView).focus(in: window)

    XCTAssertEqual(try press("-"), larger)
    XCTAssertEqual(try press("0"), standard)
  }

  /// 会話を拡大しても、確認カードの差分は元の大きさのまま。
  func testInquiryCardKeepsItsTextSize() throws {
    let zoom = HarnessTextZoom()
    let hosting = NSHostingView(
      rootView: HarnessTabScreenView(model: DesignSceneFixtures.harnessInquiryPermissionModel())
        .environment(\.chromeTranslucency, ChromeTranslucency())
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
        .environment(\.harnessTextZoom, zoom))
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 920, height: 720), styleMask: [.borderless],
        backing: .buffered, defer: false))
    window.contentView = hosting
    flush(window)

    func fontSizes(isConversation: Bool) -> [CGFloat] {
      views(HarnessSelectableTextView.self, in: hosting)
        .filter { ($0 is HarnessInlineLinkTextView) == isConversation }
        .compactMap(\.font?.pointSize)
    }
    let conversation = try XCTUnwrap(fontSizes(isConversation: true).first)
    let card = fontSizes(isConversation: false)
    XCTAssertFalse(card.isEmpty, "前提: 確認カードに差分が出ている")

    for _ in 0..<5 { zoom.adjust(.increase) }
    flush(window)

    XCTAssertGreaterThan(try XCTUnwrap(fontSizes(isConversation: true).first), conversation)
    XCTAssertEqual(fontSizes(isConversation: false), card)
  }

  /// コードチップは中の文字を囲み、行の端でも切れない。
  func testCodeChipsFitTheirTextAtEveryTextSize() throws {
    let runs = [
      HarnessMarkdownInlineRun("lead", style: .code), HarnessMarkdownInlineRun(" と "),
      HarnessMarkdownInlineRun("tail", style: .code),
    ]
    for percent in [80, 200] {
      let metrics = HarnessTextMetrics(percent: percent)
      let hosting = NSHostingView(
        rootView: HarnessMarkdownInlineTextView(
          runs: runs, baseFont: metrics.nsFont(Theme.Typography.harnessMdBody),
          lineHeight: Theme.Typography.harnessMdBodyLineHeight
        )
        .environment(\.harnessTextMetrics, metrics))
      let window = holdUntilTestEnds(
        OrbeWindowFake(
          contentRect: NSRect(x: 0, y: 0, width: 420, height: 240), styleMask: [.borderless],
          backing: .buffered, defer: false))
      window.contentView = hosting
      flush(window)

      let view = try XCTUnwrap(views(HarnessInlineLinkTextView.self, in: hosting).first)
      let container = try XCTUnwrap(view.textContainer)
      let chips = view.harnessLayoutManager.codeChipRects(
        in: container, origin: view.textContainerOrigin)
      let font = try XCTUnwrap(
        view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
      let textWidth = ("lead" as NSString).size(withAttributes: [.font: font]).width
      XCTAssertEqual(chips.count, 2)
      XCTAssertGreaterThan(chips[0].width, textWidth, "\(percent)%")
      for chip in chips {
        XCTAssertGreaterThan(chip.height, font.ascender - font.descender, "\(percent)%")
        XCTAssertTrue(view.bounds.contains(chip), "チップが切れる: \(percent)%")
      }
    }
  }

  /// 表示行数を超える下書きは、大きさを変えても、書いている行が欄の中に見えている。
  func testInsertionPointStaysVisibleWhenALongDraftIsResized() throws {
    let coordinator = HarnessFocusCoordinator()
    let draft = (1...10).map { "\($0) 行目" }.joined(separator: "\n")
    func field(percent: Int) -> some View {
      let metrics = HarnessTextMetrics(percent: percent)
      let lineHeight = metrics.rowHeight(Theme.Layout.harnessComposerInputLineHeight)
      return HarnessComposerTextField(
        text: draft, programmaticSerial: 0, discardUndo: true, placeholder: "", isEditable: true,
        maxLines: 6,
        metrics: MessageTextView.Metrics(
          font: metrics.nsFont(Theme.Typography.harnessComposerInput), height: lineHeight,
          lineHeight: lineHeight, leading: 0, trailing: 0),
        focusCoordinator: coordinator, focusSlot: .composer, onWindowAttached: { _ in },
        onUserTextChange: { _ in }, onCompositionChange: { _ in }, onCommit: {},
        onKeyCommand: { _ in false }
      )
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxHeight: .infinity, alignment: .bottom)
    }
    let hosting = NSHostingView(rootView: field(percent: 100))
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 400), styleMask: [.borderless],
        backing: .buffered, defer: false))
    window.contentView = hosting
    flush(window)
    let textView = try XCTUnwrap(coordinator.composerTextView)
    let scroll = try XCTUnwrap(textView.enclosingScrollView)
    let end = (draft as NSString).length
    textView.setSelectedRange(NSRange(location: end, length: 0))
    textView.scrollRangeToVisible(textView.selectedRange())

    for percent in [200, 100, 90] {
      let height = scroll.frame.height
      hosting.rootView = field(percent: percent)
      flush(window)
      XCTAssertNotEqual(scroll.frame.height, height, "前提: 欄の高さが変わる")
      let layout = try XCTUnwrap(textView.layoutManager)
      let line = layout.lineFragmentRect(
        forGlyphAt: layout.glyphIndexForCharacter(at: end - 1), effectiveRange: nil
      ).offsetBy(dx: 0, dy: textView.textContainerOrigin.y)
      let visible = scroll.contentView.bounds
      XCTAssertGreaterThanOrEqual(line.minY, visible.minY - 0.5, "\(percent)%")
      XCTAssertLessThanOrEqual(line.maxY, visible.maxY + 0.5, "\(percent)%")
    }
  }

  /// 発話カードの文字は、スキル名が付いていても本文と同じ倍率で大きくなる。
  func testUserTurnTextGrowsWithTheConversation() {
    func height(percent: Int, skill: String?) -> CGFloat {
      let hosting = NSHostingView(
        rootView: HarnessUserTurnCardView(
          itemId: "u1", skill: skill, text: "1 行目\n2 行目\n3 行目\n4 行目", isFirst: true,
          spine: HarnessTurnSpineModel(), isStaticPreview: true
        )
        .environment(\.chromeFontResolver, ChromeFontResolver())
        .environment(\.harnessTextMetrics, HarnessTextMetrics(percent: percent))
        .frame(width: 600))
      return hosting.fittingSize.height
    }
    let padding = Theme.Layout.harnessUserCardPadY * 2 + Theme.Layout.harnessTurnBottomGap
    for skill in [nil, "/review"] {
      let standard = height(percent: 100, skill: skill) - padding
      let doubled = height(percent: 200, skill: skill) - padding
      XCTAssertEqual(doubled / standard, 2, accuracy: 0.1, skill ?? "スキル名なし")
    }
  }

  // MARK: - Helpers

  private struct TextSizes: Equatable {
    var conversation: CGFloat
    var input: CGFloat
  }

  private func textSizes(in tab: WorkspaceTab) throws -> TextSizes {
    let host = try XCTUnwrap(tab.harnessBody?.hostView)
    return TextSizes(
      conversation: try XCTUnwrap(
        views(HarnessInlineLinkTextView.self, in: host).first?.font?.pointSize),
      input: try XCTUnwrap(views(MessageTextView.self, in: host).first?.font?.pointSize))
  }

  /// 会話を表示したハーネスタブを 2 つ持つ窓。
  private func openTwoHarnessTabs() throws -> (WindowController, [WorkspaceTab]) {
    let dir = TestScratch.caseDir.path
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir, activeTab: 0,
          tabs: [TabState(cwd: dir, agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(state).write(to: workspacesFile())
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 920, height: 720), styleMask: [.borderless],
      backing: .buffered, defer: false)
    let controller = WindowController(window: window)
    holdUntilTestEnds(window)
    addTeardownBlock {
      MainActor.assumeIsolated {
        controller.finalizeHarnessForTermination()
        nextTurn()
      }
    }
    window.isKey = true
    let scene = DesignSceneFixtures.harnessMarkdownHeadingsAndCodeModel()
    let tabs = try (0..<2).map { _ in
      let opened = try XCTUnwrap(
        controller.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
      let tab = try XCTUnwrap(controller.controlResolveTab(opened.tabId))
      tab.harnessBody?.cancelResumeTask()
      let stream = try XCTUnwrap(tab.harnessBody?.hostView.streamModel)
      stream.previewSource = scene.previewSource
      stream.reloadAll()
      flush(window)
      return tab
    }
    return (controller, tabs)
  }

  private func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
    root.subviews.flatMap { [$0 as? V].compactMap { $0 } + views(type, in: $0) }
  }
}
