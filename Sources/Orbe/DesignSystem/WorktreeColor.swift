import Foundation

enum WorktreeColor {
  static func index(forKey key: String) -> Int {
    let name = (key as NSString).lastPathComponent.precomposedStringWithCanonicalMapping
    var h: UInt32 = 0x811c_9dc5
    for b in name.utf8 {
      h ^= UInt32(b)
      h = h &* 0x0100_0193
    }
    return Int(h % UInt32(WorktreePalette.count))
  }
}
