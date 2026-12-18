import Foundation

/// 開いている diff（差分の並びの区画 1 つ）ごとの、PR のコメントの書き込みの見せ方——書き込みの対象ごとの結果の帯と、スレッド
/// ごとの、結果を待っている返信のボタン。帯と送信中の返信のボタンの持ち主はここだけで、絵の差し込みは、今この区画の差分
/// 1 つを出しているコメントの層が、ここから写したもの。差分の並びが区画ごとに持つので、区画の差分 1 つとそのコメントの層を
/// 手放しても（区画を畳む・見えている範囲から遠ざかる）残り、層を手放した後に届いた結果も、作り直した層が出す。
@MainActor
final class PrCommentWrites {
  /// 書き込みの対象 → 最後の書き込みの結果の帯（次の書き込みを始めたら消す）。
  private(set) var bands: [PullRequestState.ReviewTarget: PrCommentBand] = [:]
  /// スレッドの id → 押して受け付けられ、結果を待っている返信のボタン。
  private(set) var sendingReplies: [String: PrCommentControl] = [:]
  /// 対象の帯か送信中の返信のボタンが変わった（今この区画の差分 1 つを出しているコメントの層が、絵の差し込みへ写す）。
  var onChange: ((PullRequestState.ReviewTarget) -> Void)?
  /// 書き込みの結果の帯が届いた（差分の並びが、区画を畳んでいれば開く——畳んだ区画には帯を出す所が無いため）。
  var onBand: (() -> Void)?

  /// 対象 `target` の帯を `band` にする（書き込みを始めた・押したその場で断った）。
  func setBand(_ band: PrCommentBand?, of target: PullRequestState.ReviewTarget) {
    bands[target] = band
    onChange?(target)
  }

  /// 対象 `target` の書き込みの結果の帯 `band` が届いた。
  func receive(_ band: PrCommentBand, for target: PullRequestState.ReviewTarget) {
    setBand(band, of: target)
    onBand?()
  }

  /// スレッド `thread` の、結果を待っている返信のボタンを `control` にする（結果が届いたら nil）。
  func setSendingReply(_ control: PrCommentControl?, to thread: String) {
    sendingReplies[thread] = control
    onChange?(.thread(thread))
  }
}
