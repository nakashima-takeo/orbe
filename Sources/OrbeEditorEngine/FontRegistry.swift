import CoreText

final class FontRegistry {
  private var fonts: [(font: CTFont, isColor: Bool)] = []
  private var index: [String: UInt16] = [:]
  private var instances: [ObjectIdentifier: (font: CTFont, id: UInt16)] = [:]
  private static let instanceLimit = 256

  func id(_ font: CTFont) -> UInt16 {
    let key = "\(CTFontCopyPostScriptName(font) as String)@\(CTFontGetSize(font))"
    if let id = index[key] { return id }
    let id = UInt16(fonts.count)
    fonts.append((font, CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)))
    index[key] = id
    return id
  }

  func id(instance font: CTFont) -> UInt16 {
    let object = ObjectIdentifier(font)
    if let hit = instances[object] { return hit.id }
    if instances.count >= Self.instanceLimit { instances.removeAll() }
    let id = id(font)
    instances[object] = (font, id)
    return id
  }

  func font(_ id: UInt16) -> (font: CTFont, isColor: Bool) { fonts[Int(id)] }

  func isColor(_ id: UInt16) -> Bool { fonts[Int(id)].isColor }
}
