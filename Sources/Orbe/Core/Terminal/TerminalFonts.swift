import CoreText
import Foundation

enum TerminalFonts {
  static let bundledResources = [
    "JetBrainsMonoNerdFont-Regular",
    "JetBrainsMonoNerdFont-Bold",
    "JetBrainsMonoNerdFont-Italic",
    "JetBrainsMonoNerdFont-BoldItalic",
    "JuliaMono-Regular",
    "NotoColorEmoji-sbix",
  ]

  static func registerBundled() {
    for resource in bundledResources {
      guard let url = BundledResources.root?.appendingPathComponent("\(resource).ttf"),
        FileManager.default.fileExists(atPath: url.path)
      else { continue }
      CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
  }
}
