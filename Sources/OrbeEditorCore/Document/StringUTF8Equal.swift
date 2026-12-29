import Foundation

extension String {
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

public func utf8Equal(_ lhs: String?, _ rhs: String?) -> Bool {
  switch (lhs, rhs) {
  case (nil, nil): true
  case (let a?, let b?): a.utf8Equals(b)
  default: false
  }
}

public func utf8Equal(_ lhs: String??, _ rhs: String??) -> Bool {
  switch (lhs, rhs) {
  case (nil, nil): true
  case (let a?, let b?): utf8Equal(a, b)
  default: false
  }
}
