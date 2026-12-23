import AppKit
import SwiftUI

/// 最前面固定中の主窓の外側の光。NSWindow の標準の影は着色できないので、主窓の背後に添える子ウィンドウで描く。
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

  /// 主窓の移動には WindowServer が子ウィンドウを追従させるので、ここで変わるのは主に大きさ。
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

/// 光だけを載せる透明な窓。操作は背後の窓へ通す。
final class WindowPinAuraWindow: NSWindow {
  init(content: NSView) {
    super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    animationBehavior = .none
    // Mission Control に、主窓と別の 1 枚として並ばない。
    collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
    contentView = content
  }

  /// 主窓が画面の端やメニューバーに接しているとき、既定の制約はこの窓だけを押し戻し、光が主窓からずれる。
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }

  override func isAccessibilityElement() -> Bool { false }
}

/// 光の 9 スライス画像を貼る。大きさが変わっても描き直さず、画像の中央を伸ばす。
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

/// 光の 9 スライス画像。窓の内側に当たる画素は完全に透明——半透明の主窓越しに紫が透けないように。
enum WindowPinAuraRenderer {
  /// 角の 1 片の一辺の長さ。面の端から、角丸と光が直線の辺と同じ見え方に落ち着くところまで。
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
      // 形は画像の外に置き、影だけを中へ落とす。中で塗ると、角の切り抜きの境目の画素に塗りの色が残る。
      // `setShadow` の値は、座標変換を受けない画素の単位。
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
        // 線の内側半分は切り抜きで消え、外側の 1pt だけが残る。
        context.setStrokeColor(Theme.Color.windowPinAuraRim.cgColor)
        context.setLineWidth(Theme.Stroke.hairline * 2)
        context.addPath(windowShape)
        context.strokePath()
      }
    }
    return context.makeImage()
  }
}
