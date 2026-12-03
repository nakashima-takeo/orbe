import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ブラウザツールバーの単一ツリー配置（`BrowserToolbarLayout`）と URL 入力欄アイデンティティを守る。
/// 全面めくり・幅変更で URL 欄編集（文字列・IME・field editor 焦点）が破棄されないこと、
/// 最小右シート幅・極狭閉じプレビュー幅で主要 6 ボタンが左クリップされず、幅不足の全面めくりで
/// 案内ピルだけが 0×0 に畳まれることを検証する。
extension BrowserLayerViewTests {
  /// 右シート最小幅（240pt）でも主要 6 ボタンと URL 欄が収まり（Console は 0×0 へ退避）、
  /// URL 編集時は全幅展開し、全面 Peek の狭幅では案内ピルが先に省略されてボタンが切れない。
  func testToolbarFitsAllActionButtonsAtMinimumSheetWidthAndDropsPeekPillWhenNarrow() throws {
    let leading = Theme.Layout.browserBarLeading
    let trailing = Theme.Layout.browserBarTrailing
    let button = Theme.Layout.browserIconButton
    let gap = Theme.Layout.browserBarGap
    let leftSpan = leading + button * 4 + gap * 4
    let rightTwoSpan = trailing + button * 2 + gap * 2

    // 1. 240pt 最小右シート幅（非編集中）: Console が 0×0 へ退避し、主要 6 ボタンと URL 欄が収まる。
    let frames240 = measureToolbarLayout(
      width: BrowserResizeSession.closeThresholdWidth, showsPeekPill: false)
    let url240 = try XCTUnwrap(frames240["url"])
    XCTAssertGreaterThanOrEqual(url240.minX, leftSpan, "240pt 右シートで左 4 ボタン側へはみ出さない")
    XCTAssertLessThanOrEqual(
      url240.maxX, BrowserResizeSession.closeThresholdWidth - rightTwoSpan,
      "240pt 右シートで右端 2 ボタンを押し出さない")
    XCTAssertGreaterThan(url240.width, 30, "240pt 右シートでも URL 欄幅を確保する")
    XCTAssertEqual(frames240["console"]?.size, .zero, "240pt 右シートでは Console ボタンを 0×0 へ畳む")
    XCTAssertLessThanOrEqual(
      frames240["more"]?.maxX ?? 999, BrowserResizeSession.closeThresholdWidth - trailing + 0.5)

    // 2. 実 BrowserBarRoot の URL 編集中は他ボタンを畳み、ツールバー全幅へ展開する。
    let sheetHosted = hostBrowser()
    sheetHosted.browser.setMode(.sheet, animated: false)
    sheetHosted.browser.setSheetRatio(BrowserResizeSession.minRatio)
    let editingRect240 = try measureEditingURLField(in: sheetHosted, width: 800)
    XCTAssertEqual(
      sheetHosted.browser.sheetView.frame.width, BrowserResizeSession.closeThresholdWidth,
      accuracy: 0.5)
    XCTAssertEqual(
      editingRect240.minX, leading + Theme.Layout.browserURLPadLeading, accuracy: 1.0,
      "URL 編集中は左端余白まで全幅展開する")
    XCTAssertEqual(
      editingRect240.maxX,
      BrowserResizeSession.closeThresholdWidth - leading - Theme.Layout.browserURLPadTrailing,
      accuracy: 1.0, "URL 編集中は右端余白まで全幅展開する")

    // 3. 全面 Peek: 広幅（600pt）では案内ピルと Console が並び、狭幅（320pt）では案内ピルを先に省略する。
    let wide = measureToolbarLayout(width: 600, showsPeekPill: true)
    let narrow = measureToolbarLayout(width: 320, showsPeekPill: true)
    XCTAssertEqual(wide["pill"]?.width ?? 0, 96, accuracy: 0.5, "600pt 全面 Peek では案内ピルを表示する")
    XCTAssertEqual(wide["console"]?.width ?? 0, button, accuracy: 0.5)
    XCTAssertEqual(narrow["pill"]?.size, .zero, "320pt 全面 Peek では案内ピルを先に 0×0 へ畳む")
    XCTAssertEqual(
      narrow["console"]?.width ?? 0, button, accuracy: 0.5,
      "320pt 全面 Peek では案内ピルのみ退避し Console ボタンは残る")
    XCTAssertGreaterThanOrEqual(
      narrow["url"]?.minX ?? -1, leftSpan, "320pt 全面 Peek で左 4 ボタン側へはみ出さない")
    XCTAssertLessThanOrEqual(
      narrow["more"]?.maxX ?? 999, 320 - trailing + 0.5, "320pt 全面 Peek で右端ボタンを押し出さない")

    // 4. 240pt 右シート非編集中（赤バッジあり／なし）: 0×0 退避 Console が URL 欄右端クリックを乗っ取らず、⋯ も反応する。
    assertCollapsedConsoleDoesNotHijackURLOrMoreClicksAt240pt(in: sheetHosted)
  }

