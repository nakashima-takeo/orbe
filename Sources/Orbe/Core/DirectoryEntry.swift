import Darwin

enum DirectoryEntry {
  static func nameBytes(_ entry: UnsafeMutablePointer<dirent>) -> [UInt8] {
    let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name)!
    let bounded = max(
      0, min(Int(entry.pointee.d_namlen), Int(entry.pointee.d_reclen) - nameOffset))
    let raw = UnsafeRawBufferPointer(
      start: UnsafeRawPointer(entry).advanced(by: nameOffset), count: bounded)
    return Array(raw.prefix { $0 != 0 })
  }
}
