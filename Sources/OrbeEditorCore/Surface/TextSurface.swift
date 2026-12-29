import AppKit

@MainActor
public protocol TextSurface: AnyObject {
  var viewport: TextViewport { get }

  func reveal(_ range: NSRange, policy: TextReveal)

  func scroll(to position: RowPosition)

  var readingPosition: ReadingPosition { get }

  func scroll(to reading: ReadingPosition)

  func lineRow(of position: RowPosition) -> LineRow

  func position(ofLineRow row: LineRow) -> RowPosition

  func reveal(from: RowPosition, to: RowPosition, policy: TextReveal, motion: ScrollMotion)

  func reveal(
    _ zone: SurfaceZone, from top: CGFloat, to bottom: CGFloat, policy: TextReveal,
    motion: ScrollMotion)

  var selectedRange: NSRange { get set }

  var caretLocation: Int { get }

  var cursorSelections: [NSRange] { get }

  func selectAllOccurrences()

  var searchContinuation: SearchQuestion? { get }

  func setHighlights(_ ranges: [NSRange], for kind: TextHighlightKind)

  func setIndentation(_ indentation: Indentation)

  func setLineBreak(_ lineBreak: LineBreak)

  func markUndoBoundary()

  func commitMarkedText()

  func replaceAll(with text: String)

  func rolesDidChange(_ ranges: IndexSet)

  func setLineMarks(_ marks: LineMarks)

  func setPresentation(_ presentation: SurfacePresentation, rows: SurfaceRows)

  func setCharacters(_ characters: SurfaceCharacters)

  func setInsertedCharacters(_ characters: InsertedCharacters)

  func rowSourceRolesDidChange(_ ranges: IndexSet)

  func redrawZone(_ zone: SurfaceZone)

  func replaceText(of field: ZoneTextField, with text: String)

  func focus(_ field: ZoneTextField)

  var isEditable: Bool { get set }

  func close()

  var host: TextSurfaceHost? { get set }

  var delegate: TextSurfaceDelegate? { get set }
}

@MainActor
public protocol TextSurfaceHost: AnyObject {
  func openFiles(_ urls: [URL])
  func insertionText(forFiles urls: [URL]) -> String
  func contextMenu(for target: SurfaceMenuTarget, on surface: (any TextSurface)?) -> NSMenu
  func openLink(_ raw: String)
  func hoveredLinkDidChange(_ url: String?, at windowPoint: NSPoint?)
  func consumeEscape() -> Bool
}

@MainActor
public protocol TextSurfaceDelegate: AnyObject {
  func surface(_ surface: any TextSurface, didChange edits: [TextEdit])
  func surface(_ surface: any TextSurface, focusDidChange focused: Bool)
  func surfaceDidChangeViewport(_ surface: any TextSurface)
  func surfaceDidReceiveUserInput(_ surface: any TextSurface)
  func surfaceDidChangeSelection(_ surface: any TextSurface)
  func surfaceContent(_ surface: any TextSurface) -> SurfaceContent
}

extension TextSurface {
  public func reveal(from: RowPosition, to: RowPosition, policy: TextReveal) {
    reveal(from: from, to: to, policy: policy, motion: .instant)
  }

  public func reveal(_ zone: SurfaceZone, from top: CGFloat, to bottom: CGFloat, policy: TextReveal)
  {
    reveal(zone, from: top, to: bottom, policy: policy, motion: .instant)
  }
}

extension TextSurfaceHost {
  public func hoveredLinkDidChange(_ url: String?, at windowPoint: NSPoint?) {}
}

extension TextSurfaceDelegate {
  public func surfaceDidReceiveUserInput(_ surface: any TextSurface) {}
}

public struct SurfaceContent: Sendable {
  public let text: TextRope
  public let roles: RoleRuns
  public let version: Int

  public init(text: TextRope, roles: RoleRuns, version: Int) {
    self.text = text
    self.roles = roles
    self.version = version
  }
}

public enum TextHighlightKind: Sendable {
  case selectionOccurrence
  case wordOccurrence
  case findMatch
  case currentFindMatch
}

public struct TextViewport: Equatable, Sendable {
  public var top: RowPosition
  public var visibleLines: CGFloat
  public var lines: [ClosedRange<Int>]

  public init(top: RowPosition, visibleLines: CGFloat, lines: [ClosedRange<Int>]) {
    self.top = top
    self.visibleLines = visibleLines
    self.lines = lines
  }

  public static let empty = TextViewport(top: RowPosition(line: 0), visibleLines: 0, lines: [])
}