  private func assertCollapsedConsoleDoesNotHijackURLOrMoreClicksAt240pt(in hosted: Hosted) {
    let (window, browser) = (hosted.window, hosted.browser)
    browser.cancelURLEditing()
    placeOffscreen(window)
    for errorCount in [0, 5] {
      browser.toolbar.consoleErrorCount = errorCount
      browser.setConsoleOpen(false, focusingBrowser: false)
      browser.closePopover()
      flush(window)
      let barY = stageSize.height - Theme.Layout.browserBar / 2
      let sheetMinX = browser.sheetView.frame.minX
      // URL 欄右端付近（退避した Console ボタンが中心寄せで左にはみ出していた位置）を実クリック。
      let urlRightX = sheetMinX + 240 - Theme.Layout.browserBarTrailing - 26 * 2 - 4 * 2 - 8
      clickWindowPoint(NSPoint(x: urlRightX, y: barY), in: window)
      XCTAssertFalse(
        browser.consoleModel.isOpen,
        "240pt 非編集中(err=\(errorCount))で退避 Console が URL 欄クリックを奪わない")
      XCTAssertTrue(
        browser.isEditingURL,
        "240pt 非編集中(err=\(errorCount))の URL 欄右端実クリックで URL 編集に入る")
      browser.cancelURLEditing()
      flush(window)
      let moreX = sheetMinX + 240 - Theme.Layout.browserBarTrailing - 13
      clickWindowPoint(NSPoint(x: moreX, y: barY), in: window)
      XCTAssertEqual(browser.popoverState, .moreMenu, "240pt 非編集中で ⋯ ボタンが実クリックできる")
      browser.closePopover()
    }
  }

  /// 全面表示で URL 欄を本物の `BrowserInlineTextField`（field editor＋IME 未確定文字あり）で編集中に、
  /// `setPeeking(true)` → ピル表示閾値（`browserURLPeekMinWidth`）を跨ぐ幅変更 → `setPeeking(false)` を
  /// 往復しても、編集状態・入力文字列・IME 未確定文字・field editor 焦点・`NSTextField` 実体が破棄されない。
  func testFullPeekAndWidthThresholdCrossingPreserveURLEditingAndIME() throws {
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.setPeekUnderlay(.editor)
    resizeHosted(hosted, width: 600)

    let editor = try beginAndFocusURLField(in: hosted)
    let originalField = try XCTUnwrap(firstTextField(in: browser.barHost))
    replaceAll("https://draft.example/", in: editor)
    markComposing(editor, "けんさく")
    let expectedText = editor.string

    func assertIntact(_ phase: String, file: StaticString = #filePath, line: UInt = #line) {
      flush(window)
      nextTurn(file: file, line: line)
      XCTAssertTrue(browser.isEditingURL, "\(phase): URL 編集状態が維持される", file: file, line: line)
      XCTAssertTrue(
        firstTextField(in: browser.barHost) === originalField,
        "\(phase): NSTextField の構造的アイデンティティが保たれる", file: file, line: line)
      XCTAssertTrue(
        window.firstResponder === editor, "\(phase): field editor の焦点が保たれる",
        file: file, line: line)
      XCTAssertTrue(editor.hasMarkedText(), "\(phase): IME 未確定文字列が維持される", file: file, line: line)
      XCTAssertEqual(editor.string, expectedText, "\(phase): 入力文字列が維持される", file: file, line: line)
    }

    browser.setPeeking(true, animated: false)
    assertIntact("全面 Peek 開始")

    resizeHosted(hosted, width: 280)
    assertIntact("Peek ピル省略幅（280pt）への縮小")

    resizeHosted(hosted, width: 600)
    assertIntact("Peek ピル再表示幅（600pt）への拡大")

    browser.setPeeking(false, animated: false)
    assertIntact("全面 Peek 解除")
  }

