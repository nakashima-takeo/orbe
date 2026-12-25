import AppKit
import CoreText
import Foundation

enum FontCatalog {
  static func names() -> [String] {
    families(where: isMonospace)
  }

  static func allNames() -> [String] {
    families { _ in true }
  }

  static func resolve(family: String, size: CGFloat) -> NSFont? {
    let descriptor = NSFontDescriptor(fontAttributes: [.family: family])
    guard let matched = descriptor.matchingFontDescriptor(withMandatoryKeys: [.family]) else {
      return nil
    }
    return NSFont(descriptor: matched, size: size)
  }

  private static func families(where include: (CTFontDescriptor) -> Bool) -> [String] {
    let collection = CTFontCollectionCreateFromAvailableFonts(nil)
    guard
      let descriptors = CTFontCollectionCreateMatchingFontDescriptors(collection)
        as? [CTFontDescriptor]
    else { return [] }

    var families: Set<String> = []
    for descriptor in descriptors {
      guard include(descriptor),
        let family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute)
          as? String
      else { continue }
      families.insert(family)
    }
    return families.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
  }

  private static func isMonospace(_ descriptor: CTFontDescriptor) -> Bool {
    guard
      let traits = CTFontDescriptorCopyAttribute(descriptor, kCTFontTraitsAttribute)
        as? [CFString: Any],
      let symbolic = traits[kCTFontSymbolicTrait] as? UInt32
    else { return false }
    return CTFontSymbolicTraits(rawValue: symbolic).contains(.traitMonoSpace)
  }
}
