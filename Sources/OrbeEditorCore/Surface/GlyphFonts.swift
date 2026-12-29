import CoreText
import Foundation
import os

public enum GlyphFonts {
  public struct Glyphs {
    fileprivate let slots: [UInt16]
    fileprivate let fonts: [CTFont]
    fileprivate let widths: [Float]

    public func font(at index: Int) -> CTFont? {
      let slot = slots[index]
      return slot >= Slot.firstFont ? fonts[Int(slot - Slot.firstFont)] : nil
    }

    public func sameFont(_ index: Int, _ other: Int) -> Bool { slots[index] == slots[other] }

    public func width(at index: Int) -> CGFloat? {
      let width = widths[index]
      return width.isNaN ? nil : CGFloat(width)
    }
  }

  fileprivate enum Slot {
    static let unknown: UInt16 = 0
    static let mixed: UInt16 = 1
    static let firstFont: UInt16 = 2
  }

  private struct Entry {
    var slot: UInt16
    var width: Float
  }

  private struct Table: @unchecked Sendable {
    let font: CTFont
    let coversASCII: Bool
    var fonts: [CTFont]
    var pages = [UInt16](repeating: 0, count: 256)
    var storage = [UInt16](repeating: Slot.unknown, count: 256)
    var advances = [Float](repeating: .nan, count: 256)
    var clusters: [ContiguousArray<UInt16>: Entry] = [:]

    init(font: CTFont) {
      self.font = font
      var units = (0x20...0x7E).map { UniChar($0) }
      var glyphs = [CGGlyph](repeating: 0, count: units.count)
      coversASCII = CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count)
      fonts = [font]
    }

    func slot(_ unit: UInt16) -> UInt16 {
      storage[Int(pages[Int(unit >> 8)]) << 8 | Int(unit & 0xFF)]
    }

    func advance(_ unit: UInt16) -> Float {
      advances[Int(pages[Int(unit >> 8)]) << 8 | Int(unit & 0xFF)]
    }

    mutating func set(_ entry: Entry, for cluster: ContiguousArray<UInt16>) {
      guard cluster.count == 1 else { return clusters[cluster] = entry }
      let unit = cluster[0]
      if pages[Int(unit >> 8)] == 0 {
        pages[Int(unit >> 8)] = UInt16(storage.count >> 8)
        storage.append(contentsOf: repeatElement(Slot.unknown, count: 256))
        advances.append(contentsOf: repeatElement(.nan, count: 256))
      }
      let index = Int(pages[Int(unit >> 8)]) << 8 | Int(unit & 0xFF)
      storage[index] = entry.slot
      advances[index] = entry.width
    }

