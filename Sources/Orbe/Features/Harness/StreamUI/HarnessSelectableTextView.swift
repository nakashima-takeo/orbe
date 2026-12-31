import AppKit
import SwiftUI

class HarnessSelectableTextView: NSTextView {
  enum WrapMode: Equatable {
    case wrapped
    case unwrapped
  }

  struct Bleed: Equatable {
    var top: CGFloat = 0
    var leading: CGFloat = 0
    var bottom: CGFloat = 0
    var trailing: CGFloat = 0

    static let zero = Bleed()
  }

  struct ContentConfiguration {
    let attributedString: NSAttributedString
    let baseFont: NSFont
    let lineHeight: CGFloat
    let textMetrics: HarnessTextMetrics
    let wrapMode: WrapMode
    let bleed: Bleed
    let showsCaret: Bool
    let endsWithCodeChip: Bool
  }

  static let unconstrainedWidth: CGFloat = 10_000_000

  var responseCopy: HarnessResponseCopy?
  var localization = LocalizationStore(language: .systemDefault)

  private let ownedStorage: NSTextStorage
  let harnessLayoutManager: HarnessTextLayoutManager

  private(set) var wrapMode: WrapMode = .wrapped
  private(set) var bleed: Bleed = .zero
  private(set) var targetLineHeight: CGFloat =
    Theme.Typography.harnessMdBody.pointSize * Theme.Typography.harnessMdBodyLineHeight
  private(set) var configuredBaseFont: NSFont = Theme.Typography.harnessMdBody
  private(set) var endsWithCodeChip = false
  private(set) var contentRevision: UInt64 = 0

  private struct ConstrainedSizeCache {
    let revision: UInt64
    let widthKey: Int
    let size: CGSize
  }

  private var appliedSource: NSAttributedString?
  private var unspecifiedCache: (revision: UInt64, size: CGSize)?
  private var constrainedCache: ConstrainedSizeCache?
  private var searched: (needle: String, revision: UInt64) = ("", 0)
  var searchFragment: HarnessSearchFragmentID?
  var streamFocusScope: HarnessStreamFocusScope?

