import AppKit

/// 押せるリンクの開く先。
enum HarnessInlineLinkTarget: Sendable, Equatable {
  case web(URL)
  /// 実在を確かめた絶対パス。
  case file(path: String, position: HarnessFileOpenRequest.Position?)

  /// ホバーに出す正規化した URL。見出しは、`%XX` を字に戻して読めるようにする。
  var previewURL: String {
    switch self {
    case .web(let url): return url.absoluteString
    case .file(let path, let position):
      let url = URL(filePath: path, directoryHint: .notDirectory).absoluteString
      switch position {
      case .pointed(.file(let lines)): return "\(url)#\(lines.fragment)"
      case .heading(let heading): return "\(url)#\(heading.removingPercentEncoding ?? heading)"
      case .pointed(.diff), .suggested, nil: return url
      }
    }
  }
}

/// `NSAttributedString` 上でリンク 1 インスタンスを一意に表す不変ペイロード。
/// `NSObject` 準拠で値等価を実装し、TextKit の属性ラン統合と等価比較を正常に機能させる。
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
  /// インラインコードチップ 1 単位の識別子（`Int`）。
  static let harnessInlineCodeChipId = NSAttributedString.Key(
    "dev.orbe.harness.inlineCodeChipId")
  /// 自前リンク属性（`HarnessInlineLinkPayload`）。AppKit 標準 `.link` を使わずに制御する。
  static let harnessLinkInstance = NSAttributedString.Key(
    "dev.orbe.harness.linkInstance")
  /// インラインコード境界に付与した `.kern` 値（`CGFloat`）。実適用分だけ右端から控除する。
  static let harnessBoundaryKern = NSAttributedString.Key(
    "dev.orbe.harness.boundaryKern")
}

/// 全行の行高を一定に固定し、主フォントの字面を行の上下中央へ配置する TextKit 1 デリゲート。
/// 段落前の余白（`paragraphSpacingBefore`）は行高に含めず、行の上に空ける。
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

/// ハーネス Assistant 本文・コードブロック・diff 本文共用の TextKit 1 レイアウトマネージャ。
/// インラインコードチップ・常時／ホバー強調リンク下線・生成中キャレットの描画と当たり矩形を単一計算源で共有する。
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
  /// 検索の一致（文字範囲、昇順）と、その中の現在の一致。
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

  /// `baseFont` と `lineHeight` は倍率を掛けた後の値で受ける。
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

  /// `NSTextView.draw(_:)` の `super.draw` 直後に呼び、グリフ外側のブリード帯や末尾空行でも確実にキャレットを描く。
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

  /// 表示用・共有計測器共通の寸法算出。全行の `lineFragmentUsedRect.width` 最大値と全行高を返す。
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
