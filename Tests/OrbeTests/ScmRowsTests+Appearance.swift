import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ソース管理パネルの視覚・レイアウト境界——最小サイドバー幅（180pt）でのタブ行の右端ツール保持、
/// 変更 0 件時の「変更」タブ件数非表示、注記行の `editor.muted` 描画色。
extension ScmRowsTests {
  /// 最小サイドバー幅（180pt）で英語タブや 3 桁件数が出ても、右端ツール（再読込・「…」）が枠内に収まりクリップされない。
  @MainActor
  func testSidebarTabsKeepTrailingToolsInsideMinimumSidebarWidth() {
    let minWidth = Theme.Layout.editorSidebarMinWidth
    let toolsWidth = Theme.Layout.editorScmTool * 2 + Theme.Layout.editorScmToolGap
    let cases: [(Language, Int?)] = [(.en, nil), (.en, 120), (.ja, 120)]
    for (language, count) in cases {
      var trailingFrame: CGRect = .null
      let view = EditorSidebarTabs(
        items: [
          .init(
            tab: ScmPanel.Tab.changes, title: L10n.string(.editorScmChanges, language), count: count
          ),
          .init(tab: ScmPanel.Tab.graph, title: L10n.string(.editorScmGraph, language), count: nil),
        ],
        selected: .changes,
        select: { _ in },
        trailing: {
          HStack(spacing: Theme.Layout.editorScmToolGap) {
            Color.clear.frame(width: Theme.Layout.editorScmTool, height: Theme.Layout.editorScmTool)
            Color.clear.frame(width: Theme.Layout.editorScmTool, height: Theme.Layout.editorScmTool)
          }
          .background(
            GeometryReader { geometry in
              Color.clear.preference(
                key: TrailingFrameKey.self, value: geometry.frame(in: .named("tabs")))
            })
        }
      )
      .coordinateSpace(name: "tabs")
      .onPreferenceChange(TrailingFrameKey.self) { trailingFrame = $0 }
      .frame(width: minWidth)

      let host = NSHostingView(rootView: view)
      let height = host.fittingSize.height
      host.frame = NSRect(x: 0, y: 0, width: minWidth, height: height)
      let window = NSWindow(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      window.contentView = host
      holdUntilTestEnds(window)
      host.layoutSubtreeIfNeeded()
      nextTurn()

      XCTAssertEqual(
        trailingFrame.width, toolsWidth, accuracy: 0.5,
        "\(language) count=\(String(describing: count)): 右端ツール幅が潰れない")
      XCTAssertLessThanOrEqual(
        trailingFrame.maxX, minWidth - Theme.Layout.editorSidebarTabsPadX + 0.5,
        "\(language) count=\(String(describing: count)): 右端ツールが 180pt 枠内に収まる")
    }
  }

  /// 左の列の「変更」タブは、変更 0 件時は件数 `"0"` を出さず、変更が 1 件以上あるときだけ件数を表示する。
  @MainActor
  func testChangesTabHidesZeroCountAndShowsPositiveCount() throws {
    let repo = try TempGitRepo()
    let panel = ScmPanel(root: repo.root)
    let list = RowList(source: ScmListSource(panel: panel), rowHeight: Theme.Layout.editorRow)
    let graphList = RowList(
      source: CommitListSource(model: panel.commitTree),
      rowHeight: Theme.Layout.editorCommitListRowHeight)
    let panelHost = hostedPanel(
      ScmPanelView(panel: panel, list: list, graphList: graphList, focusBody: {})
        .environment(\.localization, LocalizationStore(language: .ja)))
    defer {
      panel.isShown = false
      panel.isLive = false
    }
    panel.isLive = true
    panel.isShown = true
    pumpMain(until: { panel.isManaged == true && !panel.changesArePending }, "0 件の status 完了")

    let expectedNone = try tabStrip(of: hostedPanel(referenceTabs(count: nil)))
    let expectedZero = try tabStrip(of: hostedPanel(referenceTabs(count: 0)))
    let expectedOne = try tabStrip(of: hostedPanel(referenceTabs(count: 1)))
    XCTAssertNotEqual(expectedNone, expectedZero, "前提: 件数 0 の有無で描画結果が区別できる")
    XCTAssertEqual(try tabStrip(of: panelHost), expectedNone, "0 件時は「変更」タブに件数 0 を出さない")

    try repo.write("added.txt", "hello\n")
    pumpMain(until: { panel.count == 1 }, "変更が 1 件増える")
    XCTAssertEqual(try tabStrip(of: panelHost), expectedOne, "1 件以上のときは件数 1 を表示する")
  }

  /// 注記の行（空区分「なし」等）は、コントラストの低い `editor.tertiary` ではなく契約色の `editor.muted` で描く。
  @MainActor
  func testNoteRowDrawsWithEditorMutedRatherThanTertiary() throws {
    let appearance = try XCTUnwrap(NSAppearance(named: .aqua))
    let view = ScmRowView(frame: NSRect(x: 0, y: 0, width: 200, height: Theme.Layout.editorScmNote))
    view.appearance = appearance
    view.show(.note(.staged, .empty), language: .ja, emoji: nil)

    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: Int(Theme.Layout.editorScmNote),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
    appearance.performAsCurrentDrawingAppearance {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      context.cgContext.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      context.cgContext.fill(CGRect(x: 0, y: 0, width: 200, height: Theme.Layout.editorScmNote))
      view.draw(view.bounds)
      NSGraphicsContext.restoreGraphicsState()
    }

    // Light モードで editor.muted は #736b89（R≈115）、editor.tertiary は #aca4bd（R≈172）。
    var darkestRed = 255
    for y in 0..<bitmap.pixelsHigh {
      for x in 0..<bitmap.pixelsWide {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        darkestRed = min(darkestRed, Int((color.redComponent * 255).rounded()))
      }
    }
    XCTAssertLessThan(
      darkestRed, 145,
      "注記行の文字色が editor.muted（R≈115）の濃さで描かれ、editor.tertiary（R≈172）ではない")
  }

  @MainActor
  private func referenceTabs(count: Int?) -> some View {
    EditorSidebarPanel {
      EditorSidebarTabs(
        items: [
          .init(
            tab: ScmPanel.Tab.changes, title: L10n.string(.editorScmChanges, .ja), count: count),
          .init(tab: ScmPanel.Tab.graph, title: L10n.string(.editorScmGraph, .ja), count: nil),
        ],
        selected: .changes,
        select: { _ in },
        trailing: { EmptyView() }
      )
      Spacer(minLength: 0)
    }
  }

  @MainActor
  private func hostedPanel<V: View>(_ view: V) -> NSView {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: Theme.Layout.editorSidebar, height: 120)
    host.appearance = NSAppearance(named: .darkAqua)
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    holdUntilTestEnds(window)
    return host
  }

  /// 左の列の上端にあるタブ領域（左 140pt × 高さ 38pt）を描画したビットマップ。
  @MainActor
  private func tabStrip(of host: NSView) throws -> Data {
    host.layoutSubtreeIfNeeded()
    nextTurn()
    host.layoutSubtreeIfNeeded()
    let height =
      Theme.Layout.editorSidebarTabsTop + Theme.Layout.editorSidebarTab
      + Theme.Layout.editorSidebarTabsBottom
    let rect = NSRect(x: 0, y: 0, width: 140, height: height)
    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
    host.cacheDisplay(in: rect, to: rep)
    return try XCTUnwrap(rep.tiffRepresentation)
  }
}

private struct TrailingFrameKey: PreferenceKey {
  static let defaultValue: CGRect = .null

  static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
    let next = nextValue()
    if !next.isNull { value = next }
  }
}
