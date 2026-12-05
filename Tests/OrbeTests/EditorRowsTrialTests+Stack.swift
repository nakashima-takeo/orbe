import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 試しの場の並びの型（→ `EditorRowsTrialTests`）。
extension EditorRowsTrialTests {
  // MARK: - 並びの型

  func stack() throws {
    let shown = try showStack()
    defer { shown.window.orderOut(nil) }
    runShownWindow(for: Double(environment["ORBE_EDITOR_ROWS_SECONDS"] ?? "") ?? 180)
  }

  /// 並びの合成の型: 並びの view の上へ、窓の出来事の配り（`NSWindow.sendEvent`）でマウスのホイールとトラックパッドの
  /// 指のドラッグとはじき・押下・打鍵を流し、並びが描いた位置・キーの行き先の面・面の文書の本文を確かめる。
  func stackSynthetic() throws {
    let shown = try showStack()
    let (window, stack) = (shown.window, shown.stack)
    defer { window.orderOut(nil) }
    let view = stack.place.view
    let moves: [(String, () -> Void)] = [
      ("wheel", { self.wheel(view, lines: -5, times: 6) }),
      ("trackpad drag", { self.scroll(view, drag: 0.4, speed: 2000) }),
      (
        "trackpad flick",
        {
          let momentum = self.scroll(view, flick: 3000)
          XCTAssertGreaterThan(momentum, 0, "はじきの momentum が並びに届いた")
        }
      ),
    ]
    for (name, move) in moves {
      runShownWindow(for: 0.3)
      let before = drawnPosition(stack)
      move()
      runShownWindow(for: 1.2)
      let after = drawnPosition(stack)
      print("[rows-trial] stack \(name): before \(before) after \(after)")
      XCTAssertGreaterThan(after.y, before.y, "\(name): 並びが下へ動く")
    }
    let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    let surface = stack.surface(at: center)
    let pane = try XCTUnwrap(
      shown.panes.first { $0.surface === surface && $0.editable }, "前提: 見えている中ほどに編集できる面がある")
    let before = pane.document.text.length
    click(view, at: center)
    runShownWindow(for: 0.2)
    XCTAssertTrue(stack.keySurfaceIfMounted === pane.surface, "押した面がキーの行き先になる")
    type(window, "x")
    runShownWindow(for: 0.3)
    print("[rows-trial] stack typed into \(pane.name): \(before) → \(pane.document.text.length)")
    XCTAssertGreaterThan(pane.document.text.length, before, "打鍵はキーの行き先の面の文書に届く")
  }

  /// 並びの描画スレッドが最後に描いたコマの位置。
  private func drawnPosition(_ stack: MetalSurfaceStack) -> SIMD2<Double> {
    let id = stack.place.id
    return RenderThread.shared.performAndWait { $0.place(id)?.drawnPosition ?? SIMD2(-1, -1) }
  }

  private func click(_ view: NSView, at point: CGPoint) {
    guard let window = view.window else { return }
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      if let event = NSEvent.mouseEvent(
        with: type, location: view.convert(point, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1)
      {
        window.sendEvent(event)
      }
    }
  }

  private func type(_ window: NSWindow, _ characters: String) {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      if let event = NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: [], timestamp: CACurrentMediaTime(),
        windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 7)
      {
        window.sendEvent(event)
      }
    }
  }

  /// 並びの窓を前面に出す。区画は、頭の絵、見出しを持つ面と空きの交互の列、試しの区画、左右の面。面は 200KB の Swift を 9 つに
  /// 分けた本文で、偶数番目は編集でき、奇数番目は読むだけ。窓の下のボタンで、試しの区画を空きと面で行き来させ、見出しを持つ
  /// 区画を畳み（見出しだけにする）、左右の面の左の幅を替える。見出しの「畳む」と、境のドラッグ・ダブルクリックも効く。
  private func showStack() throws -> ShownStack {
    let registry = LanguageRegistry(
      queriesRoot: Bundle(for: Self.self).bundleURL.deletingLastPathComponent())
    let lines = Self.swiftSource().components(separatedBy: "\n")
    let chunk = 300
    let panes = try (0..<9).map { index in
      let text = lines[(index * chunk)..<((index + 1) * chunk)].joined(separator: "\n") + "\n"
      let name = "part\(index).swift"
      let url = try caseFile(name, text)
      let surface = MetalTextSurface(style: EditorStyle.make(), omittedLabel: { "+\($0)" })
      let document = EditorDocument(
        url: url, contents: try EditorDocument.read(url), surface: surface, registry: registry)
      XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60))
      surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
      surface.isEditable = index % 2 == 0
      return StackPane(
        name: name, surface: surface, document: document, editable: index % 2 == 0)
    }
    let stack = MetalSurfaceStack(style: EditorStyle.make(), overview: .thumbs)
    let sections = StackSections(stack: stack, panes: panes)
    let window = OrbeWindow(
      contentRect: NSRect(x: 120, y: 120, width: 1200, height: 800),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "並びの試しの場"
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = StackTrialView(stack: stack, sections: sections)
    sections.apply()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    window.makeFirstResponder(stack.responder)
    runShownWindow(for: 0.5)
    addTeardownBlock { _ = (panes, sections) }
    return ShownStack(window: window, stack: stack, panes: panes)
  }
}