  /// 極狭幅（`120pt` 閉じプレビュー等 `176pt` 未満）で `BrowserToolbarLayout` と実 `BrowserBarRoot` を
  /// 配置しても左端サイドバーボタンが `x >= bounds.minX` で左クリップされず、幅不足の全面めくりでは
  /// Peek ピルが 0×0 に畳まれ URL 欄・主要 6 ボタンが壊れない。
  func testToolbarLayoutAlignsLeadingAtUltraNarrowWidthAndCollapsesPeekPillToZero() throws {
    let leading = Theme.Layout.browserBarLeading
    let trailing = Theme.Layout.browserBarTrailing
    let button = Theme.Layout.browserIconButton
    let gap = Theme.Layout.browserBarGap

    // 1. 極狭幅 120pt（閉じプレビュー最小幅）: 左端ボタンが左クリップされず左詰めに収まる。
    let frames120 = measureToolbarLayout(width: 120, showsPeekPill: false)
    XCTAssertEqual(
      frames120["sidebar"]?.minX ?? -1, leading, accuracy: 0.5, "120pt でサイドバーボタンが左クリップされない")
    XCTAssertEqual(frames120["sidebar"]?.width ?? 0, button, accuracy: 0.5)
    XCTAssertEqual(frames120["back"]?.minX ?? -1, leading + button + gap, accuracy: 0.5)
    XCTAssertEqual(frames120["forward"]?.minX ?? -1, leading + (button + gap) * 2, accuracy: 0.5)
    XCTAssertEqual(frames120["reload"]?.minX ?? -1, leading + (button + gap) * 3, accuracy: 0.5)
    XCTAssertEqual(frames120["url"]?.width ?? -1, 0, accuracy: 0.5, "極狭幅では URL 欄は幅 0 に畳まれる")

    // 2. 実 BrowserBarRoot の 120pt で URL 編集開始時は全幅展開して入力欄幅を確保する。
    let ultraHosted = hostBrowser()
    ultraHosted.browser.setMode(.full, animated: false)
    let barRect120 = try measureEditingURLField(in: ultraHosted, width: 120)
    XCTAssertEqual(
      barRect120.minX, leading + Theme.Layout.browserURLPadLeading, accuracy: 1.0,
      "実 BrowserBarRoot の 120pt URL 編集時は左余白から展開する")
    XCTAssertGreaterThan(barRect120.width, 60, "実 BrowserBarRoot の 120pt URL 編集時は入力幅を確保する")

    // 3. 全面めくり: 広幅（600pt）ではピル表示＋URL >= 120pt、狭幅（280pt）ではピル 0×0＋6 ボタン健全。
    let wide = measureToolbarLayout(width: 600, showsPeekPill: true)
    XCTAssertEqual(wide["pill"]?.width ?? 0, 96, accuracy: 0.5, "広幅では Peek ピルが理想幅で並ぶ")
    XCTAssertGreaterThanOrEqual(wide["url"]?.width ?? 0, Theme.Layout.browserURLPeekMinWidth)
    XCTAssertLessThanOrEqual(wide["more"]?.maxX ?? 999, 600 - trailing + 0.5)

    let tight = measureToolbarLayout(width: 280, showsPeekPill: true)
    XCTAssertEqual(tight["sidebar"]?.minX ?? -1, leading, accuracy: 0.5)
    XCTAssertEqual(tight["pill"]?.size, .zero, "幅不足の全面めくりでは Peek ピルを 0×0 に畳む")
    XCTAssertGreaterThan(tight["url"]?.width ?? 0, 70, "ピル省略後の残余幅を URL 欄へ配分する")
    XCTAssertEqual(tight["toggle"]?.width ?? 0, button, accuracy: 0.5)
    XCTAssertEqual(tight["more"]?.width ?? 0, button, accuracy: 0.5)
    XCTAssertLessThanOrEqual(tight["more"]?.maxX ?? 999, 280 - trailing + 0.5)
  }

