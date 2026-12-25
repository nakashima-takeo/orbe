import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// エディター面の pane を窓に載せて調べるテストの共通の足場。
extension OrbeTestCase {
  /// このテストの隔離ディレクトリにファイルを作る。
  func caseFile(_ name: String, _ text: String) throws -> URL {
    let dir = TestScratch.caseDir
    let url = dir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  /// タブの器を幅 `width` の窓に載せ、エディターを開く（→ `mountEditor`）。足場が持つのは窓だけで、窓はテストの終わりまで
  /// 残る。タブは呼び出し元が持つので、窓はタブより後まで残る。タブを手放した後もランループを回すテストは、タブもテストの
  /// 終わりまで持つこと。持たないと、窓に載ったままの面が、タブへの参照（`EditorPaneView.group`。弱い参照）を失ったまま
  /// 根のサービス（ファイルの監視と git）を保持し続け、ランループが回ると監視の通知を受けて動作する。本番には無いこの状態での
  /// 動作に、テストの結果が左右される。
  @discardableResult
  func hostEditor(_ tab: WorkspaceTab, width: CGFloat, height: CGFloat = 400) -> NSWindow {
    holdUntilTestEnds(mountEditor(tab, width: width, height: height))
  }

  /// タブの器を幅 `width` の窓に載せ、エディターを開く。窓はテスト用の `OrbeWindowFake` で、確認のシートを画面に出さない。
  /// 窓をテストに預けないので、寿命は呼び出し元が決める。呼ぶのは、窓の解放そのものを確かめるテストと、計測の区間ごとに
  /// 窓を手放す性能計測だけ（ほかは `hostEditor`）。
  func mountEditor(_ tab: WorkspaceTab, width: CGFloat, height: CGFloat = 400) -> NSWindow {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = tab.group.view
    tab.group.view.show(.editor, animated: false)
    tab.group.view.layoutSubtreeIfNeeded()
    return window
  }

  /// 文書の本文。テキスト面（エンジン）の本文を読み、文書の写しと UTF-16 の単位で
  /// 一致すること（片割れのサロゲートも含めて）を確かめてから返す——製品の契約に本文を読む口は無いので、写しが面を
  /// 追えているかはテストがエンジンから読んで見る。
  @MainActor
  func bodyText(
    _ document: EditorDocument, file: StaticString = #filePath, line: UInt = #line
  ) -> String {
    let engine = engineUnits(document)
    XCTAssertEqual(
      Array(document.text.contiguousUnits()), engine, "文書の写しが面の本文と違う", file: file, line: line)
    return String(decoding: engine, as: UTF16.self)
  }

  /// テキスト面（エンジン）の本文の UTF-16 の単位。
  @MainActor
  func engineUnits(_ document: EditorDocument) -> [UInt16] {
    guard let text = (document.surface as? MetalTextSurface)?.currentContent?.text
    else { return [] }
    return Array(text.substring(NSRange(location: 0, length: text.length)).utf16)
  }

  /// 文書の裏の仕事（構文・行差分・検索・出現）が今の版に追いつき、結果を受け取るまで待つ（受け取り箱を見て待つ。時間では
  /// 待たない）。
  @MainActor
  func catchUp(_ document: EditorDocument, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(document.waitUntilCaughtUp(), "裏の仕事が追いつかない", file: file, line: line)
  }

  /// pane が見せている文書の裏の仕事が追いつくのを待つ（→ `catchUp(_:)`）。
  @MainActor
  func catchUp(_ pane: EditorPaneView, file: StaticString = #filePath, line: UInt = #line) {
    guard let document = pane.document else { return }
    catchUp(document, file: file, line: line)
  }

  /// 面の座標 x（y は中ほど）を窓座標へ。
  func panePoint(_ pane: EditorPaneView, _ x: CGFloat) -> NSPoint {
    pane.convert(NSPoint(x: x, y: 200), to: nil)
  }

  /// 面を描いて測る。`ready` が成立するまで描き直す（SwiftUI の描画コミットに固定で眠らない）。成立しなければ
  /// 最後の測定を返し、この場で落ちる。
  func probe(
    _ pane: EditorPaneView, file: StaticString = #filePath, line: UInt = #line,
    until ready: (PaneProbe) throws -> Bool
  ) throws -> PaneProbe {
    var probe: PaneProbe?
    let settled = try waitUntil(5) {
      let measured = try PaneProbe(pane)
      probe = measured
      return try ready(measured)
    }
    XCTAssertTrue(settled, "5 秒以内に成立しない", file: file, line: line)
    return try XCTUnwrap(probe)
  }

  /// 行内入力の入力欄（field editor）が焦点を取るまで待って返す。
  func inputField(_ pane: EditorPaneView, in window: NSWindow) throws -> NSTextView {
    pumpMain(
      until: { (window.firstResponder as? NSView)?.isDescendant(of: pane.sideHost) == true },
      "入力欄が焦点を取る")
    return try XCTUnwrap(window.firstResponder as? NSTextView)
  }

  /// ポインタを面の座標の点へ動かす（`host` はその点の上の SwiftUI の器）。SwiftUI の onHover は
  /// ポインタの下の view が受ける mouseEntered / mouseMoved で動く。点の下に view が無ければ、呼んだ行で失敗を記録する。
  @MainActor
  func movePointer(
    _ pane: EditorPaneView, to point: NSPoint, over host: NSView,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let local = host.convert(point, from: pane)
    guard let target = host.hitTest(host.convert(local, to: host.superview)) else {
      XCTFail("ポインタを動かす点 \(point) の下に view が無い", file: file, line: line)
      return
    }
    let event = timedMouse(.mouseMoved, at: pane.convert(point, to: nil), in: pane.window)
    target.mouseExited(with: event)
    target.mouseEntered(with: event)
    target.mouseMoved(with: event)
  }

  /// ポインタを面の座標の点 `point`（`host` の上）から面の外へ出す。点の下に view が無ければ、呼んだ行で失敗を記録する。
  @MainActor
  func movePointerOut(
    _ pane: EditorPaneView, from point: NSPoint, over host: NSView,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let local = host.convert(point, from: pane)
    guard let target = host.hitTest(host.convert(local, to: host.superview)) else {
      XCTFail("ポインタを出す点 \(point) の下に view が無い", file: file, line: line)
      return
    }
    target.mouseExited(with: timedMouse(.mouseMoved, at: NSPoint(x: -10, y: -10), in: pane.window))
  }

  /// ツリーのつまみの矩形（窓の座標）。本番のつまみと同じく、ツリーの今の位置から、一覧の右端・全高のトラックに置く。
  @MainActor
  func treeThumbFrame(_ pane: EditorPaneView) -> NSRect? {
    guard let tree = scrollView(in: pane.sideHost), let document = tree.documentView else {
      return nil
    }
    let visible = tree.documentVisibleRect
    let geometry = SidebarScrollbar.Metrics(
      position: visible.minY, total: document.frame.height, visible: visible.height
    ).geometry
    let width = Theme.Layout.editorSidebarScrollbar
    return tree.convert(
      NSRect(
        x: tree.bounds.maxX - width, y: geometry.sliderPosition, width: width,
        height: geometry.sliderLength), to: nil)
  }

  /// view（面など）の座標の点を押して離す（→ `deliverClick`。窓は `placeOffscreen` で並べておくこと）。`count` は何回目の
  /// 押下か（2 ならダブルクリックの 2 回目）。
  @MainActor
  func click(
    _ view: NSView, at point: NSPoint, count: Int = 1,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let window = try XCTUnwrap(view.window, file: file, line: line)
    deliverClick(
      at: view.convert(point, to: nil), in: window, clickCount: count, file: file, line: line)
  }

  /// 今の時刻を持つマウスのイベント（SwiftUI のジェスチャーとホバーは時刻 0 のイベントを取りこぼす）。
  private func timedMouse(
    _ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow?
  ) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: location, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
  }