/// 前面に出した並びの窓と、載せた面。
@MainActor
private struct ShownStack {
  let window: NSWindow
  let stack: MetalSurfaceStack
  let panes: [StackPane]
}

/// 並びに載せる面と、その文書。
@MainActor
private struct StackPane {
  let name: String
  let surface: MetalTextSurface
  let document: EditorDocument
  let editable: Bool
}

/// 並びの型の区画の列と配置——頭の絵、見出しを持つ 6 枚の面と空きの交互の列、試しの区画（空きか 7 枚目の面）、左右の面
/// （8・9 枚目）。窓の下のボタンと、見出しの「畳む」と、境のドラッグ・ダブルクリックを受けて置き直す。
@MainActor
private final class StackSections: NSObject, SurfaceStackDelegate {
  private let stack: MetalSurfaceStack
  private let panes: [StackPane]
  private var headers: [AnyHashable: StackTrialHeader] = [:]
  private var spareShown = false
  private var folded: Set<AnyHashable> = []
  /// 左右の面の左の幅の、並びの幅に対する比。
  private var ratio: CGFloat = 0.5
  private let lead = StackTrialHeader(title: "並びの試しの場——見出し・絵・面・空き・左右の面", height: 56)

  init(stack: MetalSurfaceStack, panes: [StackPane]) {
    self.stack = stack
    self.panes = panes
    super.init()
    stack.delegate = self
  }

  /// 見出しを持つ区画の id（畳めるもの）。
  private var foldable: [AnyHashable] {
    (0..<6).map { "surface-\($0)" } + ["pair"]
  }

  private func header(_ id: AnyHashable, _ title: String) -> StackSection.Header {
    let header =
      headers[id]
      ?? StackTrialHeader(title: title, height: 28) { [weak self] in self?.toggleFold(id) }
    headers[id] = header
    header.folded = folded.contains(id)
    return StackSection.Header(zone: header, height: header.height)
  }

  private var list: [StackSection] {
    var list = [StackSection(id: "lead", body: .picture(lead))]
    for (index, pane) in panes.prefix(6).enumerated() {
      let id: AnyHashable = "surface-\(index)"
      let title = "\(pane.name)（\(pane.editable ? "編集できる" : "読むだけ")）"
      list.append(
        StackSection(
          id: id, header: header(id, title),
          body: folded.contains(id) ? .none : .surface(pane.surface)))
      list.append(StackSection(id: "gap-\(index)", body: .space(estimatedHeight: 80)))
    }
    list.append(
      StackSection(
        id: "spare", body: spareShown ? .surface(panes[6].surface) : .space(estimatedHeight: 240)))
    list.append(
      StackSection(
        id: "pair", header: header("pair", "\(panes[7].name) と \(panes[8].name)（左右の面）"),
        body: folded.contains("pair")
          ? .none : .pair(left: panes[7].surface, right: panes[8].surface)))
    return list
  }

  private var layout: StackLayout {
    StackLayout(leftWidth: (stack.view.bounds.width * ratio).rounded())
  }

  func apply() {
    stack.setSections(list, layout: layout)
  }

  @objc func toggleSpare() {
    spareShown.toggle()
    apply()
  }

