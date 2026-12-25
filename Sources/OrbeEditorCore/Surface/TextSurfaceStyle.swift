import AppKit

public struct TextSurfaceStyle {
  public var font: NSFont
  public var lineHeight: CGFloat
  public var wrapLimit: Int
  public var topInset: CGFloat
  public var textColor: NSColor
  public var backgroundColor: NSColor
  public var caretColor: NSColor
  public var caretSize: CGSize
  public var selectionColor: NSColor
  public var inactiveSelectionColor: NSColor
  public var gutterFont: NSFont
  public var gutterTextColor: NSColor
  public var gutterWidth: CGFloat
  public var gutterTrailingInset: CGFloat
  public var roleColors: [SyntaxRole: NSColor]
  public var marks: Marks
  public var decorations: Decorations
  public var highlights: Highlights
  public var overview: Overview

  public struct Marks {
    public var gutterWidth: CGFloat
    public var barWidth: CGFloat
    public var barInset: CGFloat
    public var barRadius: CGFloat
    public var triangleSize: CGFloat
    public var added: NSColor
    public var modified: NSColor
    public var removed: NSColor

    public init(
      gutterWidth: CGFloat, barWidth: CGFloat, barInset: CGFloat, barRadius: CGFloat,
      triangleSize: CGFloat, added: NSColor, modified: NSColor, removed: NSColor
    ) {
      self.gutterWidth = gutterWidth
      self.barWidth = barWidth
      self.barInset = barInset
      self.barRadius = barRadius
      self.triangleSize = triangleSize
      self.added = added
      self.modified = modified
      self.removed = removed
    }
  }

  public struct Decorations {
    public var whitespaceColor: NSColor
    public var whitespaceDiameter: CGFloat
    public var linkUnderlineThickness: CGFloat
    public var linkUnderlineOffset: CGFloat
    public var strikethroughThickness: CGFloat

    public init(
      whitespaceColor: NSColor, whitespaceDiameter: CGFloat, linkUnderlineThickness: CGFloat,
      linkUnderlineOffset: CGFloat, strikethroughThickness: CGFloat
    ) {
      self.whitespaceColor = whitespaceColor
      self.whitespaceDiameter = whitespaceDiameter
      self.linkUnderlineThickness = linkUnderlineThickness
      self.linkUnderlineOffset = linkUnderlineOffset
      self.strikethroughThickness = strikethroughThickness
    }
  }

  public struct Highlights {
    public var findMatch: NSColor
    public var currentFindMatch: NSColor
    public var currentFindLine: NSColor
    public var selectionOccurrence: NSColor
    public var selectionOccurrenceInactive: NSColor
    public var wordOccurrence: NSColor

    public init(
      findMatch: NSColor, currentFindMatch: NSColor, currentFindLine: NSColor,
      selectionOccurrence: NSColor, selectionOccurrenceInactive: NSColor, wordOccurrence: NSColor
    ) {
      self.findMatch = findMatch
      self.currentFindMatch = currentFindMatch
      self.currentFindLine = currentFindLine
      self.selectionOccurrence = selectionOccurrence
      self.selectionOccurrenceInactive = selectionOccurrenceInactive
      self.wordOccurrence = wordOccurrence
    }
  }

  public struct Overview {
    public var minimap: Minimap
    public var scrollbar: Scrollbar
    public var topShadow: NSColor
    public var minimapShadow: NSColor
    public var fadeIn: Double
    public var fadeOut: Double
    public var hideDelay: Double

    public init(
      minimap: Minimap, scrollbar: Scrollbar, topShadow: NSColor, minimapShadow: NSColor,
      fadeIn: Double, fadeOut: Double, hideDelay: Double
    ) {
      self.minimap = minimap
      self.scrollbar = scrollbar
      self.topShadow = topShadow
      self.minimapShadow = minimapShadow
      self.fadeIn = fadeIn
      self.fadeOut = fadeOut
      self.hideDelay = hideDelay
    }
  }

  public struct Minimap {
    public var maxWidth: CGFloat
    public var slider: NSColor
    public var sliderHover: NSColor
    public var sliderActive: NSColor
    public var selection: NSColor
    public var findMatch: NSColor
    public var wordOccurrence: NSColor
    public var added: NSColor
    public var modified: NSColor
    public var removed: NSColor

    public init(
      maxWidth: CGFloat, slider: NSColor, sliderHover: NSColor, sliderActive: NSColor,
      selection: NSColor, findMatch: NSColor, wordOccurrence: NSColor, added: NSColor,
      modified: NSColor, removed: NSColor
    ) {
      self.maxWidth = maxWidth
      self.slider = slider
      self.sliderHover = sliderHover
      self.sliderActive = sliderActive
      self.selection = selection
      self.findMatch = findMatch
      self.wordOccurrence = wordOccurrence
      self.added = added
      self.modified = modified
      self.removed = removed
    }
  }

  public struct Scrollbar {
    public var width: CGFloat
    public var horizontalHeight: CGFloat
    public var slider: NSColor
    public var sliderHover: NSColor
    public var sliderActive: NSColor
    public var border: NSColor
    public var findMatch: NSColor
    public var wordOccurrence: NSColor
    public var added: NSColor
    public var modified: NSColor
    public var removed: NSColor
    public var caret: NSColor

    public init(
      width: CGFloat, horizontalHeight: CGFloat, slider: NSColor, sliderHover: NSColor,
      sliderActive: NSColor, border: NSColor, findMatch: NSColor, wordOccurrence: NSColor,
      added: NSColor, modified: NSColor, removed: NSColor, caret: NSColor
    ) {
      self.width = width
      self.horizontalHeight = horizontalHeight
      self.slider = slider
      self.sliderHover = sliderHover
      self.sliderActive = sliderActive
      self.border = border
      self.findMatch = findMatch
      self.wordOccurrence = wordOccurrence
      self.added = added
      self.modified = modified
      self.removed = removed
      self.caret = caret
    }
  }

  public init(
    font: NSFont, lineHeight: CGFloat, wrapLimit: Int, topInset: CGFloat, textColor: NSColor,
    backgroundColor: NSColor, caretColor: NSColor, caretSize: CGSize, selectionColor: NSColor,
    inactiveSelectionColor: NSColor, gutterFont: NSFont, gutterTextColor: NSColor,
    gutterWidth: CGFloat, gutterTrailingInset: CGFloat,
    roleColors: [SyntaxRole: NSColor], marks: Marks, decorations: Decorations,
    highlights: Highlights, overview: Overview
  ) {
    self.font = font
    self.lineHeight = lineHeight
    self.wrapLimit = wrapLimit
    self.topInset = topInset
    self.textColor = textColor
    self.backgroundColor = backgroundColor
    self.caretColor = caretColor
    self.caretSize = caretSize
    self.selectionColor = selectionColor
    self.inactiveSelectionColor = inactiveSelectionColor
    self.gutterFont = gutterFont
    self.gutterTextColor = gutterTextColor
    self.gutterWidth = gutterWidth
    self.gutterTrailingInset = gutterTrailingInset
    self.roleColors = roleColors
    self.marks = marks
    self.decorations = decorations
    self.highlights = highlights
    self.overview = overview
  }
}
