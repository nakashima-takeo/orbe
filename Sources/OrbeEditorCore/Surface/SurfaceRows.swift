import Foundation

public struct SurfaceRows {
  public var insertions: [RowInsertion]
  public var spans: [LineSpan]
  public var sources: [any SurfaceRowSource]
  public var characters: SurfaceCharacters
  public var insertedCharacters: InsertedCharacters
  public var leadingMarkTarget: (any SurfaceLeadingMarkTarget)?
  public var folds: [Range<Int>]
  public var foldTarget: (any SurfaceFoldTarget)?
  public var actionGutterTarget: (any SurfaceActionGutterTarget)?
  public var numberSelectTarget: (any SurfaceNumberSelectTarget)?

  public init(
    insertions: [RowInsertion] = [], spans: [LineSpan] = [],
    sources: [any SurfaceRowSource] = [], characters: SurfaceCharacters = SurfaceCharacters(),
    insertedCharacters: InsertedCharacters = InsertedCharacters(),
    leadingMarkTarget: (any SurfaceLeadingMarkTarget)? = nil, folds: [Range<Int>] = [],
    foldTarget: (any SurfaceFoldTarget)? = nil,
    actionGutterTarget: (any SurfaceActionGutterTarget)? = nil,
    numberSelectTarget: (any SurfaceNumberSelectTarget)? = nil
  ) {
    self.insertions = insertions
    self.spans = spans
    self.sources = sources
    self.characters = characters
    self.insertedCharacters = insertedCharacters
    self.leadingMarkTarget = leadingMarkTarget
    self.folds = folds
    self.foldTarget = foldTarget
    self.actionGutterTarget = actionGutterTarget
    self.numberSelectTarget = numberSelectTarget
  }
}

@MainActor
public protocol SurfaceFoldTarget: AnyObject {
  func surface(_ surface: any TextSurface, didEnterFolds folds: IndexSet)

  func surface(_ surface: any TextSurface, didPressFold fold: Int)
}

@MainActor
public protocol SurfaceLeadingMarkTarget: AnyObject {
  func surface(
    _ surface: any TextSurface, didMarkFrom first: LeadingMarkLine, to last: LeadingMarkLine)
}

public enum LeadingMarkLine: Equatable, Sendable {
  case document(Int)
  case source(Int)
}

@MainActor
public protocol SurfaceRowSource: AnyObject {
  var rowSourceContent: SurfaceContent { get }
}

public struct GutterButton: Equatable, Sendable {
  public var id: Int
  public var style: Int

  public init(id: Int, style: Int) {
    self.id = id
    self.style = style
  }

  @inlinable
  public static func == (lhs: GutterButton, rhs: GutterButton) -> Bool {
    lhs.id == rhs.id && lhs.style == rhs.style
  }
}

public struct GutterButtons: Equatable, Sendable {
  public var leading: GutterButton?
  public var trailing: GutterButton?

  public init(leading: GutterButton? = nil, trailing: GutterButton? = nil) {
    self.leading = leading
    self.trailing = trailing
  }

  @inlinable
  public static func == (lhs: GutterButtons, rhs: GutterButtons) -> Bool {
    lhs.leading == rhs.leading && lhs.trailing == rhs.trailing
  }
}

@MainActor
public protocol SurfaceActionGutterTarget: AnyObject {
  func surface(_ surface: any TextSurface, didPressGutterButton id: Int)
}

public enum NumberSelectRow: Equatable, Hashable, Sendable {
  case document(Int)
  case inserted(source: Int, line: Int)
}

public enum NumberSelectEvent: Equatable, Sendable {
  case toggle(NumberSelectRow, group: Int)
  case extend(to: NumberSelectRow, group: Int)
  case drag(from: NumberSelectRow, to: NumberSelectRow, group: Int, selecting: Bool)
}

@MainActor
public protocol SurfaceNumberSelectTarget: AnyObject {
  func surface(_ surface: any TextSurface, isNumberRowSelected row: NumberSelectRow, group: Int)
    -> Bool
  func surface(_ surface: any TextSurface, didSelectNumbers event: NumberSelectEvent)
}

public struct LineSpan: Equatable, Sendable {
  public var line: Int
  public var style: Int?
  public var otherNumber: Int?
  public var markGroup: Int?
  public var override: Int?
  public var gutterFill: Int?
  public var gutterButtons: GutterButtons?
  public var numberSelectGroup: Int?

  public init(
    line: Int, style: Int? = nil, otherNumber: Int? = nil, markGroup: Int? = nil,
    override: Int? = nil, gutterFill: Int? = nil, gutterButtons: GutterButtons? = nil,
    numberSelectGroup: Int? = nil
  ) {
    self.line = line
    self.style = style
    self.otherNumber = otherNumber
    self.markGroup = markGroup
    self.override = override
    self.gutterFill = gutterFill
    self.gutterButtons = gutterButtons
    self.numberSelectGroup = numberSelectGroup
  }

  @inlinable
  public static func == (lhs: LineSpan, rhs: LineSpan) -> Bool {
    lhs.line == rhs.line && lhs.style == rhs.style && lhs.otherNumber == rhs.otherNumber
      && lhs.markGroup == rhs.markGroup && lhs.override == rhs.override
      && lhs.gutterFill == rhs.gutterFill && lhs.gutterButtons == rhs.gutterButtons
      && lhs.numberSelectGroup == rhs.numberSelectGroup
  }
}

public struct RowInsertion: Equatable {
  public var line: Int
  public var content: Content

  public enum Content: Equatable {
    case lines([InsertedLine])
    case zone(SurfaceZone)
    case gap(SurfaceZone)
    case rowBand(Int)

    public static func == (lhs: Content, rhs: Content) -> Bool {
      switch (lhs, rhs) {
      case (.lines(let a), .lines(let b)): a == b
      case (.zone(let a), .zone(let b)): a === b
      case (.gap(let a), .gap(let b)): a === b
      case (.rowBand(let a), .rowBand(let b)): a == b
      default: false
      }
    }
  }

  public init(line: Int, content: Content) {
    self.line = line
    self.content = content
  }
}

public struct InsertedLine: Equatable, Sendable {
  public var line: Int?
  public var source: Int
  public var showsNumber: Bool
  public var style: Int?
  public var markGroup: Int?
  public var override: Int?
  public var gutterFill: Int?
  public var gutterButtons: GutterButtons?
  public var numberSelectGroup: Int?

  public init(
    line: Int? = nil, source: Int = 0, showsNumber: Bool = true, style: Int? = nil,
    markGroup: Int? = nil, override: Int? = nil, gutterFill: Int? = nil,
    gutterButtons: GutterButtons? = nil, numberSelectGroup: Int? = nil
  ) {
    self.line = line
    self.source = source
    self.showsNumber = showsNumber
    self.style = style
    self.markGroup = markGroup
    self.override = override
    self.gutterFill = gutterFill
    self.gutterButtons = gutterButtons
    self.numberSelectGroup = numberSelectGroup
  }

  @inlinable
  public static func == (lhs: InsertedLine, rhs: InsertedLine) -> Bool {
    lhs.line == rhs.line && lhs.source == rhs.source && lhs.showsNumber == rhs.showsNumber
      && lhs.style == rhs.style && lhs.markGroup == rhs.markGroup && lhs.override == rhs.override
      && lhs.gutterFill == rhs.gutterFill && lhs.gutterButtons == rhs.gutterButtons
      && lhs.numberSelectGroup == rhs.numberSelectGroup
  }
}
