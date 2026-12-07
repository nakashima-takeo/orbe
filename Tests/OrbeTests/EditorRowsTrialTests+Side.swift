import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 試しの場の並列の型（→ `EditorRowsTrialTests`）。
extension EditorRowsTrialTests {
  // MARK: - 並列の型

  func sideBySide() throws {
    let shown = try showSide()
    defer { shown.window.orderOut(nil) }
    runShownWindow(for: Double(environment["ORBE_EDITOR_ROWS_SECONDS"] ?? "") ?? 180)
  }

  /// 並列の合成の型: 並びの view の左右の面の上へ、窓の出来事の配り（`NSWindow.sendEvent`。点の下の view を引いて
  /// 配る——人の操作と同じ道）でマウスのホイールとトラックパッドの指のドラッグとはじきを流し（はじきの momentum は
  /// 始まりを受けた view へ直接渡す）、並びの描画スレッドが最後に描いた位置が下へ動くかを確かめる。左右の面は並びの
  /// 1 本のスクロールで動くので、どちらの上で動かしても並びが動く。`ORBE_EDITOR_ROWS_SCREEN` で窓を出す画面を選べる。
  func sideSynthetic() throws {
    let shown = try showSide()
    let (window, stack) = (shown.window, shown.stack)
    defer { window.orderOut(nil) }
    let view = stack.place.view
    let press = { (window.contentView as? SideTrialView)?.press() }
    let left = view.convert(NSPoint(x: view.bounds.width * 0.25, y: view.bounds.midY), to: nil)
    let right = view.convert(NSPoint(x: view.bounds.width * 0.75, y: view.bounds.midY), to: nil)
    let fling = { (point: NSPoint) in
      self.scroll(view, at: point, drag: 0.4, speed: 2000)
      let momentum = self.scroll(view, at: point, flick: 3000)
      print("[rows-trial] side momentum events delivered: \(momentum)")
      XCTAssertGreaterThan(momentum, 0, "はじきの momentum が並びに届いた")
    }
    let steps: [SideStep] = [
      SideStep(name: "wheel right") { self.wheel(view, at: right, lines: -5, times: 6) },
      SideStep(name: "wheel left") { self.wheel(view, at: left, lines: -5, times: 6) },
      SideStep(name: "trackpad right") { fling(right) },
      SideStep(name: "trackpad left") { fling(left) },
      SideStep(name: "trackpad left after click") {
        self.click(window, at: left)
        fling(left)
      },
      SideStep(name: "trackpad right after toggle") {
        press()
        self.runShownWindow(for: 0.3)
        fling(right)
      },
      SideStep(name: "wheel left after toggle") {
        press()
        self.runShownWindow(for: 0.3)
        self.wheel(view, at: left, lines: -5, times: 6)
      },
    ]
    for step in steps {
      runShownWindow(for: 0.3)
      let before = drawnPosition(stack)
      step.run()
      runShownWindow(for: 1.2)
      let after = drawnPosition(stack)
      print("[rows-trial] side \(step.name): before \(before) after \(after)")
      XCTAssertGreaterThan(after.y, before.y, "\(step.name): 並びが下へ動く")
    }
  }

  /// マウスのホイール（行単位・段なし）を `times` 回、30ms おきに、窓の座標の点 `point`（省けば `view` の中央）で
  /// 窓の出来事の配りへ通す。
  func wheel(_ view: NSView, at point: NSPoint? = nil, lines: Int32, times: Int) {
    guard let window = view.window else { return }
    let point = point ?? view.centerInWindow
    for _ in 0..<times {
      guard
        let event = CGEvent(
          scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0,
          wheel3: 0)
      else { continue }
      event.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
      event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      if let scroll = NSEvent(cgEvent: event) { window.sendEvent(scroll) }
      runShownWindow(for: 0.03)
    }
  }

