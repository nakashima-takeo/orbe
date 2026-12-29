import AppKit
import SwiftUI

final class WindowPinAuraController {
  private weak var parent: NSWindow?
  private let view = WindowPinAuraView()
  private let window: WindowPinAuraWindow

  init(parent: NSWindow) {
    self.parent = parent
    window = WindowPinAuraWindow(content: view)
  }

  deinit { teardown() }

  func sync(visible: Bool, isMain: Bool) {
    guard visible, let parent else { return teardown() }
    view.isMain = isMain
    syncFrame()
    if window.parent == nil { parent.addChildWindow(window, ordered: .below) }
  }

  func syncFrame() {
    guard let parent else { return }
    let inset = Theme.WindowPinAura.inset
    let frame = parent.frame.insetBy(dx: -inset, dy: -inset)
    guard window.frame != frame else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    window.setFrame(frame, display: true)
    CATransaction.commit()
  }

  func teardown() {
    parent?.removeChildWindow(window)
    window.orderOut(nil)
  }
}

final class WindowPinAuraWindow: NSWindow {
  init(content: NSView) {
    super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    animationBehavior = .none
    collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
    contentView = content
  }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }

  override func isAccessibilityElement() -> Bool { false }
}

final class WindowPinAuraView: NSView {
  var isMain = true {
    didSet { if isMain != oldValue { needsDisplay = true } }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    guard let layer, let scale = window?.backingScaleFactor else { return }
    layer.contents = WindowPinAuraRenderer.image(
      isMain: isMain, appearance: effectiveAppearance, scale: scale)
    layer.contentsScale = scale
    layer.contentsCenter = WindowPinAuraRenderer.contentsCenter
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsDisplay = true
  }
}

enum WindowPinAuraRenderer {
  private static let cap =
    Theme.WindowPinAura.inset + Theme.WindowPinAura.windowCornerRadius + Theme.WindowPinAura.reach
  private static let stretch: CGFloat = 4
  private static let side = cap * 2 + stretch

  static let contentsCenter = CGRect(
    x: cap / side, y: cap / side, width: stretch / side, height: stretch / side)

  static func image(isMain: Bool, appearance: NSAppearance, scale: CGFloat) -> CGImage? {
    let pixels = Int((side * scale).rounded())
    guard
      let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.scaleBy(x: scale, y: scale)

    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    let inset = Theme.WindowPinAura.inset
    let windowShape = RoundedRectangle(
      cornerRadius: Theme.WindowPinAura.windowCornerRadius, style: .continuous
    ).path(in: bounds.insetBy(dx: inset, dy: inset)).cgPath
    context.addRect(bounds)
    context.addPath(windowShape)
    context.clip(using: .evenOdd)

    let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    appearance.performAsCurrentDrawingAppearance {
      let glow =
        isMain ? Theme.Color.windowPinAuraGlow : Theme.Color.windowPinAuraGlowInactive
      context.saveGState()
      let away = side * 2
      context.setShadow(
        offset: CGSize(width: away * scale, height: 0),
        blur: Theme.WindowPinAura.blur(isMain: isMain, isDark: isDark) * scale,
        color: glow.cgColor)
      context.translateBy(x: -away, y: 0)
      context.setFillColor(.black)
      context.addPath(windowShape)
      context.fillPath()
      context.restoreGState()
      if isMain {
        context.setStrokeColor(Theme.Color.windowPinAuraRim.cgColor)
        context.setLineWidth(Theme.Stroke.hairline * 2)
        context.addPath(windowShape)
        context.strokePath()
      }
    }
    return context.makeImage()
  }
}