  /// IPv4・数値 IPv6・RTL 文字を含むホストにアラビア語／ヘブライ語の RTL パスを与えても、
  /// `BrowserBarRoot` の URL 表示ラベルはホストを左に固定したままパスをその右側へ描画する。
  func testDisplayLabelKeepsHostLeftAndRTLPathRightForNumericAndRTLHosts() throws {
    /// `diffXRange` でホスト域とパス域を独立に分離するため、`hostA`/`hostB` および `pathA`/`pathB` は
    /// `Theme.Typography.browserURL` での描画幅が一致する同一描画幅ペアにする必要がある。
    struct BidiCase {
      let hostA: String
      let hostB: String
      let pathA: String
      let pathB: String
      let label: String
      var layoutDirection: LayoutDirection = .leftToRight
    }
    let cases = [
      BidiCase(
        hostA: "192.0.2.1", hostB: "888.8.8.8",
        pathA: "/العربية/bank", pathB: "/مرحبااا/xxxx", label: "IPv4 + アラビア語パス"),
      BidiCase(
        hostA: "192.0.2.1:8080", hostB: "888.8.8.8:9999",
        pathA: "/עברית/login", pathB: "/שלוםם/xxxxx", label: "ポート付き IPv4 + ヘブライ語パス"),
      BidiCase(
        hostA: "[2001:1234::1]:3000", hostB: "[8888:9999::8]:4444",
        pathA: "/العربية/verify", pathB: "/مرحبااا/xxxxxx", label: "数値 IPv6 + アラビア語パス"),
      BidiCase(
        hostA: "[::1]", hostB: "[::8]",
        pathA: "/עברית/account", pathB: "/שלוםם/xxxxxxx", label: "短縮数値 IPv6 + ヘブライ語パス"),
      BidiCase(
        hostA: "example.ببب", hostB: "example.تتت",
        pathA: "/العربية/check", pathB: "/مرحبااا/xxxxx", label: "末尾 RTL ホスト + アラビア語パス"),
      BidiCase(
        hostA: "192.0.2.1", hostB: "888.8.8.8",
        pathA: "/العربية/bank", pathB: "/مرحبااا/xxxx", label: "RTL 親環境 + IPv4 + アラビア語パス",
        layoutDirection: .rightToLeft),
    ]

    for item in cases {
      XCTAssertEqual(
        browserURLTextWidth(item.hostA), browserURLTextWidth(item.hostB), accuracy: 0.5,
        "\(item.label): 前提 host ペアの描画幅一致")
      XCTAssertEqual(
        browserURLTextWidth(item.pathA), browserURLTextWidth(item.pathB), accuracy: 0.5,
        "\(item.label): 前提 path ペアの描画幅一致")
      let base = try renderBarSnapshot(
        displayURL: BrowserDisplayURL(
          host: item.hostA, path: item.pathA, isSecure: true,
          raw: "https://\(item.hostA)\(item.pathA)"),
        layoutDirection: item.layoutDirection)
      let altHost = try renderBarSnapshot(
        displayURL: BrowserDisplayURL(
          host: item.hostB, path: item.pathA, isSecure: true,
          raw: "https://\(item.hostB)\(item.pathA)"),
        layoutDirection: item.layoutDirection)
      let altPath = try renderBarSnapshot(
        displayURL: BrowserDisplayURL(
          host: item.hostA, path: item.pathB, isSecure: true,
          raw: "https://\(item.hostA)\(item.pathB)"),
        layoutDirection: item.layoutDirection)

      let hostRange = try XCTUnwrap(diffXRange(base, altHost), "\(item.label): ホスト描画域を検出")
      let pathRange = try XCTUnwrap(diffXRange(base, altPath), "\(item.label): パス描画域を検出")
      XCTAssertLessThanOrEqual(
        hostRange.upperBound, pathRange.lowerBound + 2,
        "\(item.label): ホスト(\(hostRange))が左、パス(\(pathRange))が右に配置される")
    }
  }

  private func browserURLTextWidth(_ text: String) -> CGFloat {
    NSAttributedString(string: text, attributes: [.font: Theme.Typography.browserURL]).size().width
  }

