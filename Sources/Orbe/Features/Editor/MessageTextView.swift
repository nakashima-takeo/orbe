import AppKit

final class MessageScrollView: NSScrollView {
  override var scrollerStyle: NSScroller.Style {
    get { super.scrollerStyle }
    // swiftlint:disable:next unused_setter_value
    set { super.scrollerStyle = .overlay }
  }

  var revealsInsertionPointAfterResize = false

  override func tile() {
    super.tile()
    guard revealsInsertionPointAfterResize, let textView = documentView as? NSTextView else {
      return
    }
    revealsInsertionPointAfterResize = false
    textView.scrollRangeToVisible(textView.selectedRange())
  }
}

final class MessageTextView: NSTextView {
  enum KeyCommand: Equatable {
    case moveUp
    case moveDown
    case moveRight
  }

  struct Metrics: Equatable {
    var font: NSFont
    var height: CGFloat
    var lineHeight: CGFloat?
    var leading: CGFloat
    var trailing: CGFloat
  }

  var placeholder = "" {
    didSet { if placeholder != oldValue, string.isEmpty { needsDisplay = true } }
  }
  var placeholderColor: NSColor = Theme.Color.editorTertiary {
    didSet { if placeholderColor != oldValue, string.isEmpty { needsDisplay = true } }
  }
  var allowsNewlines = true
  var wrapsLines = true {
    didSet {
      guard wrapsLines != oldValue else { return }
      isHorizontallyResizable = !wrapsLines
      setFrameSize(frame.size)
    }
  }
  var onFocus: ((Bool) -> Void)?
  var onWindow: (() -> Void)?
  var onCommit: (() -> Void)?
  var onComposition: ((String) -> Void)?
  var onEscape: (() -> Void)?
  var onKeyCommand: ((KeyCommand) -> Bool)?
  private var interpreting: NSEvent?
  var isRepeatingKey: Bool { interpreting?.isARepeat == true }
  private let storage: NSTextStorage
  private let measuring: NSTextContainer
  private var typesetting: Typesetting
  var attributes: [NSAttributedString.Key: Any] { typesetting.attributes }

  init(metrics: Metrics) {
    let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = false
    container.lineFragmentPadding = 0
    let layout = NSLayoutManager()
    layout.addTextContainer(container)
    let storage = NSTextStorage()
    storage.addLayoutManager(layout)
    let measuring = NSTextContainer(size: .zero)
    measuring.lineFragmentPadding = 0
    let measuringLayout = NSLayoutManager()
    measuringLayout.backgroundLayoutEnabled = false
    measuringLayout.addTextContainer(measuring)
    storage.addLayoutManager(measuringLayout)
    self.storage = storage
    self.measuring = measuring
    typesetting = Typesetting(metrics: metrics)
    super.init(frame: .zero, textContainer: container)
    font = metrics.font
    textColor = Theme.Color.textPrimary
    insertionPointColor = Theme.Color.accentPrimary
    drawsBackground = false
    isRichText = false
    allowsUndo = true
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    isAutomaticTextReplacementEnabled = false
    isVerticallyResizable = true
    isHorizontallyResizable = false
    maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    installTypesetting()
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  func applyMetrics(_ metrics: Metrics) {
    guard metrics != typesetting.metrics else { return }
    typesetting = Typesetting(metrics: metrics)
    installTypesetting()
    alignTypeAttributes()
    fitTextContainerWidth()
    contentHeightMayHaveChanged()
    scrollRangeToVisible(selectedRange())
    (enclosingScrollView as? MessageScrollView)?.revealsInsertionPointAfterResize = true
    needsDisplay = true
  }

  private func installTypesetting() {
    layoutManager?.delegate = typesetting.lineLayout
    measuring.layoutManager?.delegate = typesetting.lineLayout
    defaultParagraphStyle = typesetting.typeAttributes[.paragraphStyle] as? NSParagraphStyle
    typingAttributes = attributes
    textContainerInset = NSSize(width: 0, height: typesetting.verticalInset)
  }

  private func alignTypeAttributes() {
    storage.addAttributes(
      typesetting.typeAttributes, range: NSRange(location: 0, length: storage.length))
  }

  override var textContainerOrigin: NSPoint {
    NSPoint(x: typesetting.metrics.leading, y: super.textContainerOrigin.y)
  }

  override func setFrameSize(_ newSize: NSSize) {
    guard wrapsLines else {
      if let textContainer, textContainer.size.width != Self.unwrappedWidth {
        textContainer.size = NSSize(
          width: Self.unwrappedWidth, height: CGFloat.greatestFiniteMagnitude)
      }
      super.setFrameSize(NSSize(width: unwrappedFrameWidth, height: newSize.height))
      return
    }
    super.setFrameSize(newSize)
    fitTextContainerWidth()
  }

  private func fitTextContainerWidth() {
    let metrics = typesetting.metrics
    textContainer?.size = NSSize(
      width: max(0, frame.width - metrics.leading - metrics.trailing),
      height: CGFloat.greatestFiniteMagnitude)
  }

  private static let unwrappedWidth: CGFloat = 10_000_000

  private var unwrappedFrameWidth: CGFloat {
    guard let layout = layoutManager, let container = textContainer else { return frame.width }
    layout.ensureLayout(for: container)
    let metrics = typesetting.metrics
    let content =
      metrics.leading + ceil(layout.usedRect(for: container).width) + metrics.trailing
      + Theme.Space.hair
    return max(content, enclosingScrollView?.contentView.bounds.width ?? 0)
  }

  func fittingHeight(width: CGFloat, maxLines: Int) -> CGFloat {
    let metrics = typesetting.metrics
    let limit = typesetting.textLineHeight * CGFloat(maxLines)
    guard let layout = measuring.layoutManager else { return metrics.height }
    let size = NSSize(
      width: max(0, width - metrics.leading - metrics.trailing), height: .greatestFiniteMagnitude)
    if measuring.size != size { measuring.size = size }
    layout.ensureLayout(
      forBoundingRect: NSRect(x: 0, y: 0, width: size.width, height: limit), in: measuring)
    let used = max(layout.usedRect(for: measuring).height, typesetting.textLineHeight)
    return min(used, limit) + typesetting.verticalInset * 2
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { DispatchQueue.main.async { [weak self] in self?.onWindow?() } }
  }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { onFocus?(true) }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { onFocus?(false) }
    return resigned
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
    let metrics = typesetting.metrics
    let placeholderAttributes: [NSAttributedString.Key: Any] = [
      .font: metrics.font, .foregroundColor: placeholderColor,
    ]
    let origin = textContainerOrigin
    let line = NSAttributedString(string: placeholder, attributes: placeholderAttributes)
    let top = typesetting.lineLayout.map { $0.baseline - metrics.font.ascender } ?? 0
    line.draw(
      with: NSRect(
        x: origin.x, y: origin.y + top, width: max(0, bounds.width - origin.x - metrics.trailing),
        height: typesetting.textLineHeight - top),
      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
  }

  override func keyDown(with event: NSEvent) {
    interpreting = event
    defer { interpreting = nil }
    super.keyDown(with: event)
  }

  override func insertNewline(_ sender: Any?) {
    if let onCommit, let press = interpreting,
      press.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
      press.specialKey == .carriageReturn || press.specialKey == .enter
    {
      if !press.isARepeat { onCommit() }
      return
    }
    guard allowsNewlines else { return }
    super.insertNewline(sender)
  }

  override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
    guard allowsNewlines else { return }
    super.insertNewlineIgnoringFieldEditor(sender)
  }