  /// 見えている先頭の、見出しを持つ区画を畳む・開く（見出しだけにする）。
  @objc func toggleFirstFold() {
    let visible = Set(stack.visibleSections)
    guard let id = foldable.first(where: visible.contains) else { return }
    toggleFold(id)
  }

  private func toggleFold(_ id: AnyHashable) {
    if folded.remove(id) == nil { folded.insert(id) }
    apply()
    if let header = headers[id] { stack.redrawZone(header) }
  }

  /// 左の幅を 30%・50%・70% で巡らせる。
  @objc func cycleLeftWidth() {
    ratio = ratio < 0.4 ? 0.5 : ratio < 0.6 ? 0.7 : 0.3
    apply()
  }

  func stackDidChangeSections(_ stack: any SurfaceStack) {}
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {}

  /// 境を引いた——並びの幅の 20〜80% に収めて左の幅を置き直す。
  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {}

  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat) {
    let width = max(1, stack.view.bounds.width)
    ratio = min(max(left / width, 0.2), 0.8)
    apply()
  }

  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {
    ratio = 0.5
    apply()
  }
}

/// 試しの場の見出しと頭の絵——地の箱と題と、畳める見出しなら右端の押せる「畳む／開く」。
@MainActor
private final class StackTrialHeader: SurfaceZone {
  let title: String
  let height: CGFloat
  private let toggle: (() -> Void)?
  var folded = false

  init(title: String, height: CGFloat, toggle: (() -> Void)? = nil) {
    self.title = title
    self.height = height
    self.toggle = toggle
  }

  private static let font = NSFont.systemFont(ofSize: 12, weight: .medium)

  func picture(width: CGFloat) -> ZonePicture {
    let baseline = (height - Self.font.ascender + Self.font.descender) / 2 + Self.font.ascender
    var elements: [ZoneElement] = [
      .box(
        ZoneBox(frame: CGRect(x: 0, y: 0, width: width, height: height), fill: Theme.Color.bgBase)),
      .text(
        ZoneTextLine(
          origin: CGPoint(x: 12, y: baseline),
          runs: [ZoneTextRun(title, font: Self.font, color: Theme.Color.textPrimary)])),
    ]
    if toggle != nil {
      let label = folded ? "開く" : "畳む"
      let frame = CGRect(x: width - 72, y: 4, width: 56, height: height - 8)
      elements += [
        .box(ZoneBox(frame: frame, radius: 4, fill: Theme.Color.bgDeepest)),
        .text(
          ZoneTextLine(
            origin: CGPoint(x: frame.minX + 16, y: baseline),
            runs: [ZoneTextRun(label, font: Self.font, color: Theme.Color.textPrimary)])),
        .button(ZoneButton(id: "fold", frame: frame)),
      ]
    }
    return ZonePicture(height: height, layers: [(.zero, ZoneLayer(elements: elements))])
  }

  func zone(_ event: ZoneEvent) {
    if case .pressed = event { toggle?() }
  }
}

/// 並びの型の窓の中身——並びの view を上に、下に「空きを面に替える」「区画を畳む（見出しだけにする）」「左の幅を替える」を
/// 置く。並びの幅が変われば、左の幅を比で置き直す。
@MainActor
private final class StackTrialView: NSView {
  private let stack: MetalSurfaceStack
  private let sections: StackSections
  private let buttons: [NSButton]
  private static let strip: CGFloat = 36

  init(stack: MetalSurfaceStack, sections: StackSections) {
    self.stack = stack
    self.sections = sections
    buttons = [
      NSButton(
        title: "空きを面に替える", target: sections, action: #selector(StackSections.toggleSpare)),
      NSButton(
        title: "区画を畳む（見出しだけにする）", target: sections,
        action: #selector(StackSections.toggleFirstFold)),
      NSButton(
        title: "左の幅を替える", target: sections, action: #selector(StackSections.cycleLeftWidth)),
    ]
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(stack.view)
    for button in buttons { addSubview(button) }
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = Theme.Color.bgBase.cgColor
    }
    let height = max(0, bounds.height - Self.strip)
    let resized = stack.view.frame.width != bounds.width
    stack.view.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
    var x: CGFloat = 12
    for button in buttons {
      button.sizeToFit()
      button.frame.origin = NSPoint(x: x, y: height + (Self.strip - button.frame.height) / 2)
      x = button.frame.maxX + 8
    }
    if resized { sections.apply() }
  }
}
