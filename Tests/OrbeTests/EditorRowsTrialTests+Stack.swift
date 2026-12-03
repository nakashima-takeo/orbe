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

  /// 並びの窓を前面に出す。区画は、頭の空き・面と空きを交互に・試しの空き。面は 200KB の Swift を 6 つに分けた本文で、
  /// 偶数番目は編集でき、奇数番目は読むだけ。試しの空きは、窓の下の「空きを面に替える」で面と空きを行き来する。
  private func showStack() throws -> ShownStack {
    let registry = LanguageRegistry(
      queriesRoot: Bundle(for: Self.self).bundleURL.deletingLastPathComponent())
    let lines = Self.swiftSource().components(separatedBy: "\n")
    let chunk = 300
    let panes = try (0..<7).map { index in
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
    let stack = MetalSurfaceStack(style: EditorStyle.make())
    let sections = StackSections(panes: panes)
    stack.setSections(sections.list, layout: StackLayout())
    let window = OrbeWindow(
      contentRect: NSRect(x: 120, y: 120, width: 1200, height: 800),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "並びの試しの場"
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    let toggle = StackSpareToggle(stack: stack, sections: sections)
    window.contentView = StackTrialView(stack: stack, toggle: toggle)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    window.makeFirstResponder(stack.responder)
    runShownWindow(for: 0.5)
    addTeardownBlock { _ = (panes, toggle) }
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

/// 並びの型の区画の列——頭の空き・6 枚の面と空きを交互に・試しの区画（空きか 7 枚目の面）。
@MainActor
private final class StackSections {
  private let panes: [StackPane]
  var spareShown = false

  init(panes: [StackPane]) { self.panes = panes }

  var list: [StackSection] {
    var list = [StackSection(id: "lead", body: .space(estimatedHeight: 160))]
    for (index, pane) in panes.dropLast().enumerated() {
      list.append(StackSection(id: "surface-\(index)", body: .surface(pane.surface)))
      list.append(StackSection(id: "gap-\(index)", body: .space(estimatedHeight: 80)))
    }
    let spare = panes[panes.count - 1].surface
    list.append(
      StackSection(id: "spare", body: spareShown ? .surface(spare) : .space(estimatedHeight: 240)))
    return list
  }
}

/// 試しの区画を、空きと面で行き来させる。
@MainActor
private final class StackSpareToggle: NSObject {
  private let stack: MetalSurfaceStack
  private let sections: StackSections

  init(stack: MetalSurfaceStack, sections: StackSections) {
    self.stack = stack
    self.sections = sections
  }

  @objc func toggle() {
    sections.spareShown.toggle()
    stack.setSections(sections.list, layout: StackLayout())
  }
}

/// 並びの型の窓の中身——並びの view を上に、下に「空きを面に替える」を置く。
@MainActor
private final class StackTrialView: NSView {
  private let stack: MetalSurfaceStack
  private let button: NSButton
  private static let strip: CGFloat = 36

  init(stack: MetalSurfaceStack, toggle: StackSpareToggle) {
    self.stack = stack
    button = NSButton(
      title: "空きを面に替える", target: toggle, action: #selector(StackSpareToggle.toggle))
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(stack.view)
    addSubview(button)
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = Theme.Color.bgBase.cgColor
    }
    let height = max(0, bounds.height - Self.strip)
    stack.view.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
    button.sizeToFit()
    button.frame.origin = NSPoint(x: 12, y: height + (Self.strip - button.frame.height) / 2)
  }
}
