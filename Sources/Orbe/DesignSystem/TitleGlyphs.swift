import AppKit
import CoreText
import SwiftUI

enum TitleGlyphs {
  static let notoEmoji: NSFont? = {
    guard let url = BundledResources.root?.appendingPathComponent("NotoColorEmoji-sbix.ttf"),
      let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
      let desc = descs.first
    else { return nil }
    return CTFontCreateWithFontDescriptor(desc, Theme.Typography.chrome.pointSize, nil) as NSFont
  }()

  private enum Kind {
    case nerd, julia, emoji
  }

  private static func glyphKind(for scalar: Unicode.Scalar) -> Kind? {
    switch scalar.value {
    case 0xE000...0xF8FF, 0xF0000...0xFFFFD: return .nerd
    case 0x2800...0x28FF: return .julia
    default: return nil
    }
  }

  private static func kind(for ch: Character) -> Kind? {
    if let glyph = ch.unicodeScalars.first.flatMap(glyphKind(for:)) { return glyph }
    return (isEmojiPresentation(ch) || emojiPromoted(ch) != nil) ? .emoji : nil
  }

  static func needsAssignment(_ text: String) -> Bool {
    text.contains { kind(for: $0) != nil }
  }

  static func attributed(_ title: String, base: NSFont, emoji: NSFont?) -> AttributedString {
    var out = AttributedString()
    for segment in segments(title) {
      var run = AttributedString(segment.text)
      let font = segment.kind.flatMap {
        glyphFont(for: $0, size: base.pointSize, emoji: emoji)
      }
      if let font { run.font = Font(font as CTFont) }
      out += run
    }
    return out
  }

  static func nsAttributed(
    _ title: String, base: NSFont, emoji: NSFont?,
    attributes: [NSAttributedString.Key: Any]
  ) -> NSAttributedString {
    var plain = attributes
    plain[.font] = base
    guard needsAssignment(title) else {
      return NSAttributedString(string: title, attributes: plain)
    }
    let out = NSMutableAttributedString()
    for segment in segments(title) {
      var run = plain
      if let font = segment.kind.flatMap({
        glyphFont(for: $0, size: base.pointSize, emoji: emoji)
      }) {
        run[.font] = font
      }
      out.append(NSAttributedString(string: segment.text, attributes: run))
    }
    return out
  }

  static func width(_ title: String, base: NSFont, emoji: NSFont?) -> CGFloat {
    segments(title).reduce(0) { acc, segment in
      let font =
        segment.kind.flatMap { glyphFont(for: $0, size: base.pointSize, emoji: emoji) } ?? base
      return acc + (segment.text as NSString).size(withAttributes: [.font: font]).width
    }
  }

  private static func glyphFont(for kind: Kind, size: CGFloat, emoji: NSFont?) -> NSFont? {
    switch kind {
    case .nerd: return NSFont(name: "JetBrainsMonoNF-Regular", size: size)
    case .julia: return NSFont(name: "JuliaMono-Regular", size: size)
    case .emoji:
      guard let emoji else { return nil }
      return emoji.pointSize == size ? emoji : NSFont(descriptor: emoji.fontDescriptor, size: size)
    }
  }

  private static func segments(_ title: String) -> [(text: String, kind: Kind?)] {
    var result: [(text: String, kind: Kind?)] = []
    for ch in title {
      let k = kind(for: ch)
      let text = (k == .emoji ? emojiPromoted(ch) : nil) ?? String(ch)
      if !result.isEmpty, result[result.count - 1].kind == k {
        result[result.count - 1].text += text
      } else {
        result.append((text, k))
      }
    }
    return result
  }

  private static func isEmojiPresentation(_ ch: Character) -> Bool {
    ch.unicodeScalars.contains { $0.properties.isEmojiPresentation }
      || ch.unicodeScalars.contains { $0.value == 0xFE0F }
  }

  private static func emojiPromoted(_ ch: Character) -> String? {
    guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first,
      scalar.value > 0x7F, scalar.properties.isEmoji, !scalar.properties.isEmojiPresentation
    else { return nil }
    return String(ch) + "\u{FE0F}"
  }
}
