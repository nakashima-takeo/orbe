import AppKit
import OrbeEditorCore

@testable import OrbeEditorEngine

extension ZonePicture {
  static func single(height: CGFloat, elements: [ZoneElement] = [], texts: [ZoneText] = [])
    -> ZonePicture
  {
    ZonePicture(height: height, layers: [(.zero, ZoneLayer(elements: elements, texts: texts))])
  }
}

extension ZoneText {
  static func laid(
    _ id: AnyHashable, _ content: ZoneStyledText, width: CGFloat = 100_000, origin: CGPoint,
    lineHeight: CGFloat = 16
  ) -> ZoneText {
    let typeset = ZoneTextLayout.typeset(content, width: width)
    return ZoneText(
      id: id, typeset: typeset,
      origins: typeset.lines.indices.map {
        CGPoint(x: origin.x, y: origin.y + CGFloat($0) * lineHeight)
      })
  }
}

extension ZoneHits {
  var lines: [Line] {
    layers.flatMap { placed in placed.hits.lines.map { $0.moved(by: placed.origin) } }
  }

  var buttons: [Button] {
    layers.flatMap { placed in
      placed.hits.buttons.map {
        var button = $0
        button.frame = button.frame.offsetBy(dx: placed.origin.x, dy: placed.origin.y)
        return button
      }
    }
  }
}

extension ZoneMaterial {
  var runs: [Run] {
    layers.flatMap { placed in
      placed.layer.runs.map {
        var run = $0
        run.origin = CGPoint(x: run.origin.x + placed.origin.x, y: run.origin.y + placed.origin.y)
        return run
      }
    }
  }

  var images: [Image] { layers.flatMap(\.layer.images) }
}

@MainActor
final class BoxZone: SurfaceZone {
  var height: CGFloat
  var color: NSColor
  private(set) var widths: [CGFloat] = []

  init(height: CGFloat, color: NSColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)) {
    self.height = height
    self.color = color
  }

  func picture(width: CGFloat) -> ZonePicture {
    widths.append(width)
    return ZonePicture.single(
      height: height,
      elements: [
        .box(ZoneBox(frame: CGRect(x: 0, y: 0, width: width, height: height), fill: color))
      ])
  }

  func zone(_ event: ZoneEvent) {}
}

@MainActor
final class PictureZone: SurfaceZone {
  var draw: (CGFloat) -> ZonePicture

  init(_ draw: @escaping (CGFloat) -> ZonePicture) {
    self.draw = draw
  }

  func picture(width: CGFloat) -> ZonePicture { draw(width) }

  func zone(_ event: ZoneEvent) {}
}

