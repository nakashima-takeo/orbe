import Foundation

/// 文書の行 `line` か、その前の差し込みの中の差し込んだ行（`offset`。負で、下から数える——−1 は文書の行のすぐ上の差し込んだ
/// 行。0 なら文書の行そのもの）と、その項目の上端から何段下か `segment`（項目の高さで止まる）。絵の差し込みと空きの高さを数えないので、それらの高さが
/// 変わっても同じ差し込んだ行を指す——表示の単位の段（`RowPosition`）とは別の座標。
public struct LineRow: Hashable, Sendable {
  public let line: Int
  public let offset: Int
  public let segment: Int

  public init(line: Int, offset: Int = 0, segment: Int = 0) {
    self.line = line
    self.offset = offset
    self.segment = segment
  }
}
