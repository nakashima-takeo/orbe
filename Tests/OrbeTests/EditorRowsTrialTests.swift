import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 差し込みを人が判定する試しの場（`scripts/preview-editor-rows.sh`）。`ORBE_EDITOR_ROWS_TRIAL=1` のときだけ走り、
/// 通常の `swift test` と CI では skip。製品の機能・設定・制御 API には何も足さない。
///
/// 人が触る型（既定）: ミニマップを出さない構成の 200KB の文書の面（試しの場が作り、窓に直に載せる）に、30 行ごとに試しのスレッド（枠・頭・コメント・返信欄を
/// 持ち、ボタンのホバーと押下で見た目が変わり、返信の入力欄に打てる）と、13 行ごとに文書に無い行を差し込み、窓を画面に出して
/// `ORBE_EDITOR_ROWS_SECONDS` 秒（既定 180）前面に置く。見るのは、スレッドが本文の空きから離れて見えないか・窓の幅を
/// 変えたときスレッドの高さが中身に合うか・入力欄の日本語と候補窓・スクロール中の焦点・スレッドの文の選択と
/// コピー・ボタンのホバー。
///
/// 合成の型（`ORBE_EDITOR_ROWS_MODE=synthetic`）: スレッドの上下に印の行（全角の塗りの字）を置いた文書で、合成のはじき
/// （6000pt/s）と端の弾みを流しながら、窓が画面に出したコマを ScreenCaptureKit で受け、コマごとにスレッドの枠線の行と、
/// 上下の印の行の字の画素の距離を引く。スレッドが本文と同じコマに描かれていれば、距離はどのコマでも同じ（±1 画素）。
/// 受けたコマを連番の PNG と、並べた 1 枚に書き出す（`.preview/flows/rows-trial/`）。
///
/// 並列の型（`ORBE_EDITOR_ROWS_MODE=side`）: 200KB の文書の 2 版（行を書き換え・消し・足したもの）を、並列の
/// diff の 2 面（番号 1 列・追加 / 削除の地・詰め物）に開き、差分の並びと同じく、面の並びの左右の面の区画に載せて窓に出す。
/// 窓の下の「並びを置き直す」は、両面の 1 行目の後に詰め物の行を同じ周で足す・外す。見るのは、どちらの面の上で速く・はじいて・
/// 端で弾ませても 2 面が 1 枚の紙として動くか・置き直しで跳ねないか・境の強調とドラッグ。
///
/// PR の型（`ORBE_EDITOR_ROWS_MODE=pr`）: fixture の PR の diff を窓に出し、返信欄を人が触る（→ `pullRequest`）。
///
/// 概要の一覧の型（`ORBE_EDITOR_ROWS_MODE=pr-list`）: fixture の PR の、先頭に概要の絵の区画を置いた一覧を窓に出し、
/// スレッドへ送る動きと強調、確認済みでの折りたたみを人が見る（→ `pullRequestList`）。
///
/// 一覧の型（`ORBE_EDITOR_ROWS_MODE=list`）: fixture の一覧の差分の並びを pane ごと窓に出し、人が触る（→ `list`）。
///
/// 並びの型（`ORBE_EDITOR_ROWS_MODE=stack`）: 200KB の文書を分けた面（編集できる面と読むだけの面を交互に）を、頭の絵の
/// 区画、見出しを持つ面の区画、空きの区画、左右の面の区画と一緒に 1 つの面の並びに積んで窓に出す。窓の下の「空きを面に替える」は
/// 試しの区画を空きと面で行き来させ、「区画を畳む（見出しだけにする）」は見えている先頭の見出しを持つ区画を畳み・開き、
/// 「左の幅を替える」は左右の面の左の幅を巡らせる。見るのは、並び全体が 1 本のスクロールで動くか・見出しが上端に留まり次の
/// 見出しに押し出されるか・押した面に打てるか・候補窓が並びの中の面の位置に出るか・置き直しで見えている所が跳ねないか・
/// 境のドラッグとダブルクリックで左の幅が変わるか。
/// 合成の型（`stack-synthetic`）は、同じ窓にホイール・トラックパッド・押下・打鍵を流して確かめる（→ `stackSynthetic`）。
///
/// テストは `NSApp.run` を回さないので、待つ間はアプリの出来事を配る（→ `runShownWindow`）。配らないと、窓が見えている
/// 知らせも人の入力も面に届かず、面は本文を描かない。アプリと同じメインメニュー（`MainMenu`）を据える——⌘A ⌘C ⌘X ⌘V
/// ⌘Z ⌘⇧Z は編集メニューの key equivalent が first responder へ配るので、無いと人がアプリと同じ操作を試せない。
/// 窓は主窓と同じ `OrbeWindow` にし、キーが窓を通る道をアプリと揃える。
@MainActor
final class EditorRowsTrialTests: OrbeTestCase {
  var environment: [String: String] { ProcessInfo.processInfo.environment }
  /// 試しのスレッドを置く間隔（行）。
  private static let zoneEvery = 30