  init() {
    let storage = NSTextStorage()
    let layout = HarnessTextLayoutManager()
    let container = NSTextContainer(
      size: NSSize(width: Self.unconstrainedWidth, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.widthTracksTextView = false
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    self.ownedStorage = storage
    self.harnessLayoutManager = layout
    super.init(frame: .zero, textContainer: container)
    configureBaseTextView()
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  private func configureBaseTextView() {
    isEditable = false
    isSelectable = true
    drawsBackground = false
    isRichText = true
    isFieldEditor = false
    isVerticallyResizable = false
    isHorizontallyResizable = false
    allowsUndo = false
    isAutomaticLinkDetectionEnabled = false
    isAutomaticDataDetectionEnabled = false
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    isAutomaticTextReplacementEnabled = false
    isAutomaticSpellingCorrectionEnabled = false
    isContinuousSpellCheckingEnabled = false
    textContainerInset = .zero
    focusRingType = .none
  }

  @discardableResult
  func applyContentIfNeeded(_ config: ContentConfiguration) -> Bool {
    let same =
      wrapMode == config.wrapMode
      && bleed == config.bleed
      && abs(targetLineHeight - config.lineHeight) < 0.001
      && configuredBaseFont == config.baseFont
      && harnessLayoutManager.textMetrics == config.textMetrics
      && harnessLayoutManager.showsCaret == config.showsCaret
      && endsWithCodeChip == config.endsWithCodeChip
      && appliedSource?.isEqual(to: config.attributedString) == true
    if same { return false }

    wrapMode = config.wrapMode
    bleed = config.bleed
    targetLineHeight = config.lineHeight
    configuredBaseFont = config.baseFont
    endsWithCodeChip = config.endsWithCodeChip
    harnessLayoutManager.configureTypography(
      baseFont: config.baseFont, lineHeight: config.lineHeight, textMetrics: config.textMetrics)
    harnessLayoutManager.showsCaret = config.showsCaret

    if let container = textContainer {
      container.lineBreakMode = config.wrapMode == .unwrapped ? .byClipping : .byWordWrapping
    }
    syncTextContainerWidth()

    ownedStorage.setAttributedString(config.attributedString)
    appliedSource = config.attributedString.copy() as? NSAttributedString
    contentRevision &+= 1
    unspecifiedCache = nil
    constrainedCache = nil
    invalidateIntrinsicContentSize()
    needsDisplay = true
    return true
  }

  func setCaretVisible(_ visible: Bool) {
    guard harnessLayoutManager.isCaretVisible != visible else { return }
    let oldRect = currentCaretDisplayRect()
    harnessLayoutManager.isCaretVisible = visible
    let newRect = currentCaretDisplayRect()
    if let rect = unionRect(oldRect, newRect) {
      setNeedsDisplay(rect.insetBy(dx: -2, dy: -2))
    } else {
      needsDisplay = true
    }
  }

  override var textContainerOrigin: NSPoint {
    NSPoint(x: bleed.leading, y: bleed.top)
  }

  var logicalBounds: NSRect {
    NSRect(
      x: bleed.leading,
      y: bleed.top,
      width: max(0, bounds.width - bleed.leading - bleed.trailing),
      height: max(0, bounds.height - bleed.top - bleed.bottom)
    )
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    syncTextContainerWidth()
  }

  private func syncTextContainerWidth() {
    guard let container = textContainer else { return }
    let targetWidth: CGFloat =
      wrapMode == .unwrapped
      ? Self.unconstrainedWidth
      : max(1, bounds.width - bleed.leading - bleed.trailing)
    if abs(container.size.width - targetWidth) > 0.001 {
      container.size = NSSize(width: targetWidth, height: .greatestFiniteMagnitude)
    }
  }

  func fittingSize(for proposal: ProposedViewSize) -> CGSize {
    if wrapMode == .unwrapped {
      return measureUnwrapped()
    }
    guard let proposedWidth = proposal.width, proposedWidth.isFinite else {
      return measureUnspecifiedWrapped()
    }
    let rawLogicalW = proposedWidth - bleed.leading - bleed.trailing
    guard rawLogicalW > 0 else {
      return CGSize(
        width: bleed.leading + bleed.trailing,
        height: ceil(targetLineHeight) + bleed.top + bleed.bottom)
    }
    let logicalW = max(1, rawLogicalW)
    let widthKey = Int((logicalW * 100).rounded())
    if let cached = constrainedCache,
      cached.revision == contentRevision,
      cached.widthKey == widthKey
    {
      return cached.size
    }
    let measured: CGSize
    if let container = textContainer, abs(container.size.width - logicalW) < 0.01 {
      measured = HarnessTextLayoutManager.measureLayout(
        layoutManager: harnessLayoutManager,
        in: container,
        textMetrics: harnessLayoutManager.textMetrics,
        showsCaret: harnessLayoutManager.showsCaret,
        endsWithCodeChip: endsWithCodeChip
      )
    } else {
      measured = HarnessTextMeasurer.shared.measure(
        attributedString: ownedStorage,
        width: logicalW,
        lineHeight: targetLineHeight,
        baseFont: configuredBaseFont,
        textMetrics: harnessLayoutManager.textMetrics,
        showsCaret: harnessLayoutManager.showsCaret,
        endsWithCodeChip: endsWithCodeChip
      )
    }
    let actualLogicalW = min(ceil(measured.width + 0.01), logicalW)
    let size = CGSize(
      width: actualLogicalW + bleed.leading + bleed.trailing,
      height: ceil(measured.height) + bleed.top + bleed.bottom
    )
    constrainedCache = ConstrainedSizeCache(
      revision: contentRevision, widthKey: widthKey, size: size)
    return size
  }

  private func measureUnwrapped() -> CGSize {
    if let cached = unspecifiedCache, cached.revision == contentRevision {
      return cached.size
    }
    let measured: CGSize
    if let container = textContainer {
      measured = HarnessTextLayoutManager.measureLayout(
        layoutManager: harnessLayoutManager,
        in: container,
        textMetrics: harnessLayoutManager.textMetrics,
        showsCaret: harnessLayoutManager.showsCaret,
        endsWithCodeChip: endsWithCodeChip
      )
    } else {
      measured = .zero
    }
    let size = CGSize(
      width: ceil(measured.width) + bleed.leading + bleed.trailing,
      height: ceil(measured.height) + bleed.top + bleed.bottom
    )
    unspecifiedCache = (contentRevision, size)
    return size
  }

  private func measureUnspecifiedWrapped() -> CGSize {
    if let cached = unspecifiedCache, cached.revision == contentRevision {
      return cached.size
    }
    let measured = HarnessTextMeasurer.shared.measure(
      attributedString: ownedStorage,
      width: Self.unconstrainedWidth,
      lineHeight: targetLineHeight,
      baseFont: configuredBaseFont,
      textMetrics: harnessLayoutManager.textMetrics,
      showsCaret: harnessLayoutManager.showsCaret,
      endsWithCodeChip: endsWithCodeChip
    )
    let size = CGSize(
      width: ceil(measured.width) + bleed.leading + bleed.trailing,
      height: ceil(measured.height) + bleed.top + bleed.bottom
    )
    unspecifiedCache = (contentRevision, size)
    return size
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if let container = textContainer {
      harnessLayoutManager.drawCaretIfNeeded(
        in: container, at: textContainerOrigin, dirtyRect: dirtyRect)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, frame.contains(point) else { return nil }
    let localPoint = convert(point, from: superview)
    return isPointInInteractiveArea(localPoint) ? self : nil
  }

  func isPointInInteractiveArea(_ localPoint: NSPoint) -> Bool {
    logicalBounds.contains(localPoint)
  }

  override func mouseDown(with event: NSEvent) {
    if let window, window.firstResponder !== self {
      guard acceptsFirstResponder, window.makeFirstResponder(self) else { return }
    }
    super.mouseDown(with: event)
  }

  func linkMenuItems(at localPoint: NSPoint) -> [ActionMenu.Item] { [] }

  override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
    [.string]
  }

  override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
    guard type == .string else { return false }
    let text = selectedPlainText()
    guard !text.isEmpty else { return false }
    return pboard.setString(text, forType: .string)
  }

  override func copy(_ sender: Any?) {
    let text = selectedPlainText()
    guard !text.isEmpty else { return }
    AppPasteboard.copy(text)
  }

  func selectedPlainText() -> String {
    let nsString = string as NSString
    let length = nsString.length
    var parts: [String] = []
    for value in selectedRanges {
      let range = value.rangeValue
      guard range.location >= 0, range.length > 0, NSMaxRange(range) <= length else { continue }
      parts.append(nsString.substring(with: range))
    }
    return parts.joined()
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned, selectedRange().length > 0 {
      setSelectedRange(NSRange(location: 0, length: 0))
    }
    return resigned
  }
}

private extension HarnessSelectableTextView {
  func currentCaretDisplayRect() -> NSRect? {
    guard let container = textContainer else { return nil }
    return harnessLayoutManager.caretRect(in: container, origin: textContainerOrigin)
  }

  func unionRect(_ lhs: NSRect?, _ rhs: NSRect?) -> NSRect? {
    switch (lhs, rhs) {
    case (let a?, let b?): a.union(b)
    case (let a?, nil): a
    case (nil, let b?): b
    case (nil, nil): nil
    }
  }
}

extension HarnessSelectableTextView {
  func applyStreamContext(
    from environment: EnvironmentValues, searchHighlight: HarnessSearchHighlight?
  ) {
    streamFocusScope = environment.harnessStreamFocusScope
    searchFragment = environment.harnessSearchScope?.fragment
    applySearchHighlight(searchHighlight)
  }

  func applySearchHighlight(_ highlight: HarnessSearchHighlight?) {
    let needle = highlight?.needle ?? ""
    let isStale = searched != (needle, contentRevision)
    if isStale {
      searched = (needle, contentRevision)
      harnessLayoutManager.searchRanges =
        needle.isEmpty ? [] : HarnessStreamSearchIndex.ranges(of: needle, in: string)
    }
    guard isStale || harnessLayoutManager.currentSearchIndex != highlight?.currentOrdinal else {
      return
    }
    harnessLayoutManager.currentSearchIndex = highlight?.currentOrdinal
    harnessLayoutManager.updateCurrentSearchTextColor()
    needsDisplay = true
  }
}
