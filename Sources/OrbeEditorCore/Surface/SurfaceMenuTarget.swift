import Foundation

/// 右クリックで押した所の事実。面が選択とキャレットを置いた後の状態で作って渡し、メニューの項目は載せる側が決める。
public enum SurfaceMenuTarget: Equatable, Sendable {
  /// 本文（行番号の列と git ガターを含む）。
  case body(Body)
  /// 絵の差し込みの入力欄。
  case field
  /// 選べる文（絵の差し込みの文か、面の並びが描く絵の文）。
  case zoneText

  public struct Body: Equatable, Sendable {
    /// 行番号の列か git ガターの上か。
    public let isOnLineNumbers: Bool
    /// 選択の行（0 始まり）。選択が空ならキャレットの行。
    public let rows: ClosedRange<Int>
    /// 主の選択。
    public let selection: NSRange
    /// 選択が空のときの、キャレットの語（⌘⇧L が探す語）。
    public let word: NSRange?
    /// 押した字のリンクの元記述文字列（パーセント符号化前）。
    public let link: String?
    /// 本文を編集でき、貼れるものがあるか。
    public let canPaste: Bool
    /// 押した行。揃えるための空きの行・帯・絵・最終行より下なら nil。
    public let pressedRow: NumberSelectRow?
    /// 押した行の行番号選択の組（行番号で選べない行なら nil）。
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
