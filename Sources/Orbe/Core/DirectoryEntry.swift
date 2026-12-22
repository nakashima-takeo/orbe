import Darwin

/// `readdir` が返した項目の読み取り。
enum DirectoryEntry {
  /// 項目 `entry` の名前の生バイト。OS が返した項目の長さの内側だけを読む——項目の領域は `dirent` の宣言の大きさより小さい。
  static func nameBytes(_ entry: UnsafeMutablePointer<dirent>) -> [UInt8] {
    let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name)!
    let bounded = max(
      0, min(Int(entry.pointee.d_namlen), Int(entry.pointee.d_reclen) - nameOffset))
    let raw = UnsafeRawBufferPointer(
      start: UnsafeRawPointer(entry).advanced(by: nameOffset), count: bounded)
    return Array(raw.prefix { $0 != 0 })
  }
}
