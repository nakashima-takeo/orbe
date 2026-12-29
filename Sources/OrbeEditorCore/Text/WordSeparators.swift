import Foundation

public enum WordSeparators {
  public static let characters = "`~!@#$%^&*()-=+[{]}\\|;:'\",.<>/?"
  public static let units: Set<UInt16> = Set(characters.utf16)
}