  override static var presentsOnScreen: Bool { true }

  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(environment["ORBE_EDITOR_ROWS_TRIAL"] == "1", "ORBE_EDITOR_ROWS_TRIAL=1 で走る")
    NSApplication.shared.setActivationPolicy(.accessory)
    let replaced = NSApp.mainMenu
    addTeardownBlock { MainActor.assumeIsolated { NSApp.mainMenu = replaced } }
    let main = MainMenu.build(appName: "Orbe", language: .ja)
    NSApp.mainMenu = main
    NSApp.servicesMenu = MainMenu.servicesMenu(of: main)
  }

  func testTrial() throws {
    if environment["ORBE_EDITOR_ROWS_MODE"] == "synthetic" { return try synthetic() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "side" { return try sideBySide() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "side-synthetic" { return try sideSynthetic() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "pr" { return try pullRequest() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "pr-list" { return try pullRequestList() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "list" { return try list() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "stack" { return try stack() }
    if environment["ORBE_EDITOR_ROWS_MODE"] == "stack-synthetic" { return try stackSynthetic() }
    let window = try show(Self.swiftSource()).window
    defer { window.orderOut(nil) }
    runShownWindow(for: Double(environment["ORBE_EDITOR_ROWS_SECONDS"] ?? "") ?? 180)
  }

  // MARK: - 合成の型

  /// 要素が箱ならその箱。
  private static func box(_ element: ZoneElement) -> ZoneBox? {
    guard case .box(let box) = element else { return nil }
    return box
  }

  private func synthetic() throws {
    let shown = try show(Self.markedSource())
    let (window, surface) = (shown.window, shown.surface)
    defer { window.orderOut(nil) }
    surface.scroll(toFirstLine: 20)
    runShownWindow(for: 0.5)
    let scale = window.backingScaleFactor
    let left = surface.surfaceLayout.text.minX
    // 並びの view の点 → 受けるコマ（窓の枠全体。上が原点）の画素。
    let image = { (x: CGFloat, y: CGFloat) -> (Int, Int) in
      let point = surface.placeView.convert(NSPoint(x: x, y: y), to: nil)
      return (Int(point.x * scale), Int((window.frame.height - point.y) * scale))
    }
    let box = try XCTUnwrap(
      surface.zones.values.first?.picture.layers.lazy.flatMap(\.layer.elements).compactMap(
        Self.box
      ).first, "前提: 試しのスレッドの枠の箱")
    let recorder = WindowRecorder(
      strokeX: image(left + 4, 0).0, markerX: image(left + 30, 0).0,
      top: image(0, surface.config.topInset + 8).1,
      boxHeight: Int((box.frame.height * scale).rounded()), output: try outputDirectory())
    let started = expectation(description: "窓のコマを受け始める")
    var failure: Error?
    Task {
      do { try await recorder.start(window) } catch { failure = error }
      started.fulfill()
    }
    wait(for: [started], timeout: 10)
    if let failure { throw failure }
    runShownWindow(for: 0.3)
    let down = scroll(surface.placeView, flick: 6000)
    runShownWindow(for: 1.6)
    scroll(surface.placeView, drag: 0.4, speed: -9000)
    let bounce = scroll(surface.placeView, flick: -6000)
    runShownWindow(for: 1.6)
    let stopped = expectation(description: "コマを受け終える")
    Task {
      await recorder.stop()
      stopped.fulfill()
    }
    wait(for: [stopped], timeout: 10)
    let report = recorder.finish()
    print("[rows-trial] momentum events delivered: flick \(down), bounce \(bounce)")
    print("[rows-trial] frames \(report.frames), measured zones \(report.above.count)")
    print(
      "[rows-trial] gap above px \(report.range(report.above)), below px \(report.range(report.below))"
    )
    print("[rows-trial] wrote \(report.sheet?.path ?? "-")")
    XCTAssertGreaterThan(down, 0, "前提: はじきの momentum が面に届いた")
    XCTAssertGreaterThan(bounce, 0, "前提: 端の弾みの momentum が面に届いた")
    XCTAssertGreaterThan(report.frames, 30, "前提: スクロールの間のコマを受けた")
    XCTAssertGreaterThan(report.above.count, 30, "前提: スレッドの枠線と上下の印の行を引けた")
    XCTAssertLessThanOrEqual(
      (report.above.max() ?? 0) - (report.above.min() ?? 0), 2,
      "スレッドの上端と上の行の距離は、どのコマでも同じ（スレッドが本文と同じコマに描かれる）")
    XCTAssertLessThanOrEqual(
      (report.below.max() ?? 0) - (report.below.min() ?? 0), 2,
      "スレッドの下端と下の行の距離は、どのコマでも同じ")
    XCTAssertGreaterThan(report.above.min() ?? 0, 0, "スレッドが上の行の字に重ならない")
    XCTAssertGreaterThan(report.below.min() ?? 0, 0, "スレッドが下の行の字に重ならない")
  }

  private func outputDirectory() throws -> URL {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let directory = root.appendingPathComponent(".preview/flows/rows-trial", isDirectory: true)
    try? FileManager.default.removeItem(at: directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  // MARK: - 窓

  /// 前面に出した窓と、その面と、面を載せた文書の並び。
  private struct Shown {
    /// 面の文書を生かしておく（面は文書を弱く持つ）。
    let document: EditorDocument
    let window: NSWindow
    let surface: MetalTextSurface
    let stack: DocumentStack
  }

  /// 1200×800 の動かせる窓に `text` を開き、差し込みを置いて前面に出す。面と文書と文書の並びは試しの場が作り、pane の本体と
  /// 同じ地で窓に直に載せる——pane は本体の文書の面に、配置のたびにコードの見え方（並びなし）を丸ごと載せ直すので、pane の文書の面に
  /// 置いた差し込みは次の配置で外れる。
  private func show(_ text: String) throws -> Shown {
    let surfaces = EditorSurfaces(
      queriesRoot: Bundle(for: Self.self).bundleURL.deletingLastPathComponent())
    let surface = try XCTUnwrap(surfaces.make() as? MetalTextSurface)
    let url = try caseFile("trial.swift", text)
    let document = EditorDocument(
      url: url, contents: try EditorDocument.read(url), surface: surface,
      registry: surfaces.registry)
    let window = OrbeWindow(
      contentRect: NSRect(x: 120, y: 120, width: 1200, height: 800),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "差し込みの試しの場"
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    let stack = DocumentStack(
      document: document, stack: try XCTUnwrap(surfaces.makeStack(.document)))
    window.contentView = TrialGround(stack.view)
    XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60))
    let (insertions, threads) = insertions(lineCount: document.text.lineCount)
    for thread in threads { thread.surface = surface }
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: insertions, sources: [Self.removedLines]))
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    window.makeFirstResponder(surface.placeView)
    runShownWindow(for: 0.5)
    XCTAssertTrue(surface.stack?.visible == true, "前提: 窓が見えていると面の並びが知っている")
    return Shown(document: document, window: window, surface: surface, stack: stack)
  }

  /// 文書に無い行の字。
  private static let removedLines = TextRowSource("-   removed line\n-   // gone")

  /// 30 行ごとの試しのスレッドと、13 行ごとの文書に無い行 2 行（スレッドと同じ境には置かない）。
  private func insertions(lineCount: Int) -> ([RowInsertion], [SampleThreadZone]) {
    var result: [RowInsertion] = []
    var threads: [SampleThreadZone] = []
    for line in 1..<lineCount {
      if line % 13 == 0, line % Self.zoneEvery != 0 {
        result.append(
          RowInsertion(
            line: line,
            content: .lines([InsertedLine(line: 0), InsertedLine(line: 1)])))
      }
      if line % Self.zoneEvery == 0 {
        let thread = SampleThreadZone.sample(line: line, id: "reply-\(line)")
        threads.append(thread)
        result.append(RowInsertion(line: line, content: .zone(thread)))
      }
    }
    return (result, threads)
  }

  /// 200KB の Swift（人が触る型）。
  static func swiftSource() -> String {
    EditorTypingPerfTests.swiftSource(bytes: 200_000)
  }

  /// スレッドの上下の行を印の行（全角の塗りの字）にした文書（合成の型）。字の画素の上端と下端が行ごとに変わらない。
  private static func markedSource() -> String {
    (0..<3000).map { line in
      line % zoneEvery == zoneEvery - 1 || (line % zoneEvery == 0 && line > 0)
        ? String(repeating: "\u{2588}", count: 12) : "let value\(line) = compute(\(line)) // filler"
    }.joined(separator: "\n") + "\n"
  }

  // MARK: - 合成のスクロール

  /// 指を一定の速さ（pt/秒。正は下へ送る）で `seconds` 秒動かす（`point` は窓の座標の指の位置。省けば `view` の中央）。
  func scroll(_ view: NSView, at point: NSPoint? = nil, drag seconds: Double, speed: Double) {
    let step = 0.0057
    var events = [Planned(at: 0, phase: 1)]
    for k in 1...Int(seconds / step) {
      events.append(Planned(at: Double(k) * step, phase: 2, dy: -speed * step))
    }
    events.append(Planned(at: seconds + step, phase: 4))
    feed(view, at: point ?? view.centerInWindow, events)
  }

  /// はじく: 80ms で速さ `peak`（pt/秒）まで上げて離し、OS の momentum の出来事（0.95 倍ずつ落ちる列）が続く。届いた
  /// momentum の出来事の数を返す（`point` は窓の座標の指の位置。省けば `view` の中央）。
  @discardableResult
  func scroll(_ view: NSView, at point: NSPoint? = nil, flick peak: Double) -> Int {
    let step = 0.0057
    var events = [Planned(at: 0, phase: 1)]
    let ramp = Int(0.08 / step)
    for k in 1...ramp {
      events.append(
        Planned(at: Double(k) * step, phase: 2, dy: -peak * Double(k) / Double(ramp) * step))
    }
    var t = Double(ramp + 1) * step
    events.append(Planned(at: t, phase: 4))
    var d = -peak * step
    events.append(Planned(at: t, momentum: 1, dy: d))
    while abs(d) > 0.5 {
      t += step
      d *= 0.95
      events.append(Planned(at: t, momentum: 2, dy: d))
    }
    events.append(Planned(at: t + step, momentum: 3))
    return feed(view, at: point ?? view.centerInWindow, events)
  }

  /// 合成のスクロールの出来事（`phase`・`momentum` は CGEvent の段の値）を実時間で `view` の上の点 `point`（窓の座標）へ流し、届いた momentum の
  /// 出来事の数を返す。段の出来事は窓の配り（`NSWindow.sendEvent`。点の下の view を引く——人の操作と同じ道）に通す。
  /// momentum の出来事は始まりの段を受けた view へ直接渡す——窓の配りは合成の momentum の出来事を view へ届けない
  /// （実測）。
  @discardableResult
  private func feed(_ view: NSView, at point: NSPoint, _ events: [Planned]) -> Int {
    guard let window = view.window, let content = window.contentView else { return 0 }
    let start = CACurrentMediaTime()
    var receiver: NSView?
    var momentum = 0
    for planned in events {
      while CACurrentMediaTime() < start + planned.at { runShownWindow(for: 0.001) }
      guard
        let event = CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(planned.dy),
          wheel2: 0, wheel3: 0)
      else { continue }
      event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: planned.phase)
      event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: planned.momentum)
      event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: planned.dy)
      event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: planned.dy)
      event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      // 窓を持たない出来事の locationInWindow は画面の座標（左下が原点）なので、窓の中の点がそのまま入るように置く。
      event.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
      guard let scroll = NSEvent(cgEvent: event) else { continue }
      if planned.momentum == 0 {
        if planned.phase == 1 {
          receiver = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
          XCTAssertTrue(receiver === view, "前提: 窓は点の下のこの面へ配る")
        }
        window.sendEvent(scroll)
      } else if let receiver {
        receiver.scrollWheel(with: scroll)
        momentum += 1
      }
    }
    return momentum
  }
}

/// 合成するスクロールの出来事（`phase`・`momentum` は CGEvent の段の値）。
private struct Planned {
  var at: Double
  var phase: Int64 = 0
  var momentum: Int64 = 0
  var dy: Double = 0
}

/// 面を載せる地（pane の本体の地と同じ、不透明な `bgBase`）。面は地いっぱいに広がる。
final class TrialGround: NSView {
  init(_ content: NSView) {
    super.init(frame: .zero)
    content.autoresizingMask = [.width, .height]
    addSubview(content)
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  override func layout() {
    super.layout()
    subviews.first?.frame = bounds
  }

  override func draw(_ dirtyRect: NSRect) {
    Theme.Color.bgBase.setFill()
    dirtyRect.fill()
  }
}