@MainActor
final class ThreadZone: SurfaceZone {
  static let bodyFont = NSFont.systemFont(ofSize: 12)
  static let headFont = NSFont.systemFont(ofSize: 11)
  static let ink = NSColor(srgbRed: 0.85, green: 0.85, blue: 0.9, alpha: 1)
  static let accent = NSColor(srgbRed: 0.55, green: 0.45, blue: 0.95, alpha: 1)
  static let glyph: NSImage = {
    let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
      ThreadZone.accent.setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
      return true
    }
    return image
  }()

  static let margin = CGSize(width: 40, height: 4)
  static let inset: CGFloat = 12
  static let lineHeight: CGFloat = 19

  var comment: String
  var content: ZoneStyledText?
  let field: ZoneTextField?
  weak var surface: (any TextSurface)?
  private(set) var hovered: AnyHashable?
  private(set) var events: [ZoneEvent] = []
  private(set) var widths: [CGFloat] = []
  private var fieldLines = 0

  init(comment: String, content: ZoneStyledText? = nil, field: ZoneTextField? = nil) {
    self.comment = comment
    self.content = content
    self.field = field
    fieldLines = field?.lineCount ?? 0
    field?.didChange = { [weak self] field in
      guard let self, field.lineCount != self.fieldLines else { return }
      self.fieldLines = field.lineCount
      self.surface?.redrawZone(self)
    }
  }

  static let commentText: AnyHashable = "comment"
  static let resolve: AnyHashable = "resolve"
  static let collapse: AnyHashable = "collapse"

  func picture(width: CGFloat) -> ZonePicture {
    widths.append(width)
    let frame = CGRect(
      x: Self.margin.width, y: Self.margin.height,
      width: max(80, width - Self.margin.width - 16), height: 0)
    var body: [ZoneElement] = []
    var text: ZoneText?
    let bottom = layOutComment(in: frame, into: &body, text: &text)
    let height = bottom - frame.minY
    return ZonePicture.single(
      height: frame.minY + height + 8,
      elements: chrome(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height))
        + body,
      texts: text.map { [$0] } ?? [])
  }

  private static let head: CGFloat = 26

  private func chrome(_ frame: CGRect) -> [ZoneElement] {
    var elements: [ZoneElement] = [
      .box(
        ZoneBox(
          frame: frame, radius: 6,
          fill: NSColor(srgbRed: 0.16, green: 0.16, blue: 0.2, alpha: 0.85),
          stroke: .init(color: Self.accent.withAlphaComponent(0.35), width: 1),
          shadow: .init(color: NSColor(white: 0, alpha: 0.35), offset: 10, blur: 30))),
      .box(
        ZoneBox(
          frame: CGRect(
            x: frame.minX + 1, y: frame.minY + 1, width: frame.width - 2, height: Self.head),
          fill: Self.accent.withAlphaComponent(0.08))),
      .text(
        ZoneTextLine(
          origin: CGPoint(x: frame.minX + Self.inset, y: frame.minY + 17),
          runs: [ZoneTextRun("行 12 · 試し", font: Self.headFont, color: Self.ink)])),
    ]
    for (index, id) in [Self.resolve, Self.collapse].enumerated() {
      let button = CGRect(
        x: frame.maxX - Self.inset - CGFloat(2 - index) * 60, y: frame.minY + 4, width: 52,
        height: 18)
      let fill =
        hovered == id ? Self.accent.withAlphaComponent(0.3) : NSColor(white: 1, alpha: 0.06)
      elements += [
        .box(ZoneBox(frame: button, radius: 3, fill: fill)),
        .text(
          ZoneTextLine(
            origin: CGPoint(x: button.minX + 8, y: button.minY + 13),
            runs: [ZoneTextRun(index == 0 ? "解決" : "畳む", font: Self.headFont, color: Self.ink)])),
        .button(ZoneButton(id: id, frame: button)),
      ]
    }
    return elements
  }

  private func layOutComment(
    in frame: CGRect, into body: inout [ZoneElement], text: inout ZoneText?
  ) -> CGFloat {
    let inner = frame.width - 2 * Self.inset
    var y = frame.minY + Self.head + 10
    body += [
      .box(
        ZoneBox(
          frame: CGRect(x: frame.minX + Self.inset, y: y, width: 20, height: 20), radius: 10,
          fill: NSColor(srgbRed: 0.3, green: 0.3, blue: 0.35, alpha: 1))),
      .text(
        ZoneTextLine(
          origin: CGPoint(x: frame.minX + Self.inset + 6, y: y + 14),
          runs: [ZoneTextRun("T", font: Self.headFont, color: Self.ink)])),
      .image(
        ZoneImage(
          frame: CGRect(x: frame.minX + Self.inset + 4, y: y + 24, width: 12, height: 12),
          image: Self.glyph)),
    ]
    let laid = ZoneText.laid(
      Self.commentText, content ?? Self.content(comment), width: max(10, inner - 30),
      origin: CGPoint(x: frame.minX + Self.inset + 30, y: y + 14), lineHeight: Self.lineHeight)
    text = laid
    y += CGFloat(laid.typeset.lines.count) * Self.lineHeight
    y += 8
    guard let field else { return y }
    let box = CGRect(
      x: frame.minX + Self.inset, y: y, width: inner - 120,
      height: max(26, CGFloat(field.lineCount) * field.style.lineHeight + 8))
    body += [
      .box(
        ZoneBox(
          frame: box, radius: 4, fill: NSColor(white: 0, alpha: 0.35),
          stroke: .init(color: Self.accent.withAlphaComponent(0.55), width: 1))),
      .field(ZoneField(frame: box.insetBy(dx: 8, dy: 4), field: field)),
    ]
    return box.maxY + 10
  }

  func zone(_ event: ZoneEvent) {
    events.append(event)
    switch event {
    case .entered(let id): hovered = id
    case .exited(let id) where hovered == id: hovered = nil
    default: break
    }
  }

  static func content(_ string: String) -> ZoneStyledText {
    ZoneStyledText([(string, ZoneTextStyle(font: bodyFont, color: ink))])
  }

  static func fieldStyle() -> ZoneTextField.Style {
    ZoneTextField.Style(
      font: .systemFont(ofSize: 12), lineHeight: 18, textColor: ink, caretColor: .white,
      selectionColor: NSColor(srgbRed: 0.15, green: 0.31, blue: 0.47, alpha: 1),
      inactiveSelectionColor: NSColor(srgbRed: 0.23, green: 0.24, blue: 0.26, alpha: 1))
  }
}
