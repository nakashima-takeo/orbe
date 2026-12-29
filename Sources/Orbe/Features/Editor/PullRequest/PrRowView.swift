import AppKit

final class PrRowView: ListRowView {
  enum Check: Equatable {
    case off, on, partial
  }

  enum Content {
    case overview(TextLine)
    case folder(Folder)
    case file(File)
  }

  struct Folder {
    let check: Check
    let depth: Int
    let isOpen: Bool
    let icon: NSImage?
    let prefix: TextLine?
    let name: TextLine
    let viewed: String
  }

  struct File {
    let check: Check
    let depth: Int
    let icon: NSImage?
    let name: TextLine
    let directory: TextLine?
    let badge: TextLine
    let badgeKind: GitStatus.Badge
    let comments: TextLine?
    let isViewed: Bool
  }

  private(set) var content: Content?
  private var key: Key?

  static func prepare(for appearance: NSAppearance) {
    _ = RowColors.of(appearance)
    _ = ScmRowColors.of(appearance)
    _ = PrRowColors.of(appearance)
    TextLine.prepare([
      Theme.Typography.editorTreeRow, Theme.Typography.editorTreeFolder,
      Theme.Typography.editorScmDirectory, Theme.Typography.editorPrCount,
      Theme.Typography.editorTreeBadge,
    ])
    FileIcons.prepare(for: appearance)
  }

  func show(_ item: PrLayout.Item, facts: Facts, language: Language, emoji: NSFont?) {
    let key = Key(item: item, facts: facts, language: language, emoji: emoji?.fontName)
    guard key != self.key else { return }
    self.key = key
    content = Self.content(item, facts, language, emoji)
    setAccessibilityLabel(Self.label(item, facts, language))
    needsDisplay = true
  }

  var groundRect: NSRect {
    let inset = Theme.Layout.editorTreeInset
    return NSRect(
      x: inset, y: 0, width: max(0, bounds.width - inset * 2),
      height: min(bounds.height, Theme.Layout.editorRow))
  }

  func checkRect() -> NSRect? {
    let depth: Int
    switch content {
    case .folder(let folder): depth = folder.depth
    case .file(let file): depth = file.depth
    default: return nil
    }
    let size = Theme.Layout.editorPrCheckbox
    let x =
      Self.twistieX(depth) + Theme.Layout.editorTreeTwistie + Theme.Layout.editorTreeTwistieGap + 4
    return NSRect(x: x, y: snap(groundRect.midY - size / 2), width: size, height: size)
  }

  static let leading = Theme.Layout.editorTreeInset + Theme.Layout.editorTreeRowLeading

  static func twistieX(_ depth: Int) -> CGFloat {
    leading + CGFloat(depth) * Theme.Layout.editorTreeIndent
  }

  override func control(at point: NSPoint) -> ListRowControl? {
    guard let rect = checkRect(), rect.insetBy(dx: -3, dy: -3).contains(point) else { return nil }
    return ListRowControl(id: PrControl.viewed.rawValue, frame: rect, isEnabled: true)
  }

  override func help(at point: NSPoint) -> String? {
    guard case .folder(let folder) = content, control(at: point) != nil else { return nil }
    return folder.viewed
  }

  override func pointerDidChange(from old: NSPoint?) {
    let ground = groundRect
    let inside = { (point: NSPoint?) in point.map(ground.contains) ?? false }
    if inside(old) != inside(pointer) { needsDisplay = true }
  }

  var isHovered: Bool { pointer.map(groundRect.contains) ?? false }

  override var ground: (rect: NSRect, radius: CGFloat) {
    (groundRect, Theme.Layout.editorTreeRowRadius)
  }

  override func drawContent(_ colors: RowColors, in context: CGContext) {
    let pr = PrRowColors.of(effectiveAppearance)
    let scm = ScmRowColors.of(effectiveAppearance)
    if isHovered, !isSelected {
      fill(groundRect, radius: Theme.Layout.editorTreeRowRadius, scm.rowHover, in: context)
    }
    switch content {
    case .overview(let name): draw(overview: name, colors, in: context)
    case .folder(let folder): draw(folder, colors, pr, in: context)
    case .file(let file): draw(file, colors, scm, pr, in: context)
    case nil: break
    }
  }
}

struct PrRowColors {
  let guide: CGColor
  let checkOn: CGColor
  let checkMark: CGColor
  let checkBorder: CGColor
  let checkGround: CGColor
  let comments: CGColor

  @MainActor private static let resolved = PerAppearance { PrRowColors() }

  @MainActor static func of(_ appearance: NSAppearance) -> PrRowColors { resolved(appearance) }

  private init() {
    guide = EditorStyle.hairline(Theme.Opacity.editorTreeGuide).cgColor
    checkOn = Theme.Color.accentPrimary.cgColor
    checkMark = Theme.Color.accentCheckStroke.cgColor
    checkBorder = Theme.Color.surfaceInk.withAlphaComponent(0.28).cgColor
    checkGround = Theme.Color.editorPrCheckGround.cgColor
    comments = Theme.Color.editorWaiting.cgColor
  }
}