  /// 配下の最初の NSScrollView（SwiftUI の ScrollView の裏）。
  func scrollView(in view: NSView) -> NSScrollView? {
    for subview in view.subviews {
      if let scroll = subview as? NSScrollView { return scroll }
      if let scroll = scrollView(in: subview) { return scroll }
    }
    return nil
  }
}

/// 面の描画 1 枚。色を x, y で引く（y 省略はツリーの下の空き＝根の行より下）。
struct PaneProbe {
  let rep: NSBitmapImageRep
  let scale: CGFloat
  private let bottom: CGFloat

  init(_ pane: EditorPaneView) throws {
    rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
    pane.cacheDisplay(in: pane.bounds, to: rep)
    scale = CGFloat(rep.pixelsWide) / pane.bounds.width
    bottom = pane.bounds.height - 12
  }

  func rgb(_ x: CGFloat, y: CGFloat? = nil) throws -> [Int] {
    let c = try XCTUnwrap(
      rep.colorAt(x: Int(x * scale), y: Int((y ?? bottom) * scale))?.usingColorSpace(.deviceRGB))
    return [c.redComponent, c.greenComponent, c.blueComponent].map { Int($0 * 255) }
  }

  static func same(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 2 } }
}

extension EditorDiff {
  /// 区画の中身に載せている面（左から。インラインなら新しい側の面 1 枚、並列なら左右 2 面。見せていなければ空）。
  var shownSurfaces: [any TextSurface] {
    guard let new = newSurface, presented != nil else { return [] }
    guard presented == .side, let old = oldSurface else { return [new] }
    return [old, new]
  }
}

extension EditorPaneView {
  /// 本体の個別の差分の区画に、面の並びが描いている、表示できない理由の一文（描いていなければ nil）。
  var diffNotice: L10nKey? {
    guard let key = diff?.id, let stack = diffList?.stack as? MetalSurfaceStack,
      let index = stack.index(of: AnyHashable(key)),
      case .picture(let entry) = stack.sections[index].body
    else { return nil }
    return (entry.zone as? DiffNoticeZone)?.key
  }
}

extension EditorPaneView {
  /// 本体の個別の差分の見出しが描いている値（本体が個別の差分でなければ nil）。値の元が変わったときに描き直されなければ、
  /// 前の値のまま。
  var diffHeader: DiffHeaderValue? {
    diff.flatMap { diffList?.header(of: $0.id)?.value }
  }
}

extension EditorPaneView {
  /// 上のバーの右端のボタンに出ている、今の文書への操作（ボタンが無ければ nil）。
  var fileAction: EditorShellModel.FileAction? {
    guard case .file(let file) = shell.currentItem else { return nil }
    return file.action
  }

  /// 上のバーの右端のボタンを押す（製品の押下と同じ入口）。
  func pressFileAction(file: StaticString = #filePath, line: UInt = #line) throws {
    shell.performFileAction(try XCTUnwrap(fileAction, "右端のボタン", file: file, line: line))
  }
}

extension EditorPaneView {
  /// 差分の面 `surface` をキーの行き先にし、焦点を差分の面の並びへ移す（利用者が区画の本文を押したのと同じ行き先）。
  func focusDiff(_ surface: any TextSurface) {
    guard let stack = diffList?.stack else { return XCTFail("本体が差分の並びでない") }
    stack.keySurface = surface
    window?.makeFirstResponder(stack.responder)
  }
}
