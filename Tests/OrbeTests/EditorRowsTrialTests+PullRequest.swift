import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 試しの場の PR の型（→ `EditorRowsTrialTests`）。
extension EditorRowsTrialTests {
  /// PR の型（`ORBE_EDITOR_ROWS_MODE=pr`）: fixture の PR（`PrFixtures`。未送信のレビューが無い所から始める）の
  /// StateHooks.swift の diff を窓に出し、`ORBE_EDITOR_ROWS_SECONDS` 秒（既定 180）前面に置く。書き込みは本物の GitHub に
  /// 届かず、fixture が答える。答え方は `ORBE_EDITOR_ROWS_WRITES` で選ぶ——`succeed`（既定。通す）・`hold`（答えを返さない。
  /// 送信中の姿のまま）・`fail`（接続できない失敗）・`conflict`（窓を出した後に、ほかの画面で未送信のレビューが作られた
  /// 状況にする。次の「返信」が競合になる）・`resolve-fail`（解決だけを失敗させる）。見るのは、返信欄にフォーカスを入れたときに
  /// 入力欄の下へボタンの並び（操作の段）が開く動きとその下の diff の行の動き・送信中の見え方・失敗と競合の帯・競合の後の
  /// ⌘↵・日本語入力の変換中の ⌘↵・窓の幅を変えたときの操作の段の折り返し。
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

/// 試しの場の、概要の一覧の型（→ `EditorRowsTrialTests`）。
extension EditorRowsTrialTests {
  /// 概要の一覧の型（`ORBE_EDITOR_ROWS_MODE=pr-list`）: fixture の PR（未解決のスレッドの付いた概要
  /// の見本）の、先頭に概要の絵の区画を置いた一覧を、pane ごと窓に出す。一覧の区画の数は
  /// `ORBE_EDITOR_ROWS_FILES`（既定 50。足りない分は、一覧の前の方にどれも同じ 60 行の本文の偽のフ
  /// ァイルを足す）で決め、`ORBE_EDITOR_ROWS_SECONDS` 秒（既定 180）前面に置く。概要の未解決のスレ
  /// ッドの場所（ファイルのパスと行番号）か「表示」を押すと、一覧のままそのスレッドへなめらかに送っ
  /// て強調し、左の列で確認済みを付け外しすると、一覧の区画の畳みが追従する。見るのは、送る動きと強
  /// 調の出方と消え方・確認済みでの畳み・概要から一覧へ続くスクロール。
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
