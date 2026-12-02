import AppKit

/// PR のパネルの変更ファイルの列の 1 行（「概要」・フォルダ・ファイル）を描く。行は列の左右に 6 の余白を置いた角丸の枠で、
/// 選択と hover の地もその枠に描く。寸法と字は Files のツリーの行と同じ。文字は CoreText の行で持ち、中身が変わったときだけ
/// 組み直す。行の中の部品（確認済みのチェック）は位置を `control(at:)` で答える。
final class PrRowView: ListRowView {
  /// 確認済みのチェックの姿。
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
    /// いちばん深いフォルダの名前と、開いているかどうかで決まるアイコン。
    let icon: NSImage?
    /// 連なりの前の段（`/` で終わる。1 段のフォルダは nil）と、最後の段の名前。
    let prefix: TextLine?
    let name: TextLine
    /// チェックの説明（「3/5 確認済み」）。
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
    /// コメントの数（無ければ nil）。
    let comments: TextLine?
    let isViewed: Bool
  }

  private(set) var content: Content?
  /// 描いている中身の同一性（同じなら組み直さない）。
  private var key: Key?

  /// 最初の行を描く前に 1 度だけ要る準備（色の解決・字体の初回の字組み・アイコンの対応表と最初の画像）。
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

  /// 行 `item` を見せる。中身の同一性（`key`）が変わったときだけ字を組み直す。
  func show(_ item: PrLayout.Item, facts: Facts, language: Language, emoji: NSFont?) {
    let key = Key(item: item, facts: facts, language: language, emoji: emoji?.fontName)
    guard key != self.key else { return }
    self.key = key
    content = Self.content(item, facts, language, emoji)
    setAccessibilityLabel(Self.label(item, facts, language))
    needsDisplay = true
  }

  // MARK: - 寸法

  /// 行の地の枠（列の左右に余白を置いた角丸の枠。「概要」の行は、下の空きを除く）。
  var groundRect: NSRect {
    let inset = Theme.Layout.editorTreeInset
    return NSRect(
      x: inset, y: 0, width: max(0, bounds.width - inset * 2),
      height: min(bounds.height, Theme.Layout.editorRow))
  }

  /// 確認済みのチェックの枠（フォルダ・ファイル）。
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

  /// 字下げの線が始まる位置（地の枠の左端から 4）。
  static let leading = Theme.Layout.editorTreeInset + Theme.Layout.editorTreeRowLeading

  /// 深さ `depth` の行のシェブロンの枠の左端。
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

  /// ポインタが乗っている行が変わったときだけ描き直す（行の地）。
  override func pointerDidChange(from old: NSPoint?) {
    let ground = groundRect
    let inside = { (point: NSPoint?) in point.map(ground.contains) ?? false }
    if inside(old) != inside(pointer) { needsDisplay = true }
  }

  var isHovered: Bool { pointer.map(groundRect.contains) ?? false }

  // MARK: - 描画

  override func drawSelection(_ color: CGColor, in context: CGContext) {
    fill(groundRect, radius: Theme.Layout.editorTreeRowRadius, color, in: context)
  }

  override func drawContent(_ colors: RowColors, in context: CGContext) {
    let pr = PrRowColors.of(effectiveAppearance)
    let scm = ScmRowColors.of(effectiveAppearance)
    if isHovered, !isSelected {
      fill(groundRect, radius: Theme.Layout.editorTreeRowRadius, scm.fileHover, in: context)
    }
    switch content {
    case .overview(let name): draw(overview: name, colors, in: context)
    case .folder(let folder): draw(folder, colors, pr, in: context)
    case .file(let file): draw(file, colors, scm, pr, in: context)
    case nil: break
    }
  }
}

/// PR のパネルの行だけが使う色（行に共通の色は `RowColors`、ソース管理と同じ色は `ScmRowColors`）。外観ごとに 1 度だけ解いて
/// 使い回す。
struct PrRowColors {
  /// 字下げの線（hairline .08）とコミットの線（hairline .15）。
  let guide: CGColor
  let commitLine: CGColor
  /// チェックの付いた地（accent）・レ点と横線（accentCheckStroke）・付いていない枠（ink .28）と地。
  let checkOn: CGColor
  let checkMark: CGColor
  let checkBorder: CGColor
  let checkGround: CGColor
  /// ファイルの行のコメントの数と印（stateWaiting）。
  let comments: CGColor
  /// コミットの点の中の地（左の列の地と同じ色で、線を隠す）。
  let commitDotGround: CGColor

  @MainActor private static let resolved = PerAppearance { PrRowColors() }

  @MainActor static func of(_ appearance: NSAppearance) -> PrRowColors { resolved(appearance) }

  private init() {
    guide = EditorStyle.hairline(Theme.Opacity.editorTreeGuide).cgColor
    commitLine = EditorStyle.hairline(0.15).cgColor
    checkOn = Theme.Color.accentPrimary.cgColor
    checkMark = Theme.Color.accentCheckStroke.cgColor
    checkBorder = Theme.Color.surfaceInk.withAlphaComponent(0.28).cgColor
    checkGround = Theme.Color.editorPrCheckGround.cgColor
    comments = Theme.Color.stateWaiting.cgColor
    commitDotGround = Theme.Color.editorPrCommitDotGround.cgColor
  }
}