  private func renderBarSnapshot(
    displayURL: BrowserDisplayURL, layoutDirection: LayoutDirection = .leftToRight
  ) throws -> NSBitmapImageRep {
    let model = BrowserToolbarModel()
    model.mode = .full
    model.isInteractiveFocused = true
    model.displayURL = displayURL
    let width = 520
    let height = Int(Theme.Layout.browserBar)
    let host = NSHostingView(
      rootView: BrowserBarRoot(model: model, localization: LocalizationStore(language: .ja))
        .environment(\.layoutDirection, layoutDirection))
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: width * 4, bitsPerPixel: 32))
    rep.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep
  }

  private func diffXRange(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> ClosedRange<Int>? {
    let width = min(lhs.pixelsWide, rhs.pixelsWide)
    let height = min(lhs.pixelsHigh, rhs.pixelsHigh)
    guard let lBase = lhs.bitmapData, let rBase = rhs.bitmapData else { return nil }
    var minX = Int.max
    var maxX = -1
    for y in 0..<height {
      let lRow = UnsafeRawPointer(lBase.advanced(by: y * lhs.bytesPerRow))
      let rRow = UnsafeRawPointer(rBase.advanced(by: y * rhs.bytesPerRow))
      for x in 0..<width
      where lRow.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
        != rRow.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
      {
        if x < minX { minX = x }
        if x > maxX { maxX = x }
      }
    }
    return maxX >= minX ? minX...maxX : nil
  }

  private func resizeHosted(_ hosted: Hosted, width: CGFloat) {
    let size = NSSize(width: width, height: 600)
    hosted.window.setFrame(NSRect(origin: .zero, size: size), display: false)
    hosted.stage.frame = NSRect(origin: .zero, size: size)
    hosted.stage.layoutSubtreeIfNeeded()
  }

  private func measureEditingURLField(in hosted: Hosted, width: CGFloat) throws -> NSRect {
    resizeHosted(hosted, width: width)
    hosted.browser.beginURLEditing()
    hosted.stage.layoutSubtreeIfNeeded()
    flush(hosted.window)
    let field = try XCTUnwrap(firstTextField(in: hosted.browser.barHost))
    return field.convert(field.alignmentRect(forFrame: field.bounds), to: hosted.browser.barHost)
  }

  private func firstTextField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable { return field }
    for subview in view.subviews {
      if let found = firstTextField(in: subview) { return found }
    }
    return nil
  }

  private func measureToolbarLayout(width: CGFloat, showsPeekPill: Bool) -> [String: CGRect] {
    let store = ToolbarProbeStore()
    let height = Theme.Layout.browserBar - Theme.Stroke.hairline
    let btn = Theme.Layout.browserIconButton
    let root = BrowserToolbarLayout(
      spacing: Theme.Layout.browserBarGap,
      urlMarginX: Theme.Layout.browserURLMarginX,
      urlPeekMinWidth: Theme.Layout.browserURLPeekMinWidth
    ) {
      ToolbarLayoutProbe(id: "sidebar", store: store).frame(width: btn, height: btn)
      ToolbarLayoutProbe(id: "back", store: store).frame(width: btn, height: btn)
      ToolbarLayoutProbe(id: "forward", store: store).frame(width: btn, height: btn)
      ToolbarLayoutProbe(id: "reload", store: store).frame(width: btn, height: btn)
      ToolbarLayoutProbe(id: "url", store: store)
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: Theme.Layout.browserURLHeight)
        .browserToolbarURL()
      if showsPeekPill {
        Color.clear
          .frame(width: 96, height: 20)
          .browserToolbarPeekPill()
          .overlay { ToolbarLayoutProbe(id: "pill", store: store) }
      }
      Color.clear
        .frame(width: btn, height: btn)
        .browserToolbarOptionalButton()
        .overlay { ToolbarLayoutProbe(id: "console", store: store) }
      ToolbarLayoutProbe(id: "toggle", store: store).frame(width: btn, height: btn)
      ToolbarLayoutProbe(id: "more", store: store).frame(width: btn, height: btn)
    }
    .padding(.leading, Theme.Layout.browserBarLeading)
    .padding(.trailing, Theme.Layout.browserBarTrailing)
    .frame(width: width, height: height, alignment: .leading)

    let host = NSHostingView(rootView: root)
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    host.layoutSubtreeIfNeeded()
    return store.rects(in: host)
  }
}

@MainActor
private final class ToolbarProbeStore {
  var views: [String: NSView] = [:]

  func rects(in host: NSView) -> [String: CGRect] {
    var result: [String: CGRect] = [:]
    for (id, view) in views {
      result[id] = view.convert(view.bounds, to: host)
    }
    return result
  }
}

private struct ToolbarLayoutProbe: NSViewRepresentable {
  let id: String
  let store: ToolbarProbeStore

  func makeNSView(context: Context) -> NSView {
    let view = NSView(frame: .zero)
    store.views[id] = view
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    store.views[id] = nsView
  }
}
