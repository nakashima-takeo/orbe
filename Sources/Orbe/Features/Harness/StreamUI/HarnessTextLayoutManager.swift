import AppKit

enum HarnessInlineLinkTarget: Sendable, Equatable {
  case web(URL)
  case file(path: String, position: HarnessFileOpenRequest.Position?)

  private var baseURL: URL {
    switch self {
    case .web(let url): url
    case .file(let path, _): URL(filePath: path, directoryHint: .notDirectory)
    }
  }

  private var fileFragment: String? {
    guard case .file(_, let position) = self else { return nil }
    return switch position {
    case .pointed(.file(let lines)): lines.fragment
    case .heading(let heading): heading.removingPercentEncoding ?? heading
    case .pointed(.diff), .suggested, nil: nil
    }
  }

  var previewURL: String {
    let url = baseURL.absoluteString
    guard let fileFragment else { return url }
    return "\(url)#\(fileFragment)"
  }

  var accessibilityURL: URL {
    let url = baseURL
    guard let fileFragment, var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return url }
    components.fragment = fileFragment
    return components.url ?? url
  }
}

final class HarnessInlineLinkPayload: NSObject, Sendable {
  let id: Int
  let target: HarnessInlineLinkTarget

  init(id: Int, target: HarnessInlineLinkTarget) {
    self.id = id
    self.target = target
    super.init()
  }

  override func isEqual(_ object: Any?) -> Bool {
    guard let other = object as? HarnessInlineLinkPayload else { return false }
    return id == other.id && target == other.target
  }

  override var hash: Int { id.hashValue }
}

extension NSAttributedString.Key {
  static let harnessInlineCodeChipId = NSAttributedString.Key(
    "dev.orbe.harness.inlineCodeChipId")
  static let harnessLinkInstance = NSAttributedString.Key(
    "dev.orbe.harness.linkInstance")
  static let harnessBoundaryKern = NSAttributedString.Key(
    "dev.orbe.harness.boundaryKern")
}

final class HarnessLineLayoutDelegate: NSObject, NSLayoutManagerDelegate {
  private(set) var lineHeight: CGFloat
  private(set) var baseline: CGFloat

  init(lineHeight: CGFloat, font: NSFont) {
    self.lineHeight = lineHeight
    self.baseline = Self.computeBaseline(lineHeight: lineHeight, font: font)
    super.init()
  }

  func update(lineHeight: CGFloat, font: NSFont) {
    self.lineHeight = lineHeight
    self.baseline = Self.computeBaseline(lineHeight: lineHeight, font: font)
  }

  static func computeBaseline(lineHeight: CGFloat, font: NSFont) -> CGFloat {
    (lineHeight - (font.ascender - font.descender)) / 2 + font.ascender
  }

  // swiftlint:disable:next function_parameter_count
  func layoutManager(
    _ layoutManager: NSLayoutManager,
    shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
    lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
    baselineOffset: UnsafeMutablePointer<CGFloat>,
    in textContainer: NSTextContainer,
    forGlyphRange glyphRange: NSRange
  ) -> Bool {
    let spacingBefore = lineFragmentUsedRect.pointee.minY - lineFragmentRect.pointee.minY
    lineFragmentRect.pointee.origin.y += spacingBefore
    lineFragmentRect.pointee.size.height = lineHeight
    lineFragmentUsedRect.pointee.size.height = lineHeight
    baselineOffset.pointee = baseline
    return true
  }
}

final class HarnessTextLayoutManager: NSLayoutManager {
  struct LinkHitRect {
    let payload: HarnessInlineLinkPayload
    let rect: NSRect
  }

  struct UnderlineSegment {
    let payload: HarnessInlineLinkPayload
    let underlineRect: NSRect
    let hitRect: NSRect
  }

  let lineLayoutDelegate: HarnessLineLayoutDelegate
  private(set) var baseFont: NSFont
  private(set) var textMetrics = HarnessTextMetrics.standard
  private(set) var codeFont = Theme.Typography.harnessMdInlineCode
  var hoveredLinkId: Int?
  var showsCaret = false
  var isCaretVisible = false
  var searchRanges: [NSRange] = []
  var currentSearchIndex: Int?

