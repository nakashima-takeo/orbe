import AppKit

@MainActor
public final class ZoneTextField: SiteText {
  public let id: AnyHashable
  public let style: Style
  public private(set) var text: TextRope
  private var version = 0
  private var roles: RoleRuns

  public var didChange: ((ZoneTextField) -> Void)?
  public var didChangePrimary: ((ZoneTextField, Bool) -> Void)?
  public var didSubmit: ((ZoneTextField) -> Void)?

  public struct Style {
    public var font: NSFont
    public var lineHeight: CGFloat
    public var textColor: NSColor
    public var caretColor: NSColor
    public var selectionColor: NSColor
    public var inactiveSelectionColor: NSColor

    public init(
      font: NSFont, lineHeight: CGFloat, textColor: NSColor, caretColor: NSColor,
      selectionColor: NSColor, inactiveSelectionColor: NSColor
    ) {
      self.font = font
      self.lineHeight = lineHeight
      self.textColor = textColor
      self.caretColor = caretColor
      self.selectionColor = selectionColor
      self.inactiveSelectionColor = inactiveSelectionColor
    }
  }

  public init(id: AnyHashable, text: String = "", style: Style) {
    self.id = id
    self.style = style
    self.text = TextRope(text)
    roles = RoleRuns(length: self.text.length)
  }

  public var string: String { text.substring(NSRange(location: 0, length: text.length)) }

  public var lineCount: Int { text.lineCount }

  public func apply(_ edits: [TextEdit]) {
    for edit in edits.reversed() { text.replace(edit.range, with: edit.replacement) }
    version += 1
    roles = RoleRuns(length: text.length)
    didChange?(self)
  }

  public var content: SurfaceContent? {
    SurfaceContent(text: text, roles: roles, version: version)
  }
}