  /// 窓の座標の点 `point` を押して離す。
  private func click(_ window: NSWindow, at point: NSPoint) {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      if let event = NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: CACurrentMediaTime(),
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
      {
        window.sendEvent(event)
      }
    }
  }

  /// 並びの描画スレッドが最後に描いたコマの位置。
  private func drawnPosition(_ stack: MetalSurfaceStack) -> SIMD2<Double> {
    let id = stack.place.id
    return RenderThread.shared.performAndWait { $0.place(id)?.drawnPosition ?? SIMD2(-1, -1) }
  }

  /// 並列の 2 面を、面の並びの、左右の面の区画（差分の並びと同じ載せ方）に載せた窓を前面に出す。
  private func showSide() throws -> ShownSide {
    let (old, new) = Self.sideSample()
    let registry = LanguageRegistry(
      queriesRoot: Bundle(for: Self.self).bundleURL.deletingLastPathComponent())
    let panes = try [("old.swift", old), ("new.swift", new)].map { name, text in
      let url = try caseFile(name, text)
      let surface = MetalTextSurface(style: EditorStyle.make(), omittedLabel: { "+\($0)" })
      let document = EditorDocument(
        url: url, contents: try EditorDocument.read(url), surface: surface, registry: registry)
      XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60))
      return (surface: surface, document: document)
    }
    let window = OrbeWindow(
      contentRect: NSRect(x: 120, y: 120, width: 1200, height: 800),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "並列の試しの場"
    if let index = Int(environment["ORBE_EDITOR_ROWS_SCREEN"] ?? ""),
      NSScreen.screens.indices.contains(index)
    {
      let screen = NSScreen.screens[index].visibleFrame
      window.setFrameOrigin(NSPoint(x: screen.minX + 60, y: screen.minY + 60))
    }
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    let side = DiffRows.side(
      LineDiff.hunks(base: old, current: TextRope(new), limit: EditorDiff.hunkLimit),
      old: DiffRows.Side(TextRope(old)), new: DiffRows.Side(TextRope(new)))
    let rows = [side.left, side.right]
    for (pane, rows) in zip(panes, rows) {
      pane.surface.setPresentation(DiffStyle.side, rows: rows)
      pane.surface.isEditable = false
    }
    let stack = MetalSurfaceStack(style: EditorStyle.make(), overview: .thumbs)
    let toggle = SideRowsToggle(surfaces: panes.map(\.surface), rows: rows)
    let content = SideTrialView(
      stack: stack, left: panes[0].surface, right: panes[1].surface, toggle: toggle)
    window.contentView = content
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    window.makeFirstResponder(stack.responder)
    stack.keySurface = panes[1].surface
    runShownWindow(for: 0.5)
    print(
      "[rows-trial] window \(window.frame) screen \(String(describing: window.screen?.localizedName))"
    )
    let documents = panes.map(\.document)
    addTeardownBlock { _ = (documents, content) }
    return ShownSide(window: window, stack: stack)
  }

  /// 200KB の Swift の 2 版——17 行ごとに 1 行を 2 行に書き換え、29 行ごとに 1 行を消し、23 行ごとに 3 行を足したもの。
  fileprivate static func sideSample() -> (old: String, new: String) {
    let lines = swiftSource().components(separatedBy: "\n").dropLast()
    var old: [String] = []
    var new: [String] = []
    for (index, line) in lines.enumerated() {
      old.append(line)
      if index % 17 == 5 {
        new += [line + " // changed", "    // split \(index)"]
      } else if index % 29 != 7 {
        new.append(line)
      }
      if index % 23 == 11 {
        new += (0..<3).map { "    // added \(index)-\($0)" }
      }
    }
    return (old.map { $0 + "\n" }.joined(), new.map { $0 + "\n" }.joined())
  }
}

/// 並列の合成の型の手順 1 つ——名前と、流す操作。
private struct SideStep {
  let name: String
  let run: () -> Void
}

/// 前面に出した並列の窓と、その面の並び。
@MainActor
private struct ShownSide {
  let window: NSWindow
  let stack: MetalSurfaceStack
}

/// 並列の型の窓の中身——左右の面の区画 1 つの面の並びを上に、下に「並びを置き直す」を置く。境は差分の並びと同じ線・
/// 当たり・強調で、引けば左の幅が並びの幅の 20〜80% で変わり、ダブルクリックで
/// 等分に戻る。
@MainActor
private final class SideTrialView: NSView, SurfaceStackDelegate {
  private let stack: MetalSurfaceStack
  private let left: MetalTextSurface
  private let right: MetalTextSurface
  private let button: NSButton
  private let toggle: SideRowsToggle
  /// 左の面の幅の、並びの幅に対する比。
  private var ratio: CGFloat = 0.5
  private static let strip: CGFloat = 36

  init(
    stack: MetalSurfaceStack, left: MetalTextSurface, right: MetalTextSurface,
    toggle: SideRowsToggle
  ) {
    self.stack = stack
    self.left = left
    self.right = right
    self.toggle = toggle
    button = NSButton(title: "並びを置き直す", target: toggle, action: #selector(SideRowsToggle.toggle))
    super.init(frame: .zero)
    wantsLayer = true
    stack.delegate = self
    addSubview(stack.view)
    addSubview(button)
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  /// 「並びを置き直す」を押す。
  func press() { button.performClick(nil) }

  override var isFlipped: Bool { true }

  private func apply() {
    let layout = StackLayout(
      leftWidth: (stack.view.bounds.width * ratio).rounded(),
      divider: StackLayout.Divider(
        width: Theme.Stroke.hairline, color: EditorStyle.hairline(Theme.Opacity.editorDiffDivider),
        hitWidth: Theme.Layout.editorDiffDividerHandle,
        highlight: StackLayout.DividerHighlight(
          color: Theme.Color.accentPrimary, width: Theme.Layout.editorResizeHighlight)))
    stack.setSections(
      [StackSection(id: "pair", body: .pair(left: left, right: right))], layout: layout)
  }

  override func layout() {
    super.layout()
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = Theme.Color.bgBase.cgColor
    }
    let height = max(0, bounds.height - Self.strip)
    stack.view.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
    apply()
    button.sizeToFit()
    button.frame.origin = NSPoint(x: 12, y: height + (Self.strip - button.frame.height) / 2)
  }

  func stackDidChangeSections(_ stack: any SurfaceStack) {}
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {}

  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {}

  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat) {
    ratio = min(max(left / max(1, stack.view.bounds.width), 0.2), 0.8)
    apply()
  }

  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {
    ratio = 0.5
    apply()
  }
}

/// 両面の 1 行目の後（境 1）に詰め物の行を 6 行、同じ周で足す・外す。
@MainActor
private final class SideRowsToggle: NSObject {
  private let surfaces: [MetalTextSurface]
  private let rows: [SurfaceRows]
  private var padded = false

  init(surfaces: [MetalTextSurface], rows: [SurfaceRows]) {
    self.surfaces = surfaces
    self.rows = rows
  }

  @objc func toggle() {
    padded.toggle()
    let pads = (0..<6).map { _ in InsertedLine(style: DiffStyle.pad) }
    for (surface, base) in zip(surfaces, rows) {
      var next = base
      if padded { next.insertions.insert(RowInsertion(line: 1, content: .lines(pads)), at: 0) }
      surface.setPresentation(surface.presentation, rows: next)
    }
  }
}