  override init() {
    let font = Theme.Typography.harnessMdBody
    let lineHeight = font.pointSize * Theme.Typography.harnessMdBodyLineHeight
    self.baseFont = font
    self.lineLayoutDelegate = HarnessLineLayoutDelegate(lineHeight: lineHeight, font: font)
    super.init()
    self.delegate = lineLayoutDelegate
    self.backgroundLayoutEnabled = false
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  var chipPadX: CGFloat { textMetrics.length(Theme.Layout.harnessMdInlineCodePadX) }
  var chipPadY: CGFloat { textMetrics.length(Theme.Layout.harnessMdInlineCodePadY) }
  var chipRadius: CGFloat { textMetrics.length(Theme.Layout.harnessMdInlineCodeRadius) }

  func configureTypography(
    baseFont: NSFont, lineHeight: CGFloat, textMetrics: HarnessTextMetrics
  ) {
    self.baseFont = baseFont
    self.textMetrics = textMetrics
    codeFont = textMetrics.nsFont(Theme.Typography.harnessMdInlineCode)
    lineLayoutDelegate.update(lineHeight: lineHeight, font: baseFont)
  }

  override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
    guard glyphsToShow.length > 0, let container = textContainers.first else {
      super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
      return
    }
    drawCodeChips(forGlyphRange: glyphsToShow, in: container, at: origin)
    super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    drawSearchMatches(forGlyphRange: glyphsToShow, in: container, at: origin)
  }

  override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
    super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
    guard glyphsToShow.length > 0, let container = textContainers.first else { return }
    drawLinkUnderlines(forGlyphRange: glyphsToShow, in: container, at: origin)
  }

  func drawCaretIfNeeded(in container: NSTextContainer, at origin: NSPoint, dirtyRect: NSRect) {
    guard showsCaret, isCaretVisible, let rect = caretRect(in: container, origin: origin) else {
      return
    }
    guard rect.insetBy(dx: -1, dy: -1).intersects(dirtyRect) else { return }
    NSGraphicsContext.saveGraphicsState()
    Theme.Color.stateWorking.setFill()
    let radius = textMetrics.length(Theme.Layout.harnessStreamCaretRadius)
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    NSGraphicsContext.restoreGraphicsState()
  }

  static func measureLayout(
    layoutManager: NSLayoutManager,
    in container: NSTextContainer,
    textMetrics: HarnessTextMetrics,
    showsCaret: Bool,
    endsWithCodeChip: Bool
  ) -> CGSize {
    layoutManager.ensureLayout(for: container)
    let glyphCount = layoutManager.numberOfGlyphs
    let extraRect = layoutManager.extraLineFragmentRect
    var maxWidth: CGFloat = 0
    var totalHeight: CGFloat = 0
    if glyphCount > 0 {
      var glyphIndex = 0
      while glyphIndex < glyphCount {
        var lineRange = NSRange(location: 0, length: 0)
        let lineRect = layoutManager.lineFragmentRect(
          forGlyphAt: glyphIndex, effectiveRange: &lineRange)
        let usedRect = layoutManager.lineFragmentUsedRect(
          forGlyphAt: glyphIndex, effectiveRange: nil)
        var lineWidth = usedRect.width
        let isLastLine = NSMaxRange(lineRange) == glyphCount && extraRect.height <= 0
        if showsCaret, isLastLine {
          let chipTail: CGFloat =
            endsWithCodeChip ? textMetrics.length(Theme.Layout.harnessMdInlineCodePadX) : 0
          lineWidth += chipTail + HarnessStreamingCaret.trailingExtent(textMetrics)
        }
        maxWidth = max(maxWidth, lineWidth)
        totalHeight = max(totalHeight, lineRect.maxY)
        glyphIndex = NSMaxRange(lineRange)
      }
    }
    if extraRect.height > 0 {
      if showsCaret {
        maxWidth = max(maxWidth, textMetrics.length(Theme.Layout.harnessStreamCaretWidth))
      }
      totalHeight = max(totalHeight, extraRect.maxY)
    }
    totalHeight = max(totalHeight, layoutManager.usedRect(for: container).height)
    return CGSize(width: maxWidth, height: totalHeight)
  }
}
