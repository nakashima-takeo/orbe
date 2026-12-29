import Foundation

public enum SurfaceMenuTarget: Equatable, Sendable {
  case body(Body)
  case field
  case zoneText

  public struct Body: Equatable, Sendable {
    public let isOnLineNumbers: Bool
    public let rows: ClosedRange<Int>
    public let selection: NSRange
    public let word: NSRange?
    public let link: String?
    public let canPaste: Bool
    public let pressedRow: NumberSelectRow?
    public let numberSelectGroup: Int?

    public init(
      isOnLineNumbers: Bool, rows: ClosedRange<Int>, selection: NSRange, word: NSRange?,
      link: String?, canPaste: Bool, pressedRow: NumberSelectRow?, numberSelectGroup: Int?
    ) {
      self.isOnLineNumbers = isOnLineNumbers
      self.rows = rows
      self.selection = selection
      self.word = word
      self.link = link
      self.canPaste = canPaste
      self.pressedRow = pressedRow
      self.numberSelectGroup = numberSelectGroup
    }
  }
}