  override func insertParagraphSeparator(_ sender: Any?) {
    guard allowsNewlines else { return }
    super.insertParagraphSeparator(sender)
  }

  override func insertTab(_ sender: Any?) {
    guard allowsNewlines else { return }
    super.insertTab(sender)
  }

  override func insertTabIgnoringFieldEditor(_ sender: Any?) {
    guard allowsNewlines else { return }
    super.insertTabIgnoringFieldEditor(sender)
  }

  override func insertBacktab(_ sender: Any?) {
    guard allowsNewlines else { return }
    super.insertBacktab(sender)
  }

  override var string: String {
    get { super.string }
    set {
      super.string = newValue
      storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
    }
  }

  override func doCommand(by selector: Selector) {
    if selector == #selector(NSResponder.cancelOperation(_:)), let onEscape, !hasMarkedText() {
      if interpreting?.isARepeat != true { onEscape() }
      return
    }
    super.doCommand(by: selector)
  }

  override func moveUp(_ sender: Any?) {
    if !hasMarkedText(), onKeyCommand?(.moveUp) == true { return }
    super.moveUp(sender)
  }

  override func moveDown(_ sender: Any?) {
    if !hasMarkedText(), onKeyCommand?(.moveDown) == true { return }
    super.moveDown(sender)
  }

  override func moveRight(_ sender: Any?) {
    if !hasMarkedText(), onKeyCommand?(.moveRight) == true { return }
    super.moveRight(sender)
  }

  override func insertLineBreak(_ sender: Any?) {
    guard allowsNewlines else { return }
    super.insertNewline(sender)
  }

  override func didChangeText() {
    if let undoManager, undoManager.isUndoing || undoManager.isRedoing { alignTypeAttributes() }
    super.didChangeText()
    needsDisplay = true
    contentHeightMayHaveChanged()
    reportComposition()
  }

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    reportComposition()
  }

  override func unmarkText() {
    super.unmarkText()
    reportComposition()
  }

  func confirmComposition() {
    guard hasMarkedText() else { return }
    unmarkText()
    inputContext?.discardMarkedText()
  }

  private func reportComposition() {
    onComposition?(hasMarkedText() ? (string as NSString).substring(with: markedRange()) : "")
  }

  func replaceDiscardingUndo(with message: String) {
    breakUndoCoalescing()
    string = message
    undoManager?.removeAllActions()
    contentHeightMayHaveChanged()
  }

  fileprivate func contentHeightMayHaveChanged() {
    enclosingScrollView?.invalidateIntrinsicContentSize()
  }
}

extension MessageTextView {
  func applyProgrammaticText(_ message: String, discardUndo: Bool) {
    confirmComposition()
    if discardUndo {
      replaceDiscardingUndo(with: message)
    } else {
      let fullRange = NSRange(location: 0, length: (string as NSString).length)
      breakUndoCoalescing()
      if shouldChangeText(in: fullRange, replacementString: message) {
        textStorage?.replaceCharacters(
          in: fullRange, with: NSAttributedString(string: message, attributes: attributes))
        didChangeText()
      } else {
        string = message
        contentHeightMayHaveChanged()
      }
    }
    let end = (string as NSString).length
    let caret = NSRange(location: end, length: 0)
    setSelectedRange(caret)
    scrollRangeToVisible(caret)
  }
}
