import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessTextZoomTests {
  func testTextSizeKeysResizeEveryHarnessTabAndAreRemembered() throws {
    let (controller, tabs) = try openTwoHarnessTabs()
    let window = controller.window
    controller.session.select(.tab(tabs[0]))
    flush(window)
    let standard = try textSizes(in: tabs[0], of: controller)
    try XCTUnwrap(controller.harnessHost(of: tabs[0])).focus(in: window)

    func press(_ key: String) throws -> TextSizes {
      XCTAssertTrue(window.performKeyEquivalent(with: .key(key)), "⌘\(key)")
      flush(window)
      return try textSizes(in: tabs[0], of: controller)
    }

    let larger = try press("=")
    XCTAssertGreaterThan(larger.conversation, standard.conversation)
    XCTAssertGreaterThan(larger.input, standard.input)
    let largest = try press("+")
    XCTAssertGreaterThan(largest.conversation, larger.conversation)
    XCTAssertGreaterThan(largest.input, larger.input)
    XCTAssertEqual(HarnessTextZoom.loaded().percent, controller.harnessTextZoom.percent)

    controller.session.select(.tab(tabs[1]))
    flush(window)
    XCTAssertEqual(try textSizes(in: tabs[1], of: controller), largest, "裏にあったタブ")
    controller.session.select(.tab(tabs[0]))
    try XCTUnwrap(controller.harnessHost(of: tabs[0])).focus(in: window)

    XCTAssertEqual(try press("-"), larger)
    XCTAssertEqual(try press("0"), standard)
  }

  func testInquiryCardKeepsItsTextSize() throws {
    let zoom = HarnessTextZoom()
    let model = DesignSceneFixtures.harnessInquiryPermissionModel()
    let hosting = NSHostingView(
      rootView: HarnessTabScreenView(model: model)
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

    func fontSizes(in region: HarnessFocusCoordinator.ContentRegion) throws -> [CGFloat] {
      let anchor = try XCTUnwrap(model.focusCoordinator.anchorView(for: region))
      return try views(HarnessSelectableTextView.self, in: hosting)
        .filter {
          !$0.string.isEmpty && $0.convert($0.visibleRect, to: anchor).intersects(anchor.bounds)
        }
        .map { view in
          let font = try XCTUnwrap(
            view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
          return font.pointSize
        }
    }
    let conversation = try XCTUnwrap(fontSizes(in: .stream).first)
    let card = try fontSizes(in: .dock)
    XCTAssertFalse(card.isEmpty, "前提: 確認カードに差分が出ている")

    for _ in 0..<5 { zoom.adjust(.increase) }
    flush(window)

    XCTAssertGreaterThan(try XCTUnwrap(fontSizes(in: .stream).first), conversation)
    XCTAssertEqual(try fontSizes(in: .dock), card)
  }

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
      let bleed = view.bleed
      let horizontal = bleed.leading + bleed.trailing
      let minimum = CGSize(
        width: horizontal, height: ceil(view.targetLineHeight) + bleed.top + bleed.bottom)
      XCTAssertGreaterThan(horizontal, 0)
      for width in [horizontal - 1, horizontal] {
        XCTAssertEqual(view.fittingSize(for: ProposedViewSize(width: width, height: nil)), minimum)
      }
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

  func testUserTurnTextGrowsWithTheConversation() {
    func height(percent: Int, skill: String?) -> CGFloat {
      let hosting = NSHostingView(
        rootView: HarnessUserTurnCardView(
          itemId: "u1", skill: skill, text: "1 行目\n2 行目\n3 行目\n4 行目",
          spine: HarnessTurnSpineModel(), isStaticPreview: true
        )
        .environment(\.harnessTextMetrics, HarnessTextMetrics(percent: percent))
        .frame(width: 600))
      return hosting.fittingSize.height
    }
    let padding = Theme.Layout.harnessUserCardPadY * 2
    for skill in [nil, "/review"] {
      let standard = height(percent: 100, skill: skill) - padding
      let doubled = height(percent: 200, skill: skill) - padding
      XCTAssertEqual(doubled / standard, 2, accuracy: 0.1, skill ?? "スキル名なし")
    }
  }

  private struct TextSizes: Equatable {
    var conversation: CGFloat
    var input: CGFloat
  }

  private func textSizes(in tab: WorkspaceTab, of controller: WindowController) throws -> TextSizes
  {
    let host = try XCTUnwrap(controller.harnessHost(of: tab))
    return TextSizes(
      conversation: try XCTUnwrap(
        views(HarnessInlineLinkTextView.self, in: host).first?.font?.pointSize),
      input: try XCTUnwrap(views(MessageTextView.self, in: host).first?.font?.pointSize))
  }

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
        controller.session.finalizeHarnessForTermination()
        nextTurn()
      }
    }
    window.isKey = true
    let scene = DesignSceneFixtures.harnessMarkdownHeadingsAndCodeModel()
    let tabs = try (0..<2).map { _ in
      let opened = try XCTUnwrap(
        controller.session.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
      let tab = try XCTUnwrap(controller.session.controlResolveTab(opened.tabId))
      tab.harnessBody?.cancelResumeTask()
      let stream = try XCTUnwrap(controller.harnessHost(of: tab)?.streamModel)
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
