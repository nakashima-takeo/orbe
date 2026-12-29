import AppKit
import SwiftUI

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

  static func image(forFile name: String, _ flavor: Flavor) -> NSImage? {
    image(flavor) { $0.icon(forFile: name) }
  }

  static func adaptiveImage(forFile name: String) -> NSImage? {
    adaptiveImage { $0.icon(forFile: name) }
  }

  static func image(forFolder name: String, isOpen: Bool, _ flavor: Flavor) -> NSImage? {
    image(flavor) { $0.icon(forFolder: name, isOpen: isOpen) }
  }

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

  private static func fit(_ size: NSSize, in rect: NSRect) -> NSRect {
    let scale = min(rect.width / size.width, rect.height / size.height)
    let fitted = NSSize(width: size.width * scale, height: size.height * scale)
    return NSRect(
      x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2, width: fitted.width,
      height: fitted.height)
  }
}

struct FileIconView: View {
  let name: String
  var size: CGFloat = Theme.Layout.editorFileIcon
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    IconImageView(image: FileIcons.image(forFile: name, FileIcons.Flavor(scheme)), size: size)
  }
}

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