    mutating func slot(of font: CTFont) -> UInt16 {
      if let index = fonts.firstIndex(where: { $0 === font })
        ?? fonts.firstIndex(where: { CFEqual($0, font) })
      {
        return UInt16(index) + Slot.firstFont
      }
      fonts.append(font)
      return UInt16(fonts.count - 1) + Slot.firstFont
    }
  }

  private static let tables = OSAllocatedUnfairLock<[Table]>(initialState: [])

  public static func glyphs(_ units: ContiguousArray<UInt16>, font: CTFont) -> Glyphs {
    var unknown: [Range<Int>] = []
    var lookup: Lookup
    var fonts: [CTFont]
    (lookup, fonts) = tables.withLockUnchecked { tables -> (Lookup, [CTFont]) in
      let table = index(of: font, in: &tables)
      return (read(units, tables[table], unknown: &unknown), tables[table].fonts)
    }
    guard !unknown.isEmpty else {
      return Glyphs(slots: lookup.slots, fonts: fonts, widths: lookup.widths)
    }
    let clusters = Set(unknown.map { ContiguousArray(units[$0]) })
    let found = Dictionary(uniqueKeysWithValues: clusters.map { ($0, alone($0, font: font)) })
    var assigned: [ContiguousArray<UInt16>: Entry] = [:]
    fonts = tables.withLockUnchecked { tables in
      let table = index(of: font, in: &tables)
      for (cluster, alone) in found {
        let entry = Entry(
          slot: alone.font.map { tables[table].slot(of: $0) } ?? Slot.mixed, width: alone.width)
        tables[table].set(entry, for: cluster)
        assigned[cluster] = entry
      }
      return tables[table].fonts
    }
    for range in unknown {
      let entry = assigned[ContiguousArray(units[range])]!
      for index in range { lookup.slots[index] = entry.slot }
      lookup.widths[range.lowerBound] = entry.width
    }
    return Glyphs(slots: lookup.slots, fonts: fonts, widths: lookup.widths)
  }

  public static func asciiWidths(_ font: CTFont) -> [CGFloat] {
    let glyphs = glyphs(ContiguousArray((0x20...0x7E).map { UInt16($0) }), font: font)
    return (0..<95).map { glyphs.width(at: $0) ?? 0 }
  }

  public static func coversASCII(_ font: CTFont) -> Bool {
    tables.withLockUnchecked { tables in tables[index(of: font, in: &tables)].coversASCII }
  }

  private static func index(of font: CTFont, in tables: inout [Table]) -> Int {
    if let index = tables.firstIndex(where: { $0.font === font })
      ?? tables.firstIndex(where: { CFEqual($0.font, font) })
    {
      return index
    }
    tables.append(Table(font: font))
    return tables.count - 1
  }

  private typealias Lookup = (slots: [UInt16], widths: [Float])

  private static func read(
    _ units: ContiguousArray<UInt16>, _ table: Table, unknown: inout [Range<Int>]
  ) -> Lookup {
    var slots = [UInt16](repeating: Slot.unknown, count: units.count)
    var widths = [Float](repeating: .nan, count: units.count)
    if units.allSatisfy(isStandalone) {
      for (index, unit) in units.enumerated() {
        let slot = table.slot(unit)
        slots[index] = slot
        widths[index] = table.advance(unit)
        if slot == Slot.unknown { unknown.append(index..<index + 1) }
      }
      return (slots, widths)
    }
    var location = 0
    for character in String(decoding: units, as: UTF16.self) {
      let range = location..<location + character.utf16.count
      location = range.upperBound
      let entry =
        range.count == 1
        ? Entry(
          slot: table.slot(units[range.lowerBound]), width: table.advance(units[range.lowerBound]))
        : table.clusters[ContiguousArray(units[range])] ?? Entry(slot: Slot.unknown, width: .nan)
      guard entry.slot != Slot.unknown else {
        unknown.append(range)
        continue
      }
      for index in range { slots[index] = entry.slot }
      widths[range.lowerBound] = entry.width
    }
    return (slots, widths)
  }

  private static func alone(_ cluster: ContiguousArray<UInt16>, font: CTFont) -> (
    font: CTFont?, width: Float
  ) {
    let string = cluster.withUnsafeBufferPointer {
      CFStringCreateWithCharacters(nil, $0.baseAddress, $0.count)!
    }
    let attributes: [CFString: Any] = [
      kCTFontAttributeName: font, kCTLanguageAttributeName: TextLanguage.neutral,
    ]
    let line = CTLineCreateWithAttributedString(
      CFAttributedStringCreate(nil, string, attributes as CFDictionary))
    let fonts = (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap(self.font(of:))
    return (
      fonts.first.flatMap { first in fonts.allSatisfy { CFEqual($0, first) } ? first : nil },
      Float(CTLineGetTypographicBounds(line, nil, nil, nil))
    )
  }

  public static func font(of run: CTRun) -> CTFont? {
    CFDictionaryGetValue(
      CTRunGetAttributes(run), Unmanaged.passUnretained(kCTFontAttributeName).toOpaque()
    ).map { Unmanaged<CTFont>.fromOpaque($0).takeUnretainedValue() }
  }

  private static func isStandalone(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x0000...0x000C, 0x000E...0x02FF, 0x0370...0x0482, 0x048A...0x058F, 0x1E00...0x1FFF,
      0x2010...0x20CF, 0x2100...0x2BFF, 0x2E00...0x3029, 0x3030...0x3098, 0x309B...0x9FFF,
      0xAC00...0xD7A3, 0xE000...0xFAFF, 0xFE10...0xFE1F, 0xFE30...0xFE6F, 0xFF00...0xFF9D,
      0xFFA0...0xFFEF, 0xFFFC, 0xFFFD:
      return true
    default:
      return false
    }
  }
}
