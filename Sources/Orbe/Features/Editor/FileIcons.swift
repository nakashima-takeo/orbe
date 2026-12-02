import AppKit
import SwiftUI

/// ファイルの名前と、フォルダの名前と開閉からアイコンの画像を返す。素材は同梱物の `file-icons/`（Catppuccin Icons for
/// VS Code を `scripts/gen-file-icons.py` が置いたもの）で、外観が Dark なら Mocha、Light なら Latte の画像を使う。
/// 同梱物が無ければ画像は無い（nil）。同じアイコンには同じ画像を返し、同梱物のルートが替われば読み直す。
@MainActor
enum FileIcons {
  enum Flavor: String {
    case mocha, latte

    init(_ appearance: NSAppearance) {
      self = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .mocha : .latte
    }

    init(_ scheme: ColorScheme) {
      self = scheme == .dark ? .mocha : .latte
    }
  }

  /// 配色を指定して取得する画像。SwiftUI の view が使う（SwiftUI は外観に追従する画像を、外観が変わっても描き直さない）。
  static func image(forFile name: String, _ flavor: Flavor) -> NSImage? {
    image(flavor) { $0.icon(forFile: name) }
  }

  /// 外観に追従する画像（16×16）。描くときの外観で配色を選び、画像を縦横比を保って中央に描く。AppKit の行が使う。
  static func adaptiveImage(forFile name: String) -> NSImage? {
    adaptiveImage { $0.icon(forFile: name) }
  }

  /// フォルダの名前（パスを含まない）と開閉に対応する画像を、配色を指定して取得する（`image(forFile:_:)` のフォルダ版）。
  static func image(forFolder name: String, isOpen: Bool, _ flavor: Flavor) -> NSImage? {
    image(flavor) { $0.icon(forFolder: name, isOpen: isOpen) }
  }

  /// フォルダの名前（パスを含まない）と開閉に対応する、外観に追従する画像を返す（`adaptiveImage(forFile:)` のフォルダ版）。
  static func adaptiveImage(forFolder name: String, isOpen: Bool) -> NSImage? {
    adaptiveImage { $0.icon(forFolder: name, isOpen: isOpen) }
  }

  private static func image(_ flavor: Flavor, _ icon: (FileIconTheme) -> String) -> NSImage? {
    let assets = current()
    return assets.theme.flatMap { assets.image(icon($0), flavor) }
  }

  private static func adaptiveImage(_ icon: (FileIconTheme) -> String) -> NSImage? {
    let assets = current()
    return assets.theme.map { assets.adaptiveImage(icon($0)) }
  }

  /// 初回だけかかるコスト（対応表の読み込みと、最初の画像の読み込みと描画）を、最初の行を描く前に済ませておく。
  static func prepare(for appearance: NSAppearance) {
    let assets = current()
    guard let theme = assets.theme else { return }
    assets.prepare(theme.file, Flavor(appearance))
  }

  private static var loaded: Assets?

  fileprivate static func current() -> Assets {
    let root = BundledResources.root
    if let loaded, loaded.root == root { return loaded }
    let assets = Assets(root: root)
    loaded = assets
    return assets
  }
}

/// 1 つの同梱物のルートから読んだ対応表と画像。
@MainActor
private final class Assets {
  private static let canvas = NSSize(width: 16, height: 16)

  let root: URL?
  let theme: FileIconTheme?
  private let directory: URL?
  private var images: [String: NSImage?] = [:]
  private var adaptiveImages: [String: NSImage] = [:]
  private var prepared: Set<FileIcons.Flavor> = []

  init(root: URL?) {
    self.root = root
    directory = root?.appendingPathComponent("file-icons", isDirectory: true)
    theme =
      directory
      .flatMap { try? Data(contentsOf: $0.appendingPathComponent("theme.json")) }
      .flatMap(FileIconTheme.init(json:))
  }

  func image(_ icon: String, _ flavor: FileIcons.Flavor) -> NSImage? {
    let key = "\(flavor.rawValue)/\(icon)"
    if let image = images[key] { return image }
    let image = directory.flatMap { NSImage(contentsOf: $0.appendingPathComponent("\(key).svg")) }
    images[key] = image
    return image
  }

  func adaptiveImage(_ icon: String) -> NSImage {
    if let image = adaptiveImages[icon] { return image }
    let image = NSImage(size: Self.canvas, flipped: false) { rect in
      MainActor.assumeIsolated {
        let flavor = FileIcons.Flavor(NSAppearance.currentDrawing())
        guard let image = FileIcons.current().image(icon, flavor) else { return true }
        image.draw(in: Self.fit(image.size, in: rect))
        return true
      }
    }
    adaptiveImages[icon] = image
    return image
  }

  func prepare(_ icon: String, _ flavor: FileIcons.Flavor) {
    guard prepared.insert(flavor).inserted, let image = image(icon, flavor) else { return }
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(Self.canvas.width),
        pixelsHigh: Int(Self.canvas.height),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(origin: .zero, size: Self.canvas))
    NSGraphicsContext.restoreGraphicsState()
  }

  /// 上流には正方形でない画像がある（`midi` 16×17・`phtml` 16×18）。
  private static func fit(_ size: NSSize, in rect: NSRect) -> NSRect {
    let scale = min(rect.width / size.width, rect.height / size.height)
    let fitted = NSSize(width: size.width * scale, height: size.height * scale)
    return NSRect(
      x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2, width: fitted.width,
      height: fitted.height)
  }
}

/// SwiftUI の行のファイルのアイコン。`size` 角の枠に、画像を縦横比を保って収める。画像が無ければ同じ寸法の空き。
struct FileIconView: View {
  let name: String
  var size: CGFloat = Theme.Layout.editorFileIcon
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    IconImageView(image: FileIcons.image(forFile: name, FileIcons.Flavor(scheme)), size: size)
  }
}

/// SwiftUI の行のフォルダのアイコン（`FileIconView` のフォルダ版。開閉で替わる）。
struct FolderIconView: View {
  let name: String
  let isOpen: Bool
  var size: CGFloat = Theme.Layout.editorFileIcon
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    IconImageView(
      image: FileIcons.image(forFolder: name, isOpen: isOpen, FileIcons.Flavor(scheme)), size: size)
  }
}

private struct IconImageView: View {
  let image: NSImage?
  let size: CGFloat

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
      } else {
        Color.clear
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}
