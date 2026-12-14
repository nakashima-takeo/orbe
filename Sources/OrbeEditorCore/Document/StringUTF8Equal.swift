import Foundation

extension String {
  /// Unicode 正準等価（`String.==`）ではなく UTF-8 バイト列の厳密一致（NFC と NFD を区別）。
  /// 連続 UTF-8 ストレージ同士はポインタ一致の O(1) 短絡と `memcmp` で比較する。
  public func utf8Equals(_ other: String) -> Bool {
    let fast: Bool?? = utf8.withContiguousStorageIfAvailable { lhs in
      other.utf8.withContiguousStorageIfAvailable { rhs in
        guard lhs.count == rhs.count else { return false }
        guard lhs.count > 0, let lhsBase = lhs.baseAddress, let rhsBase = rhs.baseAddress else {
          return true
        }
        if lhsBase == rhsBase { return true }
        return memcmp(lhsBase, rhsBase, lhs.count) == 0
      }
    }
    if let result = fast ?? nil { return result }
    return utf8.elementsEqual(other.utf8)
  }
}

/// Unicode 正準等価ではなく UTF-8 バイト列の厳密一致。
public func utf8Equal(_ lhs: String, _ rhs: String) -> Bool {
  lhs.utf8Equals(rhs)
}

/// Optional 文字列の UTF-8 バイト列厳密一致。
public func utf8Equal(_ lhs: String?, _ rhs: String?) -> Bool {
  switch (lhs, rhs) {
  case (nil, nil): true
  case (let a?, let b?): a.utf8Equals(b)
  default: false
  }
}

/// 二重 Optional 文字列（未取得 `nil` と版不在 `.some(nil)` の区別）の UTF-8 バイト列厳密一致。
public func utf8Equal(_ lhs: String??, _ rhs: String??) -> Bool {
  switch (lhs, rhs) {
  case (nil, nil): true
  case (let a?, let b?): utf8Equal(a, b)
  default: false
  }
}
